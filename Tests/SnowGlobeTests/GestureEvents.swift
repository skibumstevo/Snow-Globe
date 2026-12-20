#if os(macOS)
import XCTest
import AppKit

/// Scroll, pinch and mouse events built from Quartz events that are never
/// posted. The phase fields are documented; field 137 (the Natural scrolling
/// flag that `isDirectionInvertedFromDevice` reads) and the gesture fields
/// 110, 113 and 132 (a pinch, its magnification and phase) are not, so each
/// maker checks that the event came out as meant and fails the test if not.
/// Used by the library's tests and by the demo's tests in the Xcode target.
@MainActor
enum GestureEvents {
    private static func quartzPhase(_ phase: NSEvent.Phase) -> Int64 {
        var value: Int64 = 0
        if phase.contains(.began) { value |= 1 }
        if phase.contains(.changed) { value |= 2 }
        if phase.contains(.ended) { value |= 4 }
        if phase.contains(.cancelled) { value |= 8 }
        if phase.contains(.mayBegin) { value |= 128 }
        return value
    }

    private static func quartzMomentum(_ phase: NSEvent.Phase) -> Int64 {
        if phase.contains(.began) { return 1 }
        if phase.contains(.changed) { return 2 }
        if phase.contains(.ended) { return 3 }
        return 0
    }

    /// `point` (AppKit's global coordinates) as Quartz has it.
    private static func quartzPoint(_ point: NSPoint) -> CGPoint {
        let primary = NSScreen.screens.first?.frame ?? .zero
        return CGPoint(x: point.x, y: primary.maxY - point.y)
    }

    private static func check(_ condition: Bool, _ message: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        if !condition { XCTFail(message, file: file, line: line) }
    }

    /// `at`: where the pointer is, in AppKit's global coordinates (if not
    /// given, wherever Quartz puts it).
    static func scroll(_ deltaY: Int32, precise: Bool = true, phase: NSEvent.Phase = [],
                       momentum: NSEvent.Phase = [], inverted: Bool = false, at point: NSPoint? = nil) -> NSEvent {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                            wheelCount: 1, wheel1: deltaY, wheel2: 0, wheel3: 0)!
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: quartzPhase(phase))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: quartzMomentum(momentum))
        event.setIntegerValueField(CGEventField(rawValue: 137)!, value: inverted ? 1 : 0)
        if let point { event.location = quartzPoint(point) }
        let built = NSEvent(cgEvent: event)!
        check(built.phase == phase && built.momentumPhase == momentum && built.scrollingDeltaY == CGFloat(deltaY)
              && built.isDirectionInvertedFromDevice == inverted,
              "The scroll event did not come out as meant")
        check(point == nil || built.cgEvent?.location == event.location, "The scroll event is not where meant")
        return built
    }

    /// A mouse event at `point` (AppKit's global coordinates) with the click
    /// count AppKit would give it. The panel reads the position from the
    /// Quartz event, as for real events.
    static func mouse(_ type: CGEventType, at point: NSPoint, clicks: Int) -> NSEvent {
        let event = CGEvent(mouseEventSource: nil, mouseType: type,
                            mouseCursorPosition: quartzPoint(point), mouseButton: .left)!
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        let built = NSEvent(cgEvent: event)!
        check(built.clickCount == clicks && built.cgEvent?.location == event.location,
              "The mouse event did not come out as meant")
        return built
    }

    static func pinch(_ magnification: Double, phase: NSEvent.Phase, at point: NSPoint? = nil) -> NSEvent {
        let event = CGEvent(source: nil)!
        event.type = CGEventType(rawValue: 29)!   // a gesture
        event.setIntegerValueField(CGEventField(rawValue: 110)!, value: 8)   // zoom
        event.setDoubleValueField(CGEventField(rawValue: 113)!, value: magnification)
        event.setIntegerValueField(CGEventField(rawValue: 132)!, value: quartzPhase(phase))
        if let point { event.location = quartzPoint(point) }
        let built = NSEvent(cgEvent: event)!
        check(built.type == .magnify && built.phase == phase && abs(built.magnification - magnification) < 1e-6,
              "The pinch event did not come out as meant")
        check(point == nil || built.cgEvent?.location == event.location, "The pinch event is not where meant")
        return built
    }

    /// A press of any mouse button, or a move of the pointer (`.mouseMoved`),
    /// at `point` (AppKit's global coordinates).
    static func press(_ type: CGEventType, at point: NSPoint) -> NSEvent {
        let button: CGMouseButton = type == .rightMouseDown ? .right : type == .otherMouseDown ? .center : .left
        let event = CGEvent(mouseEventSource: nil, mouseType: type,
                            mouseCursorPosition: quartzPoint(point), mouseButton: button)!
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        return NSEvent(cgEvent: event)!
    }
}
#endif
