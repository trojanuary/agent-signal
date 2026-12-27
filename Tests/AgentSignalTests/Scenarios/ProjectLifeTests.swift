import XCTest
@testable import AgentSignal

/// Stories about how sessions are grouped into projects over weeks: folders, repos, worktrees, names, order.
@MainActor
final class ProjectLifeTests: ReplayTestCase {
    var code: String { Paths.home + "/code" }
    var names: [String] { store.orderedProjects.map(\.name) }
    var shownNames: [String] { store.orderedProjects.filter { $0.hidden != true }.map(\.name) }
    func named(_ name: String) -> Project { store.data.projects.first { $0.name == name }! }

    /// A checkout on disk, written by hand. No `remote`: a repo that was never pushed.
    func gitRepo(_ path: String, remote: String? = nil) {
        let origin = remote.map { "[remote \"origin\"]\n\turl = git@github.com:\($0).git\n\tfetch = +refs/heads/*:refs/remotes/origin/*\n" } ?? ""
        TestEnv.write("[core]\n\tbare = false\n" + origin, to: path + "/.git/config")
    }
    /// A worktree of `repo` at `path`: there .git is a file that points back.
    func worktree(_ path: String, of repo: String, pointer: String? = nil) {
        TestEnv.write("gitdir: \(pointer ?? repo + "/.git/worktrees/" + (path as NSString).lastPathComponent)\n", to: path + "/.git")
    }
    /// The real hook helper, so .git is read as it is in real life.
    func realClaude(_ event: String, _ session: String, folder: String) {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        runBinary(["hook", "claude"], stdin: #"{"hook_event_name":"\#(event)","session_id":"\#(session)","cwd":"\#(folder)"}"#)
        tick()
    }
    func thread(_ id: String, _ status: SessionStatus, folder: String) {
        store.syncProjectThread(cloud(id, status, title: id, repo: ""), folder: folder)
    }
    func claudeProjects(_ entries: [(String, String)]) {
        let list = entries.map { #"{"sessionId":"\#($0.0)","folders":["/Users/me/\#($0.1)"]}"# }.joined(separator: ",")
        TestEnv.write(#"{"entries":[\#(list)]}"#, to: ClaudeApp.coworkFolder + "/a/o/remote-session-spaces.json")
    }

    // MARK: cd in the middle of a session

    // You start Claude in app, it runs `cd web`, then Claude names the session: the card takes the name.
    func test_sessionThatChangedFolderStillGetsClaudesName() {
        XCTExpectFailure("Known issue 19: After the agent runs `cd`, the card's folder, name and Resume are wrong")
        let log = Paths.home + "/.claude/projects/-work-app/s1.jsonl"
        let more = ["transcript_path": log]
        claude("SessionStart", folder: "/work/app", more: more); tick()
        claude("UserPromptSubmit", folder: "/work/app", ask: "fix the login", more: more); tick()
        claude("PostToolUse", folder: "/work/app/web", tool: "Bash", input: "cd web", more: more); tick()
        XCTAssertEqual(names, ["app"], "it stays in its project")
        TestEnv.write(#"{"type":"ai-title","aiTitle":"Fix login redirect","sessionId":"s1"}"# + "\n", to: log)
        tick()
        claude("Stop", folder: "/work/app/web", more: more); tick()
        expect("Fix login redirect: finished")
    }

    // You cd into another project's folder mid-session: the card stays where it was, also after a restart.
    func test_cdIntoAnotherProjectKeepsTheCardWhereItWas() {
        claude("UserPromptSubmit", "a", folder: "/work/app", ask: "one"); claude("UserPromptSubmit", "b", folder: "/work/site", ask: "two"); tick()
        claude("PostToolUse", "a", folder: "/work/site", tool: "Bash", input: "cd ../site"); tick()
        XCTAssertEqual(project(of: "a"), "app")
        claude("Stop", "a", folder: "/work/site"); tick(); restart()
        XCTAssertEqual(project(of: "a"), "app")
        XCTAssertEqual(names, ["app", "site"])
    }

    // MARK: Repos, subfolders, worktrees

    // You once asked something in ~/code itself. Weeks later a session in the repo ~/code/web gets its own project.
    func test_repoInsideAFolderYouOnceUsedGetsItsOwnProject() {
        XCTExpectFailure("Known issue 27: A repo inside a folder you once used joins that folder's project")
        gitRepo(code + "/web", remote: "acme/web")
        realClaude("UserPromptSubmit", "a", folder: code)
        realClaude("Stop", "a", folder: code)
        letTimePass(hours: 24 * 14); restart()
        realClaude("UserPromptSubmit", "b", folder: code + "/web")
        XCTAssertEqual(project(of: "b"), "web")
    }

    // Monorepo: first you work in two packages, later at the root. It is one repo, so one project.
    func test_monorepoPackagesSeenBeforeTheRootAreOneProject() {
        XCTExpectFailure("Known issue 44: Some folders get the wrong project: packages, worktrees, a typed slash, a renamed Unsorted")
        let repo = code + "/mono"
        gitRepo(repo, remote: "acme/mono")
        realClaude("UserPromptSubmit", "a", folder: repo + "/packages/web")
        realClaude("UserPromptSubmit", "b", folder: repo + "/packages/api")
        realClaude("UserPromptSubmit", "c", folder: repo)
        restart()
        XCTAssertEqual(names, ["mono"])
    }

    // Monorepo, root first: the packages join it, before and after a restart.
    func test_monorepoRootFirstTakesItsPackages() {
        let repo = code + "/mono"
        gitRepo(repo, remote: "acme/mono")
        realClaude("UserPromptSubmit", "a", folder: repo)
        realClaude("UserPromptSubmit", "b", folder: repo + "/packages/web")
        restart()
        realClaude("UserPromptSubmit", "c", folder: repo + "/packages/api")
        XCTAssertEqual(names, ["mono"])
        XCTAssertEqual(store.sessions(in: named("mono")).count, 3)
    }

    // Claude Code's worktree in .claude/worktrees is the first thing seen; then the repo, then a subfolder of the worktree.
    func test_claudeWorktreeInsideTheRepoSeenFirstIsTheRepoProject() {
        let repo = code + "/app", tree = repo + "/.claude/worktrees/eager-fox"
        gitRepo(repo, remote: "acme/app"); worktree(tree, of: repo)
        realClaude("UserPromptSubmit", "a", folder: tree)
        XCTAssertEqual(names, ["app"])
        realClaude("UserPromptSubmit", "b", folder: repo)
        realClaude("UserPromptSubmit", "c", folder: tree + "/src")
        try? FileManager.default.removeItem(atPath: tree); restart()
        XCTAssertEqual(names, ["app"])
        XCTAssertEqual(store.sessions(in: named("app")).count, 3)
    }

    // A worktree next to the repo, and the agent is started in a folder inside it: still the repo's project.
    func test_subfolderOfAWorktreeOutsideTheRepoJoinsIt() {
        XCTExpectFailure("Known issue 44: Some folders get the wrong project: packages, worktrees, a typed slash, a renamed Unsorted")
        let repo = code + "/app", tree = code + "/app-feature"
        gitRepo(repo, remote: "acme/app"); worktree(tree, of: repo)
        realClaude("UserPromptSubmit", "a", folder: repo)
        realClaude("UserPromptSubmit", "b", folder: tree + "/server")
        XCTAssertEqual(names, ["app"])
    }

    // git with worktree.useRelativePaths writes "gitdir: ../app/.git/worktrees/…": same repo, same project.
    func test_worktreeWithARelativePointerJoinsItsRepo() {
        XCTExpectFailure("Known issue 44: Some folders get the wrong project: packages, worktrees, a typed slash, a renamed Unsorted")
        let repo = code + "/app", tree = code + "/app-fix"
        gitRepo(repo, remote: "acme/app"); worktree(tree, of: repo, pointer: "../app/.git/worktrees/app-fix")
        realClaude("UserPromptSubmit", "a", folder: repo)
        realClaude("UserPromptSubmit", "b", folder: tree)
        XCTAssertEqual(names, ["app"])
    }

    // MARK: Clones, moves, forks, the cloud

    // Cloud first, then you clone the repo into a folder with another name, then restart and use the cloud again.
    func test_cloudRepoThenACloneUnderAnotherName() {
        store.syncCloud([cloud("c1", .working, repo: "acme/web")], agent: .claude, home: Paths.home + "/.claude")
        gitRepo(code + "/web-local", remote: "acme/web")
        realClaude("UserPromptSubmit", "a", folder: code + "/web-local")
        restart()
        store.syncCloud([cloud("c1", .finished, repo: "acme/web"), cloud("c2", .working, repo: "Acme/Web")], agent: .claude, home: Paths.home + "/.claude")
        XCTAssertEqual(names, ["web"])
        XCTAssertEqual(store.sessions(in: named("web")).count, 3)
    }

    // Two forks with the same name on this Mac and in the cloud: each owner keeps its own project.
    func test_forksWithTheSameNameEachGetTheirCloudSessions() {
        gitRepo(code + "/alice/app", remote: "alice/app"); gitRepo(code + "/bob/app", remote: "bob/app")
        realClaude("UserPromptSubmit", "a", folder: code + "/alice/app")
        realClaude("UserPromptSubmit", "b", folder: code + "/bob/app")
        store.syncCloud([cloud("ca", .working, repo: "alice/app"), cloud("cb", .working, repo: "bob/app")], agent: .claude, home: Paths.home + "/.claude")
        restart()
        XCTAssertEqual(card("ca")?.projectID, card("a")?.projectID)
        XCTAssertEqual(card("cb")?.projectID, card("b")?.projectID)
        XCTAssertNotEqual(card("a")?.projectID, card("b")?.projectID)
    }

    // opencode sees your clone of alice/app first, Claude later. A cloud session of bob/app is another repo.
    func test_forkInTheCloudStaysApartFromAProjectFirstSeenByOpencode() {
        XCTExpectFailure("Known issue 44: Some folders get the wrong project: packages, worktrees, a typed slash, a renamed Unsorted")
        gitRepo(code + "/app", remote: "alice/app")
        opencode([(id: "o1", folder: code + "/app", busy: true, minutesAgo: 0)]); tick()
        realClaude("UserPromptSubmit", "a", folder: code + "/app")
        store.syncCloud([cloud("cb", .working, repo: "bob/app")], agent: .claude, home: Paths.home + "/.claude")
        XCTAssertNotEqual(card("cb")?.projectID, card("a")?.projectID)
    }

    // MARK: Hidden projects, then used again

    // You hide a project. Next day you start a new opencode session in that folder: you see it.
    func test_newOpencodeSessionShowsItsHiddenProject() {
        XCTExpectFailure("Known issue 17: A hidden project stays hidden when new work starts in it")
        claude("UserPromptSubmit", folder: "/work/app", ask: "x"); claude("Stop", folder: "/work/app"); tick()
        store.setHidden(named("app"), true)
        letTimePass(hours: 24); restart()
        opencode([(id: "o2", folder: "/work/app", busy: true, minutesAgo: 0)]); tick()
        XCTAssertTrue(store.sessions.contains { $0.id == "o2" }, "the new session is on screen: \(cards)")
    }

    // Same with a new Code tab session in the Claude app.
    func test_newClaudeAppSessionShowsItsHiddenProject() {
        XCTExpectFailure("Known issue 17: A hidden project stays hidden when new work starts in it")
        claudeApp("one", title: "Old work"); tick()
        store.setHidden(named("app"), true)
        claudeApp("two", title: "New work"); tick()
        XCTAssertTrue(store.sessions.contains { $0.id == "two" }, "\(cards)")
    }

    // You hid a project; later you start a new cloud session on that repo.
    func test_newCloudSessionShowsItsHiddenProject() {
        XCTExpectFailure("Known issue 17: A hidden project stays hidden when new work starts in it")
        store.syncCloud([cloud("c1", .finished, minutesAgo: 5)], agent: .claude, home: "/c")
        store.setHidden(named("web"), true)
        store.syncCloud([cloud("c1", .finished, minutesAgo: 5), cloud("c2", .working)], agent: .claude, home: "/c"); tick()
        XCTAssertTrue(store.sessions.contains { $0.id == "c2" }, "\(cards)")
    }

    // You add a session by hand for a folder whose project is hidden: the card appears.
    func test_sessionYouAddByHandShowsInAHiddenProject() {
        XCTExpectFailure("Known issue 17: A hidden project stays hidden when new work starts in it")
        claude("UserPromptSubmit", ask: "x"); claude("Stop"); tick()
        store.setHidden(named("app"), true)
        store.addManualSession(title: "Job on the cluster", agent: .claude, projectID: nil, machine: "hpc", folder: "/work/app", status: .working, note: "")
        XCTAssertEqual(store.sessions.map(\.title), ["Job on the cluster"])
    }

    // MARK: Removed projects

    // A Claude app project with three threads. You remove it; the next online check must not bring it back.
    func test_removedClaudeProjectStaysGoneWhenItsThreadsAreAskedFor() {
        XCTExpectFailure("Known issue 8: A removed session with Remote Control returns as an \"Another computer\" card")
        claudeProjects([("t1", "Research"), ("t2", "Research"), ("t3", "Research")]); tick()
        XCTAssertEqual(names, ["Research"])
        store.remove(named("Research")); restart(); tick()
        XCTAssertEqual(names, [])
        // fetchProjectThreads asks for every entry it has no card for and was not told to forget.
        for id in ["t1", "t2", "t3"] where !store.wasRemoved(id) { thread(id, .finished, folder: "Research") }
        XCTAssertEqual(names, [], "\(cards)")
    }

    // You remove a project, then use the folder again: one fresh project, and opencode's old rows stay away.
    func test_removedProjectUsedAgainStartsClean() {
        opencode([(id: "o1", folder: "/work/app", busy: false, minutesAgo: 1)])
        claude("UserPromptSubmit", ask: "x"); claude("Stop"); tick()
        store.remove(named("app")); restart(); tick()
        XCTAssertEqual(names, [])
        claude("UserPromptSubmit", "s2", ask: "again"); tick(); restart(); tick()
        XCTAssertEqual(names, ["app"])
        expect("app: working")
    }

    // MARK: Projects made by hand

    // The app already made "app" for your folder. You make your own project for it: new sessions go there.
    func test_projectYouMakeForAFolderGetsItsSessions() {
        XCTExpectFailure("Known issue 44: Some folders get the wrong project: packages, worktrees, a typed slash, a renamed Unsorted")
        claude("UserPromptSubmit", folder: "/work/app", ask: "x"); claude("Stop", folder: "/work/app"); tick()
        store.newProject(named: "Thesis", folder: "/work/app")
        restart()
        claude("UserPromptSubmit", "s2", folder: "/work/app", ask: "y"); tick()
        XCTAssertEqual(project(of: "s2"), "Thesis")
    }

    // You type the folder into New Project with a slash at the end, as the shell completes it.
    func test_folderTypedWithASlashAtTheEndStillMatches() {
        XCTExpectFailure("Known issue 44: Some folders get the wrong project: packages, worktrees, a typed slash, a renamed Unsorted")
        store.newProject(named: "Thesis", folder: "/work/app/")
        claude("UserPromptSubmit", folder: "/work/app", ask: "x"); tick()
        XCTAssertEqual(project(of: "s1"), "Thesis")
    }

    // MARK: Cards you moved

    // You move a card into "Home folder" to keep scratch things together: it is still there after a restart.
    func test_cardMovedIntoHomeFolderStaysThereAfterRestart() {
        XCTExpectFailure("Known issue 42: A card you moved to another project jumps back")
        claude("UserPromptSubmit", "h", folder: Paths.home, ask: "x"); tick()
        claude("UserPromptSubmit", "n", folder: Paths.home + "/notes", ask: "y"); tick()
        var c = card("n")!; c.projectID = named("Home folder").id; store.update(c)
        restart()
        XCTAssertEqual(project(of: "n"), "Home folder")
    }

    // A Codex chat that belongs to the Codex project "Website": you move its card, and it stays moved.
    func test_codexCardYouMovedStaysMoved() {
        XCTExpectFailure("Known issue 42: A card you moved to another project jumps back")
        codexLogin("me@example.com", plan: "pro")
        codexChat("x1", title: "Header", project: "Website")
        claude("UserPromptSubmit", folder: "/work/app", ask: "x"); tick()
        codex("UserPromptSubmit", folder: "/work/app", ask: "header"); codex("Stop", folder: "/work/app"); tick()
        XCTAssertEqual(project(of: "x1"), "Website")
        var c = card("x1")!; c.projectID = named("app").id; store.update(c)
        tick(); restart()
        XCTAssertEqual(project(of: "x1"), "app")
    }

    // MARK: Names, order, odd folders

    // Folderless sessions share "Unsorted". You rename it; the next one joins the renamed project.
    func test_renamedUnsortedStillTakesSessionsWithoutAFolder() {
        XCTExpectFailure("Known issue 44: Some folders get the wrong project: packages, worktrees, a typed slash, a renamed Unsorted")
        store.syncCloud([cloud("c1", .working, repo: "")], agent: .claude, home: "/c")
        var p = named("Unsorted"); p.name = "Loose"; store.update(p)
        restart()
        store.syncCloud([cloud("c1", .working, repo: ""), cloud("c2", .working, repo: "")], agent: .claude, home: "/c")
        XCTAssertEqual(names, ["Loose"])
    }

    // Drag, rename, hide, new projects, restarts, then use the hidden one: order and names are as you left them.
    func test_orderAndNamesSurviveWeeksOfUse() {
        for (id, f) in [("a", "alpha"), ("b", "bravo"), ("c", "charlie")] { claude("UserPromptSubmit", id, folder: "/w/" + f, ask: "x"); claude("Stop", id, folder: "/w/" + f) }
        tick()
        store.moveProject(named("charlie").id, before: named("alpha").id)
        var p = named("bravo"); p.name = "Zed"; store.update(p)
        store.setHidden(named("alpha"), true)
        letTimePass(hours: 24 * 7); restart()
        XCTAssertEqual(shownNames, ["charlie", "Zed"])
        claude("UserPromptSubmit", "d", folder: "/w/delta", ask: "x"); claude("UserPromptSubmit", "d2", folder: "/w/aardvark", ask: "x"); tick()
        XCTAssertEqual(shownNames, ["charlie", "Zed", "aardvark", "delta"])
        claude("UserPromptSubmit", "a", folder: "/w/alpha/sub", ask: "back"); claude("UserPromptSubmit", "b2", folder: "/w/bravo", ask: "x"); tick()
        restart()
        XCTAssertEqual(names, ["charlie", "alpha", "Zed", "aardvark", "delta"])
        XCTAssertEqual(project(of: "b2"), "Zed")
    }

    // Emoji and accents, written composed by one agent and decomposed by another, are one project.
    func test_accentsAndEmojiAreOneProjectInEitherSpelling() {
        let composed = "/work/caf\u{00E9} 🚀", decomposed = "/work/cafe\u{0301} 🚀"
        claude("UserPromptSubmit", "a", folder: composed, ask: "x"); tick()
        codex("UserPromptSubmit", "x1", folder: decomposed, ask: "y"); tick()
        restart()
        claude("UserPromptSubmit", "b", folder: decomposed + "/Sub", ask: "z"); tick()
        claudeProjects([("t1", "caf\u{00C9} 🚀")]); tick()
        XCTAssertEqual(store.data.projects.count, 1, "\(names)")
    }

    // Sessions in "/", the home folder and /private/tmp: none swallows your projects.
    func test_rootHomeAndTmpDoNotSwallowProjects() {
        claude("UserPromptSubmit", "r", folder: "/", ask: "x"); claude("UserPromptSubmit", "h", folder: Paths.home, ask: "x")
        claude("UserPromptSubmit", "t", folder: "/private/tmp", ask: "x"); tick()
        claude("UserPromptSubmit", "a", folder: Paths.home + "/code/app", ask: "x"); claude("UserPromptSubmit", "w", folder: "/work/app", ask: "x"); tick()
        restart()
        XCTAssertEqual(names, ["/", "app", "app", "Home folder", "tmp"])
        XCTAssertEqual(store.sessions.count, 5)
    }

    // A Claude app project and a Codex project named like your folder: all share one project.
    func test_appProjectsNamedLikeAFolderShareItsProject() {
        codexLogin("me@example.com", plan: "pro")
        claude("UserPromptSubmit", folder: "/work/app", ask: "x"); tick()
        claudeProjects([("t1", "App")]); tick()
        codexChat("x1", title: "Header", project: "APP")
        codex("UserPromptSubmit", folder: Paths.home + "/Documents/Codex/2026-12-20/header", ask: "y"); tick()
        restart(); tick()
        XCTAssertEqual(names, ["app"])
        XCTAssertEqual(store.sessions.count, 3)
    }

    // You keep a second clone of the same repo: one project per repo.
    func test_secondCloneOfARepoJoinsItsProject() {
        XCTExpectFailure("Known issue 78: A second clone or a moved repo gets a new project")
        gitRepo(code + "/app", remote: "acme/app"); gitRepo(Paths.home + "/review/app", remote: "acme/app")
        realClaude("UserPromptSubmit", "a", folder: code + "/app")
        realClaude("UserPromptSubmit", "b", folder: Paths.home + "/review/app")
        XCTAssertEqual(names, ["app"])
    }

    // You rename and drag a project, then move the repo's folder on disk: it is still your project, in its place.
    func test_movedRepoKeepsYourProjectNameAndPlace() {
        XCTExpectFailure("Known issue 78: A second clone or a moved repo gets a new project")
        let old = code + "/app", new = Paths.home + "/work/app"
        gitRepo(old, remote: "acme/app")
        realClaude("UserPromptSubmit", "a", folder: old); realClaude("Stop", "a", folder: old)
        claude("UserPromptSubmit", "z", folder: "/work/blog", ask: "x"); tick()
        var p = named("app"); p.name = "Shop"; store.update(p)
        store.moveProject(named("Shop").id, before: named("blog").id)
        try! FileManager.default.createDirectory(atPath: Paths.home + "/work", withIntermediateDirectories: true)
        try! FileManager.default.moveItem(atPath: old, toPath: new)
        restart()
        realClaude("UserPromptSubmit", "b", folder: new)
        XCTAssertEqual(names, ["Shop", "blog"])
    }
}
