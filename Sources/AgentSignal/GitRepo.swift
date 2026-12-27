import Foundation

/// What a folder's .git says, read straight from its files (no git command runs).
struct GitRepo {
    /// The main checkout, also when the folder is a worktree of it.
    var root: String
    /// "owner/name" on GitHub or wherever `origin` points.
    var name: String?

    /// nil when the folder isn't in a checkout or worktree. A repo that is your whole home folder (dotfiles)
    /// doesn't count for the folders in it.
    init?(folder: String) {
        guard folder.hasPrefix("/") else { return nil }
        let start = folder
        var folder = folder
        while !FileManager.default.fileExists(atPath: folder + "/.git") || (folder == Paths.home && folder != start) {
            guard folder != "/", folder != Paths.home else { return nil }
            folder = (folder as NSString).deletingLastPathComponent
        }
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: folder + "/.git", isDirectory: &isFolder)
        root = folder
        if !isFolder.boolValue {
            // In a worktree, .git is a file: "gitdir: /code/app/.git/worktrees/feature", or "gitdir: ../app/.git/…".
            let link = (try? String(contentsOfFile: folder + "/.git")) ?? ""
            guard link.hasPrefix("gitdir: "), let end = link.range(of: "/.git/worktrees/") else { return nil }
            let main = String(link[..<end.lowerBound].dropFirst("gitdir: ".count))
            root = main.hasPrefix("/") ? main : URL(fileURLWithPath: folder + "/" + main).standardized.path
        }
        let config = (try? String(contentsOfFile: root + "/.git/config")) ?? ""
        let origin = config.components(separatedBy: "[remote \"origin\"]").dropFirst().first?.components(separatedBy: "\n[").first
        let url = origin?.split(separator: "\n").first { $0.contains("url = ") }?.components(separatedBy: "url = ").last
        name = url.flatMap(GitRepo.ownerAndName)
    }

    /// "git@github.com:acme/app.git", "github.com/acme/app" and "acme/app" are all "acme/app".
    static func ownerAndName(_ url: String) -> String? {
        let parts = url.trimmingCharacters(in: .whitespaces).split { "/:".contains($0) }.suffix(2)
        guard parts.count == 2 else { return nil }
        let path = parts.joined(separator: "/")
        return path.hasSuffix(".git") ? String(path.dropLast(4)) : path
    }
}

extension FileHandle {
    /// Writing to a program that already quit fails, instead of ending this one.
    func noSigPipe() { _ = fcntl(fileDescriptor, F_SETNOSIGPIPE, 1) }
}
