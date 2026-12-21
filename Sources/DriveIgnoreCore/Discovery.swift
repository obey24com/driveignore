import Foundation

/// A Google Drive for desktop account mounted under ~/Library/CloudStorage.
public struct DriveAccount: Identifiable, Hashable, Sendable {
    public let email: String
    /// ~/Library/CloudStorage/GoogleDrive-<email>
    public let mountURL: URL
    /// The account's "My Drive" folder (localized names are detected).
    public let myDriveURL: URL
    /// The account's "Shared drives" folder, when the account has any.
    public let sharedDrivesURL: URL?

    public var id: String { email }
}

public enum DriveLocator {
    static let myDriveNames = ["My Drive", "Meine Ablage", "Mi unidad", "Mon Drive", "Il mio Drive", "Meu Drive", "Mijn Drive"]
    static let sharedDrivesNames = ["Shared drives", "Geteilte Ablagen", "Unidades compartidas", "Drive partagés", "Drive condivisi", "Drives compartilhados", "Gedeelde drives"]

    public static var defaultCloudStorage: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/CloudStorage", isDirectory: true)
    }

    /// Lists mounted Google Drive accounts, sorted by email.
    public static func accounts(in cloudStorage: URL = defaultCloudStorage) -> [DriveAccount] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: cloudStorage, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        return entries.compactMap { mount -> DriveAccount? in
            let name = mount.lastPathComponent
            guard name.hasPrefix("GoogleDrive-") else { return nil }
            let email = String(name.dropFirst("GoogleDrive-".count))
            guard let myDrive = folder(in: mount, named: myDriveNames) else { return nil }
            return DriveAccount(email: email, mountURL: mount, myDriveURL: myDrive,
                                sharedDrivesURL: folder(in: mount, named: sharedDrivesNames))
        }
        .sorted { $0.email.localizedCaseInsensitiveCompare($1.email) == .orderedAscending }
    }

    static func folder(in mount: URL, named names: [String]) -> URL? {
        let fm = FileManager.default
        for name in names {
            let candidate = mount.appendingPathComponent(name, isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                return candidate
            }
        }
        return nil
    }

    /// The account whose mount contains `path`, if any.
    public static func account(containing path: URL, among accounts: [DriveAccount]) -> DriveAccount? {
        let target = path.standardizedFileURL.path + "/"
        return accounts.first { target.hasPrefix($0.mountURL.standardizedFileURL.path + "/") }
    }

    /// True when `path` lies inside one of the accounts' Shared drives folders.
    public static func isInSharedDrive(_ path: URL, among accounts: [DriveAccount]) -> Bool {
        let target = path.standardizedFileURL.path + "/"
        return accounts.contains { account in
            guard let shared = account.sharedDrivesURL else { return false }
            return target.hasPrefix(shared.standardizedFileURL.path + "/")
        }
    }
}

/// A git repository found inside a Drive folder.
public struct FoundRepository: Hashable, Sendable {
    public let url: URL
    /// The folder carries the File Provider ignore flag, so Drive leaves it alone.
    public let isExcluded: Bool
    /// Drive has already uploaded the folder.
    public let isInCloud: Bool
    /// `.git` is a file: a linked worktree or submodule checkout.
    public let isLinkedCheckout: Bool
}

/// Finds git repositories below Drive folders.
public enum RepoScanner {
    static let skippedNames: Set<String> = ["node_modules", "Pods", "DerivedData", ".build", "vendor"]

    /// True when `folder` directly contains a `.git` folder or file.
    public static func isRepository(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path)
    }

    /// True for a linked git worktree or other checkout whose `.git` is a file, not a folder.
    public static func isLinkedCheckout(_ repository: URL) -> Bool {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: repository.appendingPathComponent(".git").path, isDirectory: &isDir)
        return exists && !isDir.boolValue
    }

    public static func describe(_ repository: URL) -> FoundRepository {
        FoundRepository(
            url: repository.standardizedFileURL,
            isExcluded: LocalOnly.isExcluded(repository),
            isInCloud: LocalOnly.isInCloud(repository),
            isLinkedCheckout: isLinkedCheckout(repository)
        )
    }

    /// Returns the repositories below `roots`, sorted by path.
    ///
    /// The search does not descend into a repository once found, into hidden folders, into
    /// folders that are already excluded from Drive, or into online-only folders whose contents
    /// were never downloaded (listing those would fetch them from the network).
    public static func scan(roots: [URL], skipping: [URL] = [], maxDepth: Int = 8, isCancelled: () -> Bool = { false }) -> [FoundRepository] {
        let fm = FileManager.default
        let skipped = Set(skipping.map { $0.standardizedFileURL.path })
        var found: [FoundRepository] = []
        var queue: [(URL, Int)] = roots.map { ($0, 0) }
        var index = 0
        while index < queue.count {
            if isCancelled() { break }
            let (directory, depth) = queue[index]
            index += 1
            if skipped.contains(directory.standardizedFileURL.path) { continue }
            if depth > 0 && isRepository(directory) {
                found.append(describe(directory))
                continue
            }
            if depth > 0 && LocalOnly.isExcluded(directory) { continue }
            guard depth < maxDepth,
                  let children = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
                continue
            }
            for child in children {
                if skippedNames.contains(child.lastPathComponent) { continue }
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                if LocalOnly.isDatalessFolder(child) { continue }
                queue.append((child, depth + 1))
            }
        }
        return found.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }

    /// The repository root for a changed path, found by walking up to (but not past) `root`.
    /// Used by the watcher: a change at `.../project/.git/HEAD` belongs to `.../project`.
    public static func repositoryRoot(forChangedPath path: String, within root: String) -> URL? {
        let rootPath = root.hasSuffix("/") ? String(root.dropLast()) : root
        guard path.hasPrefix(rootPath + "/") else { return nil }
        // Anything at or under a .git entry names its repository directly.
        if let range = path.range(of: "/.git/") {
            let candidate = String(path[..<range.lowerBound])
            if candidate.count > rootPath.count { return URL(fileURLWithPath: candidate, isDirectory: true) }
        } else if path.hasSuffix("/.git") {
            let candidate = String(path.dropLast(5))
            if candidate.count > rootPath.count { return URL(fileURLWithPath: candidate, isDirectory: true) }
        }
        var current = URL(fileURLWithPath: path)
        while current.path.count > rootPath.count {
            if isRepository(current) { return current }
            current.deleteLastPathComponent()
        }
        return nil
    }
}
