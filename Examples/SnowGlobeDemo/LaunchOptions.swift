import Foundation
import os

/// The demo's command-line options, read in one place. A mistyped flag, a
/// missing value or a value that is not a number is reported at launch (on
/// standard error and in the unified log) instead of being ignored silently.
/// Single-dash arguments (`-NSDocumentRevisionsDebugMode YES` and other
/// AppKit/Xcode settings) are left alone.
struct LaunchOptions: Sendable {
    enum Kind: Sendable {
        /// A number; values outside the range are clamped where they are used.
        case number(ClosedRange<Double>)
        case choice([String])
        case text
    }

    /// Flags that take the next argument as their value.
    static let valueFlags: [String: Kind] = [
        "--preview-activity": .number(GlobeDisplay.effortRange),
        "--particle-limit": .number(DemoTuning.particleLimitRange),
        "--particle-size": .number(DemoTuning.particleSizeRange),
        "--glass-effect": .number(DemoTuning.glassEffectRange),
        "--transparency": .number(DemoTuning.transparencyRange),
        "--settle-after": .number(0...Double.greatestFiniteMagnitude),
        "--activity-source": .choice(ActivitySource.allCases.map(\.rawValue)),
        "--activity-log": .text,
        "--window-info": .text,
    ]
    /// Flags that stand alone.
    static let switches: Set<String> = ["--light", "--disc", "--floating", "--embedded",
                                        "--disconnected", "--reset-settings"]
    static let current = LaunchOptions(CommandLine.arguments)

    /// What was wrong with the arguments, one line each, already worded for a person.
    private(set) var problems: [String] = []
    private var values: [String: String] = [:]
    private var present: Set<String> = []

    /// `arguments[0]` is the program path, as in `CommandLine.arguments`.
    init(_ arguments: [String]) {
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            index += 1
            guard argument.hasPrefix("--") else { continue }
            if let kind = Self.valueFlags[argument] {
                // Any following "--" word is the next option, known or not, so
                // a mistyped flag is reported instead of becoming the value.
                guard index < arguments.count, !arguments[index].hasPrefix("--") else {
                    problems.append("\(argument) needs a value; ignored")
                    continue
                }
                let value = arguments[index]
                index += 1
                if values[argument] != nil {
                    problems.append("\(argument) is given more than once; using the first")
                } else if let problem = Self.problem(with: value, kind) {
                    problems.append("\(argument) \(value): \(problem)")
                    if case .number(let range) = kind, let number = Double(value), number.isFinite,
                       !range.contains(number) {
                        values[argument] = value  // usable; clamped where it is read
                    }
                } else {
                    values[argument] = value
                }
            } else if Self.switches.contains(argument) {
                present.insert(argument)
            } else {
                problems.append("unknown option \(argument)")
            }
        }
    }

    func has(_ flag: String) -> Bool {
        assert(Self.switches.contains(flag), "\(flag) is not a known switch")
        return present.contains(flag)
    }

    func value(_ flag: String) -> String? {
        assert(Self.valueFlags[flag] != nil, "\(flag) is not a known option")
        return values[flag]
    }

    /// The flag's number, if it was given one that is finite.
    func number(_ flag: String) -> Double? {
        value(flag).flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil }
    }

    /// Report each problem on standard error and in the unified log.
    func report() {
        guard !problems.isEmpty else { return }
        let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "SnowGlobeDemo", category: "launch")
        for problem in problems {
            logger.warning("Launch option: \(problem, privacy: .public)")
            FileHandle.standardError.write(Data("Snow Globe: \(problem)\n".utf8))
        }
    }

    private static func problem(with value: String, _ kind: Kind) -> String? {
        switch kind {
        case .text:
            return nil
        case .choice(let choices):
            return choices.contains(value) ? nil : "not one of \(choices.joined(separator: ", ")); ignored"
        case .number(let range):
            guard let number = Double(value), number.isFinite else { return "not a number; ignored" }
            if range.contains(number) { return nil }
            let limit = number < range.lowerBound ? range.lowerBound : range.upperBound
            return "outside the allowed range; using \(limit.formatted())"
        }
    }
}
