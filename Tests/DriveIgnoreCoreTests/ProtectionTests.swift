import Foundation
import Testing
@testable import DriveIgnoreCore

/// A temporary folder that stands in for a Drive folder.
final class Sandbox {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("driveignore-tests-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func url(_ relative: String) -> URL { root.appendingPathComponent(relative) }

    func write(_ relative: String, _ contents: String = "x") throws {
        let url = url(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    func mkdir(_ relative: String) throws {
        try FileManager.default.createDirectory(at: url(relative), withIntermediateDirectories: true)
    }

    @discardableResult
    func gitInit(_ relative: String) throws -> URL {
        let repo = url(relative)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let result = try ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/git"), ["-C", repo.path, "init", "-q"])
        #expect(result.status == 0)
        return repo
    }

    func relative(_ url: URL) -> String {
        String(url.resolvingSymlinksInPath().path.dropFirst(root.path.count + 1))
    }
}

@Suite("Ignore flag")
struct LocalOnlyTests {
    @Test func setsAndRemovesFlag() throws {
        let box = try Sandbox()
        try box.mkdir("repo")
        let repo = box.url("repo")
        #expect(!LocalOnly.isExcluded(repo))
        try LocalOnly.setExcluded(true, at: repo)
        #expect(LocalOnly.isExcluded(repo))
        try LocalOnly.setExcluded(true, at: repo) // idempotent
        try LocalOnly.setExcluded(false, at: repo)
        #expect(!LocalOnly.isExcluded(repo))
        try LocalOnly.setExcluded(false, at: repo) // removing a missing flag is fine
    }

    @Test func detectsDriveItemMarker() throws {
        let box = try Sandbox()
        try box.mkdir("uploaded")
        let folder = box.url("uploaded")
        #expect(!LocalOnly.isInCloud(folder))
        let value: [UInt8] = Array("abc".utf8)
        #expect(setxattr(folder.path, LocalOnly.driveItemAttribute, value, value.count, 0, 0) == 0)
        #expect(LocalOnly.isInCloud(folder))
    }

    @Test func failsOnMissingPath() throws {
        let box = try Sandbox()
        #expect(throws: (any Error).self) { try LocalOnly.setExcluded(true, at: box.url("missing")) }
    }
}

@Suite("Repository scan")
struct ScannerTests {
    @Test func findsReposWithoutDescending() throws {
        let box = try Sandbox()
        try box.gitInit("Projects/app")
        try box.gitInit("Projects/app/nested")
        try box.gitInit("Clients/acme/site")
        try box.mkdir(".hidden/repo/.git")
        try box.mkdir("Projects/app2/node_modules/pkg/.git")
        let repos = RepoScanner.scan(roots: [box.root]).map { box.relative($0.url) }
        #expect(repos == ["Clients/acme/site", "Projects/app"])
    }

    @Test func skipsExcludedFoldersButReportsExcludedRepos() throws {
        let box = try Sandbox()
        try box.gitInit("archive/old")
        try LocalOnly.setExcluded(true, at: box.url("archive"))
        let flaggedRepo = try box.gitInit("work/kept")
        try LocalOnly.setExcluded(true, at: flaggedRepo)
        let found = RepoScanner.scan(roots: [box.root])
        #expect(found.map { box.relative($0.url) } == ["work/kept"])
        #expect(found.first?.isExcluded == true)
        #expect(found.first?.isInCloud == false)
    }

    @Test func recognisesWorktrees() throws {
        let box = try Sandbox()
        try box.gitInit("main")
        try box.write("wt/.git", "gitdir: /somewhere/.git/worktrees/wt")
        let found = RepoScanner.scan(roots: [box.root])
        #expect(found.map { box.relative($0.url) } == ["main", "wt"])
        #expect(found.map(\.isLinkedCheckout) == [false, true])
    }

    @Test func mapsChangedPathsToRepositories() throws {
        let box = try Sandbox()
        let repo = try box.gitInit("a/project")
        let root = box.root.path
        #expect(RepoScanner.repositoryRoot(forChangedPath: repo.path + "/.git/HEAD", within: root)?.path == repo.path)
        #expect(RepoScanner.repositoryRoot(forChangedPath: repo.path + "/.git", within: root)?.path == repo.path)
        try box.write("a/project/src/main.swift")
        #expect(RepoScanner.repositoryRoot(forChangedPath: repo.path + "/src/main.swift", within: root)?.path == repo.path)
        try box.write("a/notes.txt")
        #expect(RepoScanner.repositoryRoot(forChangedPath: box.url("a/notes.txt").path, within: root) == nil)
        #expect(RepoScanner.repositoryRoot(forChangedPath: "/elsewhere/x/.git/HEAD", within: root) == nil)
    }
}

@Suite("Protection modes")
struct ProtectionTests {
    @Test func localOnlyFlagsTheRepositoryFolder() throws {
        let box = try Sandbox()
        let repo = try box.gitInit("repo")
        let flagged = try Protection.apply(.localOnly, to: repo)
        #expect(flagged == [""])
        #expect(LocalOnly.isExcluded(repo))
    }

    @Test func sourceOnlyFlagsGitAndIgnoredPaths() throws {
        let box = try Sandbox()
        let repo = try box.gitInit("repo")
        try box.write("repo/.gitignore", "node_modules/\n.env\ndist/\n")
        try box.write("repo/src/index.js")
        try box.write("repo/node_modules/pkg/index.js")
        try box.write("repo/dist/bundle.js")
        try box.write("repo/.env", "SECRET=1")
        let flagged = try Protection.apply(.sourceOnly, to: repo)
        #expect(Set(flagged) == [".git", "node_modules", "dist", ".env"])
        #expect(!LocalOnly.isExcluded(repo))
        #expect(LocalOnly.isExcluded(repo.appendingPathComponent("node_modules")))
        #expect(LocalOnly.isExcluded(repo.appendingPathComponent(".env")))
        #expect(!LocalOnly.isExcluded(repo.appendingPathComponent("src")))
    }

    @Test func switchingModesCleansUpFlags() throws {
        let box = try Sandbox()
        let repo = try box.gitInit("repo")
        try box.write("repo/.gitignore", "node_modules/\n")
        try box.write("repo/node_modules/pkg/index.js")

        var flagged = try Protection.apply(.sourceOnly, to: repo)
        flagged = try Protection.apply(.localOnly, to: repo, previouslyFlagged: flagged)
        #expect(flagged == [""])
        #expect(LocalOnly.isExcluded(repo))
        #expect(!LocalOnly.isExcluded(repo.appendingPathComponent("node_modules")))

        flagged = try Protection.apply(.sourceOnly, to: repo, previouslyFlagged: flagged)
        #expect(!LocalOnly.isExcluded(repo))
        #expect(LocalOnly.isExcluded(repo.appendingPathComponent(".git")))

        flagged = try Protection.apply(.sync, to: repo, previouslyFlagged: flagged)
        #expect(flagged.isEmpty)
        #expect(!LocalOnly.isExcluded(repo.appendingPathComponent(".git")))
        #expect(!LocalOnly.isExcluded(repo.appendingPathComponent("node_modules")))
    }

    @Test func syncRemovesAForeignRootFlag() throws {
        let box = try Sandbox()
        let repo = try box.gitInit("repo")
        try LocalOnly.setExcluded(true, at: repo) // set by hand or by another tool
        try Protection.apply(.sync, to: repo)
        #expect(!LocalOnly.isExcluded(repo))
    }
}

@Suite("Drive accounts")
struct DriveLocatorTests {
    @Test func detectsAccountsAndSharedDrives() throws {
        let box = try Sandbox()
        try box.mkdir("CloudStorage/GoogleDrive-b@example.com/My Drive")
        try box.mkdir("CloudStorage/GoogleDrive-b@example.com/Shared drives/Team")
        try box.mkdir("CloudStorage/GoogleDrive-a@example.com/Meine Ablage")
        try box.mkdir("CloudStorage/Dropbox")
        let accounts = DriveLocator.accounts(in: box.url("CloudStorage"))
        #expect(accounts.map(\.email) == ["a@example.com", "b@example.com"])
        #expect(accounts.first?.myDriveURL.lastPathComponent == "Meine Ablage")
        #expect(accounts.first?.sharedDrivesURL == nil)
        #expect(accounts.last?.sharedDrivesURL?.lastPathComponent == "Shared drives")
        #expect(DriveLocator.isInSharedDrive(box.url("CloudStorage/GoogleDrive-b@example.com/Shared drives/Team/repo"), among: accounts))
        #expect(!DriveLocator.isInSharedDrive(box.url("CloudStorage/GoogleDrive-b@example.com/My Drive/repo"), among: accounts))
    }
}

@Suite("Extra patterns")
struct ExtraPatternTests {
    @Test func sourceOnlyFlagsExtraPatternsOnTopOfGitignore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cd-patterns-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("app/node_modules/x"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("src"), withIntermediateDirectories: true)
        try "SECRET=1".write(to: root.appendingPathComponent(".env.local"), atomically: true, encoding: .utf8)
        try "code".write(to: root.appendingPathComponent("src/main.swift"), atomically: true, encoding: .utf8)
        // Not a git repository: only the patterns apply.
        let flagged = try Protection.apply(.sourceOnly, to: root, extraPatterns: ["node_modules", ".env.*"])
        #expect(Set(flagged) == [".env.local", "app/node_modules"])
        #expect(LocalOnly.isExcluded(root.appendingPathComponent("app/node_modules")))
        #expect(!LocalOnly.isExcluded(root.appendingPathComponent("src")))
        let cleared = try Protection.apply(.sync, to: root, previouslyFlagged: flagged)
        #expect(cleared.isEmpty)
        #expect(!LocalOnly.isExcluded(root.appendingPathComponent("app/node_modules")))
    }

    @Test func scanSkipsLeftOutFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cd-skip-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["a", "b"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent("\(name)/.git"), withIntermediateDirectories: true)
            try "ref: refs/heads/main".write(to: root.appendingPathComponent("\(name)/.git/HEAD"), atomically: true, encoding: .utf8)
        }
        let found = RepoScanner.scan(roots: [root], skipping: [root.appendingPathComponent("b")])
        #expect(found.map(\.url.lastPathComponent) == ["a"])
    }
}
