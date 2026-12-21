import Foundation

/// How Drive treats one repository.
public enum ProtectionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// The whole repository stays on this Mac; Drive does not sync any of it.
    case localOnly
    /// Drive syncs the source code but not `.git` or anything git ignores (node_modules, builds, .env).
    case sourceOnly
    /// Drive syncs the repository normally.
    case sync

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .localOnly: return "Local only"
        case .sourceOnly: return "Sync source only"
        case .sync: return "Sync everything"
        }
    }

    public var detail: String {
        switch self {
        case .localOnly: return "Stays on this Mac. Drive does not upload any of it."
        case .sourceOnly: return "Drive uploads the code but skips .git and everything in .gitignore."
        case .sync: return "Drive syncs the whole folder as usual."
        }
    }
}

public enum Protection {
    /// Applies `mode` to `repository` and returns the relative paths that now carry the ignore flag
    /// ("" stands for the repository folder itself). `previouslyFlagged` is what an earlier call
    /// returned, so flags this app set are removed when they are no longer wanted.
    ///
    /// In `.sourceOnly` mode, `extraPatterns` (file name globs such as `node_modules` or `.env*`) are kept
    /// local in addition to what git ignores. Folders that are not git repositories use only the patterns.
    @discardableResult
    public static func apply(_ mode: ProtectionMode, to repository: URL, previouslyFlagged: [String] = [],
                             extraPatterns: [String] = []) throws -> [String] {
        var wanted: [String]
        switch mode {
        case .localOnly:
            wanted = [""]
        case .sourceOnly:
            wanted = RepoScanner.isRepository(repository) ? try Git.ignoredPaths(in: repository) : []
            let known = Set(wanted)
            wanted += matches(extraPatterns, in: repository, skipping: known).filter { !known.contains($0) }
        case .sync:
            wanted = []
        }
        let wantedSet = Set(wanted)

        // Flag first, then unflag, so the repository is never briefly fully exposed when switching modes.
        for relative in wanted {
            let url = resolve(relative, in: repository)
            guard FileManager.default.fileExists(atPath: url.path) || isSymlink(url) else { continue }
            if !LocalOnly.isExcluded(url) { try LocalOnly.setExcluded(true, at: url) }
        }
        var stale = Set(previouslyFlagged).subtracting(wantedSet)
        if mode != .localOnly { stale.insert("") } // a root flag would hide everything below it
        for relative in stale {
            let url = resolve(relative, in: repository)
            guard FileManager.default.fileExists(atPath: url.path) || isSymlink(url) else { continue }
            if LocalOnly.isExcluded(url) { try LocalOnly.setExcluded(false, at: url) }
        }
        return wanted.filter { relative in
            let url = resolve(relative, in: repository)
            return FileManager.default.fileExists(atPath: url.path) || isSymlink(url)
        }
    }

    /// Relative paths below `root` whose file or folder name matches one of the glob `patterns`.
    /// Matched folders are not searched further, and neither are `.git`, `skipping` paths or
    /// online-only folders.
    public static func matches(_ patterns: [String], in root: URL, skipping: Set<String> = [], maxDepth: Int = 12) -> [String] {
        let cleaned = patterns.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return [] }
        let fm = FileManager.default
        var result: [String] = []
        var queue: [(URL, String, Int)] = [(root, "", 0)]
        var index = 0
        while index < queue.count {
            let (directory, relative, depth) = queue[index]
            index += 1
            guard let children = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: []) else { continue }
            for child in children {
                let name = child.lastPathComponent
                let childRelative = relative.isEmpty ? name : relative + "/" + name
                if name == ".git" || skipping.contains(childRelative) { continue }
                if cleaned.contains(where: { fnmatch($0, name, 0) == 0 }) {
                    result.append(childRelative)
                    continue
                }
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard depth + 1 < maxDepth, values?.isDirectory == true, values?.isSymbolicLink != true,
                      !LocalOnly.isDatalessFolder(child), !LocalOnly.isExcluded(child) else { continue }
                queue.append((child, childRelative, depth + 1))
            }
        }
        return result.sorted()
    }

    static func resolve(_ relative: String, in repository: URL) -> URL {
        relative.isEmpty ? repository : repository.appendingPathComponent(relative)
    }

    static func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }
}
