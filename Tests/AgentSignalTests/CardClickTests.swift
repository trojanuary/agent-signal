import SwiftUI
import XCTest
@testable import AgentSignal

/// Clicks on a real session card in a window, without moving your pointer.
final class CardClickTests: AgentSignalTestCase {
    // On glass only the lines of the ✓ took clicks. The rest of the button opened the card's details.
    @MainActor func test_V01_aClickAnywhereOnTheCheckMarkMarksItFinished() {
        let store = Store(live: false)
        var session = Session(id: "s", agent: .claude, machine: "Cloud", folder: "/w/app", title: "Retry failed webhooks", runsIn: .cloud)
        session.status = .needsYou
        var openedDetails = false
        let card = SessionCard(session: session, onSelect: { _ in openedDetails = true }, hovering: true)
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 404, height: 70), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: card.environment(store))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date() + 0.3)

        /// Clicks this far from the card's top left corner. Returns the session's status after it.
        func click(_ x: Double, _ y: Double) -> SessionStatus {
            store.data.sessions = [session]
            openedDetails = false
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: window.frame.height - y), modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
            RunLoop.main.run(until: Date() + 0.3)   // a click reaches the button a moment later
            return store.data.sessions[0].status
        }

        for (x, y) in [(309.0, 16.0), (302, 16), (316, 16), (309, 11), (309, 21)] {   // the ✓: its middle and near each edge
            XCTAssertEqual(click(x, y), .finished, "click at \(x), \(y)")
            XCTAssertFalse(openedDetails, "click at \(x), \(y)")
        }
        for (x, y) in [(322.0, 16.0), (309, 26)] {   // between ✓ and ■, and just below ✓
            XCTAssertEqual(click(x, y), .needsYou, "click at \(x), \(y)")
            XCTAssertFalse(openedDetails, "click at \(x), \(y)")
        }
        _ = click(150, 35)
        XCTAssertTrue(openedDetails, "the rest of the card still opens the details")
    }
}
