import AppKit

// Pure phase sequences only. No event injection and no window or monitor.
@main struct NavigationGestureTests {
    static func main() {
        var input = NavigationSwipe()
        var time: TimeInterval = 1
        func sample(_ phase: NSEvent.Phase, _ x: CGFloat = 0, _ y: CGFloat = 0,
                    inertia: NSEvent.Phase = [], expect: Bool? = nil, line: Int = #line) {
            let value = input.scroll(x: x, y: y, phase: phase, momentum: inertia, time: time)
            precondition(value == expect, "Unexpected navigation at line \(line)")
            time += 0.01
        }

        sample(.mayBegin)
        sample(.began, 12, 1)
        sample(.changed, 52, 0)
        sample(.changed, 200, 3)
        sample(.ended, expect: false)
        sample(.ended)
        sample([], 77, inertia: .began)
        sample([], 55, inertia: .changed)
        sample([], inertia: .ended)
        precondition(input.swipe(x: -1, y: 0, time: time) == nil)
        time += 0.5
        sample(.began, -44, 3)
        sample(.changed, -56, -3)
        sample(.ended, expect: true)
        print("PASS gestures navigate once on release in either direction and ignore momentum")

        time += 1
        sample(.began, 0, 18)
        sample(.changed, 300, -18)
        sample(.ended)
        sample(.began, -70, 60)
        sample(.ended)
        sample(.began, -20, 2)
        sample(.changed, -40, 32)
        sample(.changed, -20, -32)
        sample(.ended)
        sample(.began, 63)
        sample(.ended)
        sample(.began, -90)
        sample(.changed, 65)
        sample(.ended)
        sample(.began, 109)
        sample(.cancelled)
        sample(.ended)
        sample(.began, 100)
        input.cancel()
        sample(.changed, 150)
        sample(.ended)
        sample([], 100)
        print("PASS vertical, diagonal, short, reversed, cancelled and unphased input stays native")

        time += 1
        precondition(input.swipe(x: 0, y: 1, time: time) == nil)
        precondition(input.swipe(x: 1, y: 1, time: time) == nil)
        precondition(input.swipe(x: -1, y: 0, time: time) == false)
        precondition(input.swipe(x: -1, y: 0, time: time + 0.1) == nil)
        precondition(input.swipe(x: 1, y: 0, time: time + 0.4) == true)
        print("PASS discrete swipe direction and duplicate event suppression")
    }
}
