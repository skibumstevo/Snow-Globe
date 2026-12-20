import XCTest
import Metal
import Accelerate
@testable import SnowGlobe

/// What the library's GPU tests share: running the simulation, drawing a
/// frame and reading it back, and running one of the shader's test kernels.
@MainActor
enum TestGPU {
    /// Run `steps` fixed simulation steps, eight to a command buffer.
    static func advance(_ renderer: ParticleRenderer, steps: Int) throws {
        var left = steps
        while left > 0 {
            let command = try XCTUnwrap(renderer.queue.makeCommandBuffer())
            for _ in 0..<min(8, left) { renderer.step(command: command) }
            left -= 8
            command.commit()
            command.waitUntilCompleted()
            XCTAssertNil(command.error)
        }
    }

    /// A `side` x `side` frame the renderer can draw into and the CPU can read.
    static func texture(_ renderer: ParticleRenderer, side: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: side, height: side, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.renderTarget, .shaderRead]
        return try XCTUnwrap(renderer.device.makeTexture(descriptor: descriptor))
    }

    /// Draw the renderer as it is now into a `side` x `side` frame and read it back.
    static func frame(_ renderer: ParticleRenderer, side: Int, scale: Float, sparkle: Float? = nil) throws -> [Float] {
        let texture = try texture(renderer, side: side)
        let command = try XCTUnwrap(renderer.queue.makeCommandBuffer())
        renderer.render(command: command, texture: texture, scale: scale, edr: 1, sparkleOverride: sparkle)
        command.commit()
        command.waitUntilCompleted()
        XCTAssertNil(command.error)
        return pixels(of: texture)
    }

    /// Every pixel of a frame as linear RGBA, row 0 at the top.
    static func pixels(of texture: MTLTexture) -> [Float] {
        var halves = [UInt16](repeating: 0, count: texture.width * texture.height * 4)
        halves.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: texture.width * 8,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        return floats(fromHalves: halves)
    }

    /// IEEE half precision to Float (Float16 is not available on Intel Macs).
    static func floats(fromHalves halves: [UInt16]) -> [Float] {
        var floats = [Float](repeating: 0, count: halves.count)
        halves.withUnsafeBufferPointer { source in
            floats.withUnsafeMutableBufferPointer { target in
                var from = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source.baseAddress!), height: 1,
                                         width: vImagePixelCount(halves.count), rowBytes: halves.count * 2)
                var to = vImage_Buffer(data: target.baseAddress!, height: 1,
                                       width: vImagePixelCount(halves.count), rowBytes: halves.count * 4)
                _ = vImageConvert_Planar16FtoPlanarF(&from, &to, vImage_Flags(kvImageNoFlags))
            }
        }
        return floats
    }
}

/// One of the shader's test kernels (hashProbe, layoutProbe, clockProbe,
/// contextSizeProbe), specialized as the renderer's pipelines are.
struct TestKernel {
    let device: MTLDevice
    let pipeline: MTLComputePipelineState
    private let queue: MTLCommandQueue

    init(_ name: String) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal GPU required") }
        let library = try SnowGlobeMetalLibrary.load(device: device)
        self.device = device
        pipeline = try device.makeComputePipelineState(function: ShaderClock.function(name, in: library))
        queue = try XCTUnwrap(device.makeCommandQueue())
    }

    /// A buffer of `count` floats the kernel can write and the CPU can read.
    func output(count: Int) throws -> MTLBuffer {
        try XCTUnwrap(device.makeBuffer(length: count * MemoryLayout<Float>.stride, options: .storageModeShared))
    }

    /// Run `threads` threads, with whatever `bind` sets on the encoder, and wait.
    func run(threads: Int, _ bind: (MTLComputeCommandEncoder) -> Void) throws {
        let command = try XCTUnwrap(queue.makeCommandBuffer())
        let encoder = try XCTUnwrap(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        bind(encoder)
        encoder.dispatchThreads(MTLSize(width: threads, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: min(threads, 256, pipeline.maxTotalThreadsPerThreadgroup),
                                                               height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        XCTAssertNil(command.error)
    }

    /// The first `count` floats of `buffer`.
    static func floats(_ buffer: MTLBuffer, count: Int) -> [Float] {
        Array(UnsafeBufferPointer(start: buffer.contents().bindMemory(to: Float.self, capacity: count), count: count))
    }
}
