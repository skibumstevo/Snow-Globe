import CoreGraphics
import CoreVideo
import Foundation

/// Latest local image behind a globe. This type never captures the screen; it
/// only holds what it is given (by `DesktopGlassCapture`, which does capture,
/// or by the host's own source).
/// Supply immutable BGRA buffers encoded in Display P3 with the sRGB transfer curve.
public final class GlassBackdrop: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?
    private var viewport = CGRect(x: 0,y: 0,width: 1,height: 1)

    public init() {}

    /// Publish the latest image behind the glass. It must be 32-bit BGRA in
    /// Display P3; any other pixel format clears the backdrop instead.
    public func store(_ pixelBuffer: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else { clear(); return }
        lock.lock(); buffer = pixelBuffer; lock.unlock()
    }

    /// The globe's rectangular viewport in normalized image coordinates, top-left origin.
    /// Updating this separately keeps the lens aligned during a drag over a static desktop.
    public func updateViewport(_ rect: CGRect) {
        guard [rect.origin.x,rect.origin.y,rect.width,rect.height].allSatisfy(\.isFinite),
              rect.width > 0, rect.height > 0 else { clear(); return }
        lock.lock(); viewport = rect; lock.unlock()
    }

    /// Remove the image; the globe falls back to particle-only refraction.
    public func clear() { lock.lock(); buffer = nil; lock.unlock() }

    func snapshot() -> (buffer: CVPixelBuffer, viewport: CGRect)? {
        lock.lock(); defer { lock.unlock() }
        guard let buffer else { return nil }
        return (buffer,viewport)
    }

    // MARK: Demand (main thread only)

    /// Globes showing this backdrop, and which of them are drawing now.
    @MainActor private var consumers = Set<ObjectIdentifier>()
    @MainActor private var drawing = Set<ObjectIdentifier>()
    /// Called when `isDrawn` changes, so a producer can stop and restart.
    @MainActor var onDemandChange: (() -> Void)?

    /// False while every globe showing this backdrop is paused or resting, so
    /// new images would not be seen. True when none is attached (a producer
    /// cannot tell then, so it keeps going).
    @MainActor public var isDrawn: Bool { consumers.isEmpty || !drawing.isEmpty }

    /// A globe reports whether it is drawing; nil when it no longer shows this backdrop.
    @MainActor func report(_ consumer: ObjectIdentifier, drawing isDrawing: Bool?) {
        let before = isDrawn
        if let isDrawing {
            consumers.insert(consumer)
            if isDrawing { drawing.insert(consumer) } else { drawing.remove(consumer) }
        } else {
            consumers.remove(consumer)
            drawing.remove(consumer)
        }
        if isDrawn != before { onDemandChange?() }
    }
}
