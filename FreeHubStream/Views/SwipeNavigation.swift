import SwiftUI

/// What the trackpad's back and forward swipes do on the page that is showing; nil means there is nowhere to go
/// that way. The stack on screen hands them over each time it updates, so a swipe acts on the state its page was
/// drawn from.
@Observable
final class SwipeRoutes {
    @ObservationIgnored private(set) var back: (() -> Void)?
    @ObservationIgnored private(set) var forward: (() -> Void)?

    func route(back: (() -> Void)?, forward: (() -> Void)?) {
        self.back = back
        self.forward = forward
    }
}

/// Listens for the system's page swipes while it is in a window, and only for that window: the player replaces the
/// browser (and this view with it), and Settings is a window of its own. It sits behind the whole split view,
/// because what is attached to a stack leaves the window with the stack's root page. Which fingers swipe, if any,
/// is the user's choice in System Settings > Trackpad > More Gestures.
struct SwipeListener: NSViewRepresentable {
    let routes: SwipeRoutes
    var enabled = true

    func makeNSView(context: Context) -> Listener { Listener() }

    func updateNSView(_ listener: Listener, context: Context) {
        listener.routes = enabled ? routes : nil
    }

    final class Listener: NSView {
        var routes: SwipeRoutes?
        private var monitor: Any?
        private var swipe: (back: Bool, travel: CGFloat)?   // the page swipe that owns the scroll gesture in progress

        override func viewDidMoveToWindow() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .swipe]) { [weak self] event in
                self?.handle(event) == true ? nil : event
            }
        }

        /// True when the event was a page swipe and has been taken.
        private func handle(_ event: NSEvent) -> Bool {
            guard event.window === window, let routes else { return false }
            if event.type == .swipe {   // three fingers
                guard let action = event.deltaX > 0 ? routes.back : routes.forward, event.deltaX != 0 else { return false }
                action()
                return true
            }
            // Two fingers: a scroll that starts out sideways, like Safari's. The rest of that gesture, momentum
            // included, is the swipe's too, so the page underneath doesn't scroll along.
            guard event.phase == .began else {
                guard let swipe, !(event.phase.isEmpty && event.momentumPhase.isEmpty) else { return false }
                self.swipe?.travel += event.phase == .changed ? event.scrollingDeltaX : 0
                // ponytail: a fixed distance decides it; trackSwipeEvent's velocity-aware threshold lost gestures here
                if event.phase == .ended, (swipe.back ? swipe.travel : -swipe.travel) > 100 {
                    (swipe.back ? routes.back : routes.forward)?()
                }
                return true
            }
            swipe = nil
            guard NSEvent.isSwipeTrackingFromScrollEventsEnabled,
                  abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return false }
            let goingBack = event.scrollingDeltaX > 0
            guard (goingBack ? routes.back : routes.forward) != nil,
                  !canScroll(at: event.locationInWindow, towardStart: goingBack) else { return false }
            swipe = (goingBack, event.scrollingDeltaX)
            return true
        }

        /// Whether a scroll view under the pointer still has content to show in the swipe's direction, like a catalog
        /// row that isn't at its end yet: then the swipe scrolls it instead.
        private func canScroll(at point: NSPoint, towardStart: Bool) -> Bool {
            let hit = window?.contentView?.superview?.hitTest(point)
            return sequence(first: hit, next: { $0?.superview }).prefix { $0 != nil }.contains { view in
                guard let scroll = view as? NSScrollView, let content = scroll.documentView?.frame else { return false }
                let visible = scroll.documentVisibleRect
                return towardStart ? visible.minX > content.minX + 1 : visible.maxX < content.maxX - 1
            }
        }
    }
}
