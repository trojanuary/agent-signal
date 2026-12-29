import SwiftUI
import UserNotifications

// One binary, two jobs:
//   AgentSignal                     -> the menu bar app
//   AgentSignal hook <agent> ...    -> tiny hook helper called by the agents (see HookCLI.swift)
//   AgentSignal statusline          -> Claude Code status line helper
//   AgentSignal install|uninstall claude codex opencode agy statusline   -> same as the buttons in Settings
//   AgentSignal snapshot popover|main <file.png>                 -> draw a view to a PNG
//   AgentSignal demo                -> made-up data for screenshots (see Demo.swift)
//   AgentSignal check               -> live checks with your real logins (see LiveCheck.swift)
//   AgentSignal notify-test [title] [text] -> whether macOS allows pop-ups, and a test one
let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "hook" || arguments.first == "statusline" {
    HookCLI.run(arguments)
}
if arguments.first == "demo" {
    // Only into a folder you name, never over your real data (see Demo.swift).
    guard ProcessInfo.processInfo.environment["AGENTSIGNAL_SUPPORT"] != nil else {
        print("Set AGENTSIGNAL_SUPPORT to an empty folder first, so the demo doesn't replace your real data.")
        exit(1)
    }
    Demo.write()
    exit(0)
}
if arguments.first == "notify-test" {   // run from inside the app bundle: says what macOS allows, then sends a test pop-up
    let center = UNUserNotificationCenter.current()
    let done = DispatchSemaphore(value: 0)
    center.requestAuthorization(options: [.alert, .sound]) { granted, error in
        center.getNotificationSettings { settings in
            print("granted: \(granted), status: \(settings.authorizationStatus.rawValue), alert style: \(settings.alertStyle.rawValue)",
                  error.map { "error: \($0.localizedDescription)" } ?? "")
            let content = UNMutableNotificationContent()
            // Optional title and text, e.g. demo ones for README screenshots.
            content.title = arguments.count > 1 ? arguments[1] : "AgentSignal"
            content.body = arguments.count > 2 ? arguments[2] : "Test notification."
            center.add(UNNotificationRequest(identifier: "test", content: content, trigger: nil)) { error in
                print(error.map { "not sent: \($0.localizedDescription)" } ?? "sent")
                done.signal()
            }
        }
    }
    done.wait()
    exit(0)
}
if arguments.first == "check" {
    MainActor.assumeIsolated { LiveCheck.run() }
}
if arguments.first == "snapshot" {
    MainActor.assumeIsolated { Snapshot.run(arguments) }
}
if arguments.first == "install" || arguments.first == "uninstall" {
    let install = arguments.first == "install"
    var failed = arguments.count < 2
    for name in arguments.dropFirst() {
        do {
            if name == "statusline" {
                try install ? HookInstaller.installStatusline() : HookInstaller.uninstallStatusline()
            } else if let agent = AgentKind(rawValue: name) {
                try install ? HookInstaller.install(agent) : HookInstaller.uninstall(agent)
            } else {
                failed = true
                print("Unknown agent \(name). Use claude, codex, opencode, agy or statusline.")
                continue
            }
            print("\(arguments[0])ed \(name)")
        } catch {
            failed = true
            print("\(name): \(error.localizedDescription)")
        }
    }
    exit(failed ? 1 : 0)
}

// Opened a second time, from another copy: two would each save over the other's list. The one that
// was here first shows its window instead.
if ProcessInfo.processInfo.environment["AGENTSIGNAL_SUPPORT"] == nil, let id = Bundle.main.bundleIdentifier {
    let mine = Store.processStart(getpid()) ?? Date()
    let earlier = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
        $0.processIdentifier != getpid() && !$0.isTerminated && (Store.processStart($0.processIdentifier) ?? mine) < mine
    }
    if let app = earlier?.bundleURL {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = [app.path]
        try? open.run()
        open.waitUntilExit()
        exit(0)
    }
}

AgentSignalApp.main()

extension Notification.Name {
    static let openMainWindow = Notification.Name("openMainWindow")
    static let openSetupWindow = Notification.Name("openSetupWindow")
}

/// Opening the app from Finder (or double-clicking it while it runs) shows the main window,
/// so it's obvious the app is running even if the menu bar icon is hidden behind the notch.
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Appearance.apply()
        if Store.inAppBundle {   // the bare binary has no bundle and would crash
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            // The pop-up about long-stopped sessions carries two buttons.
            center.setNotificationCategories([UNNotificationCategory(identifier: Store.stoppedCategory, actions: [
                UNNotificationAction(identifier: Store.showAction, title: "Show them", options: [.foreground]),
                UNNotificationAction(identifier: Store.hideAction, title: "Hide them", options: []),
            ], intentIdentifiers: [])])
        }
        // After the windows below are up, so the question about the old app comes on top.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { FromAgentDeck.retireOldApp() }
        let launchedAtLogin = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: keyAELaunchedAsLogInItem) != nil
        if !launchedAtLogin {
            // The very first launch shows the setup window instead (see SetupView).
            let first = !UserDefaults.standard.bool(forKey: "setupDone")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if !self.popUpJustClicked { NotificationCenter.default.post(name: first ? .openSetupWindow : .openMainWindow, object: nil) }
            }
        }
    }

    /// Show the pop-up even while AgentSignal is the active app (for example, with its window open).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound, .list])
    }

    /// A click on a pop-up opens the menu bar popover, on that session if it's about one. On the
    /// long-stopped pop-up, "Hide them" hides; anything else only shows them, outlined, in the popover.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let category = response.notification.request.content.categoryIdentifier
        let action = response.actionIdentifier
        let id = response.notification.request.identifier
        DispatchQueue.main.async {
            if category.isEmpty, action == UNNotificationDefaultActionIdentifier {
                self.openPopover { Store.current?.sessionToShow = id }
            }
            if category == Store.stoppedCategory, action != UNNotificationDismissActionIdentifier {
                if action == Store.hideAction { Store.current?.hideLongStopped() }
                else { self.openPopover { Store.current?.showLongStopped() } }
            }
            done()
        }
    }

    /// After a click on a pop-up, macOS also brings all of AgentSignal's windows to the front and tells it to
    /// reopen, as if you had opened it from Finder. For that moment the windows go to the back and none opens.
    private var popUpClicked = Date.distantPast
    private var popUpJustClicked: Bool { Date().timeIntervalSince(popUpClicked) < 1 }

    /// Opens the popover once macOS is done with that (opened sooner, it blinks and forgets the chosen card).
    private func openPopover(then show: @escaping () -> Void) {
        popUpClicked = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            MenuBarPopover.open()
            // After the popover is up, so it sees the request.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: show)
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if popUpJustClicked { NSApp.windows.filter { $0.isVisible && $0.level == .normal }.forEach { $0.orderBack(nil) } }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if popUpJustClicked { return false }
        NotificationCenter.default.post(name: .openMainWindow, object: nil)
        return true
    }
}

