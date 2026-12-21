import AppKit
import DriveIgnoreCore
import CoreServices
import Foundation
import Observation
import OSLog
import ServiceManagement
@preconcurrency import UserNotifications

// MARK: - Configuration

/// A repository DriveIgnore knows about, stored by path.
struct RepoRecord: Codable, Identifiable, Hashable {
    /// Repository folder, stored with "~" for the home folder.
    var path: String
    /// What the user chose. Nil means the repository waits for a decision.
    var mode: ProtectionMode?
    /// Relative paths this app flagged ("" is the repository folder), so they can be unflagged later.
    var flaggedPaths: [String] = []
    /// Added by hand (any folder inside Drive), rather than found as a git repository.
    var manual: Bool?

    var isManual: Bool { manual == true }
    var id: String { path }
    var url: URL { URL(fileURLWithPath: Paths.expand(path), isDirectory: true) }
    var name: String { url.lastPathComponent }
}

struct AppConfig: Codable {
    var repos: [RepoRecord] = []
    /// Keep repositories that Drive has not uploaded yet local as soon as they appear.
    var autoProtectNew = true
    /// Mode for repositories protected automatically.
    var newRepoMode: ProtectionMode = .localOnly
    /// Also look inside Shared drives. Off by default: excluding a repository there removes it for the whole team.
    var includeSharedDrives = false
    var launchAtLogin = false
    /// File and folder names kept local in "Sync source only" mode, on top of what .gitignore lists.
    var extraLocalPatterns: [String] = ["node_modules", ".env", ".env.*"]
    /// Folders the scan leaves alone, stored with "~".
    var skippedFolders: [String] = []
    /// Show a notification when a new repository is kept local automatically.
    var notifyOnAutoProtect = true

    init() {}

    // Tolerant decoding so older or hand-edited config files keep working.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppConfig()
        repos = try c.decodeIfPresent([RepoRecord].self, forKey: .repos) ?? defaults.repos
        autoProtectNew = try c.decodeIfPresent(Bool.self, forKey: .autoProtectNew) ?? defaults.autoProtectNew
        newRepoMode = try c.decodeIfPresent(ProtectionMode.self, forKey: .newRepoMode) ?? defaults.newRepoMode
        includeSharedDrives = try c.decodeIfPresent(Bool.self, forKey: .includeSharedDrives) ?? defaults.includeSharedDrives
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? defaults.launchAtLogin
        extraLocalPatterns = try c.decodeIfPresent([String].self, forKey: .extraLocalPatterns) ?? defaults.extraLocalPatterns
        skippedFolders = try c.decodeIfPresent([String].self, forKey: .skippedFolders) ?? defaults.skippedFolders
        notifyOnAutoProtect = try c.decodeIfPresent(Bool.self, forKey: .notifyOnAutoProtect) ?? defaults.notifyOnAutoProtect
    }
}

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path

    static func expand(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    static func abbreviate(_ path: String) -> String {
        path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("DriveIgnore", isDirectory: true)
    }
}

/// Persists the configuration in ~/Library/Application Support/DriveIgnore/config.json.
enum ConfigStore {
    static var configURL: URL { Paths.supportDirectory.appendingPathComponent("config.json") }

    static func load() -> AppConfig? {
        migrateFromCleanDrive()
        guard let data = try? Data(contentsOf: configURL) else { return nil }
        return try? JSONDecoder().decode(AppConfig.self, from: data)
    }

    /// Early builds were called CleanDrive: carry their settings over once.
    private static func migrateFromCleanDrive() {
        let fm = FileManager.default
        let old = Paths.supportDirectory.deletingLastPathComponent().appendingPathComponent("CleanDrive/config.json")
        guard !fm.fileExists(atPath: configURL.path), fm.fileExists(atPath: old.path) else { return }
        try? fm.createDirectory(at: Paths.supportDirectory, withIntermediateDirectories: true)
        try? fm.copyItem(at: old, to: configURL)
    }

    static func save(_ config: AppConfig) throws {
        try FileManager.default.createDirectory(at: Paths.supportDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: configURL, options: .atomic)
    }
}

// MARK: - Runtime state

/// What is true on disk right now for one repository.
struct RepoFacts: Equatable {
    var exists = true
    var isExcluded = false
    var isInCloud = false
    var isLinkedCheckout = false
    var isInSharedDrive = false
    var accountEmail: String?
    var error: String?
}

struct ActivityEntry: Identifiable {
    let id = UUID()
    let date: Date
    let repoName: String
    let message: String
    let isError: Bool
}

