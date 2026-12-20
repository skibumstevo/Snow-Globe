import Metal

/// How time reaches the shader.
///
/// The renderer keeps its clocks as `Double` seconds since it started, so they
/// never lose precision on the CPU. The GPU only has 32-bit floats, which get
/// coarser as they grow: a float's step is 4 ms from 9.1 hours, 16 ms from
/// 1.5 days, 31 ms from 3.03 days and 0.25 s from 24 days. So every clock is sent
/// modulo `period`, and the shader makes every time-driven term exactly
/// periodic over that same period (see the clock helpers in Particles.metal).
/// The wrap is then invisible, and the shader sees time just as finely after
/// a month as in the first hour.
enum ShaderClock {
    /// 8,192 s, about 2 h 17 min. A power of two, so the shader's `n/period`
    /// factors are exact in `Float`, and every time below it has a step of at
    /// most 0.49 ms. The noise pattern repeats once per period.
    static let period: Double = 8192

    /// `TIME_PERIOD` in Particles.metal is a function constant at this index,
    /// set from `period`, so the two sides cannot disagree.
    static let functionConstantIndex = 0

    /// A clock in seconds as the shader receives it: reduced modulo `period`,
    /// then rounded to `Float`. Always in `[0, period)`.
    static func gpuTime(_ seconds: Double) -> Float {
        let wrapped = seconds - period * (seconds / period).rounded(.down)
        let value = Float(wrapped)
        // Rounding to Float can land exactly on the period; that is time zero.
        return value < Float(period) ? value : 0
    }

    /// The function constants every pipeline is created with.
    static var functionConstants: MTLFunctionConstantValues {
        let values = MTLFunctionConstantValues()
        var periodValue = Float(period)
        values.setConstantValue(&periodValue, type: .float, index: functionConstantIndex)
        return values
    }

    /// A shader function specialized with `functionConstants`.
    static func function(_ name: String, in library: MTLLibrary) throws -> MTLFunction {
        try library.makeFunction(name: name, constantValues: functionConstants)
    }
}