/// The menu bar label is always alive, so it is the one that opens the window when asked.
struct MenuBarLabel: View {
    /// The menu bar draws SF Symbols in one colour, so the icon with its blue dot is drawn by hand.
    /// It's drawn when shown, so the symbol takes the menu bar's own colour (light or dark).
    static func withBlueDot(_ base: NSImage) -> NSImage {
        let size = NSSize(width: base.size.width + 3, height: base.size.height)
        let image = NSImage(size: size, flipped: false) { _ in
            let glyph = NSRect(origin: .zero, size: base.size)
            base.draw(in: glyph)
            NSColor.labelColor.set()
            glyph.fill(using: .sourceAtop)   // the symbol in the menu bar's text colour
            NSColor.systemBlue.setFill()
            NSBezierPath(ovalIn: NSRect(x: size.width - 7, y: size.height - 7, width: 7, height: 7)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    /// The icon when nothing is waiting: a small traffic light, like the app icon. It's a template
    /// image, so the menu bar draws it in its own colour.
    static let trafficLight: NSImage = {
        let image = NSImage(size: NSSize(width: 9, height: 16), flipped: false) { rect in
            NSColor.black.set()
            let body = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
            body.lineWidth = 1
            body.stroke()
            for y in [1.75, 5.75, 9.75] {
                NSBezierPath(ovalIn: NSRect(x: 2.25, y: y, width: 4.5, height: 4.5)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "AgentSignal"
        return image
    }()

    static let warning = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "AgentSignal")!
        .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))!

    let store: Store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // A triangle with a count when alerts or sessions are waiting for you (snoozed ones left out).
        let count = store.menuBarCount()
        let icon = count > 0 ? Self.warning : Self.trafficLight
        HStack(spacing: 2) {
            // A blue dot, like unread mail, when a session changed since you last opened the popover.
            if store.unread.isEmpty { Image(nsImage: icon) } else { Image(nsImage: Self.withBlueDot(icon)) }
            if count > 0 { Text("\(count)") }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openMainWindow)) { _ in
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "main")
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSetupWindow)) { _ in
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "setup")
        }
    }
}

/// Opens and closes the popover with a click on its icon: SwiftUI has no call for it, and closing only
/// the window leaves the icon lit, so the next click does nothing.
@MainActor
enum MenuBarPopover {
    static weak var window: NSWindow?   // set the first time the popover opens

    static func open() { if window?.isVisible != true { clickIcon() } }
    static func close() { if window?.isVisible == true { clickIcon() } }

    private static func clickIcon() {
        func button(in view: NSView) -> NSStatusBarButton? {
            view as? NSStatusBarButton ?? view.subviews.lazy.compactMap(button).first
        }
        NSApp.windows.lazy.compactMap { $0.contentView.flatMap(button) }.first?.performClick(nil)
    }
}

/// MenuBarExtra keeps the popover's views alive after it closes, so every change to the data
/// redrew all its cards out of sight, and each redraw of a `.help()` tooltip left memory behind
/// that was never freed (86 to 169 MB in 17 minutes of a busy agent). The popover is only drawn
/// while it is open.
struct PopoverHost: View {
    @State private var open = false
    @State private var watch: NSKeyValueObservation?

    var body: some View {
        ZStack { if open { PopoverView() } }
            .frame(width: 420, height: 680)
            // SwiftUI only reports the popover appearing and disappearing the first time; its window always knows.
            .background(WindowReader { window in
                MenuBarPopover.window = window
                watch = window.observe(\.isVisible, options: .initial) { window, _ in
                    MainActor.assumeIsolated {
                        open = window.isVisible
                        // Draw the cards now, while the window is still opening: left for later, it shows up blank first.
                        if open { window.contentView?.layoutSubtreeIfNeeded() }
                    }
                }
            })
    }
}

struct AgentSignalApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = Store()

    var body: some Scene {
        MenuBarExtra {
            PopoverHost().environment(store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)

        Window("AgentSignal", id: "main") {
            MainWindow().environment(store)
        }
        .defaultSize(width: 1180, height: 720)

        Window("Welcome to AgentSignal", id: "setup") {
            SetupView().environment(store)
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView().environment(store)
        }
    }
}