enum OverallStatus {
    case scanning, ok, needsDecision, error, noDrive

    var symbol: String {
        switch self {
        case .scanning: return "arrow.triangle.2.circlepath.icloud"
        case .ok: return "icloud.slash"
        case .needsDecision: return "exclamationmark.icloud"
        case .error: return "xmark.icloud"
        case .noDrive: return "icloud.slash"
        }
    }
}

// MARK: - Controller

let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "DriveIgnore", category: "protection")

@MainActor
@Observable
final class ProtectionController {
    private(set) var config: AppConfig
    private(set) var accounts: [DriveAccount] = []
    private(set) var facts: [String: RepoFacts] = [:]
    private(set) var activity: [ActivityEntry] = []
    private(set) var isScanning = false
    private(set) var lastScan: Date?
    /// True until the first scan's results were reviewed: nothing is changed on first launch.
    private(set) var isFirstRun: Bool

    @ObservationIgnored private var watchers: [DriveWatcher] = []
    @ObservationIgnored private var refreshTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var periodicTimer: Timer?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var scanGeneration = 0

    init() {
        if let loaded = ConfigStore.load() {
            config = loaded
            isFirstRun = false
        } else {
            config = AppConfig()
            isFirstRun = true
        }
        // All file access happens off the main thread: the first touch of a Drive folder can wait on
        // the macOS privacy prompt, and the menu must stay responsive meanwhile.
        periodicTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scan() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(20))
                self?.scan()
            }
        }
        scan()
    }

    // MARK: Derived state

    var pendingRepos: [RepoRecord] { config.repos.filter { $0.mode == nil } }
    var decidedRepos: [RepoRecord] { config.repos.filter { $0.mode != nil } }
    var localCount: Int { config.repos.filter { $0.mode == .localOnly || $0.mode == .sourceOnly }.count }

    var overallStatus: OverallStatus {
        if accounts.isEmpty { return .noDrive }
        if isScanning && config.repos.isEmpty { return .scanning }
        if facts.values.contains(where: { $0.error != nil }) { return .error }
        if !pendingRepos.isEmpty { return .needsDecision }
        return .ok
    }

    var statusTitle: String {
        switch overallStatus {
        case .noDrive: return "Google Drive is not running"
        case .scanning: return "Looking for repositories…"
        case .error: return "Needs attention"
        case .needsDecision:
            let count = pendingRepos.count
            return count == 1 ? "1 repository needs your OK" : "\(count) repositories need your OK"
        case .ok:
            if config.repos.isEmpty { return "No repositories in Google Drive" }
            return localCount == 1 ? "1 repository kept local" : "\(localCount) repositories kept local"
        }
    }

    func facts(for record: RepoRecord) -> RepoFacts { facts[record.path] ?? RepoFacts() }

    // MARK: Commands

    func refreshAccounts() {
        Task.detached(priority: .userInitiated) {
            let detected = DriveLocator.accounts()
            await MainActor.run { [weak self] in self?.setAccounts(detected) }
        }
    }

    private func setAccounts(_ detected: [DriveAccount]) {
        guard detected != accounts || watchers.isEmpty else { return }
        accounts = detected
        startWatchers()
    }

    /// Searches the Drive folders for repositories and re-applies each saved choice.
    func scan() {
        guard !isScanning else { return }
        isScanning = true
        scanGeneration += 1
        let generation = scanGeneration
        let includeShared = config.includeSharedDrives
        let skipped = config.skippedFolders.map { URL(fileURLWithPath: Paths.expand($0), isDirectory: true) }
        Task.detached(priority: .utility) {
            let started = Date()
            let detected = DriveLocator.accounts()
            let roots = ProtectionController.roots(for: detected, includeSharedDrives: includeShared)
            let found = RepoScanner.scan(roots: roots, skipping: skipped)
            logger.notice("Scan finished: \(detected.count) accounts, \(found.count) repositories in \(Date().timeIntervalSince(started), format: .fixed(precision: 1)) s")
            await MainActor.run { [weak self] in
                guard let self, generation == self.scanGeneration else { return }
                self.isScanning = false
                self.lastScan = Date()
                self.setAccounts(detected)
                if !roots.isEmpty { self.absorb(found) }
            }
        }
    }

    /// Applies `mode` to a repository. Callers confirm first when the repository is already in the cloud.
    func setMode(_ path: String, _ mode: ProtectionMode) {
        guard let index = config.repos.firstIndex(where: { $0.path == path }) else { return }
        apply(mode, toRepoAt: index, reason: nil)
        persist()
    }

    /// Applies `mode` to every repository that waits for a decision.
    func decideAllPending(_ mode: ProtectionMode) {
        for index in config.repos.indices where config.repos[index].mode == nil {
            apply(mode, toRepoAt: index, reason: nil)
        }
        finishFirstRun()
        persist()
    }

    /// Keeps any folders inside Google Drive local, git repository or not.
    /// Returns the folders that were refused because they are not inside a Drive folder.
    @discardableResult
    func addManualFolders(_ urls: [URL]) -> [URL] {
        var refused: [URL] = []
        for url in urls {
            let folder = url.standardizedFileURL
            guard DriveLocator.account(containing: folder, among: accounts) != nil else {
                refused.append(folder)
                continue
            }
            let path = Paths.abbreviate(folder.path)
            if let index = config.repos.firstIndex(where: { $0.path == path }) {
                apply(.localOnly, toRepoAt: index, reason: nil)
                continue
            }
            config.repos.append(RepoRecord(path: path, mode: nil, manual: true))
            facts[path] = RepoFacts(
                isExcluded: LocalOnly.isExcluded(folder),
                isInCloud: LocalOnly.isInCloud(folder),
                isLinkedCheckout: false,
                isInSharedDrive: DriveLocator.isInSharedDrive(folder, among: accounts),
                accountEmail: DriveLocator.account(containing: folder, among: accounts)?.email
            )
            apply(.localOnly, toRepoAt: config.repos.count - 1, reason: "Added by hand")
        }
        sortRepos()
        persist()
        return refused
    }

    /// Stops managing a repository or folder. Flags this app set are removed first, so Drive syncs it again.
    func remove(_ path: String) {
        guard let index = config.repos.firstIndex(where: { $0.path == path }) else { return }
        let record = config.repos[index]
        if !record.flaggedPaths.isEmpty || LocalOnly.isExcluded(record.url) {
            apply(.sync, toRepoAt: index, reason: "Removed")
        }
        config.repos.remove(at: index)
        facts[path] = nil
        persist()
    }

    /// Leaves a repository out of future scans. Only offered while nothing in it is flagged.
    func leaveOut(_ path: String) {
        guard let index = config.repos.firstIndex(where: { $0.path == path }) else { return }
        let record = config.repos[index]
        if !config.skippedFolders.contains(record.path) { config.skippedFolders.append(record.path) }
        config.repos.remove(at: index)
        facts[path] = nil
        log(record.name, "Left out of scans", isError: false)
        persist()
    }

    func restoreSkipped(_ path: String) {
        config.skippedFolders.removeAll { $0 == path }
        persist()
        scan()
    }

    func addSkippedFolders(_ urls: [URL]) {
        for url in urls {
            let path = Paths.abbreviate(url.standardizedFileURL.path)
            if !config.skippedFolders.contains(path) { config.skippedFolders.append(path) }
        }
        persist()
        scan()
    }

    /// Ends the first-run review: from now on new repositories are handled automatically.
    func finishFirstRun() {
        guard isFirstRun else { return }
        isFirstRun = false
        persist()
    }

    func updateSettings(_ change: (inout AppConfig) -> Void) {
        let before = config
        change(&config)
        persist()
        if before.includeSharedDrives != config.includeSharedDrives {
            startWatchers()
            scan()
        }
        if before.launchAtLogin != config.launchAtLogin { applyLoginItem() }
        if before.extraLocalPatterns != config.extraLocalPatterns {
            for index in config.repos.indices where config.repos[index].mode == .sourceOnly {
                reapply(.sourceOnly, toRepoAt: index)
            }
        }
        if before.notifyOnAutoProtect != config.notifyOnAutoProtect, config.notifyOnAutoProtect {
            requestNotificationPermission()
        }
    }

    func clearActivity() { activity.removeAll() }

    // MARK: Internals

    private var scanRoots: [URL] {
        Self.roots(for: accounts, includeSharedDrives: config.includeSharedDrives)
    }

    nonisolated static func roots(for accounts: [DriveAccount], includeSharedDrives: Bool) -> [URL] {
        accounts.flatMap { account -> [URL] in
            var roots = [account.myDriveURL]
            if includeSharedDrives, let shared = account.sharedDrivesURL { roots.append(shared) }
            return roots
        }
    }

    private func absorb(_ found: [FoundRepository]) {
        var seen = Set<String>()
        for repo in found {
            let path = Paths.abbreviate(repo.url.path)
            seen.insert(path)
            handle(repo, path: path, automatic: !isFirstRun)
        }
        // Forget repositories that were deleted or moved away; keep ones the scan merely skipped.
        let gone = config.repos.filter { record in
            if record.isManual { return !FileManager.default.fileExists(atPath: record.url.path) }
            return !seen.contains(record.path) && !FileManager.default.fileExists(atPath: record.url.appendingPathComponent(".git").path)
        }
        if !gone.isEmpty {
            config.repos.removeAll { record in gone.contains(record) }
            for record in gone { facts[record.path] = nil }
        }
        // Folders added by hand are not git repositories, so the scan does not see them: re-apply here.
        for index in config.repos.indices where config.repos[index].isManual && !seen.contains(config.repos[index].path) {
            if let mode = config.repos[index].mode { reapply(mode, toRepoAt: index) }
        }
        sortRepos()
        if isFirstRun && pendingRepos.isEmpty { isFirstRun = false }
        persist()
    }

    /// Records a repository found by a scan or the watcher and applies the right mode.
    private func handle(_ repo: FoundRepository, path: String, automatic: Bool) {
        let shared = DriveLocator.isInSharedDrive(repo.url, among: accounts)
        if let index = config.repos.firstIndex(where: { $0.path == path }) {
            updateFacts(for: path, from: repo, shared: shared)
            if let mode = config.repos[index].mode { reapply(mode, toRepoAt: index) }
            return
        }
        var record = RepoRecord(path: path, mode: nil)
        if repo.isExcluded {
            // Already kept local, by this app earlier or by hand: adopt it as is.
            record.mode = .localOnly
            record.flaggedPaths = [""]
        }
        config.repos.append(record)
        updateFacts(for: path, from: repo, shared: shared)
        guard record.mode == nil, automatic, config.autoProtectNew, !repo.isInCloud, !shared else { return }
        // Never uploaded, so keeping it local removes nothing from the cloud.
        apply(config.newRepoMode, toRepoAt: config.repos.count - 1, reason: "New repository")
        if config.notifyOnAutoProtect { notify(title: "Kept \(record.name) local", body: "Google Drive will not upload this new repository. Change it any time from the menu bar.") }
    }

    private func updateFacts(for path: String, from repo: FoundRepository, shared: Bool) {
        var current = facts[path] ?? RepoFacts()
        current.exists = true
        current.isExcluded = repo.isExcluded
        current.isInCloud = repo.isInCloud
        current.isLinkedCheckout = repo.isLinkedCheckout
        current.isInSharedDrive = shared
        current.accountEmail = DriveLocator.account(containing: repo.url, among: accounts)?.email
        facts[path] = current
    }

    private func apply(_ mode: ProtectionMode, toRepoAt index: Int, reason: String?) {
        let record = config.repos[index]
        do {
            let flagged = try Protection.apply(mode, to: record.url, previouslyFlagged: record.flaggedPaths, extraPatterns: config.extraLocalPatterns)
            config.repos[index].mode = mode
            config.repos[index].flaggedPaths = flagged
            facts[record.path]?.error = nil
            facts[record.path]?.isExcluded = LocalOnly.isExcluded(record.url)
            let prefix = reason.map { "\($0): " } ?? ""
            log(record.name, prefix + mode.title, isError: false)
            logger.notice("Applied \(mode.rawValue, privacy: .public) to \(record.path, privacy: .public)")
        } catch {
            config.repos[index].mode = mode
            facts[record.path]?.error = error.localizedDescription
            log(record.name, error.localizedDescription, isError: true)
        }
    }

    /// Re-applies a saved mode quietly: restores a flag that disappeared, or flags new ignored folders.
    private func reapply(_ mode: ProtectionMode, toRepoAt index: Int) {
        let record = config.repos[index]
        do {
            let flagged = try Protection.apply(mode, to: record.url, previouslyFlagged: record.flaggedPaths, extraPatterns: config.extraLocalPatterns)
            if flagged != record.flaggedPaths {
                config.repos[index].flaggedPaths = flagged
                persist()
            }
            facts[record.path]?.error = nil
            facts[record.path]?.isExcluded = LocalOnly.isExcluded(record.url)
        } catch {
            facts[record.path]?.error = error.localizedDescription
        }
    }

    private func sortRepos() {
        config.repos.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private func persist() {
        do { try ConfigStore.save(config) } catch {
            log("DriveIgnore", "Could not save settings: \(error.localizedDescription)", isError: true)
        }
    }

    // MARK: Watching

    private func startWatchers() {
        watchers.forEach { $0.stop() }
        watchers = scanRoots.map { root in
            let watcher = DriveWatcher(root: root.path) { [weak self] paths in
                self?.filesChanged(paths, under: root.path)
            }
            watcher.start()
            return watcher
        }
    }

    /// Reacts to file changes inside a Drive folder. A new `.git` is handled at once so the
    /// repository is flagged before Drive starts uploading it.
    private func filesChanged(_ paths: [String], under root: String) {
        var repos = Set<String>()
        for path in paths {
            if path.contains("/.git/") || path.hasSuffix("/.git") {
                if let repo = RepoScanner.repositoryRoot(forChangedPath: path, within: root) { repos.insert(repo.path) }
            } else if let record = config.repos.first(where: { path.hasPrefix($0.url.path + "/") }), record.mode == .sourceOnly {
                repos.insert(record.url.path)
            }
        }
        for repoPath in repos { repositoryChanged(URL(fileURLWithPath: repoPath, isDirectory: true), root: root) }
    }

    private func repositoryChanged(_ url: URL, root: String) {
        let path = Paths.abbreviate(url.path)
        if let index = config.repos.firstIndex(where: { $0.path == path }) {
            guard let mode = config.repos[index].mode else { return }
            if mode == .localOnly {
                if !LocalOnly.isExcluded(url) { reapply(mode, toRepoAt: index) }
            } else if mode == .sourceOnly {
                // New ignored folders (node_modules, builds) appear in bursts: settle briefly first.
                refreshTasks[path]?.cancel()
                refreshTasks[path] = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, let self,
                          let current = self.config.repos.firstIndex(where: { $0.path == path }) else { return }
                    self.refreshTasks[path] = nil
                    self.reapply(.sourceOnly, toRepoAt: current)
                }
            }
            return
        }
        guard RepoScanner.isRepository(url), !hasExcludedAncestor(url, root: root) else { return }
        handle(RepoScanner.describe(url), path: path, automatic: !isFirstRun)
        sortRepos()
        persist()
    }

    private func hasExcludedAncestor(_ url: URL, root: String) -> Bool {
        var current = url.deletingLastPathComponent()
        while current.path.count > root.count {
            if LocalOnly.isExcluded(current) { return true }
            current.deleteLastPathComponent()
        }
        return false
    }

    // MARK: Login item and log

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            let send = {
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            }
            switch settings.authorizationStatus {
            case .authorized, .provisional: send()
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in if granted { send() } }
            default: break
            }
        }
    }

    private func applyLoginItem() {
        do {
            if config.launchAtLogin {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            } else if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            log("DriveIgnore", "Launch at login: \(error.localizedDescription)", isError: true)
        }
    }

    private func log(_ repoName: String, _ message: String, isError: Bool) {
        activity.insert(ActivityEntry(date: Date(), repoName: repoName, message: message, isError: isError), at: 0)
        if activity.count > 300 { activity.removeLast(activity.count - 300) }
    }
}

