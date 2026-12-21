#if os(macOS)
@testable import SnowGlobe
import AppKit
import Metal
import CoreVideo
import simd

/// Run the exact production kernels offscreen for reproducible visual inspection
/// and numerical checks. PNG previews are SDR; HDR peaks are recorded separately.
@MainActor
enum RenderValidation {
    private static func floatFromHalf(_ bits: UInt16) -> Float {
        let sign = UInt32(bits & 0x8000) << 16
        let exponent = UInt32((bits >> 10) & 0x1f)
        let mantissa = UInt32(bits & 0x03ff)
        if exponent == 0 {
            let magnitude = Float(mantissa) * 5.960464477539063e-8
            return sign == 0 ? magnitude : -magnitude
        }
        let convertedExponent: UInt32 = exponent == 31 ? 255 : exponent + 112
        return Float(bitPattern: sign | (convertedExponent << 23) | (mantissa << 13))
    }

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw RendererFailure.unavailable(message) }
    }

    static func run(directory: String, speechAudioURL: URL) throws {
        try require(MemoryLayout<Particle>.stride == 64, "Particle CPU/GPU layout mismatch")
        try require(MemoryLayout<Uniforms>.stride == 304, "Uniform CPU/GPU layout mismatch")
        let output = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        // Keep established visual regressions at their reference settings.
        var renderer = try ParticleRenderer(initialDisc: 0, initialIdleSpeed: 1.35, initialDensity: 1, initialSize: 1, initialTrailLength: 0.25)
        print("GPU: \(renderer.device.name)")

        func advance(_ seconds: Double) throws {
            let steps = Int(seconds / Double(ParticleRenderer.fixedStep))
            for start in stride(from: 0, to: steps, by: 8) {
                guard let command = renderer.queue.makeCommandBuffer() else {
                    throw RendererFailure.unavailable("Validation command allocation failed")
                }
                for _ in start..<min(start+8,steps) { renderer.step(command: command) }
                command.commit()
                command.waitUntilCompleted()
                if let error = command.error { throw error }
            }
        }

        func stats() throws -> [String: Any] {
            let data = renderer.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
            var visible = [Int](repeating: 0, count: 5)
            var angularMomentum = [SIMD3<Float>](repeating: .zero, count: 5)
            var collisionCount = 0
            var maxRadius: Float = 0
            var energy: Float = 0
            var totalSpeed: Float = 0
            var nearWall = 0, wallGliding = 0, aboveEquator = 0
            var centralParticles = 0
            var lowY: Float = 1, highY: Float = -1
            var left: Float = 1, right: Float = -1
            for id in 0..<ParticleRenderer.particleCount {
                let p = data[id]
                let values = [p.position, p.velocity, p.orbit, p.appearance]
                try require(values.allSatisfy { vector in (0..<4).allSatisfy { vector[$0].isFinite } }, "Non-finite particle at \(id)")
                maxRadius = max(maxRadius, length(SIMD3(p.position.x,p.position.y,p.position.z)))
                if p.position.w > 0.2 {
                    visible[Int(p.orbit.w)] += 1
                    energy += p.appearance.y
                    if p.velocity.w > 0.03 { collisionCount += 1 }
                    let position = SIMD3(p.position.x,p.position.y,p.position.z)
                    let velocity = SIMD3(p.velocity.x,p.velocity.y,p.velocity.z)
                    angularMomentum[Int(p.orbit.w)] += cross(position,velocity)
                    totalSpeed += length(velocity)*renderer.motionRate
                    if length(position) < 0.45 { centralParticles += 1 }
                    let projectedX = p.position.x * 3.8 / (3.8-p.position.z)
                    left = min(left,projectedX)
                    right = max(right,projectedX)
                    lowY = min(lowY,p.position.y)
                    highY = max(highY,p.position.y)
                    if p.position.y > 0 { aboveEquator += 1 }
                    if length(position) > 0.87 {
                        nearWall += 1
                        if abs(dot(normalize(position),velocity)) < length(velocity)*0.35 {
                            wallGliding += 1
                        }
                    }
                }
            }
            try require(maxRadius <= 0.941, "Particle escaped the glass sphere")
            return ["visibleByCurrent": visible, "collisionAfterglows": collisionCount,
                    "maxRadius": maxRadius, "meanEnergy": energy/Float(max(1,visible.reduce(0,+))),
                    "nearWall": nearWall, "glidingAlongWall": wallGliding,
                    "aboveEquator": aboveEquator, "verticalExtent": [lowY,highY],
                    "horizontalExtent": [left,right],
                    "meanSpeed": totalSpeed/Float(max(1,visible.reduce(0,+))),
                    "motionRate": renderer.motionRate,
                    "spinAxes": angularMomentum.map { v -> [Float] in
                        let axis = v / max(0.0001, length(v))
                        return [axis.x,axis.y,axis.z]
                    },
                    "centralParticles": centralParticles, "discBlend": renderer.disc, "effectiveDisc": renderer.effectiveDisc,
                    "density": renderer.density, "particleSize": renderer.particleSize, "idleSpeed": renderer.idleSpeed, "trailLength": renderer.trailLength, "sparkleLevel": renderer.sparkleLevel,
                    "smoothedActivity": renderer.activity]
        }

        var report: [String: Any] = ["gpu": renderer.device.name, "particleCount": ParticleRenderer.particleCount,
                                     "fixedStepHz": 120, "pngColorSpace": "Display P3 SDR, highlights clipped for preview"]
        for (name, level) in [("idle",Float(0)),("gathering",Float(0.32)),("flow",Float(0.64)),("maximum",Float(1))] {
            renderer.targetActivity = level
            try advance(4.5)
            var state = try stats()
            if name == "idle" {
                try require((state["visibleByCurrent"] as! [Int]).dropFirst().allSatisfy { $0 == 0 }, "Extra idle currents are visible")
                try require((state["meanEnergy"] as! Float) < 0.001, "Idle particles gained color")
                let extent = state["verticalExtent"] as! [Float]
                // "> 1.2" holds near the start of a run, where this regression
                // measures it, not at any time: the idle extent varies with the
                // clocks' reading (1.02 at 3,100 s, 1.15 at 4,400 s).
                try require(extent[1]-extent[0] > 1.2, "Idle cloud failed to occupy the globe vertically")
                try require((state["aboveEquator"] as! Int) > 300, "Idle cloud is still concentrated at the bottom")
                try require((state["meanSpeed"] as! Float) < 0.13, "Idle cloud lost its gentle pace")
            }
            if name == "maximum" {
                try require((state["visibleByCurrent"] as! [Int]).allSatisfy { $0 > 2000 }, "Maximum activity is missing a current")
                try require((state["collisionAfterglows"] as! Int) > 0, "Crossing currents produced no collisions")
                try require((state["nearWall"] as! Int) > 1000, "Active currents are not reaching the glass")
                try require((state["nearWall"] as! Int) < 16000, "Active currents have collapsed into a hollow shell")
                try require((state["glidingAlongWall"] as! Int) > 500, "Wall contacts are not preserving tangential flow")
                let extent = state["verticalExtent"] as! [Float]
                try require(extent[1]-extent[0] > 1.5, "Active flow is not filling the globe vertically")
            }
            if name == "gathering" {
                try require((state["aboveEquator"] as! Int) > 50, "Low activity failed to lift wisps into the upper globe")
            }
            for (appearance, value) in [("dark",Float(1)),("light",Float(0))] {
                renderer.targetDark = value
                try advance(1.2)
                let peak = try snapshot(renderer, url: output.appendingPathComponent("\(name)-\(appearance).png"), width: 1200, height: 1000)
                state["\(appearance)PeakLinearValue"] = peak.peak
                if name == "maximum" && appearance == "dark" {
                    try require(peak.peak > 1, "HDR render did not preserve values above SDR white")
                }
            }
            report[name] = state
            print("\(name): \(state)")
        }

        // Abrupt input must change the smoothed state by only a small amount.
        let before = renderer.activity
        renderer.targetActivity = 0
        try advance(0.025)
        try require(before-renderer.activity < 0.10, "Activity transition snapped")
        try advance(9)
        let settled = try stats()
        try require(renderer.activity < 0.001, "Activity failed to return to idle")
        try require((settled["visibleByCurrent"] as! [Int]).dropFirst().allSatisfy { $0 == 0 }, "Upper currents failed to retire")
        try require((settled["meanEnergy"] as! Float) < 0.001, "Settled idle cloud retained color")
        try require((settled["meanSpeed"] as! Float) < 0.13, "Settled idle cloud retained high speed")
        report["settledAfterMaximum"] = settled

        // A portrait-size drawable confirms aspect-preserving resize behavior.
        renderer.targetDark = 1
        try advance(1)
        _ = try snapshot(renderer, url: output.appendingPathComponent("idle-portrait.png"), width: 700, height: 1100)

        // Measure the actual flow at midpoint: two populated currents with
        // perpendicular angular-momentum axes and opposite circulation signs.
        var midpoint: [String: Any] = [:]
        renderer.targetActivity = 0.5
        for (shape, disc) in [("ring",Float(0)),("disc",Float(1))] {
            renderer.targetDisc = disc
            try advance(12)
            let state = try stats()
            let currents = state["visibleByCurrent"] as! [Int]
            let axes = state["spinAxes"] as! [[Float]]
            let primary = SIMD3<Float>(axes[0][0],axes[0][1],axes[0][2])
            let secondary = SIMD3<Float>(axes[1][0],axes[1][1],axes[1][2])
            try require(currents[0] > 5000 && currents[1] > 2300 && currents.dropFirst(2).allSatisfy { $0 == 0 },
                        "Midpoint must show exactly two populated currents in \(shape)")
            try require(abs(dot(primary,secondary)) < 0.25,
                        "Midpoint current planes are not approximately perpendicular in \(shape)")
            let localPrimary = renderer.ringOrientation.inverse.act(primary)
            let localSecondary = renderer.ringOrientation.inverse.act(secondary)
            try require(localPrimary.y < -0.5 && localSecondary.z > 0.5,
                        "Midpoint currents lost opposing circulation in \(shape)")
            midpoint[shape] = state
            for (appearance, dark) in [("dark",Float(1)),("light",Float(0))] {
                renderer.targetDark = dark
                try advance(1.2)
                _ = try snapshot(renderer, url: output.appendingPathComponent("midpoint-\(shape)-\(appearance).png"), width: 1200, height: 1000)
            }
        }
        report["midpoint"] = midpoint

        var comparisons: [String: Any] = [:]
        for (name, level) in [("idle",Float(0)),("active",Float(0.4)),("maximum",Float(1))] {
            renderer.targetActivity = level
            renderer.targetDisc = 0
            renderer.targetDark = 1
            try advance(12)
            let ringState = try stats()
            _ = try snapshot(renderer, url: output.appendingPathComponent("compare-\(name)-ring-dark.png"), width: 1200, height: 1000)
            renderer.targetDark = 0
            try advance(1.2)
            _ = try snapshot(renderer, url: output.appendingPathComponent("compare-\(name)-ring-light.png"), width: 1200, height: 1000)

            let positions = renderer.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
            let before = (0..<ParticleRenderer.particleCount).map { positions[$0].position }
            renderer.targetDisc = 1
            try advance(0.025)
            try require(renderer.disc < 0.06, "Shape control snapped to the new geometry")
            let after = renderer.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
            for id in 0..<ParticleRenderer.particleCount {
                let delta = after[id].position-before[id]
                try require(length(SIMD3(delta.x,delta.y,delta.z)) < 0.10, "Shape change teleported a particle")
            }
            try advance(12)
            let discState = try stats()
            if level <= 0.4 {
                try require(renderer.effectiveDisc > 0.999, "Low-effort disc lost its fullness")
                // Ring's organic return plumes can temporarily cross the
                // center too. Judge Disc's retained interior population rather
                // than comparing cloud counts at unrelated flow phases.
                let visible = (discState["visibleByCurrent"] as! [Int]).reduce(0,+)
                try require((discState["centralParticles"] as! Int) > visible/10,
                            "Disc mode did not retain a filled center at \(name)")
            } else {
                try require(renderer.effectiveDisc < 0.001, "Maximum effort retained the disc guide")
                try require((discState["nearWall"] as! Int) > 1000 && (discState["centralParticles"] as! Int) < 500,
                            "High-effort disc failed to release particles toward the glass")
            }
            try require((discState["visibleByCurrent"] as! [Int]) == (ringState["visibleByCurrent"] as! [Int]),
                        "Shape change altered particle admission")
            try require(abs((discState["meanEnergy"] as! Float)-(ringState["meanEnergy"] as! Float)) < 0.03,
                        "Shape change altered particle energy")
            _ = try snapshot(renderer, url: output.appendingPathComponent("compare-\(name)-disc-light.png"), width: 1200, height: 1000)
            renderer.targetDark = 1
            try advance(1.2)
            _ = try snapshot(renderer, url: output.appendingPathComponent("compare-\(name)-disc-dark.png"), width: 1200, height: 1000)
            renderer.targetDisc = 0
            try advance(12)
            let returned = try stats()
            try require(renderer.disc < 0.001, "Shape did not return to Ring")
            try require(renderer.effectiveDisc < 0.001, "Returning to Ring retained disc guidance")
            comparisons[name] = ["ring": ringState,"disc": discState,"returnedToRing": returned]
            print("Shape \(name): center particles Ring=\(ringState["centralParticles"]!), Disc=\(discState["centralParticles"]!), restored Ring=\(returned["centralParticles"]!)")
        }
        report["shapeComparison"] = comparisons

        // Descending energy restores the center without toggling away from Disc.
        renderer.targetDisc = 1
        for level: Float in [0.85, 0.70, 0.55, 0.40] {
            renderer.targetActivity = level
            try advance(12)
            let state = try stats()
            report["discCooling-\(level)"] = state
            _ = try snapshot(renderer, url: output.appendingPathComponent("disc-cooling-\(level).png"), width: 1000, height: 1000)
        }
        let cooled = try stats()
        try require(renderer.effectiveDisc > 0.999 && (cooled["centralParticles"] as! Int) > 700,
                    "Cooling to 40% did not restore the full disc")

        renderer.targetActivity = 0
        renderer.targetDark = 0
        try advance(12)
        var densityCounts: [Int] = []
        for density: Float in [ParticleRenderer.minimumDensity, 1, 2] {
            let oldDensity = renderer.density
            renderer.targetDensity = density
            try advance(0.025)
            try require(abs(renderer.density-oldDensity) < 0.10, "Density change snapped")
            try advance(4)
            let state = try stats()
            densityCounts.append((state["visibleByCurrent"] as! [Int]).reduce(0,+))
            try require((state["meanEnergy"] as! Float) < 0.001 && (state["meanSpeed"] as! Float) < 0.13,
                        "Density changed the idle energy or pace")
            report["density-\(density)"] = state
            _ = try snapshot(renderer, url: output.appendingPathComponent("density-\(density).png"), width: 1000, height: 1000)
        }
        try require(densityCounts[0] < densityCounts[1]/2 && densityCounts[2] > densityCounts[1]*17/10,
                    "Density control did not change actual visible particle population")
        renderer.targetDensity = 1
        renderer.targetSize = 0.5
        try advance(4)
        let small = try snapshot(renderer, url: output.appendingPathComponent("size-small.png"), width: 1000, height: 1000)
        let sizeCount = (try stats()["visibleByCurrent"] as! [Int])
        renderer.targetSize = 20
        try advance(0.025)
        try require(renderer.particleSize < 2.5, "Particle size snapped")
        try advance(4)
        let large = try snapshot(renderer, url: output.appendingPathComponent("size-large.png"), width: 1000, height: 1000)
        try require(large.coloredPixels > small.coloredPixels*3, "Size control did not enlarge rendered particles")
        try require((try stats()["visibleByCurrent"] as! [Int]) == sizeCount, "Size changed particle admission")
        report["sizeCoverage"] = ["small": small.coloredPixels, "large": large.coloredPixels]

        // A disc opened directly at rest must touch the glass throughout slow
        // circulation, while retaining an interior population and idle speed.
        renderer.targetActivity = 0
        renderer.targetDensity = 1
        renderer.targetSize = 1
        try advance(5)
        try renderer.reset()
        var restingSamples: [[String: Any]] = []
        for sample in 0..<7 {
            let state = try stats()
            let count = (state["visibleByCurrent"] as! [Int]).reduce(0,+)
            let extent = state["horizontalExtent"] as! [Float]
            try require((state["nearWall"] as! Int) > count/5 &&
                        (state["glidingAlongWall"] as! Int) > count/6,
                        "Resting disc lost sustained glass contact at sample \(sample)")
            try require((state["centralParticles"] as! Int) > count/12,
                        "Resting disc collapsed into a hollow ring")
            try require(extent[0] < -0.85 && extent[1] > 0.85,
                        "Resting disc no longer reaches both visible sides of the glass")
            try require((state["meanSpeed"] as! Float) < 0.13 &&
                        (state["meanEnergy"] as! Float) < 0.001,
                        "Glass contact changed the idle pace or energy")
            restingSamples.append(state)
            if sample == 0 || sample == 6 {
                _ = try snapshot(renderer, url: output.appendingPathComponent("resting-disc-\(sample).png"), width: 1000, height: 1000)
            }
            try advance(6)
        }
        report["restingGlassContact"] = restingSamples

        // Start identical prewarmed clouds with different clock floors and
        // measure physical displacement over the same real-time interval.
        func idleTravel(speed: Float) throws -> Float {
            let probe = try ParticleRenderer(initialDisc: 1, initialIdleSpeed: speed, initialDensity: 1, initialSize: 1, initialTrailLength: 0.25)
            let data = probe.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
            let ids = (0..<ParticleRenderer.particleCount).filter { data[$0].position.w > 0.2 }
            let before = ids.map { data[$0].position }
            let command = probe.queue.makeCommandBuffer()!
            for _ in 0..<24 { probe.step(command: command) }
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            let after = probe.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
            var total: Float = 0
            for (index,id) in ids.enumerated() {
                let delta = after[id].position-before[index]
                total += length(SIMD3(delta.x,delta.y,delta.z))
                try require(after[id].appearance.y < 0.001, "Idle speed injected activity color")
            }
            return total/Float(ids.count)
        }
        let slowTravel = try idleTravel(speed: 0.5)
        let originalTravel = try idleTravel(speed: 1)
        let defaultTravel = try idleTravel(speed: ParticleRenderer.defaultIdleSpeed)
        let fastTravel = try idleTravel(speed: ParticleRenderer.maximumIdleSpeed)
        try require(fastTravel > slowTravel*4, "Idle speed control did not increase actual movement")
        try require(defaultTravel > originalTravel*3.2 && defaultTravel < originalTravel*4.8,
                    "New idle default did not provide the intended 4× speed increase")
        let oldFloor = renderer.idleSpeed
        renderer.targetIdleSpeed = ParticleRenderer.maximumIdleSpeed
        try advance(0.025)
        try require(renderer.idleSpeed-oldFloor < 0.2, "Idle speed slider snapped")
        try advance(4)
        let fastIdle = try stats()
        try require((fastIdle["visibleByCurrent"] as! [Int]).dropFirst().allSatisfy { $0 == 0 } &&
                    (fastIdle["meanEnergy"] as! Float) < 0.001, "Idle speed admitted activity currents or colors")
        report["idleSpeedControl"] = ["slowTravel": slowTravel,"originalTravel": originalTravel,
                                      "defaultTravel": defaultTravel,"fastTravel": fastTravel,"fastIdle": fastIdle]
        renderer.targetIdleSpeed = 1.35

        // Exercise the crowded collision path at the largest supported settings.
        renderer.targetActivity = 1
        renderer.targetDensity = 2
        renderer.targetSize = 20
        try advance(10)
        report["maximumDensity"] = try stats()
        _ = try snapshot(renderer, url: output.appendingPathComponent("maximum-density-size.png"), width: 700, height: 900)

        renderer.targetActivity = 0.5
        renderer.targetDensity = 0.25
        renderer.targetSize = 1
        try advance(10)
        let history = renderer.history.contents().bindMemory(to: SIMD4<Float>.self,
            capacity: ParticleRenderer.historySamples*ParticleRenderer.particleCount)
        let particles = renderer.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
        for sample in 0..<ParticleRenderer.historySamples {
            for id in stride(from: 0, to: ParticleRenderer.particleCount, by: 37) {
                let p = history[sample*ParticleRenderer.particleCount+id]
                try require((0..<4).allSatisfy { p[$0].isFinite } && length(SIMD3(p.x,p.y,p.z)) <= 0.941,
                            "Trail history contains an invalid or escaped position")
            }
        }
        for id in stride(from: 0, to: ParticleRenderer.particleCount, by: 37) {
            let newest = history[Int(renderer.historyCursor)*ParticleRenderer.particleCount+id]
            try require(length(newest-particles[id].position) < 0.00001, "Trail head detached from its particle")
        }
        var trailChecks: [String: Any] = [:]
        for (appearance, dark) in [("dark",Float(1)),("light",Float(0))] {
            renderer.targetDark = dark
            try advance(1.5)
            // Freeze the simulation while comparing path coverage and the exact
            // no-trail image, so natural flow drift cannot affect the result.
            let off = try snapshot(renderer, url: output.appendingPathComponent("trails-\(appearance)-off.png"), width: 1000, height: 1000, trailLength: 0)
            let short = try snapshot(renderer, url: output.appendingPathComponent("trails-\(appearance)-short.png"), width: 1000, height: 1000, trailLength: 0.25)
            let long = try snapshot(renderer, url: output.appendingPathComponent("trails-\(appearance)-long.png"), width: 1000, height: 1000, trailLength: 1)
            let restored = try snapshot(renderer, url: output.appendingPathComponent("trails-\(appearance)-restored.png"), width: 1000, height: 1000, trailLength: 0)
            let shortCoverage = short.changedPixels(from: off)
            let longCoverage = long.changedPixels(from: off)
            try require(longCoverage > shortCoverage && shortCoverage > 100,
                        "Longer trails failed to increase visible path coverage in \(appearance)")
            try require(off.pixelHash == restored.pixelHash, "Zero trail length did not restore the original particle render")
            trailChecks[appearance] = ["shortTrailPixels": shortCoverage,"longTrailPixels": longCoverage]
        }
        let oldTrail = renderer.trailLength
        renderer.targetTrailLength = 1
        try advance(0.025)
        try require(renderer.trailLength-oldTrail < 0.1, "Trail slider snapped")
        try advance(1)
        renderer.targetTrailLength = 0
        try advance(4)
        try require(renderer.trailLength < 0.0005, "Trails failed to turn fully off")
        report["trails"] = trailChecks

        // Exercise the user-visible count budget at full effort, including the
        // extended low endpoint. Counts settle to exact integers at full effort, with smooth admission between budgets.
        renderer.targetActivity = 1
        renderer.targetDensity = ParticleRenderer.minimumDensity
        try advance(10)
        let minimumBudget = try stats()
        let minimumCount = (minimumBudget["visibleByCurrent"] as! [Int]).reduce(0,+)
        try require(minimumCount == 10,
                    "The 10-particle limit did not produce exactly 10 particles at full effort")
        renderer.targetSize = 20
        try advance(5)
        try require(renderer.particleSize > 19.99, "Size failed to reach the 20× endpoint")
        for (appearance, dark) in [("dark",Float(1)),("light",Float(0))] {
            renderer.targetDark = dark
            try advance(1.5)
            _ = try snapshot(renderer, url: output.appendingPathComponent("ten-large-\(appearance).png"), width: 1000, height: 1000)
        }
        var sparseCounts: [Int] = []
        for count: Float in [50, 100, 1000] {
            renderer.targetDensity = count/ParticleRenderer.baseParticleCount
            try advance(5)
            let visible = (try stats()["visibleByCurrent"] as! [Int]).reduce(0,+)
            try require(visible == Int(count), "Sparse particle budget did not match its count")
            sparseCounts.append(visible)
        }
        report["sparseCountEndpoints"] = sparseCounts
        report["minimumParticleBudget"] = minimumBudget

        renderer.targetDensity = 0.25
        renderer.targetSize = 1
        renderer.targetTrailLength = 0.25
        var sparkleLevels: [Float] = []
        for effort: Float in [0.10, 0.15, 0.20, 0.50, 0.80, 1] {
            renderer.targetActivity = effort
            try advance(12)
            sparkleLevels.append(renderer.sparkleLevel)
        }
        try require(sparkleLevels[0] < 0.001 && sparkleLevels[1] < 0.001 &&
                    sparkleLevels[2] > 0.01 && sparkleLevels[2] < 0.2 &&
                    sparkleLevels[3] > sparkleLevels[2] && sparkleLevels[3] < 1 &&
                    sparkleLevels[4] > 0.999 && abs(sparkleLevels[5]-sparkleLevels[4]) < 0.001,
                    "Effort sparkle did not start near 15% and plateau at 80%")
        var sparkleChecks: [String: Any] = ["levelsAt10_15_20_50_80_100": sparkleLevels]
        for (appearance, dark) in [("dark",Float(1)),("light",Float(0))] {
            renderer.targetDark = dark
            try advance(1.5)
            let quiet = try snapshot(renderer, url: output.appendingPathComponent("sparkle-\(appearance)-quiet.png"), width: 1000, height: 1000, sparkleLevel: 0)
            let building = try snapshot(renderer, url: output.appendingPathComponent("sparkle-\(appearance)-building.png"), width: 1000, height: 1000, sparkleLevel: sparkleLevels[3])
            let full = try snapshot(renderer, url: output.appendingPathComponent("sparkle-\(appearance)-full.png"), width: 1000, height: 1000, sparkleLevel: 1)
            let buildingPixels = building.changedPixels(from: quiet)
            let fullPixels = full.changedPixels(from: quiet)
            try require(fullPixels > buildingPixels && buildingPixels > 100,
                        "Sparkle failed to build visually in \(appearance)")
            sparkleChecks[appearance] = ["buildingPixels": buildingPixels, "fullPixels": fullPixels]
        }
        report["effortSparkle"] = sparkleChecks

        // Verify actual launch defaults, including confinement at the higher idle floor.
        renderer = try ParticleRenderer()
        try require(abs(renderer.density*ParticleRenderer.baseParticleCount-10_000) < 0.01 &&
                    renderer.particleSize == 1.75 && renderer.idleSpeed == 4 &&
                    abs(renderer.trailLength-0.30) < 0.001 && renderer.speakingTrailLength == 0.5 &&
                    renderer.disc == 0 && renderer.targetDisc == 0,
                    "Launch defaults do not match the requested controls")
        report["launchDefaultsIdle"] = try stats()
        for (appearance, dark) in [("dark",Float(1)),("light",Float(0))] {
            renderer.targetDark = dark
            try advance(2)
            _ = try snapshot(renderer, url: output.appendingPathComponent("defaults-idle-\(appearance).png"), width: 1000, height: 1000)
        }
        renderer.targetActivity = 1
        try advance(10)
        let defaultActive = try stats()
        try require((defaultActive["visibleByCurrent"] as! [Int]).reduce(0,+) == 10_000,
                    "Default full-effort particle count is not 10,000")
        report["launchDefaultsActive"] = defaultActive

        var turning: [[String: Any]] = []
        for effort: Float in [0.5,1] {
            renderer.targetActivity = effort
            try advance(12)
            let before = try stats()
            let startAxes = before["spinAxes"] as! [[Float]]
            _ = try snapshot(renderer, url: output.appendingPathComponent("rotating-\(Int(effort*100))-start.png"), width: 1000, height: 1000)
            try advance(8)
            let after = try stats()
            let endAxes = after["spinAxes"] as! [[Float]]
            var angles: [Float] = []
            for index in 0..<2 {
                let first = SIMD3<Float>(startAxes[index][0],startAxes[index][1],startAxes[index][2])
                let last = SIMD3<Float>(endAxes[index][0],endAxes[index][1],endAxes[index][2])
                angles.append(acos(min(1,max(-1,dot(first,last))))*180/Float.pi)
            }
            try require(angles.allSatisfy { $0 > 10 }, "Current planes remained stationary at \(effort) effort")
            turning.append(["effort": effort,"degreesOverEightSeconds": angles,"before": before,"after": after])
            _ = try snapshot(renderer, url: output.appendingPathComponent("rotating-\(Int(effort*100))-end.png"), width: 1000, height: 1000)
        }
        report["rotatingCurrents"] = turning
        renderer.targetActivity = 0
        try advance(14)
        try require(abs(renderer.ringOrientation.real) > 0.999,
                    "Current frame did not settle back to its idle orientation")
        report["rotationSettledIdle"] = try stats()

        // Measure real simulation response in both directions, including the
        // extra GPU smoothing for color and current admission.
        var effortTransitions: [[String: Any]] = []
        for (name, start, end, deadline) in [
            ("small rise",Float(0),Float(0.05),Double(1.6)),
            ("medium rise",Float(0.30),Float(0.55),Double(1.0)),
            ("large rise",Float(0),Float(1),Double(0.55)),
            ("medium fall",Float(0.65),Float(0.35),Double(1.0)),
            ("large fall",Float(1),Float(0),Double(0.60))
        ] {
            renderer.targetActivity = start
            try advance(14)
            let initial = renderer.activity
            renderer.targetActivity = end
            var timeTo90: Double = 0
            var previous = renderer.activity
            for step in 1...240 {
                let command = renderer.queue.makeCommandBuffer()!
                renderer.step(command: command)
                command.commit()
                command.waitUntilCompleted()
                if let error = command.error { throw error }
                try require(abs(renderer.activity-previous) < 0.065,
                            "Effort jumped abruptly during \(name)")
                try require(renderer.activity >= min(initial,end)-0.00001 &&
                            renderer.activity <= max(initial,end)+0.00001,
                            "Effort overshot during \(name)")
                previous = renderer.activity
                if timeTo90 == 0 && abs(end-renderer.activity) <= abs(end-initial)*0.1 {
                    timeTo90 = Double(step)*Double(ParticleRenderer.fixedStep)
                }
            }
            try require(timeTo90 > 0 && timeTo90 <= deadline,
                        "Effort response is too slow for \(name): \(timeTo90)s")
            if name == "small rise" {
                try require(timeTo90 > 1.3, "Small effort changes lost their gentle easing")
            }
            let state = try stats()
            if name == "large rise" {
                try require((state["meanEnergy"] as! Float) > 0.95 &&
                            (state["visibleByCurrent"] as! [Int]).reduce(0,+) == 10_000,
                            "Color or admission lagged behind the large effort rise")
            } else if name == "large fall" {
                try require((state["meanEnergy"] as! Float) < 0.02 &&
                            (state["visibleByCurrent"] as! [Int]).dropFirst().allSatisfy { $0 == 0 },
                            "Color or extra currents lingered after the large effort fall")
            }
            effortTransitions.append(["transition": name,"timeTo90Percent": timeTo90,"stateAtTwoSeconds": state])
        }
        report["adaptiveEffortTransitions"] = effortTransitions

        var speechChecks: [String: Any] = [:]
        do {
            let envelope = try SpeechEnvelope(url: speechAudioURL)
            try require(envelope.duration > 1 && (envelope.levels.max() ?? 0) > 0.3 &&
                        envelope.levels.contains { $0 < 0.05 }, "Speech envelope missed syllables or pauses")
            renderer = try ParticleRenderer()
            for step in 0..<Int(envelope.duration/Double(ParticleRenderer.fixedStep)) {
                renderer.targetSpeech = envelope.sample(at: Double(step)*Double(ParticleRenderer.fixedStep))
                let command = renderer.queue.makeCommandBuffer()!
                renderer.step(command: command)
                command.commit(); command.waitUntilCompleted()
                if let error = command.error { throw error }
                if step == 179 || step == 299 || step == 419 || step == 659 || step == 899 {
                    _ = try snapshot(renderer, url: output.appendingPathComponent("speech-history-\(step+1).png"), width: 1200, height: 1000)
                }
            }
            let voiced = try stats()
            try require((voiced["meanEnergy"] as! Float) < 0.001 &&
                        (voiced["visibleByCurrent"] as! [Int]).dropFirst().allSatisfy { $0 == 0 },
                        "Speech changed effort colors or admitted extra currents")
            speechChecks["audioDuration"] = envelope.duration
            speechChecks["envelopePeak"] = envelope.levels.max() ?? 0
            speechChecks["spokenIdle"] = voiced
        }
        for (appearance, dark) in [("dark",Float(1)),("light",Float(0))] {
            renderer = try ParticleRenderer(initialDark: dark)
            let quiet = try snapshot(renderer, url: output.appendingPathComponent("speech-\(appearance)-quiet.png"), width: 1000, height: 1000)
            renderer.targetSpeech = SIMD2(0.85,0.5)
            try advance(0.5)
            let speaking = try snapshot(renderer, url: output.appendingPathComponent("speech-\(appearance)-speaking.png"), width: 1000, height: 1000)
            try require(speaking.changedPixels(from: quiet) > 2000,
                        "Speech did not visibly animate the \(appearance) globe")
            speechChecks[appearance] = ["changedPixels": speaking.changedPixels(from: quiet),"state": try stats()]
            renderer.targetSpeechExpression = 0
            try advance(4)
            try require(renderer.uniforms(size: CGSize(width: 1000,height: 1000)).speech.x < 0.001,
                        "Zero speech expression did not disable the animation")
            renderer.targetSpeechExpression = 2
            renderer.targetActivity = 1
            try advance(6)
            speechChecks["maximum-\(appearance)"] = try stats()
            renderer.targetSpeech = .zero
            try advance(2)
            try require(renderer.speechLevel < 0.001 && renderer.speechAccent < 0.001,
                        "Speech animation did not release into silence")
        }
        renderer = try ParticleRenderer()
        renderer.targetSpeech = SIMD2(1,0.6)
        try advance(0.08)
        renderer.targetSpeech = .zero
        try advance(0.30)
        func pulseAge() -> Float {
            var weighted: Float = 0, total: Float = 0
            for age in 0..<ParticleRenderer.speechHistorySamples {
                let index = (renderer.speechHistoryCursor+ParticleRenderer.speechHistorySamples-age)%ParticleRenderer.speechHistorySamples
                let level = renderer.speechHistory[index].x
                weighted += Float(age)*level; total += level
            }
            return weighted/max(0.0001,total)*ParticleRenderer.fixedStep
        }
        let earlyAge = pulseAge()
        try advance(0.40)
        let laterAge = pulseAge()
        try require(laterAge > earlyAge+0.38 && laterAge < earlyAge+0.42,
                    "Speech history did not carry a syllable from left to right at playback speed")
        try advance(5)
        try require(renderer.speechPresence < 0.01 && renderer.speechHistory.allSatisfy { $0 == .zero },
                    "Waveform currents did not release after the phrase tail passed")
        speechChecks["pulseTravelSeconds"] = laterAge-earlyAge
        speechChecks["settledPresence"] = renderer.speechPresence
        // Speaking trails can override an Off baseline, with smooth control changes.
        renderer = try ParticleRenderer(initialTrailLength: 0)
        renderer.targetSpeakingTrailLength = 1
        renderer.targetSpeech = SIMD2(0.85,0.5)
        try advance(2)
        try require(renderer.effectiveTrailLength > 0.995 && renderer.trailLength == 0,
                    "Speech did not temporarily raise trails to 100%")
        for (appearance, dark) in [("dark",Float(1)),("light",Float(0))] {
            renderer.targetDark = dark
            try advance(2)
            let full = try snapshot(renderer, url: output.appendingPathComponent("speech-full-trails-\(appearance).png"), width: 1000, height: 1000)
            let off = try snapshot(renderer, url: output.appendingPathComponent("speech-no-trails-\(appearance).png"), width: 1000, height: 1000, trailLength: 0)
            try require(full.changedPixels(from: off) > 1000,
                        "Automatic full speech trails were not visible in \(appearance)")
        }
        renderer.targetTrailLength = 0.3
        renderer.targetSpeechExpression = 0.5
        renderer.targetSpeakingTrailLength = 0
        let previousSpeakingLength = renderer.speakingTrailLength
        try advance(0.025)
        try require(previousSpeakingLength-renderer.speakingTrailLength < 0.1,
                    "Speaking trail slider jumped abruptly")
        try advance(3)
        try require(renderer.effectiveTrailLength < 0.001 && renderer.trailLength > 0.299,
                    "Speaking trails Off retained the normal trails at reduced expression")
        for (appearance, dark) in [("dark",Float(1)),("light",Float(0))] {
            renderer.targetDark = dark
            try advance(2)
            let automaticOff = try snapshot(renderer, url: output.appendingPathComponent("speaking-trails-off-\(appearance).png"), width: 1000, height: 1000)
            let forcedOff = try snapshot(renderer, url: output.appendingPathComponent("speaking-trails-off-reference-\(appearance).png"), width: 1000, height: 1000, trailLength: 0)
            try require(automaticOff.pixelHash == forcedOff.pixelHash,
                        "Speaking trails Off did not remove all trails in \(appearance)")
        }
        renderer.targetSpeech = .zero
        try advance(8)
        try require(abs(renderer.effectiveTrailLength-0.3) < 0.001,
                    "Speech did not restore the chosen normal trail length after silence")
        speechChecks["adjustableSpeakingTrails"] = true
        // A smaller waveform must not restore the competing return current.
        renderer = try ParticleRenderer()
        renderer.targetSpeech = SIMD2(0.85,0.5)
        renderer.targetSpeechExpression = 0.5
        try advance(5)
        let halfExpression = renderer.uniforms(size: CGSize(width: 1000,height: 1000))
        try require(halfExpression.speech.w < 0.51 && halfExpression.speechLight.w > 0.999,
                    "Return hiding weakened with the speech expression slider")
        for (appearance, dark) in [("dark",Float(1)),("light",Float(0))] {
            renderer.targetDark = dark
            try advance(2)
            _ = try snapshot(renderer, url: output.appendingPathComponent("hidden-return-half-expression-\(appearance).png"), width: 1000, height: 1000, flashFactor: 8)
        }
        renderer.targetSpeech = .zero
        try advance(8)
        try require(renderer.uniforms(size: CGSize(width: 1000,height: 1000)).speechLight.w < 0.001,
                    "Return hiding persisted after the speech history ended")
        speechChecks["independentReturnHiding"] = true
        var flashChecks: [String: Any] = [:]
        for (appearance, dark) in [("dark",Float(1)),("light",Float(0))] {
            renderer = try ParticleRenderer(initialDark: dark)
            renderer.targetSpeech = SIMD2(0.85,0.7)
            try advance(0.025)
            try require(renderer.speechFlashLevel > 0.1 && renderer.speechFlashLevel < 0.4,
                        "Speech pulse lost its rounded attack")
            try advance(2)
            let standard = try snapshot(renderer, url: output.appendingPathComponent("flash-\(appearance)-100.png"), width: 1000, height: 1000, flashFactor: 1)
            let overdrive = try snapshot(renderer, url: output.appendingPathComponent("flash-\(appearance)-800.png"), width: 1000, height: 1000, flashFactor: 8)
            try require(overdrive.peak > 1 && overdrive.peak > standard.peak+0.05 &&
                        overdrive.changedPixels(from: standard) > 500,
                        "Speech flash did not increase HDR output in \(appearance)")
            flashChecks[appearance] = ["standardPeak": standard.peak,"overdrivePeak": overdrive.peak]
            renderer.targetSpeech = .zero
            try advance(0.08)
            try require(renderer.speechFlashLevel > 0.1 && renderer.speechFlashLevel < 0.25 &&
                        renderer.speechFlashAccent > 0.08 && renderer.speechFlashAccent < 0.2 &&
                        renderer.speechLevel > 0.3,
                        "Speech pulse blinked away or retained too much glow at 80 ms")
            try advance(0.10)
            try require(renderer.speechFlashLevel < 0.05 && renderer.speechFlashAccent < 0.04,
                        "Speech pulse did not settle promptly after its rounded release")
            let pause = try snapshot(renderer, url: output.appendingPathComponent("flash-\(appearance)-pause.png"), width: 1000, height: 1000, flashFactor: 8)
            try require(renderer.speechPresence > 0.9 && pause.peak < overdrive.peak-0.2,
                        "Live flash did not subside while waveform history remained in \(appearance)")
            try advance(8)
            let quietLow = try snapshot(renderer, url: output.appendingPathComponent("flash-\(appearance)-silent-low.png"), width: 1000, height: 1000, flashFactor: 0)
            let quietHigh = try snapshot(renderer, url: output.appendingPathComponent("flash-\(appearance)-silent-high.png"), width: 1000, height: 1000, flashFactor: 8)
            try require(quietLow.pixelHash == quietHigh.pixelHash,
                        "Flash factor changed the globe during silence")
        }
        let priorFlash = renderer.flashFactor
        renderer.targetFlashFactor = 8
        try advance(0.025)
        try require(renderer.flashFactor-priorFlash < 0.5, "Flash factor slider snapped")
        speechChecks["flashFactor"] = flashChecks
        // Live mode must move individual particles vertically, not circulate
        // them through a newly drawn waveform. Exercise actual production forces.
        renderer = try ParticleRenderer()
        renderer.targetSpeech = SIMD2(0.8,0.4)
        try advance(3)
        renderer.targetLiveWaveform = 1
        try advance(0.025)
        try require(renderer.liveWaveform > 0 && renderer.liveWaveform < 0.15,
                    "Live waveform toggle snapped instead of blending")
        var liveChecks: [[String: Any]] = []
        for effort: Float in [0,0.5,1] {
            renderer.targetActivity = effort
            renderer.targetSpeech = SIMD2(0.8,0.4)
            try advance(6)
            let pointer = renderer.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
            let start = Array(UnsafeBufferPointer(start: pointer, count: ParticleRenderer.particleCount))
            var vertical: Float = 0, horizontal: Float = 0, depth: Float = 0
            var count = 0
            for level: Float in [0.12,0.9,0.25,0.7] {
                renderer.targetSpeech = SIMD2(level,0.3)
                try advance(0.12)
                let current = renderer.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
                for id in 0..<ParticleRenderer.particleCount where start[id].position.w > 0.2 {
                    horizontal += abs(current[id].position.x-start[id].position.x)
                    depth += abs(current[id].position.z-start[id].position.z)
                    vertical += abs(current[id].position.y-start[id].position.y)
                    count += 1
                }
            }
            horizontal /= Float(count); depth /= Float(count); vertical /= Float(count)
            try require(horizontal < 0.003 && depth < 0.003 && vertical > 0.015,
                        "Live waveform still circulated or failed to move vertically at effort \(effort): \(horizontal), \(depth), \(vertical)")
            liveChecks.append(["effort": effort,"meanHorizontalChange": horizontal,
                               "meanDepthChange": depth,"meanVerticalChange": vertical,"state": try stats()])
        }
        renderer.targetActivity = 0
        renderer.targetSpeechExpression = 0.5
        try advance(6)
        for (appearance, dark) in [("dark",Float(1)),("light",Float(0))] {
            renderer.targetDark = dark
            try advance(2)
            for level: Float in [0.1,0.8,0.2,0.65] {
                renderer.targetSpeech = SIMD2(level,0.3)
                try advance(0.06)
            }
            _ = try snapshot(renderer, url: output.appendingPathComponent("live-waveform-\(appearance).png"), width: 1000, height: 1000)
        }
        // The newest snippet clears quickly, while speech presence still holds
        // the particles at their stations between words.
        renderer.targetSpeech = .zero
        try advance(0.7)
        let liveQuiet = renderer.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
        var meanQuietHeight: Float = 0
        var quietCount = 0
        for id in 0..<ParticleRenderer.particleCount where liveQuiet[id].position.w > 0.2 {
            meanQuietHeight += abs(liveQuiet[id].position.y); quietCount += 1
        }
        meanQuietHeight /= Float(quietCount)
        try require(meanQuietHeight < 0.035 && renderer.speechPresence > 0.9,
                    "Live waveform retained stale amplitude instead of the current snippet")
        renderer.targetLiveWaveform = 0
        renderer.targetSpeechExpression = 1
        renderer.targetSpeech = SIMD2(0.8,0.4)
        try advance(5)
        let flowing = renderer.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
        var horizontalSpeed: Float = 0
        for id in 0..<ParticleRenderer.particleCount where flowing[id].position.w > 0.2 {
            horizontalSpeed += abs(flowing[id].velocity.x*renderer.motionRate)
        }
        try require(renderer.liveWaveform < 0.001 && horizontalSpeed/Float(quietCount) > 0.05,
                    "Turning Live waveform off failed to restore circulation")
        speechChecks["liveWaveform"] = liveChecks
        speechChecks["liveQuietHeightAfterSnippet"] = meanQuietHeight
        do {
            let envelope = try SpeechEnvelope(url: speechAudioURL)
            // A loud onset may follow silence and contain very little history.
            // Inspect a populated phrase window rather than the first loud bin.
            let detail = stride(from: SpeechEnvelope.waveformDuration,through: envelope.duration,by: 0.24)
                .map { envelope.waveform(at: $0) }
                .max { Set($0.map { $0.x }).count < Set($1.map { $0.x }).count }!
            try require(detail.count == 512 && detail.allSatisfy { $0.x.isFinite && $0.y.isFinite } &&
                        detail.contains { $0.x < -0.1 } && detail.contains { $0.y > 0.1 } &&
                        Set(detail.map { $0.x }).count > 100,
                        "Live waveform did not preserve detailed signed PCM peaks: \(detail.count) pairs, \(Set(detail.map { $0.x }).count) distinct lows")
            try require(envelope.waveform(at: envelope.duration+SpeechEnvelope.waveformDuration).allSatisfy { $0 == .zero },
                        "PCM waveform retained audio past the end of its snippet")
            let meter = SpeechMeter()
            meter.store(SIMD2(0.8,0.4),waveform: detail)
            try require(meter.snapshot().waveform == detail, "Speech meter lost the PCM snapshot")
            meter.store(.zero)
            try require(meter.snapshot().waveform.count == 512 && meter.snapshot().waveform.allSatisfy { $0 == .zero },
                        "Stopping speech did not clear its PCM waveform")
            renderer = try ParticleRenderer()
            renderer.targetLiveWaveform = 1
            renderer.targetSpeech = SIMD2(0.8,0.4)
            renderer.targetSpeakingTrailLength = 1
            try advance(3)
            for step in 0..<Int(min(6,envelope.duration)/Double(ParticleRenderer.fixedStep)) {
                // Match the real 60 Hz audio mailbox while physics runs at 120 Hz.
                if step%2 == 0 {
                    let time = Double(step)*Double(ParticleRenderer.fixedStep)
                    renderer.targetSpeech = envelope.sample(at: time)
                    renderer.targetSpeechWaveform = envelope.waveform(at: time)
                }
                let command = renderer.queue.makeCommandBuffer()!
                renderer.step(command: command)
                command.commit(); command.waitUntilCompleted()
                if let error = command.error { throw error }
                if step == 179 || step == 299 || step == 419 {
                    _ = try snapshot(renderer, url: output.appendingPathComponent("live-pcm-\(step+1).png"), width: 1200, height: 1000)
                }
            }
            renderer.targetSpeech = SIMD2(0.8,0.4)
            renderer.targetSpeechWaveform = detail
            for (appearance, dark) in [("dark",Float(1)),("light",Float(0))] {
                renderer.targetDark = dark
                try advance(2)
                try require(renderer.effectiveTrailLength < 0.0005,
                            "Live mode retained trails despite forcing them Off")
                let automatic = try snapshot(renderer, url: output.appendingPathComponent("live-pcm-\(appearance).png"), width: 1000, height: 1000)
                let off = try snapshot(renderer, url: output.appendingPathComponent("live-pcm-\(appearance)-off-reference.png"), width: 1000, height: 1000, trailLength: 0)
                try require(automatic.pixelHash == off.pixelHash,
                            "Live mode did not render exactly zero trails in \(appearance)")
            }
            speechChecks["livePCM"] = ["samplePairs": detail.count,"snippetSeconds": SpeechEnvelope.waveformDuration,
                                      "distinctNegativePeaks": Set(detail.map { $0.x }).count,"state": try stats()]
        }
        // A real playback completion must release immediately, while a quiet
        // interval within the same speech session retains the waveform.
        var completionChecks: [[String: Any]] = []
        for live: Float in [0,1] {
            renderer = try ParticleRenderer()
            renderer.targetLiveWaveform = live
            renderer.targetSpeechSessionActive = true
            renderer.targetSpeech = SIMD2(0.8,0.4)
            try advance(3)
            renderer.targetSpeech = .zero
            try advance(0.3)
            try require(renderer.speechPresence > 0.95,
                        "A sentence pause incorrectly ended the speech animation")
            renderer.targetSpeechSessionActive = false
            try advance(0.25)
            let quarterSecond = renderer.speechPresence
            try require(quarterSecond < 0.06 && abs(renderer.effectiveTrailLength-renderer.trailLength) < 0.025,
                        "Playback completion did not quickly restore the normal currents and trails")
            try advance(0.35)
            try require(renderer.speechPresence < 0.001 && renderer.speechHistory.allSatisfy { $0 == .zero },
                        "Completed speech retained its waveform history or animation influence")
            let particles = renderer.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
            var horizontalSpeed: Float = 0
            var visible = 0
            for id in 0..<ParticleRenderer.particleCount where particles[id].position.w > 0.2 {
                horizontalSpeed += abs(particles[id].velocity.x*renderer.motionRate); visible += 1
            }
            try require(horizontalSpeed/Float(visible) > 0.03,
                        "Normal current motion remained frozen after speech completion")
            completionChecks.append(["live": live,"presenceAtQuarterSecond": quarterSecond,
                                     "normalHorizontalSpeed": horizontalSpeed/Float(visible),"state": try stats()])
            renderer.targetSpeechSessionActive = true
            try advance(0.1)
            try require(renderer.speechPresence < 0.001,
                        "A fresh speech session resurrected the completed phrase before audio started")
        }
        let completionMeter = SpeechMeter()
        completionMeter.store(SIMD2(0.8,0.3),sessionActive: true)
        completionMeter.store(.zero)
        try require(completionMeter.snapshot().sessionActive,
                    "A quiet meter sample cleared the active speech session")
        completionMeter.store(.zero,sessionActive: false)
        try require(!completionMeter.snapshot().sessionActive,
                    "Playback completion did not reach the renderer mailbox")
        speechChecks["fastPlaybackCompletion"] = completionChecks
        report["speechAnimation"] = speechChecks

        var connectionChecks: [[String: Any]] = []
        for effort: Float in [0,1] {
            renderer = try ParticleRenderer()
            renderer.targetActivity = effort
            try advance(8)
            let startPointer = renderer.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
            let start = Array(UnsafeBufferPointer(start: startPointer,count: ParticleRenderer.particleCount))
            let startState = try stats()
            renderer.targetConnected = false
            renderer.targetActivity = 0
            try advance(0.025)
            let falling = renderer.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
            for id in 0..<ParticleRenderer.particleCount {
                try require(length(falling[id].position-start[id].position) < 0.07,
                            "Disconnect teleported particle \(id)")
            }
            try advance(0.5)
            _ = try stats()
            _ = try snapshot(renderer, url: output.appendingPathComponent("disconnect-falling-\(Int(effort*100)).png"), width: 1000,height: 1000)
            try advance(8)
            let bedPointer = renderer.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
            let bed = Array(UnsafeBufferPointer(start: bedPointer,count: ParticleRenderer.particleCount))
            for id in 0..<ParticleRenderer.particleCount {
                try require(bed[id].position.w == start[id].position.w,
                            "A particle disappeared while disconnecting")
                try require(bed[id].position.y < -0.73 && length(SIMD3(bed[id].velocity.x,bed[id].velocity.y,bed[id].velocity.z)) < 0.005,
                            "Disconnected particle \(id) did not settle at the bottom: position \(bed[id].position), velocity \(bed[id].velocity), effort \(effort)")
            }
            let bedState = try stats()
            try advance(2)
            let rested = renderer.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
            for id in 0..<ParticleRenderer.particleCount {
                try require(length(rested[id].position-bed[id].position) < 0.0001,
                            "Disconnected particles continued drifting after settling")
            }
            for (appearance,dark) in [("dark",Float(1)),("light",Float(0))] {
                renderer.targetDark = dark
                try advance(2)
                _ = try snapshot(renderer, url: output.appendingPathComponent("disconnected-\(Int(effort*100))-\(appearance).png"),width: 1000,height: 1000)
            }
            renderer.targetDark = 1
            renderer.targetConnected = true
            try advance(1)
            let rising = try stats()
            try require((rising["verticalExtent"] as! [Float])[1] > -0.2,
                        "Reconnecting did not lift the particles into the globe")
            _ = try snapshot(renderer, url: output.appendingPathComponent("reconnecting-\(Int(effort*100)).png"),width: 1000,height: 1000)
            try advance(6)
            let reconnected = try stats()
            try require(renderer.activity < 0.001 && (reconnected["aboveEquator"] as! Int) > 100,
                        "Reconnecting failed to restore idle circulation")
            connectionChecks.append(["startingEffort": effort,"before": startState,"settled": bedState,"rising": rising,"reconnected": reconnected])
        }
        // Connection state wins over a voice source still sending samples.
        renderer.targetLiveWaveform = 1
        renderer.targetSpeechSessionActive = true
        renderer.targetSpeech = SIMD2(0.8,0.4)
        try advance(3)
        renderer.targetConnected = false
        try advance(1)
        try require(renderer.speechPresence < 0.001 && renderer.speechFlashLevel < 0.001,
                    "Disconnected state retained speech forces or flashing")
        report["connectionStates"] = connectionChecks

        // Small drawables must retain colored particle detail at full effort,
        // instead of overlapping fixed-size halos into a nearly white globe.
        renderer = try ParticleRenderer()
        renderer.targetActivity = 1
        try advance(12)
        var compactChecks: [[String: Any]] = []
        for (appearance,dark) in [("dark",Float(1)),("light",Float(0))] {
            renderer.targetDark = dark
            try advance(2)
            for size in [160,240,360,600,1000] {
                let frame = try snapshot(renderer,url: output.appendingPathComponent("compact-maximum-\(appearance)-\(size).png"),width: size,height: size)
                let globeArea = Double.pi*pow(Double(size)*0.445,2)
                let whiteFraction = Double(frame.brightNeutralPixels)/globeArea
                let vividFraction = Double(frame.vividPixels)/globeArea
                if appearance == "dark" && size <= 360 {
                    try require(whiteFraction < 0.12 && vividFraction > 0.015,
                                "Compact globe lost detail to bloom at \(size) px: white \(whiteFraction), vivid \(vividFraction)")
                    try require(frame.peak > 1,"Compact globe lost its HDR particle highlights")
                }
                compactChecks.append(["appearance": appearance,"drawablePixels": size,
                                      "globeDiameterPoints": Double(size)*0.445,"whiteFraction": whiteFraction,
                                      "vividFraction": vividFraction,"peak": frame.peak])
            }
        }
        report["compactBloom"] = compactChecks

        let json = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted,.sortedKeys])
        try json.write(to: output.appendingPathComponent("validation.json"))
        print("PASS: finite simulation, confinement, wisps, wall gliding, five currents, collisions, EDR, smooth settling, resize, energy-driven Disc release and recovery, density range, size coverage, sustained idle glass contact, two perpendicular opposing midpoint currents, adjustable idle movement, crowded collisions, curved trail history, trail-length coverage, exact off rendering, 10–33,600 particle budgets, 20× size, and effort-driven sparkle")
    }

    /// Large context particles hold their slots, then break up into exactly the
    /// recruited number of existing stream particles. The visible total is kept.
    static func checkContextParticles(in output: URL) throws {
        try FileManager.default.createDirectory(at: output,withIntermediateDirectories: true)
        let renderer = try ParticleRenderer()
        func advance(_ seconds: Double) throws {
            let steps = Int(seconds / Double(ParticleRenderer.fixedStep))
            for start in stride(from: 0, to: steps, by: 8) {
                guard let command = renderer.queue.makeCommandBuffer() else {
                    throw RendererFailure.unavailable("Validation command allocation failed")
                }
                for _ in start..<min(start+8,steps) { renderer.step(command: command) }
                command.commit()
                command.waitUntilCompleted()
                if let error = command.error { throw error }
            }
        }
        func visibleCount() -> Int {
            let particles = renderer.particles.contents().bindMemory(to: Particle.self,capacity: ParticleRenderer.particleCount)
            return (0..<ParticleRenderer.particleCount).filter { particles[$0].position.w > 0.5 }.count
        }
        func fragmentStates() -> [Int] {
            let states = renderer.fragmentState.contents().bindMemory(to: SIMD4<Float>.self,capacity: ParticleRenderer.particleCount)
            var counts = [0,0,0]
            for id in 0..<ParticleRenderer.particleCount { counts[min(2,max(0,Int(states[id].z.rounded())))] += 1 }
            return counts
        }
        func bodies() -> [SIMD3<Float>] {
            let pointer = renderer.contextBodies.contents().bindMemory(to: ContextBody.self,capacity: ContextParticles.slotCount)
            return (0..<ContextParticles.slotCount).map { SIMD3(pointer[$0].position.x,pointer[$0].position.y,pointer[$0].position.z) }
        }
        try advance(2)
        let plain = try snapshot(renderer,url: output.appendingPathComponent("context-none.png"),width: 600,height: 600)
        let baseline = visibleCount()
        let ids = ["a","b","c"]
        renderer.targetContextItems = ids.map { SnowGlobeContextItem(id: $0) }
        try advance(1.5)
        for (slot,body) in bodies().prefix(3).enumerated() {
            try require((0..<3).allSatisfy { body[$0].isFinite } && length(body) < 0.91,
                        "Context particle \(slot) left the glass: \(body)")
        }
        // Separate rings: orbital planes differ, so the particles never march in a line.
        let velocities: [SIMD3<Float>] = {
            let pointer = renderer.contextBodies.contents().bindMemory(to: ContextBody.self,capacity: ContextParticles.slotCount)
            return (0..<3).map { SIMD3(pointer[$0].velocity.x,pointer[$0].velocity.y,pointer[$0].velocity.z) }
        }()
        let axes = (0..<3).map { normalize(cross(bodies()[$0],velocities[$0])) }
        for i in 0..<3 { for j in (i+1)..<3 {
            try require(dot(axes[i],axes[j]) < cos(Float.pi/18),"Context particles \(i) and \(j) share one ring")
        } }
        let attached = try snapshot(renderer,url: output.appendingPathComponent("context-attached-dark.png"),width: 600,height: 600)
        try require(attached.vividPixels > plain.vividPixels+60,"Context particles are not vivid against the idle stream")
        try require(attached.peak > 1.2,"Context particles did not rise above SDR white")
        renderer.targetDark = 0
        try advance(1)
        _ = try snapshot(renderer,url: output.appendingPathComponent("context-attached-light.png"),width: 600,height: 600)
        renderer.targetDark = 1
        _ = try snapshot(renderer,url: output.appendingPathComponent("context-idle-trails.png"),width: 600,height: 600,trailLength: 1)
        renderer.targetActivity = 0.6
        try advance(3)
        let trailed = try snapshot(renderer,url: output.appendingPathComponent("context-flow-trails.png"),width: 600,height: 600,trailLength: 1)
        let untrailed = try snapshot(renderer,url: output.appendingPathComponent("context-flow-no-trails.png"),width: 600,height: 600,trailLength: 0)
        try require(trailed.changedPixels(from: untrailed) > 0,"Trail setting had no effect")
        renderer.targetActivity = 0
        try advance(3)

        renderer.targetContextItems = ids.map { SnowGlobeContextItem(id: $0,state: .committed) }
        let wanted = renderer.contexts.entries.reduce(0) { total, entry in
            if case .merging(_, _, let fragments, _) = entry.phase { return total+fragments }
            return total
        }
        try require(wanted >= 3*ContextParticles.standardFragments.lowerBound,"Commit did not schedule every breakup")
        try advance(0.6)
        _ = try snapshot(renderer,url: output.appendingPathComponent("context-breaking.png"),width: 600,height: 600)
        try advance(1.1)
        let released = fragmentStates()
        try require(released[1] == 0,"Fragments were still waiting after every breakup finished")
        try require(released[2] <= wanted && released[2] >= wanted*9/10,
                    "Recruited \(released[2]) fragments, wanted \(wanted)")
        try require(!renderer.contexts.isVisible,"Context particles remained after breaking up")
        try advance(0.5)
        let after = visibleCount()
        try require(abs(after-baseline) <= max(5,baseline/100),
                    "Breakup changed the visible particle count from \(baseline) to \(after)")
        let particles = renderer.particles.contents().bindMemory(to: Particle.self,capacity: ParticleRenderer.particleCount)
        for id in 0..<ParticleRenderer.particleCount {
            let p = particles[id].position
            try require((0..<4).allSatisfy { p[$0].isFinite } && length(SIMD3(p.x,p.y,p.z)) <= 0.941,
                        "Fragment \(id) is invalid or outside the glass")
        }
        try advance(Double(ContextParticles.fragmentAfterglow)+0.5)
        try require(fragmentStates()[2] == 0,"Fragment tint never expired")

        // Removing a pending file fades it without recruiting anything.
        renderer.targetContextItems = [SnowGlobeContextItem(id: "d")]
        try advance(1)
        renderer.targetContextItems = []
        try advance(0.5)
        try require(!renderer.contexts.isVisible && fragmentStates()[1...].allSatisfy { $0 == 0 },
                    "Removing a file broke it up or left it visible")

        // Disconnecting lets pending particles fall and rest on the snow.
        renderer.targetContextItems = [SnowGlobeContextItem(id: "e"),SnowGlobeContextItem(id: "f")]
        try advance(1)
        renderer.targetConnected = false
        try advance(5)
        for body in bodies().prefix(2) {
            try require(body.y < -0.6 && body.y > -0.75,"Disconnected context particle did not rest on the bed: \(body)")
        }
        _ = try snapshot(renderer,url: output.appendingPathComponent("context-disconnected.png"),width: 600,height: 600)

        // A full set of six, each on its own ring.
        renderer.targetConnected = true
        renderer.targetContextItems = (0..<6).map { SnowGlobeContextItem(id: "full-\($0)") }
        try advance(4)
        _ = try snapshot(renderer,url: output.appendingPathComponent("context-six.png"),width: 600,height: 600)
        try advance(1.5)
        _ = try snapshot(renderer,url: output.appendingPathComponent("context-six-later.png"),width: 600,height: 600)
    }

    /// A large amber particle and a blue bead, each alone in its own globe at
    /// the same place and moment, drawn on the dark glass without the snow and
    /// read back. Each one's lit pixels have the hue of its color as the
    /// shader's color function makes it, and the bead is about 0.55 of the
    /// large particle's width. The bead was amber and large first, so that its
    /// large form keeps amber's hue beneath it: drawn without its bead amount it
    /// would be amber, not blue. In the light appearance a blue bead is darker
    /// at its core than the snow's blue body around it.
    static func checkContextColors(in output: URL) throws {
        try FileManager.default.createDirectory(at: output,withIntermediateDirectories: true)
        let width = 600, height = 600
        /// What the read-back shows of one particle: the mean hue of its lit
        /// pixels, its root-mean-square radius in pixels and how many pixels it lights.
        struct Seen { let hue: Float, radius: Float, litPixels: Int }
        func draw(_ items: [SnowGlobeContextItem], name: String) throws -> (seen: Seen, expectedHue: Float, body: SIMD3<Float>) {
            let renderer = try ParticleRenderer()
            func advance(_ seconds: Double) throws {
                let steps = Int(seconds / Double(ParticleRenderer.fixedStep))
                for start in stride(from: 0, to: steps, by: 8) {
                    guard let command = renderer.queue.makeCommandBuffer() else {
                        throw RendererFailure.unavailable("Validation command allocation failed")
                    }
                    for _ in start..<min(start+8,steps) { renderer.step(command: command) }
                    command.commit()
                    command.waitUntilCompleted()
                    if let error = command.error { throw error }
                }
            }
            func hideSnow() {
                // The renderer swaps its particle buffers as it steps: take the current one.
                let snow = renderer.particles.contents().bindMemory(to: Particle.self,capacity: ParticleRenderer.particleCount)
                for id in 0..<ParticleRenderer.particleCount { snow[id].position.w = 0 }
            }
            hideSnow()
            let glass = try snapshot(renderer,url: output.appendingPathComponent("\(name)-glass.png"),width: width,height: height,
                                     trailLength: 0,retainLinearPixels: true).linearPixels!
            for item in items {
                renderer.targetContextItems = [item]
                try advance(1.5)
            }
            hideSnow()
            let drawn = try snapshot(renderer,url: output.appendingPathComponent("\(name).png"),width: width,height: height,
                                     trailLength: 0,retainLinearPixels: true).linearPixels!
            // What the particle adds to the glass, pixel by pixel.
            var weights = [Float](repeating: 0,count: width*height)
            var lit = 0
            // Hues averaged around the wheel, each pixel weighted by its chroma.
            var hueVector = SIMD2<Float>.zero
            for pixel in 0..<width*height {
                let rgb = SIMD3(drawn[pixel*4],drawn[pixel*4+1],drawn[pixel*4+2])
                let added = rgb-SIMD3(glass[pixel*4],glass[pixel*4+1],glass[pixel*4+2])
                weights[pixel] = max(0,added.sum())
                guard added.max() > 0.05 else { continue }
                lit += 1
                let chroma = rgb.max()-rgb.min()
                let angle = 2*Float.pi*hue(of: rgb)
                hueVector += chroma*SIMD2(cos(angle),sin(angle))
            }
            let meanHue = atan2(hueVector.y,hueVector.x)/(2*Float.pi)
            // Spread about the center of what was added: its root-mean-square
            // radius, which scales with the particle and not with its brightness.
            let total = weights.reduce(0,+)
            var center = SIMD2<Float>.zero
            for pixel in 0..<width*height { center += weights[pixel]*SIMD2(Float(pixel%width),Float(pixel/width)) }
            center /= max(total,1e-6)
            var spread: Float = 0
            for pixel in 0..<width*height {
                let d = SIMD2(Float(pixel%width),Float(pixel/width))-center
                spread += weights[pixel]*simd_length_squared(d)
            }
            // The look the CPU handed the shader, through the color function's formula.
            guard let entry = renderer.contexts.entries.first else { throw RendererFailure.unavailable("The particle was not shown") }
            let color = simd_mix(hsv(entry.largeHue,0.82,1),hsv(entry.beadHue,0.70,1)*1.15,SIMD3(repeating: entry.beadAmount))
            let body = renderer.contextBodies.contents().bindMemory(to: ContextBody.self,capacity: ContextParticles.slotCount)[0].position
            return (Seen(hue: meanHue < 0 ? meanHue+1 : meanHue,
                             radius: sqrt(spread/max(total,1e-6)),litPixels: lit),
                    hue(of: color),SIMD3(body.x,body.y,body.z))
        }
        let amber = SnowGlobeContextItem(id: "a",hue: 0.10)
        let large = try draw([amber,amber],name: "context-large-amber")
        let bead = try draw([amber,SnowGlobeContextItem(id: "a",hue: 0.60,form: .bead)],name: "context-bead-blue")
        print("Context colors: large \(large), bead \(bead)")
        try require(simd_distance(large.body,bead.body) < 1e-4,"The two globes did not put their particles at the same place")
        func gap(_ a: Float,_ b: Float) -> Float { let d = abs(a-b); return min(d,1-d) }
        for (name,drawn) in [("large",large),("bead",bead)] {
            try require(drawn.seen.litPixels > 50,"The \(name) particle lit only \(drawn.seen.litPixels) pixels")
            try require(gap(drawn.seen.hue,drawn.expectedHue) < 0.04,
                        "The \(name) particle's hue is \(drawn.seen.hue), its color's \(drawn.expectedHue)")
        }
        let widths = bead.seen.radius/large.seen.radius
        try require(widths > 0.50 && widths < 0.60,"The bead is \(widths) of the large particle's width")
        try require(bead.seen.litPixels < large.seen.litPixels/2,"The bead lit \(bead.seen.litPixels) pixels, the large particle \(large.seen.litPixels)")

        // A blue bead in the light appearance, over the idle snow. Its center
        // is that of the pixels it changes, drawn alone on the glass, and its
        // core those within 4 pixels of it; the snow's body around it, the
        // pixels within 40 that the snow changes and the bead does not. Of
        // each, the mean luminance in the whole picture.
        let light = try ParticleRenderer(initialDark: 0)
        func hideLightSnow() {
            let snow = light.particles.contents().bindMemory(to: Particle.self,capacity: ParticleRenderer.particleCount)
            for id in 0..<ParticleRenderer.particleCount { snow[id].position.w = 0 }
        }
        func lightFrame(_ name: String) throws -> [Float] {
            try snapshot(light,url: output.appendingPathComponent("\(name).png"),width: width,height: height,
                         trailLength: 0,retainLinearPixels: true).linearPixels!
        }
        hideLightSnow()
        let lightGlass = try lightFrame("context-bead-light-glass")
        light.targetContextItems = [SnowGlobeContextItem(id: "a",hue: 0.60,form: .bead)]
        try TestGPU.advance(light, steps: Int(1.5/Double(ParticleRenderer.fixedStep)))
        let whole = try lightFrame("context-bead-light")
        hideLightSnow()
        let alone = try lightFrame("context-bead-light-alone")
        func rgb(_ pixels: [Float],_ pixel: Int) -> SIMD3<Float> { SIMD3(pixels[pixel*4],pixels[pixel*4+1],pixels[pixel*4+2]) }
        func luminance(_ rgb: SIMD3<Float>) -> Float { simd_dot(rgb,SIMD3(0.2126,0.7152,0.0722)) }
        func changed(_ pixels: [Float],_ pixel: Int) -> Bool { simd_length(rgb(pixels,pixel)-rgb(lightGlass,pixel)) > 0.05 }
        let beadPixels = (0..<width*height).filter { changed(alone,$0) }
        let center = beadPixels.reduce(SIMD2<Float>.zero) { $0+SIMD2(Float($1%width),Float($1/width)) }/Float(max(1,beadPixels.count))
        let snowPixels = (0..<width*height).filter { pixel in
            simd_distance(SIMD2(Float(pixel%width),Float(pixel/width)),center) < 40 && !changed(alone,pixel) && changed(whole,pixel)
        }
        let corePixels = beadPixels.filter { simd_distance(SIMD2(Float($0%width),Float($0/width)),center) <= 4 }
        func meanLuminance(_ pixels: [Int]) -> Float { pixels.reduce(0) { $0+luminance(rgb(whole,$1)) }/Float(max(1,pixels.count)) }
        let coreLuminance = meanLuminance(corePixels), snowLuminance = meanLuminance(snowPixels)
        print("Bead in the light appearance: \(beadPixels.count) pixels, its core's luminance \(coreLuminance) over \(corePixels.count), the snow's around it \(snowLuminance) over \(snowPixels.count)")
        try require(corePixels.count > 30 && snowPixels.count > 200,
                    "The bead's core has \(corePixels.count) pixels, the snow around it \(snowPixels.count)")
        try require(coreLuminance < snowLuminance*0.8,
                    "In the light appearance the bead's core is \(coreLuminance) bright, the snow's body around it \(snowLuminance)")
        try checkContextRingsAndRipples(in: output)
    }

    /// Rings and ripples, each particle in a globe of its own on the glass
    /// without the snow, all at the same place and moment. What a particle
    /// changes is measured pixel by pixel against the bare glass, and its
    /// profile is that change averaged over rings one pixel wide about the
    /// center of the particle drawn alone.
    ///
    /// - A ring is dark in its middle (within 2 pixels of its center) and lit
    ///   in its band: its middle changes less than a quarter as much as its
    ///   brightest ring of pixels, where a large particle changes most in the
    ///   ring of pixels at its center.
    /// - At a clock reading where the ripple is half way out (phase 0.29: 2
    ///   core radii of its reach of 3), a particle with the ripple lights
    ///   pixels on a thin circle beyond its body that the same particle with
    ///   plain attention does not: at least 150 pixels changed by more than
    ///   0.03 between the two, their mean distance from the center more than
    ///   1.6 times the particle's half-light radius (about its core radius),
    ///   spread by less than a fifth of it.
    /// - Each of those is drawn beside a ring, so that the rings' pipeline draws
    ///   both: there, a large particle without a ring or a ripple is drawn as
    ///   beside a large one (no pixel of it differs by more than 0.02), and one
    ///   with plain attention shows no ripple.
    /// - With the longest trails, a ring's middle (within 0.6 of its band's
    ///   radius) changes as much as the same ring's drawn without a trail,
    ///   to within 0.02: its own trail is cleared there. And a plain particle
    ///   beside a ring, with its trail, is drawn as beside a large one (no
    ///   pixel differs by more than 0.02): its trail is not cleared.
    /// - In the light appearance the ring's middle shows the globe behind it:
    ///   it changes less than a quarter as much as a large particle's center.
    static func checkContextRingsAndRipples(in output: URL) throws {
        let width = 600, height = 600
        // The ripple's phase as the shader takes it: the clock over its period,
        // rounded to whole cycles per ShaderClock.period.
        let cycles = (ShaderClock.period/1.2).rounded()
        func ripplePhase(_ renderer: ParticleRenderer) -> Double {
            let t = Double(ShaderClock.gpuTime(renderer.simulationTime))
            let turns = t*cycles/ShaderClock.period
            return turns-turns.rounded(.down)
        }
        /// The globe drawn with `items` given together, after 1.5 s and then
        /// single steps up to the ripple's phase 0.29: the change from the bare
        /// glass at each pixel, and where the first particle is.
        func draw(_ items: [SnowGlobeContextItem], dark: Float, name: String,
                  trailLength: Float = 0) throws -> (change: [Float], body: SIMD3<Float>) {
            let renderer = try ParticleRenderer(initialDark: dark)
            func hideSnow() {
                let snow = renderer.particles.contents().bindMemory(to: Particle.self,capacity: ParticleRenderer.particleCount)
                for id in 0..<ParticleRenderer.particleCount { snow[id].position.w = 0 }
            }
            hideSnow()
            let glass = try snapshot(renderer,url: output.appendingPathComponent("\(name)-glass.png"),width: width,height: height,
                                     trailLength: 0,retainLinearPixels: true).linearPixels!
            renderer.targetContextItems = items
            try TestGPU.advance(renderer, steps: Int(1.5/Double(ParticleRenderer.fixedStep)))
            var steps = 0
            while abs(ripplePhase(renderer)-0.29) > 0.004 && steps < 200 {
                try TestGPU.advance(renderer, steps: 1)
                steps += 1
            }
            try require(abs(ripplePhase(renderer)-0.29) <= 0.004,"The ripple's phase never came to 0.29")
            hideSnow()
            let drawn = try snapshot(renderer,url: output.appendingPathComponent("\(name).png"),width: width,height: height,
                                     trailLength: trailLength,retainLinearPixels: true).linearPixels!
            let change = (0..<width*height).map { pixel in
                simd_distance(SIMD3(drawn[pixel*4],drawn[pixel*4+1],drawn[pixel*4+2]),
                              SIMD3(glass[pixel*4],glass[pixel*4+1],glass[pixel*4+2]))
            }
            let body = renderer.contextBodies.contents().bindMemory(to: ContextBody.self,capacity: ContextParticles.slotCount)[0].position
            return (change,SIMD3(body.x,body.y,body.z))
        }
        func point(_ pixel: Int) -> SIMD2<Float> { SIMD2(Float(pixel%width),Float(pixel/width)) }
        /// The center of what a particle drawn alone changes.
        func center(_ change: [Float]) -> SIMD2<Float> {
            let total = change.reduce(0,+)
            return change.indices.reduce(SIMD2<Float>.zero) { $0+change[$1]*point($1) }/max(total,1e-6)
        }
        /// The mean change on each ring of pixels one pixel wide about `center`, out to `reach`.
        func profile(_ change: [Float],about center: SIMD2<Float>,reach: Int = 80) -> [Float] {
            var sums = [Float](repeating: 0,count: reach), counts = [Float](repeating: 0,count: reach)
            for pixel in change.indices {
                let bin = Int(simd_distance(point(pixel),center))
                if bin < reach { sums[bin] += change[pixel]; counts[bin] += 1 }
            }
            return zip(sums,counts).map { $0/max($1,1) }
        }
        /// The radius within which a particle drawn alone makes half its change.
        func halfLightRadius(_ change: [Float],about center: SIMD2<Float>) -> Float {
            let sorted = change.indices.map { (simd_distance(point($0),center),change[$0]) }.sorted { $0.0 < $1.0 }
            let half = change.reduce(0,+)/2
            var sum: Float = 0
            for (distance,value) in sorted { sum += value; if sum >= half { return distance } }
            return 0
        }
        /// The mean change within 2 pixels of `center`.
        func middle(_ change: [Float],_ center: SIMD2<Float>) -> Float {
            let near = change.indices.filter { simd_distance(point($0),center) <= 2 }
            return near.reduce(0) { $0+change[$1] }/Float(max(1,near.count))
        }
        let green: Float = 0.33, amber: Float = 0.10
        let large = try draw([SnowGlobeContextItem(id: "a",hue: green)],dark: 1,name: "context-ring-large")
        let ring = try draw([SnowGlobeContextItem(id: "a",hue: green,form: .ring)],dark: 1,name: "context-ring")
        try require(simd_distance(large.body,ring.body) < 1e-4,"The globes did not put their particles at the same place")
        let place = center(large.change)
        let largeProfile = profile(large.change,about: place), ringProfile = profile(ring.change,about: place)
        let ringMiddle = middle(ring.change,place), largeMiddle = middle(large.change,place)
        print("Ring: middle \(ringMiddle), brightest ring of pixels \(ringProfile.max()!) at \(ringProfile.firstIndex(of: ringProfile.max()!)!) px; large: middle \(largeMiddle), brightest \(largeProfile.max()!) at \(largeProfile.firstIndex(of: largeProfile.max()!)!) px")
        try require(largeProfile.firstIndex(of: largeProfile.max()!) == 0,"A large particle is not brightest at its center")
        try require(ringProfile.max()! > 0.1,"The ring lit nothing: \(ringProfile.max()!)")
        try require(ringMiddle < ringProfile.max()!*0.25,
                    "The ring's middle changes \(ringMiddle), its band \(ringProfile.max()!): it is not open")

        // Beside a ring, in the rings' pipeline.
        let beside = SnowGlobeContextItem(id: "beside",hue: 0.64,form: .ring)
        let plainBesideLarge = try draw([SnowGlobeContextItem(id: "a",hue: amber),SnowGlobeContextItem(id: "beside",hue: 0.64)],
                                        dark: 1,name: "context-plain-beside-large")
        let plainBesideRing = try draw([SnowGlobeContextItem(id: "a",hue: amber),beside],dark: 1,name: "context-plain-beside-ring")
        let attention = try draw([SnowGlobeContextItem(id: "a",emphasis: .attention,hue: amber),beside],
                                 dark: 1,name: "context-attention-beside-ring")
        let ripple = try draw([SnowGlobeContextItem(id: "a",emphasis: .attentionWithRipple,hue: amber),beside],
                              dark: 1,name: "context-ripple-beside-ring")
        let alone = try draw([SnowGlobeContextItem(id: "a",emphasis: .attention,hue: amber)],dark: 1,name: "context-attention-alone")
        let attentionPlace = center(alone.change)
        let halfLight = halfLightRadius(alone.change,about: attentionPlace)
        let reach = Int(halfLight*6)
        // The pixels compared lie within six half-light radii of the first
        // particle; the particle beside stays clear of them (else it would
        // show in the attention's count below).
        let nearFirst = (0..<width*height).filter { simd_distance(point($0),attentionPlace) <= Float(reach) }
        let plainDifference = nearFirst.map { abs(plainBesideRing.change[$0]-plainBesideLarge.change[$0]) }.max()!
        print("Within \(reach) px of the first particle: a plain particle beside a ring and beside a large one differ by at most \(plainDifference)")
        try require(plainDifference < 0.02,"A plain particle in the rings' pipeline differs by \(plainDifference) from one in the plain pipeline")
        let rippled = nearFirst.filter { ripple.change[$0]-attention.change[$0] > 0.03 }
        let distances = rippled.map { simd_distance(point($0),attentionPlace) }
        let mean = distances.reduce(0,+)/Float(max(1,distances.count))
        let squares = distances.map { ($0-mean)*($0-mean) }
        let spread = (squares.reduce(0,+)/Float(max(1,distances.count))).squareRoot()
        let attentionOnly = nearFirst.filter { attention.change[$0]-alone.change[$0] > 0.03 }.count
        print("Ripple: \(rippled.count) pixels lit beyond plain attention, at \(mean) px from the center (spread \(spread)); half-light radius \(halfLight) px; plain attention beside a ring against alone: \(attentionOnly) pixels")
        try require(rippled.count >= 150,"The ripple lit only \(rippled.count) pixels")
        try require(mean > 1.6*halfLight && spread < halfLight/5,
                    "The ripple's pixels lie \(mean) px out, spread \(spread), the particle's half-light radius \(halfLight)")
        try require(attentionOnly == 0,"A particle with plain attention showed a ripple beside a ring (\(attentionOnly) pixels)")

        // With trails, which the rings' pipelines draw too.
        let trail = SnowGlobeConfiguration.trailLengthRange.upperBound
        let ringTrailed = try draw([SnowGlobeContextItem(id: "a",hue: green,form: .ring)],dark: 1,name: "context-ring-trail",
                                   trailLength: trail)
        let largeTrailed = try draw([SnowGlobeContextItem(id: "a",hue: green)],dark: 1,name: "context-ring-large-trail",
                                    trailLength: trail)
        let band = Float(ringProfile.firstIndex(of: ringProfile.max()!)!)
        func inside(_ change: [Float],within radius: Float) -> Float {
            let near = change.indices.filter { simd_distance(point($0),place) <= radius }
            return near.reduce(0) { $0+change[$1] }/Float(max(1,near.count))
        }
        let clearWithout = inside(ring.change,within: band*0.6), clearWith = inside(ringTrailed.change,within: band*0.6)
        let trailAlone = zip(largeTrailed.change,large.change).map { abs($0-$1) }
        print("Ring with its trail: within \(band*0.6) px of its center it changes \(clearWith), without \(clearWithout); the trail of a large particle changes \(trailAlone.reduce(0,+)) in all, at most \(trailAlone.max()!)")
        try require(trailAlone.max()! > 0.1,"The trail drew nothing to clear: at most \(trailAlone.max()!)")
        try require(clearWith-clearWithout < 0.02,
                    "Within \(band*0.6) px of its center the ring changes \(clearWith) with its trail, \(clearWithout) without")
        let plainTrailedLarge = try draw([SnowGlobeContextItem(id: "a",hue: amber),SnowGlobeContextItem(id: "beside",hue: 0.64)],
                                         dark: 1,name: "context-plain-beside-large-trail",trailLength: trail)
        let plainTrailedRing = try draw([SnowGlobeContextItem(id: "a",hue: amber),beside],dark: 1,
                                        name: "context-plain-beside-ring-trail",trailLength: trail)
        let trailedDifference = nearFirst.map { abs(plainTrailedRing.change[$0]-plainTrailedLarge.change[$0]) }.max()!
        print("With trails, within \(reach) px of the first particle: a plain particle beside a ring and beside a large one differ by at most \(trailedDifference)")
        try require(trailedDifference < 0.02,
                    "With trails a plain particle in the rings' pipelines differs by \(trailedDifference) from one in the plain pipelines")

        // The light appearance.
        let lightLarge = try draw([SnowGlobeContextItem(id: "a",hue: green)],dark: 0,name: "context-ring-large-light")
        let lightRing = try draw([SnowGlobeContextItem(id: "a",hue: green,form: .ring)],dark: 0,name: "context-ring-light")
        let lightPlace = center(lightLarge.change)
        let lightRingMiddle = middle(lightRing.change,lightPlace), lightLargeMiddle = middle(lightLarge.change,lightPlace)
        print("Light appearance: the ring's middle changes \(lightRingMiddle), a large particle's center \(lightLargeMiddle), the ring's band \(profile(lightRing.change,about: lightPlace).max()!)")
        try require(lightRingMiddle < lightLargeMiddle*0.25,
                    "In the light appearance the ring's middle changes \(lightRingMiddle), a large particle's center \(lightLargeMiddle)")
    }

    /// The snow at full effort in three globes made alike but for the
    /// saturation of the snow's own colors: full, a third and none. Measured
    /// over the snow's lit pixels, how colored they are (chroma over value,
    /// averaged); over the whole frame, how bright (the value, the brightest
    /// channel, averaged). Desaturating at the same value lifts the other
    /// channels, so where particles of different hues overlap their sum's
    /// brightest channel rises: the frame grows a little brighter as it loses
    /// color. The bounds hold that it does not dim and does not brighten by
    /// more than that does.
    static func checkSnowSaturation(in output: URL) throws {
        try FileManager.default.createDirectory(at: output,withIntermediateDirectories: true)
        let width = 600, height = 600
        var color: [Float: Float] = [:], brightness: [Float: Float] = [:]
        for saturation: Float in [1,0.33,0] {
            let renderer = try ParticleRenderer(initialSnowSaturation: saturation)
            renderer.targetActivity = 1
            let steps = Int(4.5/Double(ParticleRenderer.fixedStep))
            for start in stride(from: 0, to: steps, by: 8) {
                guard let command = renderer.queue.makeCommandBuffer() else {
                    throw RendererFailure.unavailable("Validation command allocation failed")
                }
                for _ in start..<min(start+8,steps) { renderer.step(command: command) }
                command.commit()
                command.waitUntilCompleted()
                if let error = command.error { throw error }
            }
            let pixels = try snapshot(renderer,url: output.appendingPathComponent("snow-saturation-\(saturation).png"),
                                      width: width,height: height,retainLinearPixels: true).linearPixels!
            var lit = 0
            var chroma: Float = 0, value: Float = 0
            for pixel in 0..<width*height {
                let rgb = SIMD3(pixels[pixel*4],pixels[pixel*4+1],pixels[pixel*4+2])
                value += rgb.max()
                guard rgb.max() > 0.15 else { continue }
                lit += 1
                chroma += (rgb.max()-rgb.min())/rgb.max()
            }
            try require(lit > 5_000,"Only \(lit) lit pixels at saturation \(saturation)")
            color[saturation] = chroma/Float(lit)
            brightness[saturation] = value/Float(width*height)
        }
        print("Snow saturation: color \(color.sorted { $0.key > $1.key }), brightness \(brightness.sorted { $0.key > $1.key })")
        // Uncolored, the snow is its white, (0.88, 0.94, 1.0): 0.12 by this measure.
        try require(abs(color[0]!-0.12) < 0.035,"The uncolored snow shows a color of its own: \(color[0]!)")
        let thirdOfTheWay = (color[0.33]!-color[0]!)/(color[1]!-color[0]!)
        try require(thirdOfTheWay > 0.1 && thirdOfTheWay < 0.5,
                    "A third of the saturation is not clearly between: \(color[0.33]!) against \(color[0]!) and \(color[1]!)")
        for saturation: Float in [0.33,0] {
            let ratio = brightness[saturation]!/brightness[1]!
            try require(ratio > 0.97 && ratio < 1.30,"At saturation \(saturation) the snow is \(ratio) as bright as in full color")
        }
    }

    /// With the saturation at 0 every grain is the snow's white, at full
    /// effort as at a little: over the snow's lit pixels the summed color has
    /// white's hue, and each pixel's saturation (chroma over value), averaged,
    /// is white's.
    static func checkWhiteSnow(in output: URL) throws {
        try FileManager.default.createDirectory(at: output,withIntermediateDirectories: true)
        let width = 600, height = 600
        let white = SIMD3<Float>(0.88,0.94,1.0)
        let whiteSaturation = (white.max()-white.min())/white.max()
        for effort: Float in [1,0.3] {
            let renderer = try ParticleRenderer(initialSnowSaturation: 0)
            renderer.targetActivity = effort
            try TestGPU.advance(renderer, steps: Int(4.5/Double(ParticleRenderer.fixedStep)))
            let pixels = try snapshot(renderer,url: output.appendingPathComponent("white-snow-\(effort).png"),
                                      width: width,height: height,retainLinearPixels: true).linearPixels!
            var lit = 0
            var sum = SIMD3<Float>.zero, saturation: Float = 0
            for pixel in 0..<width*height {
                let rgb = SIMD3(pixels[pixel*4],pixels[pixel*4+1],pixels[pixel*4+2])
                guard rgb.max() > 0.15 else { continue }
                lit += 1
                sum += rgb
                saturation += (rgb.max()-rgb.min())/rgb.max()
            }
            try require(lit > 5_000,"Only \(lit) lit pixels at effort \(effort)")
            saturation /= Float(lit)
            print("White snow at effort \(effort): hue \(hue(of: sum)) (white's \(hue(of: white))), saturation \(saturation) (white's \(whiteSaturation))")
            // The glass behind the snow tints its fainter pixels a little.
            try require(abs(hue(of: sum)-hue(of: white)) < 0.01,
                        "At effort \(effort) the uncolored snow's hue is \(hue(of: sum)), white's \(hue(of: white))")
            try require(abs(saturation-whiteSaturation) < 0.035,
                        "At effort \(effort) the uncolored snow's saturation is \(saturation), white's \(whiteSaturation)")
        }
    }

    /// Flurries on uncolored snow (saturation 0) at an effort where the snow
    /// is plentiful. A lit pixel (brightest channel over 0.15) counts as a
    /// flurry's color when its saturation (chroma over value) is over 0.3,
    /// more than twice the snow's white, and its hue is within 0.05 of the
    /// flurry's. Of the grains, 30% take part; of the lit pixels fewer show
    /// it, since the color mixes where grains overlap and in their halos.
    /// A second after an amber flurry begins a clear share is amber and no
    /// pixel has another color; near its end and after it none is amber; two
    /// begun together both show; a globe's second flurry colors other grains
    /// than its first; and a flurry at saturation 0.9 is deeper than one at
    /// the default.
    /// A flurry's wide ripple, drawn by two globes made alike, one given the
    /// flurry with its ripple and one without: where the ring is at a given
    /// age, from a particle and from the middle, and that nothing is left of
    /// it after `SnowGlobeFlurry.rippleDuration`, nor drawn for an item
    /// without a particle. The snow is hidden; what differs is the ring.
    static func checkWideRipples(in output: URL) throws {
        try FileManager.default.createDirectory(at: output,withIntermediateDirectories: true)
        let width = 600, height = 600
        let blue: Float = 0.60
        func point(_ pixel: Int) -> SIMD2<Float> { SIMD2(Float(pixel%width),Float(pixel/width)) }
        func advance(_ renderer: ParticleRenderer,_ seconds: Double) throws {
            try TestGPU.advance(renderer, steps: Int((seconds/Double(ParticleRenderer.fixedStep)).rounded()))
        }
        func made(dark: Float = 1, cloud: Bool = false, items: [SnowGlobeContextItem]) throws -> ParticleRenderer {
            let renderer = try ParticleRenderer(initialDark: dark)
            renderer.cloud = cloud
            renderer.targetContextItems = items
            try advance(renderer, 1.5)
            return renderer
        }
        func frame(_ renderer: ParticleRenderer,_ name: String) throws -> [Float] {
            let snow = renderer.particles.contents().bindMemory(to: Particle.self,capacity: ParticleRenderer.particleCount)
            for id in 0..<ParticleRenderer.particleCount { snow[id].position.w = 0 }
            return try snapshot(renderer,url: output.appendingPathComponent("\(name).png"),width: width,height: height,
                                trailLength: 0,retainLinearPixels: true).linearPixels!
        }
        /// How much each pixel of `a` differs from `b`.
        func change(_ a: [Float],_ b: [Float]) -> [Float] {
            (0..<width*height).map { pixel in
                simd_distance(SIMD3(a[pixel*4],a[pixel*4+1],a[pixel*4+2]),SIMD3(b[pixel*4],b[pixel*4+1],b[pixel*4+2]))
            }
        }
        /// Where a point of the globe is drawn, in pixels, and the core
        /// radius of a bead there as the ripple takes it.
        func place(_ x: SIMD3<Float>) -> (center: SIMD2<Float>, core: Float) {
            let globeRadius = Float(min(width,height))*ParticleRenderer.globeRadiusFraction
            let perspective = 3.8/(3.8-x.z)
            let t = min(1,max(0,(x.z+0.8)/1.6)), front = t*t*(3-2*t)
            let core = max(5*2,globeRadius*0.053)*ContextParticles.beadSize*perspective*(0.85+0.25*front)
            return (SIMD2(Float(width)/2+x.x*perspective*globeRadius,Float(height)/2-x.y*perspective*globeRadius),core)
        }
        /// The radius of the brightest ring of pixels one pixel wide about `center`.
        func ringRadius(_ change: [Float],about center: SIMD2<Float>) -> (radius: Float, peak: Float) {
            var sums = [Float](repeating: 0,count: width), counts = [Float](repeating: 0,count: width)
            for pixel in change.indices {
                let bin = Int(simd_distance(point(pixel),center))
                if bin < width { sums[bin] += change[pixel]; counts[bin] += 1 }
            }
            let means = zip(sums,counts).map { $0/max($1,1) }
            let peak = means.max()!
            return (Float(means.firstIndex(of: peak)!)+0.5,peak)
        }
        func body(_ renderer: ParticleRenderer) -> SIMD3<Float> {
            let p = renderer.contextBodies.contents().bindMemory(to: ContextBody.self,capacity: ContextParticles.slotCount)[0].position
            return SIMD3(p.x,p.y,p.z)
        }
        func expectedRadius(core: Float, age: Double) -> Float {
            let phase = Float(age/SnowGlobeFlurry.rippleDuration)
            return core*(1+8*(1-(1-phase)*(1-phase)))
        }

        // From a particle: a bead, 0.5 s into the ring.
        let bead = [SnowGlobeContextItem(id: "a",hue: blue,form: .bead)]
        let with = try made(items: bead), without = try made(items: bead)
        with.targetFlurries = [SnowGlobeFlurry(id: "f",hue: blue,ripple: .item("a"))]
        without.targetFlurries = [SnowGlobeFlurry(id: "f",hue: blue)]
        try require(with.wideRipples().count == 1 && without.wideRipples().isEmpty,
                    "The globes were given \(with.wideRipples().count) and \(without.wideRipples().count) ripples")
        try advance(with,0.5); try advance(without,0.5)
        try require(simd_distance(body(with),body(without)) < 1e-4,"The globes did not put their particles at the same place")
        let fromBead = change(try frame(with,"wide-ripple-bead"),try frame(without,"wide-ripple-bead-without"))
        let beadPlace = place(body(with))
        let beadRing = ringRadius(fromBead,about: beadPlace.center)
        let beadExpected = expectedRadius(core: beadPlace.core,age: 0.5)
        print("Wide ripple from a bead at 0.5 s: brightest at \(beadRing.radius) px (\(beadRing.peak)), expected \(beadExpected) px, core \(beadPlace.core) px")
        try require(beadRing.peak > 0.05,"The ring from the bead lit nothing: \(beadRing.peak)")
        try require(abs(beadRing.radius-beadExpected) <= 2,"The ring from the bead is at \(beadRing.radius) px, not \(beadExpected)")

        // Gone after its duration, and then nothing differs at all.
        try advance(with,SnowGlobeFlurry.rippleDuration-0.5+0.05); try advance(without,SnowGlobeFlurry.rippleDuration-0.5+0.05)
        try require(with.wideRipples().isEmpty,"A ripple is still drawn after its duration")
        let after = change(try frame(with,"wide-ripple-after"),try frame(without,"wide-ripple-after-without")).max()!
        try require(after == 0,"After its duration the ripple's globe differs by \(after)")

        // From the middle, for a large particle as for none: a bead's core at the middle.
        let large = [SnowGlobeContextItem(id: "a",hue: 0.33)]
        let middle = try made(items: large), plain = try made(items: large)
        middle.targetFlurries = [SnowGlobeFlurry(id: "f",hue: blue,ripple: .center)]
        plain.targetFlurries = [SnowGlobeFlurry(id: "f",hue: blue)]
        try advance(middle,0.8); try advance(plain,0.8)
        let fromMiddle = change(try frame(middle,"wide-ripple-middle"),try frame(plain,"wide-ripple-middle-without"))
        let middlePlace = place(.zero)
        let middleRing = ringRadius(fromMiddle,about: middlePlace.center)
        let middleExpected = expectedRadius(core: middlePlace.core,age: 0.8)
        print("Wide ripple from the middle at 0.8 s: brightest at \(middleRing.radius) px (\(middleRing.peak)), expected \(middleExpected) px")
        try require(middleRing.peak > 0.03,"The ring from the middle lit nothing: \(middleRing.peak)")
        try require(abs(middleRing.radius-middleExpected) <= 2,"The ring from the middle is at \(middleRing.radius) px, not \(middleExpected)")

        // From an id that has no particle: nothing.
        let nobody = try made(items: large), alone = try made(items: large)
        nobody.targetFlurries = [SnowGlobeFlurry(id: "f",hue: blue,ripple: .item("nobody"))]
        alone.targetFlurries = [SnowGlobeFlurry(id: "f",hue: blue)]
        try advance(nobody,0.5); try advance(alone,0.5)
        try require(nobody.wideRipples().isEmpty,"A ripple from an item without a particle was drawn")
        let noParticle = change(try frame(nobody,"wide-ripple-nobody"),try frame(alone,"wide-ripple-nobody-without")).max()!
        try require(noParticle == 0,"A ripple from an item without a particle changed the frame by \(noParticle)")
        // The item arrives within the ring's time: it shows from then, at the phase it has.
        nobody.targetContextItems = large+[SnowGlobeContextItem(id: "nobody",hue: blue,form: .bead)]
        try advance(nobody,0.1)
        let late = nobody.wideRipples()
        try require(late.count == 1 && abs(late[0].y-Float(0.6/SnowGlobeFlurry.rippleDuration)) < 0.01,
                    "A ripple whose item arrived late is drawn as \(late)")

        // The light appearance and the cloud draw it too.
        for (name,dark,cloud) in [("light",Float(0),false),("cloud",Float(1),true)] {
            let shown = try made(dark: dark,cloud: cloud,items: []), bare = try made(dark: dark,cloud: cloud,items: [])
            shown.targetFlurries = [SnowGlobeFlurry(id: "f",hue: blue,ripple: .center)]
            bare.targetFlurries = [SnowGlobeFlurry(id: "f",hue: blue)]
            try advance(shown,0.5); try advance(bare,0.5)
            let ring = ringRadius(change(try frame(shown,"wide-ripple-\(name)"),try frame(bare,"wide-ripple-\(name)-without")),
                                  about: place(.zero).center)
            let expected = expectedRadius(core: place(.zero).core,age: 0.5)
            print("Wide ripple from the middle, \(name), at 0.5 s: brightest at \(ring.radius) px (\(ring.peak)), expected \(expected) px")
            try require(ring.peak > 0.03 && abs(ring.radius-expected) <= 2,
                        "In the \(name) the ring from the middle is at \(ring.radius) px (\(ring.peak)), not \(expected)")
        }

        // A globe that is reset begins the listed flurry's ripple again.
        try with.reset()
        try require(with.wideRipples().count == 1 && with.wideRipples()[0].y == 0,
                    "A reset globe's ripple is \(with.wideRipples())")
    }

    /// A particle's followers, drawn by two globes made alike, one whose
    /// particle asks for followers and one whose particle does not, so that
    /// what differs between their frames is the dots. Behind a bead, a large
    /// particle and a ring the dots are as many as asked, the same size, and
    /// the first lies where the numbers put it; they slide without a jump as
    /// a bead grows into the large particle or opens into the ring; a dot
    /// still over the particle is not drawn; they are gone with a particle
    /// that is removed or breaks up; they are pale in the dark appearance and
    /// seen in the light one; nothing is drawn when none are asked. The snow
    /// is hidden.
    static func checkFollowers(in output: URL) throws {
        try FileManager.default.createDirectory(at: output,withIntermediateDirectories: true)
        let width = 600, height = 600
        let blue: Float = 0.60, violet: Float = 0.76
        func point(_ pixel: Int) -> SIMD2<Float> { SIMD2(Float(pixel%width),Float(pixel/width)) }
        func advance(_ renderer: ParticleRenderer,_ seconds: Double) throws {
            try TestGPU.advance(renderer, steps: Int((seconds/Double(ParticleRenderer.fixedStep)).rounded()))
        }
        func asking(_ count: Int?, form: SnowGlobeContextItem.Form = .bead) -> [SnowGlobeContextItem] {
            [SnowGlobeContextItem(id: "a",hue: blue,form: form,followers: count.map { .init(count: $0,hue: violet) })]
        }
        func made(dark: Float = 1, _ items: [SnowGlobeContextItem], seconds: Double = 2.5) throws -> ParticleRenderer {
            let renderer = try ParticleRenderer(initialDark: dark)
            renderer.targetContextItems = items
            try advance(renderer, seconds)
            return renderer
        }
        func frame(_ renderer: ParticleRenderer,_ name: String) throws -> [Float] {
            let snow = renderer.particles.contents().bindMemory(to: Particle.self,capacity: ParticleRenderer.particleCount)
            for id in 0..<ParticleRenderer.particleCount { snow[id].position.w = 0 }
            return try snapshot(renderer,url: output.appendingPathComponent("\(name).png"),width: width,height: height,
                                trailLength: 0,retainLinearPixels: true).linearPixels!
        }
        func rgb(_ pixels: [Float],_ pixel: Int) -> SIMD3<Float> { SIMD3(pixels[pixel*4],pixels[pixel*4+1],pixels[pixel*4+2]) }
        func change(_ a: [Float],_ b: [Float]) -> [Float] {
            (0..<width*height).map { simd_distance(rgb(a,$0),rgb(b,$0)) }
        }
        /// Where the particle is drawn, and the core radius of a bead there
        /// at rest, in which the dots are measured.
        func place(_ renderer: ParticleRenderer) -> (center: SIMD2<Float>, core: Float) {
            let x = renderer.contextBodies.contents().bindMemory(to: ContextBody.self,capacity: ContextParticles.slotCount)[0].position
            let globeRadius = Float(min(width,height))*ParticleRenderer.globeRadiusFraction
            let perspective = 3.8/(3.8-x.z)
            let t = min(1,max(0,(x.z+0.8)/1.6)), front = t*t*(3-2*t)
            let core = max(5*2,globeRadius*0.053)*ContextParticles.beadSize*perspective*(0.85+0.25*front)
            return (SIMD2(Float(width)/2+x.x*perspective*globeRadius,Float(height)/2-x.y*perspective*globeRadius),core)
        }
        /// The dots in a change: each group of touching pixels lit above a
        /// third of the brightest, by its weighted center and the pixels lit
        /// above half its own peak.
        func dots(_ change: [Float]) -> [(center: SIMD2<Float>, area: Int)] {
            let threshold = (change.max() ?? 0)/3
            guard threshold > 0.005 else { return [] }
            var seen = [Bool](repeating: false,count: change.count)
            var found: [(center: SIMD2<Float>, area: Int)] = []
            for start in change.indices where change[start] > threshold && !seen[start] {
                var stack = [start], group: [Int] = []
                seen[start] = true
                while let pixel = stack.popLast() {
                    group.append(pixel)
                    let x = pixel%width, y = pixel/width
                    for (dx,dy) in [(1,0),(-1,0),(0,1),(0,-1)] where (0..<width).contains(x+dx) && (0..<height).contains(y+dy) {
                        let next = (y+dy)*width+x+dx
                        if change[next] > threshold && !seen[next] { seen[next] = true; stack.append(next) }
                    }
                }
                let weight = group.reduce(Float(0)) { $0+change[$1] }
                let center = group.reduce(SIMD2<Float>.zero) { $0+point($1)*change[$1] }/weight
                let peak = group.map { change[$0] }.max()!
                found.append((center,group.filter { change[$0] > peak/2 }.count))
            }
            return found
        }
        /// The first dot's distance from the particle's center, in a bead's core radii.
        func nearest(_ found: [(center: SIMD2<Float>, area: Int)],_ at: (center: SIMD2<Float>, core: Float)) -> Float {
            found.map { simd_distance($0.center,at.center)/at.core }.min() ?? .infinity
        }

        // Behind each form: as many dots as asked, the first where the
        // numbers put it, and the same size behind each.
        // A large particle's or a ring's own core radius at rest, in a bead's,
        // stretched along its motion by up to 1.35. By `straight` seconds the
        // particle has traveled far enough on a stretch of its path that is
        // nearly straight on the screen, so the dots' distances in a straight
        // line are close to theirs along the path.
        let straight = 3.5
        let largeCore = 1/ContextParticles.beadSize
        let firstExpected: [SnowGlobeContextItem.Form: ClosedRange<Float>] = [
            .bead: 2.2...2.2, .large: (largeCore+1.4)...(largeCore*1.35+1.4), .ring: (largeCore+1.4)...(largeCore*1.35+1.4)]
        var areas: [SnowGlobeContextItem.Form: Float] = [:]
        for form in [SnowGlobeContextItem.Form.bead, .large, .ring] {
            for count in [2,3] {
                let with = try made(asking(count,form: form),seconds: straight),
                    without = try made(asking(nil,form: form),seconds: straight)
                try require(with.followerDots().count == count && without.followerDots().isEmpty,
                            "\(with.followerDots().count) and \(without.followerDots().count) followers were drawn, not \(count) and 0")
                let withFrame = try frame(with,"followers-\(form)-\(count)")
                let change = change(withFrame,try frame(without,"followers-\(form)-\(count)-without"))
                let at = place(with)
                let found = dots(change)
                let first = nearest(found,at)
                let distances = found.map { simd_distance($0.center,at.center)/at.core }.sorted()
                print("Followers behind a \(form), \(count) asked: \(found.count) dots at \(distances) core radii of a bead (core \(at.core) px), areas \(found.map(\.area))")
                try require(found.count == count,"Behind a \(form) \(found.count) dots were drawn, not \(count)")
                // The path curves a little, which brings a dot nearer in a straight line.
                let expected = firstExpected[form]!
                try require(first > expected.lowerBound-0.15 && first < expected.upperBound+0.1,
                            "Behind a \(form) the first dot is \(first) core radii out, not within \(expected)")
                let gaps = zip(distances.dropFirst(),distances).map { $0-$1 }
                try require(gaps.allSatisfy { abs($0-1.6) < 0.15 },"Behind a \(form) the dots are \(gaps) apart, not 1.6")
                areas[form] = Float(found.map(\.area).reduce(0,+))/Float(found.count)

                if form == .bead {
                    // Pale in the dark appearance: the brightest change is nearly white.
                    let brightest = change.indices.max { change[$0] < change[$1] }!
                    let color = rgb(withFrame,brightest)
                    let paleness = (color.max()-color.min())/max(color.max(),0.0001)
                    print("\(count) followers: the brightest pixel's color \(color), chroma over value \(paleness)")
                    try require(paleness < 0.35,"The followers are not pale: chroma over value \(paleness)")
                }
            }
        }
        print("Followers: a dot's area behind each form, in pixels: \(areas)")
        try require(areas.values.max()!/areas.values.min()! < 1.3,"The dots are not the same size behind each form: \(areas)")

        // The slide: a bead grows into the large particle, or opens into the
        // ring, and its dots go out to their new distance a little each frame.
        for form in [SnowGlobeContextItem.Form.large, .ring] {
            let with = try made(asking(3),seconds: straight), without = try made(asking(nil),seconds: straight)
            with.targetContextItems = asking(3,form: form)
            without.targetContextItems = asking(nil,form: form)
            var before = dots(change(try frame(with,"followers-slide-\(form)-0"),try frame(without,"followers-slide-\(form)-0-without")))
            var was = place(with)
            var firsts = [nearest(before,was)]
            let step = 1.0/30
            for index in 1...18 {
                try advance(with,step); try advance(without,step)
                let found = dots(change(try frame(with,"followers-slide-\(form)-\(index)"),
                                        try frame(without,"followers-slide-\(form)-\(index)-without")))
                let at = place(with)
                try require(found.count == 3,"As a bead became a \(form), \(found.count) dots showed at frame \(index)")
                // The dots go with the particle, and slide by at most what the
                // first dot's distance can change in a step: the bead amount
                // eases at 10 a second over a change of at most 1.8 core radii.
                let allowed = simd_distance(at.center,was.center)+at.core*Float(10*step*1.8)+1
                for dot in found {
                    let moved = before.map { simd_distance($0.center,dot.center) }.min()!
                    try require(moved <= allowed,"As a bead became a \(form) a dot moved \(moved) px in a step, more than \(allowed)")
                }
                firsts.append(nearest(found,at))
                before = found
                was = at
            }
            print("Followers as a bead becomes a \(form): the first dot at \(firsts) core radii")
            let expected = firstExpected[form]!
            try require(abs(firsts[0]-2.2) < 0.15 && firsts.last! > expected.lowerBound-0.15 && firsts.last! < expected.upperBound+0.1,
                        "As a bead became a \(form) its first dot went from \(firsts[0]) to \(firsts.last!) core radii")
        }

        // A dot over the particle is not drawn: a large particle that has
        // just appeared has traveled less than its edge, so its dots lie on it.
        let fresh = try made(asking(4,form: .large),seconds: 0.3), freshWithout = try made(asking(nil,form: .large),seconds: 0.3)
        try require(fresh.followerDots().count == 4,"A particle that has just appeared asked for \(fresh.followerDots().count) followers")
        let over = change(try frame(fresh,"followers-fresh"),try frame(freshWithout,"followers-fresh-without")).max()!
        try require(over == 0,"Dots over a particle that has just appeared changed the frame by \(over)")

        // Gone with a particle that is removed, and with one that breaks up.
        let removed = try made(asking(2,form: .ring)), removedWithout = try made(asking(nil,form: .ring))
        removed.targetContextItems = []; removedWithout.targetContextItems = []
        try advance(removed,0.6); try advance(removedWithout,0.6)
        try require(removed.followerDots().isEmpty,"Followers are drawn for a particle that was removed")
        let after = change(try frame(removed,"followers-removed"),try frame(removedWithout,"followers-removed-without")).max()!
        try require(after == 0,"With its particle removed the followers' globe differs by \(after)")
        let breaking = try made(asking(2,form: .large))
        breaking.targetContextItems = [SnowGlobeContextItem(id: "a",state: .committed)]
        try advance(breaking,0.6)
        try require(breaking.followerDots().isEmpty,"Followers are drawn for a particle that is breaking up")

        // None asked: nothing drawn at all.
        let zero = try made(asking(0)), none = try made(asking(nil))
        try require(zero.followerDots().isEmpty,"A count of 0 drew followers")
        let nothing = change(try frame(zero,"followers-0"),try frame(none,"followers-none")).max()!
        try require(nothing == 0,"A count of 0 changed the frame by \(nothing)")

        // The light appearance shows them too.
        let light = try made(dark: 0,asking(2)), lightWithout = try made(dark: 0,asking(nil))
        let lightDots = change(try frame(light,"followers-light"),try frame(lightWithout,"followers-light-without"))
        print("Followers in the light appearance: \(lightDots.filter { $0 > 0.02 }.count) pixels changed, at most \(lightDots.max()!)")
        try require(lightDots.max()! > 0.1,"In the light appearance the followers changed at most \(lightDots.max()!)")
    }

    static func checkFlurries(in output: URL) throws {
        try FileManager.default.createDirectory(at: output,withIntermediateDirectories: true)
        let width = 600, height = 600
        let amber: Float = 0.10, mint: Float = 0.42
        func gap(_ a: Float,_ b: Float) -> Float { let d = abs(a-b); return min(d,1-d) }
        func made() throws -> ParticleRenderer {
            let renderer = try ParticleRenderer(initialSnowSaturation: 0)
            renderer.targetActivity = 0.64
            try advance(renderer, 4.5)
            return renderer
        }
        func advance(_ renderer: ParticleRenderer,_ seconds: Double) throws {
            try TestGPU.advance(renderer, steps: Int((seconds/Double(ParticleRenderer.fixedStep)).rounded()))
        }
        /// Each pixel's flurry hue among `hues`, -1 for a pixel colored
        /// otherwise and nil for one not colored or not lit; and how many
        /// pixels are lit.
        func colors(_ renderer: ParticleRenderer, _ name: String, hues: [Float]) throws -> (hues: [Float?], lit: Int) {
            let pixels = try snapshot(renderer,url: output.appendingPathComponent("\(name).png"),
                                      width: width,height: height,retainLinearPixels: true).linearPixels!
            var lit = 0
            var found = [Float?](repeating: nil, count: width*height)
            for pixel in 0..<width*height {
                let rgb = SIMD3(pixels[pixel*4],pixels[pixel*4+1],pixels[pixel*4+2])
                guard rgb.max() > 0.15 else { continue }
                lit += 1
                guard (rgb.max()-rgb.min())/rgb.max() > 0.3 else { continue }
                found[pixel] = hues.first { gap(hue(of: rgb),$0) < 0.05 } ?? -1
            }
            try require(lit > 5_000,"Only \(lit) lit pixels in \(name)")
            return (found,lit)
        }
        func share(_ seen: (hues: [Float?], lit: Int), _ hue: Float) -> Float {
            Float(seen.hues.filter { $0 == hue }.count)/Float(seen.lit)
        }

        // One amber flurry: a second after it begins, at its full color.
        let renderer = try made()
        let before = try colors(renderer,"flurry-none",hues: [amber])
        renderer.targetFlurries = [SnowGlobeFlurry(id: "first", hue: amber)]
        try advance(renderer, 1)
        let full = try colors(renderer,"flurry-amber-1s",hues: [amber])
        try advance(renderer, 3.6)
        let fading = try colors(renderer,"flurry-amber-4.6s",hues: [amber])
        try advance(renderer, 1.4)
        let over = try colors(renderer,"flurry-amber-6s",hues: [amber])
        print("Flurry: amber share none \(share(before,amber)), at 1 s \(share(full,amber)), at 4.6 s \(share(fading,amber)), at 6 s \(share(over,amber)); other colors \(share(before,-1)), \(share(full,-1)), \(share(fading,-1)), \(share(over,-1))")
        try require(share(before,amber) < 0.001,"The snow was amber before any flurry: \(share(before,amber))")
        try require(share(full,amber) > 0.08 && share(full,amber) < 0.3,
                    "A second after an amber flurry began, \(share(full,amber)) of the snow's lit pixels were amber")
        for seen in [before,full,fading,over] {
            try require(share(seen,-1) < 0.002,"\(share(seen,-1)) of the snow's lit pixels had another color")
        }
        // At 4.6 s the color has nearly all gone (3% of the way to amber).
        try require(share(fading,amber) < 0.01,"Near its end the flurry still colored \(share(fading,amber)) of the snow")
        try require(share(over,amber) < 0.001,"After the flurry \(share(over,amber)) of the snow was still amber")

        // Two globes made alike draw the same snow. In one an amber flurry is
        // its first; in the other, the same moment, its second.
        let first = try made(), second = try made()
        second.targetFlurries = [SnowGlobeFlurry(id: "earlier", hue: mint)]
        try advance(first, 6)
        try advance(second, 6)
        first.targetFlurries = [SnowGlobeFlurry(id: "amber", hue: amber)]
        second.targetFlurries = [SnowGlobeFlurry(id: "amber", hue: amber)]
        try advance(first, 1)
        try advance(second, 1)
        let one = try colors(first,"flurry-first",hues: [amber])
        let two = try colors(second,"flurry-second",hues: [amber])
        let amberInOne = (0..<width*height).filter { one.hues[$0] == amber }
        let sharedPixels = amberInOne.filter { two.hues[$0] == amber }.count
        let inBoth = Float(sharedPixels)/Float(max(1,amberInOne.count))
        print("Flurries one after the other: lit \(one.lit) and \(two.lit), amber \(share(one,amber)) and \(share(two,amber)), amber in both \(inBoth)")
        try require(share(one,amber) > 0.08 && share(two,amber) > 0.08,
                    "The flurries colored \(share(one,amber)) and \(share(two,amber)) of the snow")
        // Sets picked apart overlap by chance only, about as much as either
        // covers; the same set would overlap nearly everywhere.
        try require(inBoth < 0.5,"The second flurry colored the first one's grains: \(inBoth) of its amber pixels again")

        // Amber and mint begun together.
        renderer.targetFlurries = [SnowGlobeFlurry(id: "mint", hue: mint), SnowGlobeFlurry(id: "amber", hue: amber)]
        try advance(renderer, 1)
        let both = try colors(renderer,"flurry-mint-and-amber",hues: [amber,mint])
        print("Flurries together: amber \(share(both,amber)), mint \(share(both,mint))")
        try require(share(both,amber) > 0.05 && share(both,mint) > 0.05,
                    "Two flurries begun together showed amber \(share(both,amber)) and mint \(share(both,mint))")

        // A blue flurry at saturation 0.9 in one globe and at the default in
        // another made alike, a second after each begins: over the pixels the
        // default one colors blue, the mean saturation of the same pixels in each.
        let blue: Float = 0.60
        let plain = try made(), deep = try made()
        plain.targetFlurries = [SnowGlobeFlurry(id: "blue", hue: blue)]
        deep.targetFlurries = [SnowGlobeFlurry(id: "blue", hue: blue, saturation: 0.9)]
        try advance(plain, 1)
        try advance(deep, 1)
        /// Each lit pixel's saturation (chroma over value), nil for one not lit.
        func saturations(_ renderer: ParticleRenderer, _ name: String) throws -> [Float?] {
            let pixels = try snapshot(renderer,url: output.appendingPathComponent("\(name).png"),
                                      width: width,height: height,retainLinearPixels: true).linearPixels!
            return (0..<width*height).map { pixel in
                let rgb = SIMD3(pixels[pixel*4],pixels[pixel*4+1],pixels[pixel*4+2])
                return rgb.max() > 0.15 ? (rgb.max()-rgb.min())/rgb.max() : nil
            }
        }
        let plainHues = try colors(plain,"flurry-blue-0.6-hues",hues: [blue]).hues
        let bluePixels = (0..<width*height).filter { plainHues[$0] == blue }
        let plainSaturations = try saturations(plain,"flurry-blue-0.6")
        let deepSaturations = try saturations(deep,"flurry-blue-0.9")
        func mean(_ values: [Float?]) -> Float {
            bluePixels.reduce(0) { $0+(values[$1] ?? 0) }/Float(max(1,bluePixels.count))
        }
        print("Blue flurry: \(bluePixels.count) blue pixels, mean saturation \(mean(plainSaturations)) at 0.6, \(mean(deepSaturations)) at 0.9")
        try require(bluePixels.count > 1_000,"The blue flurry colored only \(bluePixels.count) pixels")
        try require(mean(deepSaturations)-mean(plainSaturations) > 0.1,
                    "At saturation 0.9 the blue flurry's pixels were \(mean(deepSaturations)) saturated, at 0.6 \(mean(plainSaturations))")
    }

    /// An accent on uncolored snow (saturation 0). A lit pixel (brightest
    /// channel over 0.15) counts as the accent's when its saturation (chroma
    /// over value) is over 0.25, twice the snow's white, and its hue is within
    /// 0.05 of the accent's. At an effort with crossing rings, a share of 0.75
    /// fills them: half of their grains take the accent, the main ring's none.
    /// Once eased a clear share of the lit pixels is violet and most are not;
    /// a quarter of a second after the accent is given some is, less than
    /// once eased; with a share of 0, or at an effort with no crossing ring,
    /// none is. In the light appearance the accent's pixels are there, and pale.
    static func checkAccent(in output: URL) throws {
        try FileManager.default.createDirectory(at: output,withIntermediateDirectories: true)
        let width = 600, height = 600
        let violet: Float = 0.76
        func made(effort: Float) throws -> ParticleRenderer {
            let renderer = try ParticleRenderer(initialSnowSaturation: 0)
            renderer.targetActivity = effort
            try advance(renderer, 4.5)
            return renderer
        }
        func advance(_ renderer: ParticleRenderer,_ seconds: Double) throws {
            try TestGPU.advance(renderer, steps: Int((seconds/Double(ParticleRenderer.fixedStep)).rounded()))
        }
        /// The share of the lit pixels that are the accent's.
        func violetShare(_ renderer: ParticleRenderer, _ name: String) throws -> Float {
            let pixels = try snapshot(renderer,url: output.appendingPathComponent("\(name).png"),
                                      width: width,height: height,retainLinearPixels: true).linearPixels!
            var lit = 0, colored = 0
            for pixel in 0..<width*height {
                let rgb = SIMD3(pixels[pixel*4],pixels[pixel*4+1],pixels[pixel*4+2])
                guard rgb.max() > 0.15 else { continue }
                lit += 1
                let gap = abs(hue(of: rgb)-violet)
                if (rgb.max()-rgb.min())/rgb.max() > 0.25 && min(gap,1-gap) < 0.05 { colored += 1 }
            }
            try require(lit > 5_000,"Only \(lit) lit pixels in \(name)")
            return Float(colored)/Float(lit)
        }

        let renderer = try made(effort: 0.75)
        let before = try violetShare(renderer,"accent-none")
        renderer.targetAccent = SnowGlobeAccent(hue: violet, share: 0.75)
        try advance(renderer, 0.25)
        let quarter = try violetShare(renderer,"accent-0.25s")
        try advance(renderer, 2.75)
        let eased = try violetShare(renderer,"accent-3s")
        let nothing = try made(effort: 0.75)
        nothing.targetAccent = SnowGlobeAccent(hue: violet, share: 0)
        try advance(nothing, 3)
        let noShare = try violetShare(nothing,"accent-share-0")
        let quiet = try made(effort: 0.30)
        quiet.targetAccent = SnowGlobeAccent(hue: violet, share: 1)
        try advance(quiet, 3)
        let noRings = try violetShare(quiet,"accent-effort-0.30")
        print("Accent: violet share none \(before), at 0.25 s \(quarter), at 3 s \(eased); share 0 \(noShare); effort 0.30 \(noRings)")
        try require(before < 0.001,"The snow was violet before any accent: \(before)")
        try require(eased > 0.05 && eased < 0.3,"Once eased, \(eased) of the snow's lit pixels were violet")
        try require(quarter > 0.01 && quarter < eased*0.8,
                    "A quarter of a second after the accent was given \(quarter) were violet, once eased \(eased)")
        try require(noShare < 0.001,"With a share of 0, \(noShare) of the snow was violet")
        try require(noRings < 0.001,"With no crossing ring, \(noRings) of the snow was violet")

        // The light appearance, once eased: of the snow's pixels (those that
        // differ from the glass alone), the accent's are those whose hue is
        // within 0.05 of its own. They are more than 2% of the snow's pixels,
        // and their mean saturation (chroma over value) is under 0.5.
        let light = try ParticleRenderer(initialDark: 0, initialSnowSaturation: 0)
        light.targetActivity = 0.75
        try advance(light, 4.5)
        light.targetAccent = SnowGlobeAccent(hue: violet, share: 0.75)
        try advance(light, 3)
        let lightSnow = try snapshot(light,url: output.appendingPathComponent("accent-light.png"),
                                     width: width,height: height,retainLinearPixels: true).linearPixels!
        let snowBuffer = light.particles.contents().bindMemory(to: Particle.self,capacity: ParticleRenderer.particleCount)
        for id in 0..<ParticleRenderer.particleCount { snowBuffer[id].position.w = 0 }
        let lightGlass = try snapshot(light,url: output.appendingPathComponent("accent-light-glass.png"),
                                      width: width,height: height,retainLinearPixels: true).linearPixels!
        var snowPixels = 0, accentPixels = 0
        var accentSaturation: Float = 0
        for pixel in 0..<width*height {
            let rgb = SIMD3(lightSnow[pixel*4],lightSnow[pixel*4+1],lightSnow[pixel*4+2])
            let glass = SIMD3(lightGlass[pixel*4],lightGlass[pixel*4+1],lightGlass[pixel*4+2])
            guard simd_length(rgb-glass) > 0.05 else { continue }
            snowPixels += 1
            let gap = abs(hue(of: rgb)-violet)
            guard min(gap,1-gap) < 0.05 else { continue }
            accentPixels += 1
            accentSaturation += (rgb.max()-rgb.min())/rgb.max()
        }
        accentSaturation /= Float(max(1,accentPixels))
        let lightShare = Float(accentPixels)/Float(max(1,snowPixels))
        print("Accent in the light appearance: \(lightShare) of \(snowPixels) snow pixels, mean saturation \(accentSaturation)")
        try require(snowPixels > 5_000,"Only \(snowPixels) pixels of snow in the light appearance")
        try require(lightShare > 0.02,"In the light appearance \(lightShare) of the snow's pixels were the accent's")
        try require(accentSaturation < 0.5,"In the light appearance the accent's pixels were \(accentSaturation) saturated")
    }

    /// The hue, 0 to 1, of a color with any brightness.
    private static func hue(of rgb: SIMD3<Float>) -> Float {
        let high = rgb.max(), low = rgb.min(), chroma = high-low
        guard chroma > 0 else { return 0 }
        let sector: Float
        if high == rgb.x { sector = (rgb.y-rgb.z)/chroma }
        else if high == rgb.y { sector = (rgb.z-rgb.x)/chroma+2 }
        else { sector = (rgb.x-rgb.y)/chroma+4 }
        let hue = sector/6
        return hue < 0 ? hue+1 : hue
    }

    /// The shader's hsv(), for the colors the tests expect.
    private static func hsv(_ h: Float,_ s: Float,_ v: Float) -> SIMD3<Float> {
        let wheel = SIMD3<Float>(h,h+2.0/3.0,h+1.0/3.0)
        let rgb = simd_clamp(abs((wheel-floor(wheel))*6-3)-1,SIMD3(repeating: 0),SIMD3(repeating: 1))
        return v*simd_mix(SIMD3(repeating: 1),rgb,SIMD3(repeating: s))
    }

    /// Validate the actual composited GPU output, including large particle halos
    /// at the glass edge and rectangular drawables in both appearances.
    static func checkTransparency(in output: URL) throws {
        try FileManager.default.createDirectory(at: output,withIntermediateDirectories: true)
        for dark: Float in [0,1] {
            let renderer = try ParticleRenderer(initialDark: dark,initialSize: 20,initialTrailLength: 1)
            let width = 320, height = 240
            let opaque = try snapshot(renderer,url: output.appendingPathComponent("opaque-\(dark).png"),width: width,height: height)
            renderer.transparentBackground = true
            let clear = try snapshot(renderer,url: output.appendingPathComponent("clear-\(dark).png"),width: width,height: height)
            var edgePixels = 0
            for y in 0..<height {
                for x in 0..<width {
                    let offset = (y*width+x)*4
                    let radius = hypot(Float(x)+0.5-Float(width)/2,Float(y)+0.5-Float(height)/2)/(Float(height)*0.445)
                    try require(opaque.pixels[offset+3] == 255,"Embedded globe must remain opaque")
                    if radius > 1.01 {
                        try require(clear.pixels[offset..<offset+4].allSatisfy { $0 == 0 },"Floating globe leaked color/alpha outside its circular boundary")
                    } else if radius < 0.99 {
                        try require(clear.pixels[offset..<offset+4] == opaque.pixels[offset..<offset+4],"Transparency changed the globe interior")
                    }
                    if clear.pixels[offset+3] > 0 && clear.pixels[offset+3] < 255 { edgePixels += 1 }
                }
            }
            try require(edgePixels > 0,"Floating globe needs an antialiased edge")
            renderer.transparentBackground = false
            let restored = try snapshot(renderer,url: output.appendingPathComponent("restored-\(dark).png"),width: width,height: height)
            try require(restored.pixels == opaque.pixels,"Returning to embedded rendering changed the frame")
        }
    }

    static func checkGlass(in output: URL) throws {
        try FileManager.default.createDirectory(at: output,withIntermediateDirectories: true)
        let width = 600, height = 600
        func changedInBand(_ a: RenderMetrics, _ b: RenderMetrics, low: Float, high: Float) -> Double {
            var changed = 0, total = 0
            for y in 0..<height { for x in 0..<width {
                let r = hypot(Float(x)+0.5-Float(width)/2,Float(y)+0.5-Float(height)/2)/(Float(height)*0.445)
                guard r >= low && r < high else { continue }
                total += 1
                let i = (y*width+x)*4
                let difference = (0..<3).reduce(0) { $0+abs(Int(a.pixels[i+$1])-Int(b.pixels[i+$1])) }
                if difference > 8 { changed += 1 }
            } }
            return Double(changed)/Double(max(1,total))
        }
        for dark: Float in [0,1] {
            let renderer = try ParticleRenderer(initialDark: dark)
            renderer.transparentBackground = true
            let off = try snapshot(renderer,url: output.appendingPathComponent("particles-\(dark)-off.png"),width: width,height: height,glassEffect: 0)
            let half = try snapshot(renderer,url: output.appendingPathComponent("particles-\(dark)-half.png"),width: width,height: height,glassEffect: 0.5)
            let full = try snapshot(renderer,url: output.appendingPathComponent("particles-\(dark)-full.png"),width: width,height: height,glassEffect: 1)
            let center = changedInBand(off,full,low: 0,high: 0.22)
            let edge = changedInBand(off,full,low: 0.72,high: 0.98)
            print("Glass appearance \(dark): center changed \(center), edge changed \(edge)")
            try require(edge > 0.10 && edge > center*2,"Glass refraction must be strongest at the edge")
            try require(half.changedPixels(from: off) > 100,"Midpoint glass setting has no optical effect")
            try require(full.changedPixels(from: half) > 100,"Glass strength does not change the optical effect")
            try require(full.pixels[0..<4].allSatisfy { $0 == 0 },"Glass optics leaked outside the globe")
            let restored = try snapshot(renderer,url: output.appendingPathComponent("particles-\(dark)-restored.png"),width: width,height: height,glassEffect: 0)
            try require(restored.pixels == off.pixels,"Glass Off must restore the original rendering")
        }
        // A synthetic desktop provides reproducible, permission-free validation
        // of pixel-buffer import, orientation, viewport motion, and refraction.
        var buffer: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferMetalCompatibilityKey as String: true,
                                         kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
        try require(CVPixelBufferCreate(nil,width,height,kCVPixelFormatType_32BGRA,attributes as CFDictionary,&buffer) == kCVReturnSuccess,"Could not create test backdrop")
        let desktop = buffer!
        CVPixelBufferLockBaseAddress(desktop,[])
        let bytes = CVPixelBufferGetBaseAddress(desktop)!.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRow(desktop)
        for y in 0..<height { for x in 0..<width {
            let i = y*row+x*4
            let line = x%30 < 3 || y%30 < 3
            bytes[i] = line ? 35 : UInt8(70+y*170/height)
            bytes[i+1] = line ? 35 : UInt8(70+x*150/width)
            bytes[i+2] = line ? 35 : 230
            bytes[i+3] = 255
        } }
        CVPixelBufferUnlockBaseAddress(desktop,[])
        let mailbox = GlassBackdrop()
        mailbox.store(desktop)
        let renderer = try ParticleRenderer(initialDark: 1,initialDensity: ParticleRenderer.minimumDensity)
        renderer.transparentBackground = true
        renderer.glassBackdrop = mailbox
        renderer.opacity = 0.5
        let nearOff = try snapshot(renderer,url: output.appendingPathComponent("desktop-near-off.png"),width: width,height: height,glassEffect: 0.0002)
        let lensed = try snapshot(renderer,url: output.appendingPathComponent("desktop-lensed.png"),width: width,height: height,glassEffect: 1)
        try require(changedInBand(nearOff,lensed,low: 0.72,high: 0.98) > 0.25,"Live backdrop was not refracted")
        // The grid's warped positions must stay fixed as transparency reveals it.
        // Comparing contrast rather than brightness isolates lens geometry from opacity.
        renderer.opacity = 0.1
        let clearLens = try snapshot(renderer,url: output.appendingPathComponent("desktop-90-percent-transparent.png"),width: width,height: height,glassEffect: 1)
        var count = 0.0, sumA = 0.0, sumB = 0.0, sumAA = 0.0, sumBB = 0.0, sumAB = 0.0
        for y in 0..<height { for x in 0..<width {
            let r = hypot(Float(x)+0.5-Float(width)/2,Float(y)+0.5-Float(height)/2)/(Float(height)*0.445)
            guard r > 0.72 && r < 0.98 else { continue }
            let i = (y*width+x)*4
            let a = Double(lensed.pixels[i]), b = Double(clearLens.pixels[i])
            count += 1; sumA += a; sumB += b
            sumAA += a*a; sumBB += b*b; sumAB += a*b
        } }
        let correlation = (count*sumAB-sumA*sumB)/sqrt((count*sumAA-sumA*sumA)*(count*sumBB-sumB*sumB))
        print("Desktop lens geometry correlation at 50% and 90% transparency: \(correlation)")
        try require(correlation > 0.97,"Transparency must reveal desktop refraction without weakening its geometry")
        renderer.opacity = 0
        let fullyClear = try snapshot(renderer,url: output.appendingPathComponent("desktop-clear-glass.png"),width: width,height: height,glassEffect: 1)
        let clearUnlensed = try snapshot(renderer,url: output.appendingPathComponent("desktop-clear-unlensed.png"),width: width,height: height,glassEffect: 0.0002)
        try require(changedInBand(clearUnlensed,fullyClear,low: 0.72,high: 0.98) > 0.25,"Fully clear glass must retain desktop refraction")
        renderer.opacity = 0.5
        let middle = ((height/2)*width+width/2)*4
        let top = ((height/4+12)*width+width/2+12)*4
        let bottom = ((height*3/4+12)*width+width/2+12)*4
        try require(lensed.pixels[middle+3] == 255,"Captured refraction must replace the underlying image without double exposure")
        try require(nearOff.pixels[bottom+2] > nearOff.pixels[top+2],"Backdrop was vertically flipped")
        mailbox.updateViewport(CGRect(x: 0.1,y: 0.1,width: 0.6,height: 0.6))
        let moved = try snapshot(renderer,url: output.appendingPathComponent("desktop-moved.png"),width: width,height: height,glassEffect: 1)
        try require(moved.changedPixels(from: lensed) > 1000,"Backdrop coordinates did not follow the moving globe")
        mailbox.clear()
        let unavailable = try snapshot(renderer,url: output.appendingPathComponent("desktop-unavailable.png"),width: width,height: height,glassEffect: 1)
        try require(abs(Int(unavailable.pixels[middle+3])-128) <= 1,"Capture loss must restore native transparency")
        renderer.opacity = 0
        let clearSnow = try snapshot(renderer,url: output.appendingPathComponent("clear-glass-no-capture.png"),width: width,height: height,glassEffect: 1)
        try require(clearSnow.peak > 0.01,"Fully clear glass must leave particles visible after capture loss")
        try require(clearSnow.pixels[middle+3] == 0,"Clear glass must reveal the native desktop between particles after capture loss")
    }

    /// Compare the same stationary particle/trail image over several glass
    /// backgrounds. Its premultiplied color and coverage must never be faded
    /// by the glass slider, including HDR emission and capture-loss fallback.
    static func checkGlassOpacity(in output: URL) throws {
        try FileManager.default.createDirectory(at: output,withIntermediateDirectories: true)
        let width = 320, height = 240
        var pixelBuffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        try require(CVPixelBufferCreate(nil,width,height,kCVPixelFormatType_32BGRA,attributes,&pixelBuffer) == kCVReturnSuccess,"Could not create opacity test backdrop")
        let desktop = pixelBuffer!
        CVPixelBufferLockBaseAddress(desktop,[])
        let bytes = CVPixelBufferGetBaseAddress(desktop)!.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRow(desktop)
        for y in 0..<height { for x in 0..<width {
            let i = y*row+x*4
            bytes[i] = 80; bytes[i+1] = 130; bytes[i+2] = 200; bytes[i+3] = 255
        } }
        CVPixelBufferUnlockBaseAddress(desktop,[])
        let mailbox = GlassBackdrop()
        mailbox.store(desktop)
        for dark: Float in [0,1] {
            // The disc, for which the tolerances below were measured.
            let renderer = try ParticleRenderer(initialDark: dark,initialDisc: 1,initialSize: 4,initialTrailLength: 1)
            renderer.transparentBackground = true
            let particles = renderer.particles.contents().bindMemory(to: Particle.self,capacity: ParticleRenderer.particleCount)
            let visibility = (0..<ParticleRenderer.particleCount).map { particles[$0].position.w }
            func setSnowVisible(_ visible: Bool) {
                for id in 0..<ParticleRenderer.particleCount { particles[id].position.w = visible ? visibility[id] : 0 }
            }
            func frame(_ name: String, glass: Float, trail: Float = 1) throws -> RenderMetrics {
                try snapshot(renderer,url: output.appendingPathComponent("\(dark)-\(glass)-\(name).png"),width: width,height: height,trailLength: trail,glassEffect: glass,retainLinearPixels: true)
            }
            for strength: Float in [0,1] {
                renderer.opacity = 0
                renderer.glassBackdrop = nil
                let snow = try frame("snow",glass: strength)
                let heads = try frame("heads",glass: strength,trail: 0)
                let reference = snow.linearPixels!
                try require(snow.peak > 0.1,"Clear glass faded particle brightness")
                try require(reference.enumerated().filter { $0.offset%4 == 3 && $0.element > 0.05 }.count > 100,"Clear glass erased particle coverage")
                try require(snow.changedPixels(from: heads) > 100,"Clear glass erased particle trails")
                for captured in [false,true] {
                    renderer.glassBackdrop = captured ? mailbox : nil
                    for opacity: Float in [0,0.5,1] {
                        renderer.opacity = opacity
                        let name = "\(captured)-\(opacity)"
                        setSnowVisible(false)
                        let background = try frame("glass-\(name)",glass: strength).linearPixels!
                        setSnowVisible(true)
                        let combined = try frame("combined-\(name)",glass: strength).linearPixels!
                        var maxError: Float = 0
                        // Stay inside the AA fringe: it has separately filtered coverage.
                        for y in 0..<height { for x in 0..<width {
                            guard hypot(Float(x)+0.5-Float(width)/2,Float(y)+0.5-Float(height)/2) < Float(height)*0.445*0.98 else { continue }
                            let i = (y*width+x)*4
                            for channel in 0..<4 {
                                let expected = reference[i+channel]+background[i+channel]*(1-reference[i+3])
                                maxError = max(maxError,abs(combined[i+channel]-expected))
                            }
                        } }
                        // The original fully opaque, optics-off pass blends each
                        // translucent particle into a half-float background. Its
                        // accumulated rounding differs from the isolated layer.
                        let tolerance: Float = strength == 0 && opacity == 1 ? 0.05 : 0.006
                        try require(maxError < tolerance,"Glass opacity \(opacity) changed particle/trail color or coverage (dark=\(dark), refraction=\(strength), capture=\(captured), error=\(maxError))")
                    }
                }
            }
        }
        print("PASS: Glass transparency preserves particle/trail brightness and coverage in both appearances, with refraction on/off and capture present/absent")
    }

    private struct RenderMetrics {
        let peak: Float
        let coloredPixels: Int
        let brightNeutralPixels: Int
        let vividPixels: Int
        let pixelHash: Int
        let pixels: Data
        let linearPixels: [Float]?

        func changedPixels(from baseline: RenderMetrics) -> Int {
            pixels.withUnsafeBytes { (current: UnsafeRawBufferPointer) in
                baseline.pixels.withUnsafeBytes { (original: UnsafeRawBufferPointer) in
                    var changed = 0
                    for offset in stride(from: 0, to: current.count, by: 4) {
                        let difference = abs(Int(current[offset])-Int(original[offset]))
                                       + abs(Int(current[offset+1])-Int(original[offset+1]))
                                       + abs(Int(current[offset+2])-Int(original[offset+2]))
                        if difference > 6 { changed += 1 }
                    }
                    return changed
                }
            }
        }
    }

    private static func snapshot(_ renderer: ParticleRenderer, url: URL, width: Int, height: Int, trailLength: Float? = nil, sparkleLevel: Float? = nil, flashFactor: Float? = nil, glassEffect: Float? = nil, retainLinearPixels: Bool = false) throws -> RenderMetrics {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.renderTarget, .shaderRead]
        guard let texture = renderer.device.makeTexture(descriptor: descriptor),
              let command = renderer.queue.makeCommandBuffer() else {
            throw RendererFailure.unavailable("Could not allocate validation render target")
        }
        renderer.render(command: command, texture: texture, scale: 2, edr: 4, trailOverride: trailLength, sparkleOverride: sparkleLevel, flashOverride: flashFactor,glassOverride: glassEffect)
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        var halfPixels = [UInt16](repeating: 0, count: width*height*4)
        halfPixels.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: width*8, from: MTLRegionMake2D(0,0,width,height), mipmapLevel: 0)
        }
        var pixels = [UInt8](repeating: 255, count: width*height*4)
        var peak: Float = 0
        var coloredPixels = 0
        var brightNeutralPixels = 0
        var vividPixels = 0
        for pixel in 0..<width*height {
            let alpha = floatFromHalf(halfPixels[pixel*4+3])
            try require(alpha.isFinite && alpha >= 0 && alpha <= 1.001,"Invalid rendered alpha")
            pixels[pixel*4+3] = UInt8(min(255,max(0,(alpha*255).rounded())))
            let rgb = (0..<3).map { floatFromHalf(halfPixels[pixel*4+$0]) }
            if rgb.min()! < rgb.max()!*0.65 { coloredPixels += 1 }
            if rgb.min()! > 0.90 { brightNeutralPixels += 1 }
            if rgb.max()! > 0.40 && rgb.min()! < rgb.max()!*0.55 { vividPixels += 1 }
            for channel in 0..<3 {
                let linear = floatFromHalf(halfPixels[pixel*4+channel])
                try require(linear.isFinite, "Non-finite rendered pixel")
                peak = max(peak,linear)
                let bounded = min(1,max(0,alpha > 0 ? linear/alpha : 0))
                let encoded = bounded <= 0.0031308 ? bounded*12.92 : 1.055*pow(bounded,1/2.4)-0.055
                pixels[pixel*4+channel] = UInt8(min(255,max(0,encoded*255)))
            }
        }
        let data = Data(pixels)
        let provider = CGDataProvider(data: data as CFData)!
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: width*4, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let bitmap = NSBitmapImageRep(cgImage: image)
        try bitmap.representation(using: .png, properties: [:])!.write(to: url)
        return RenderMetrics(peak: peak, coloredPixels: coloredPixels, brightNeutralPixels: brightNeutralPixels, vividPixels: vividPixels, pixelHash: data.hashValue, pixels: data,linearPixels: retainLinearPixels ? halfPixels.map(floatFromHalf) : nil)
    }
}

#endif
