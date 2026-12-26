import Foundation

/// What a folder's .git says, read straight from its files (no git command runs).
struct GitRepo {
    /// The main checkout, also when the folder is a worktree of it.
    var root: String
    /// "owner/name" on GitHub or wherever `origin` points.
    var name: String?

    /// nil when the folder itself isn't a checkout or worktree.
    init?(folder: String) {
        var isFolder: ObjCBool = false
        guard !folder.isEmpty, FileManager.default.fileExists(atPath: folder + "/.git", isDirectory: &isFolder) else { return nil }
        root = folder
        if !isFolder.boolValue {
            // In a worktree, .git is a file: "gitdir: /code/app/.git/worktrees/feature".
            let link = (try? String(contentsOfFile: folder + "/.git")) ?? ""
            guard link.hasPrefix("gitdir: /"), let end = link.range(of: "/.git/worktrees/") else { return nil }
            root = String(link[..<end.lowerBound].dropFirst("gitdir: ".count))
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