// MARK: - File system watching

/// Watches a Drive folder with FSEvents and hands changed paths to the main actor.
final class DriveWatcher {
    private let root: String
    private let onChange: @MainActor ([String]) -> Void
    private var stream: FSEventStreamRef?

    init(root: String, onChange: @escaping @MainActor ([String]) -> Void) {
        self.root = root
        self.onChange = onChange
    }

    func start() {
        stop()
        guard FileManager.default.fileExists(atPath: root) else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<DriveWatcher>.fromOpaque(info).takeUnretainedValue()
            let all = unsafeBitCast(rawPaths, to: NSArray.self) as? [String] ?? []
            let paths = all.prefix(count).filter(DriveWatcher.isRelevant)
            guard !paths.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { watcher.onChange(Array(paths)) }
            }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        // Short latency: a fresh clone must be flagged before Drive picks it up.
        guard let stream = FSEventStreamCreate(nil, callback, &context, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.1, flags) else {
            return
        }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "driveignore.fsevents", qos: .userInitiated))
        FSEventStreamStart(stream)
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// Drops churn that can never matter: git object writes and dependency installs.
    static func isRelevant(_ path: String) -> Bool {
        let noisy = ["/.git/objects/", "/.git/logs/", "/node_modules/"]
        if noisy.contains(where: { path.contains($0) }) { return false }
        return !path.hasSuffix("/.DS_Store")
    }

    deinit { stop() }
}
