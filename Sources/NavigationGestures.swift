import AppKit

/// One physical horizontal gesture can arrive both as phased scrolling and as
/// a discrete swipe. Resolve it once, on release, and ignore inertial movement.
struct NavigationSwipe {
    private var tracking = false
    private var horizontal: CGFloat = 0
    private var verticalTravel: CGFloat = 0
    private var lastSwipe = -TimeInterval.infinity

    mutating func cancel() {
        tracking = false
        horizontal = 0
        verticalTravel = 0
    }

    mutating func scroll(x: CGFloat, y: CGFloat, phase: NSEvent.Phase,
                         momentum: NSEvent.Phase, time: TimeInterval) -> Bool? {
        guard momentum.isEmpty else { return nil }
        if phase.contains(.cancelled) || phase.isEmpty {
            cancel()
            return nil
        }
        if phase.contains(.began) {
            cancel()
            tracking = true
        }
        guard tracking else { return nil }
        horizontal += x
        verticalTravel += abs(y)
        // Lock out any touch that started vertically or diagonally. Accumulate
        // vertical travel so a change of direction cannot cancel out that motion.
        if verticalTravel >= 8 && abs(horizontal) < 2 * verticalTravel {
            cancel()
            return nil
        }
        guard phase.contains(.ended) else { return nil }
        defer { cancel() }
        guard abs(horizontal) >= 64 else { return nil }
        // AppKit already applies the user's scroll direction to scrollingDeltaX.
        return commit(forward: horizontal < 0, time: time)
    }

    mutating func swipe(x: CGFloat, y: CGFloat, time: TimeInterval) -> Bool? {
        cancel()
        guard x != 0, y == 0 else { return nil }
        // For discrete swipe events, AppKit reports -1 for right and +1 for left.
        return commit(forward: x > 0, time: time)
    }

    private mutating func commit(forward: Bool, time: TimeInterval) -> Bool? {
        guard time - lastSwipe >= 0.24 else { return nil }
        lastSwipe = time
        return forward
    }
}

/// The monitor belongs only to the app's main window. Scroll events always
/// continue to their original responder, including the closing phase.
@MainActor
final class NavigationGestures {
    private weak var window: NSWindow?
    private let navigate: (Bool) -> Bool
    private var swipe = NavigationSwipe()
    private var monitor: Any?

    init(window: NSWindow, navigate: @escaping (Bool) -> Bool) {
        self.window = window
        self.navigate = navigate
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .swipe, .otherMouseUp]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    isolated deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let window, event.window === window, window.isKeyWindow,
              window.attachedSheet == nil, NSApp.modalWindow == nil,
              (window.firstResponder as? NSTextView)?.isEditable != true,
              event.modifierFlags.isDisjoint(with: [.shift, .control, .option, .command]) else {
            swipe.cancel()
            return event
        }
        switch event.type {
        case .scrollWheel:
            guard event.hasPreciseScrollingDeltas else { swipe.cancel(); return event }
            if event.phase.contains(.began), !canStart(event, in: window) {
                swipe.cancel()
                return event
            }
            if let forward = swipe.scroll(x: event.scrollingDeltaX, y: event.scrollingDeltaY,
                                          phase: event.phase, momentum: event.momentumPhase,
                                          time: event.timestamp) {
                _ = navigate(forward)
            }
        case .swipe:
            if canStart(event, in: window),
               let forward = swipe.swipe(x: event.deltaX, y: event.deltaY, time: event.timestamp),
               navigate(forward) { return nil }
        case .otherMouseUp:
            if (event.buttonNumber == 3 || event.buttonNumber == 4),
               canStart(event, in: window), navigate(event.buttonNumber == 4) { return nil }
        default: break
        }
        return event
    }

    // Hit-test only at the beginning of a physical gesture. The original view
    // owns the interaction even if the pointer leaves it before release.
    private func canStart(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard let root = window.contentView else { return false }
        let point = root.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard let hit = root.hitTest(point) else { return false }
        var candidate: NSView? = hit
        while let view = candidate {
            if view is NSTextField || view is NSSlider || view is NSScroller ||
                (view as? NSTextView)?.isEditable == true { return false }
            if let scroll = view as? NSScrollView,
               let document = scroll.documentView, document.frame.width > scroll.contentSize.width + 1 {
                return false
            }
            if view === root { break }
            candidate = view.superview
        }
        return true
    }
}
