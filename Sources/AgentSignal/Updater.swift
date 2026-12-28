import AppKit
import Observation
import Security
import SwiftUI

/// Updates AgentSignal from its own GitHub releases, start to finish:
///
/// 1. `check` asks GitHub for the latest release (Online.swift), once an hour. A newer one shows the badge.
/// 2. A click on the badge runs `install`: it downloads that release's DMG, checks the app inside is
///    signed by the same developer as this one, swaps the two and reopens.
///
/// If any step fails, the running app is left as it was and the badge opens the release page instead.
@MainActor @Observable
final class Updater {
    static let shared = Updater()

    /// The newer release, if there is one.
    var release: Online.Release?
    var installing = false
    /// Why the last try failed. The badge then offers the download page.
    var problem: String?
    var lastCheck: Date?

    /// "0.0.0" is a build you made yourself (see build-app.sh), which is never updated.
    nonisolated static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"

    func check(now: Bool = false, version: String = Updater.version) {
        guard Store.setupDone, UserDefaults.standard.object(forKey: "updateCheck") as? Bool ?? true,
              version != "0.0.0", !installing else { return }
        Online.fetchLatestRelease(now: now) { latest in
            self.lastCheck = Date()
            let newer = Updater.isNewer(latest.version, than: version) ? latest : nil
            if newer != self.release { self.problem = nil }
            self.release = newer
        }
    }

    /// "0.10.0" is newer than "0.9.0", and "0.3.0" is newer than its own pre-release "0.3.0-beta".
    nonisolated static func isNewer(_ latest: String, than running: String) -> Bool {
        let base = running.components(separatedBy: "-")[0]
        return latest.compare(base, options: .numeric) == .orderedDescending || (latest == base && running != base)
    }

    /// What a click on the badge does.
    func install() {
        guard let release, !installing else { return }
        if problem != nil { NSWorkspace.shared.open(release.page); return }
        installing = true
        let app = Bundle.main.bundleURL
        Task {
            do {
                let dmg = try await Online.download(release)
                try await Task.detached {
                    defer { try? FileManager.default.removeItem(at: dmg) }
                    try Updater.replace(app, from: dmg, version: release.version, signedAs: Updater.ownSignature())
                }.value
                reopen(app)
            } catch {
                problem = error.localizedDescription
                installing = false
            }
        }
    }

    // MARK: Swapping the app

    struct UpdateError: LocalizedError { let errorDescription: String? }

    /// Puts the app from the DMG in the place of `app`, after checking its signature and version.
    nonisolated static func replace(_ app: URL, from dmg: URL, version: String, signedAs signature: SecRequirement) throws {
        let files = FileManager.default
        // A temporary folder on the same disk as the app, which the swap needs.
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? files.removeItem(at: folder) }

        let disk = folder.appendingPathComponent("dmg")
        let new = folder.appendingPathComponent("AgentSignal.app")
        try files.createDirectory(at: disk, withIntermediateDirectories: true)
        try hdiutil("attach", dmg.path, "-nobrowse", "-readonly", "-mountpoint", disk.path)
        defer { try? hdiutil("detach", disk.path, "-force") }
        try files.copyItem(at: disk.appendingPathComponent("AgentSignal.app"), to: new)

        var code: SecStaticCode?
        SecStaticCodeCreateWithPath(new as CFURL, [], &code)
        let strict = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        guard let code, SecStaticCodeCheckValidity(code, strict, signature) == errSecSuccess else {
            throw UpdateError(errorDescription: "The download isn't signed by AgentSignal's developer.")
        }
        // An old release, however well signed, is not an update.
        let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleShortVersionString"] as? String == version else {
            throw UpdateError(errorDescription: "The download isn't version \(version).")
        }

        // Swaps the two in one step, so the agents' hooks, which run this app, always find one there.
        guard renamex_np(new.path, app.path, UInt32(RENAME_SWAP)) == 0 else {
            throw UpdateError(errorDescription: "AgentSignal can't be replaced in \(app.deletingLastPathComponent().path): \(String(cString: strerror(errno))).")
        }
    }

    /// What macOS calls this app's designated requirement: its id plus the developer who signed it.
    nonisolated static func ownSignature() throws -> SecRequirement {
        var me: SecCode?, onDisk: SecStaticCode?, signature: SecRequirement?
        SecCodeCopySelf([], &me)
        if let me { SecCodeCopyStaticCode(me, [], &onDisk) }
        if let onDisk { SecCodeCopyDesignatedRequirement(onDisk, [], &signature) }
        guard let signature else { throw UpdateError(errorDescription: "This copy of AgentSignal isn't signed.") }
        return signature
    }

    nonisolated private static func hdiutil(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 { throw UpdateError(errorDescription: "The downloaded disk image can't be opened.") }
    }

    /// Quits, and leaves a small shell waiting to open the new copy once this one is gone.
    private func reopen(_ app: URL) {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", #"while kill -0 "$0" 2>/dev/null; do sleep 0.1; done; open "$1""#, "\(getpid())", app.path]
        try? shell.run()
        NSApp.terminate(nil)
        exit(0)   // only reached if something, such as an open sheet, kept the app from quitting
    }
}

/// "Update available", next to the app's name in the popover, the main window and Settings.
struct UpdateBadge: View {
    private let updater = Updater.shared

    var body: some View {
        if let release = updater.release {
            Button { updater.install() } label: {
                HStack(spacing: 4) {
                    if updater.installing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                    }
                    Text(updater.installing ? "Updating…" : updater.problem != nil ? "Download update" : "Update available")
                }
                .font(.system(size: 10.5, weight: .semibold)).lineLimit(1).fixedSize()
                .foregroundStyle(Theme.blue)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Theme.fill(for: .working), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(updater.installing)
            .help(updater.problem.map { "\($0) Click to open the page of AgentSignal \(release.version)." }
                  ?? "Click to install AgentSignal \(release.version). It reopens by itself.")
        }
    }
}
