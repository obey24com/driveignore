import AppKit
import DriveIgnoreCore
import SwiftUI

// MARK: - Mode changes with confirmation

@MainActor
enum ModeChange {
    /// Applies a mode, asking first whenever the change removes something from the cloud or uploads a lot.
    static func request(_ mode: ProtectionMode, for record: RepoRecord, controller: ProtectionController) {
        let facts = controller.facts(for: record)
        let current = record.mode
        if mode == current { return }

        let removesFromCloud = facts.isInCloud && mode != .sync && (current == nil || current == .sync || (current == .sourceOnly && mode == .localOnly))
        if removesFromCloud {
            var message = mode == .localOnly
                ? "\(record.name) is already in Google Drive. Keeping it local moves its Drive copy to Drive's trash (kept 30 days). It disappears from your other devices and from anyone it is shared with. The files on this Mac stay as they are."
                : "\(record.name) is already in Google Drive. Drive's copies of the skipped files (.git, everything in .gitignore and your extra patterns) move to Drive's trash (kept 30 days). The rest keeps syncing. The files on this Mac stay as they are."
            if facts.isInSharedDrive {
                message += "\n\nThis is in a Shared drive, so it is removed for everyone on the team."
            }
            guard confirm(title: "Remove \(record.name) from Google Drive?", message: message, button: mode == .localOnly ? "Keep Local" : "Sync Source Only") else { return }
        } else if mode == .sync, current == .localOnly || current == .sourceOnly {
            guard confirm(title: "Sync \(record.name) with Google Drive?",
                          message: "Drive will upload the whole folder, including .git and folders such as node_modules.",
                          button: "Sync Everything") else { return }
        }
        controller.setMode(record.path, mode)
    }

    static func keepAllPendingLocal(controller: ProtectionController) {
        let pending = controller.pendingRepos
        let inCloud = pending.filter { controller.facts(for: $0).isInCloud }
        if !inCloud.isEmpty {
            let names = inCloud.prefix(6).map(\.name).joined(separator: ", ") + (inCloud.count > 6 ? " and \(inCloud.count - 6) more" : "")
            let shared = inCloud.contains { controller.facts(for: $0).isInSharedDrive }
            var message = "\(inCloud.count) of these are already in Google Drive (\(names)). Their Drive copies move to Drive's trash (kept 30 days) and disappear from your other devices and from anyone they are shared with. The files on this Mac stay as they are."
            if shared { message += "\n\nSome are in a Shared drive and will be removed for the whole team." }
            guard confirm(title: "Keep \(pending.count) repositories local?", message: message, button: "Keep All Local") else { return }
        }
        controller.decideAllPending(.localOnly)
    }

    static func remove(_ record: RepoRecord, controller: ProtectionController) {
        let flagged = !record.flaggedPaths.isEmpty
        if flagged {
            guard confirm(title: "Stop keeping \(record.name) local?",
                          message: "DriveIgnore removes its flags and forgets the folder. Google Drive will then upload everything in it.",
                          button: "Remove") else { return }
        }
        controller.remove(record.path)
    }

    /// Picks folders inside Google Drive and keeps them local.
    static func chooseManualFolders(controller: ProtectionController) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Choose folders in Google Drive to keep on this Mac"
        panel.prompt = "Keep Local"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = controller.accounts.first?.myDriveURL
        guard panel.runModal() == .OK else { return }
        addManual(panel.urls, controller: controller)
    }

    static func addManual(_ urls: [URL], controller: ProtectionController) {
        let inCloud = urls.filter { LocalOnly.isInCloud($0) }
        if !inCloud.isEmpty {
            let names = inCloud.map(\.lastPathComponent).joined(separator: ", ")
            guard confirm(title: "Remove \(names) from Google Drive?",
                          message: "These folders are already in Google Drive. Keeping them local moves their Drive copies to Drive's trash (kept 30 days). The files on this Mac stay as they are.",
                          button: "Keep Local") else { return }
        }
        let refused = controller.addManualFolders(urls)
        if !refused.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Only folders inside Google Drive can be kept local"
            alert.informativeText = refused.map { Paths.abbreviate($0.path) }.joined(separator: "\n")
            alert.runModal()
        }
    }

    static func confirm(title: String, message: String, button: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

// MARK: - Shared pieces

enum RepoFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case local = "Local"
    case pending = "Needs OK"
    case syncing = "Syncing"

    var id: String { rawValue }

    func includes(_ record: RepoRecord) -> Bool {
        switch self {
        case .all: return true
        case .local: return record.mode == .localOnly || record.mode == .sourceOnly
        case .pending: return record.mode == nil
        case .syncing: return record.mode == .sync
        }
    }
}

@MainActor
func filteredRepos(_ controller: ProtectionController, filter: RepoFilter, search: String) -> [RepoRecord] {
    let query = search.trimmingCharacters(in: .whitespaces)
    return controller.config.repos.filter { record in
        filter.includes(record) && (query.isEmpty || record.path.localizedCaseInsensitiveContains(query))
    }
}

/// Short location text: "account · My Drive/Projects/app".
@MainActor
func locationText(for record: RepoRecord, controller: ProtectionController) -> String {
    let path = record.url.path
    if let account = controller.accounts.first(where: { path.hasPrefix($0.mountURL.path + "/") }) {
        return account.email + " · " + String(path.dropFirst(account.mountURL.path.count + 1))
    }
    return record.path
}

@MainActor
func stateText(for record: RepoRecord, controller: ProtectionController) -> String {
    let facts = controller.facts(for: record)
    if let error = facts.error { return error }
    guard let mode = record.mode else {
        return facts.isInCloud ? "In Google Drive. Needs your OK" : "Not uploaded yet. Needs your OK"
    }
    switch mode {
    case .localOnly: return facts.isExcluded ? "Local only" : "Local only (applying…)"
    case .sourceOnly:
        let count = record.flaggedPaths.count
        return "Source syncs, \(count) item\(count == 1 ? "" : "s") kept local"
    case .sync: return "Syncs with Google Drive"
    }
}

enum QuickActions {
    static func showInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func openInTerminal(_ url: URL) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.open([url], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    static func copyPath(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }
}

struct ModeMenu: View {
    let controller: ProtectionController
    let record: RepoRecord

    var body: some View {
        Menu {
            Section("Google Drive") {
                ForEach(availableModes) { mode in
                    Button {
                        ModeChange.request(mode, for: record, controller: controller)
                    } label: {
                        if record.mode == mode { Label(mode.title, systemImage: "checkmark") } else { Text(mode.title) }
                    }
                }
            }
            Section {
                Button("Show in Finder") { QuickActions.showInFinder(record.url) }
                Button("Open in Terminal") { QuickActions.openInTerminal(record.url) }
                Button("Copy Path") { QuickActions.copyPath(record.url) }
            }
            Section {
                if record.isManual {
                    Button("Remove…") { ModeChange.remove(record, controller: controller) }
                } else if record.flaggedPaths.isEmpty {
                    Button("Leave Out of Scans") { controller.leaveOut(record.path) }
                }
            }
        } label: {
            Text(record.mode?.title ?? "Choose")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var availableModes: [ProtectionMode] {
        ProtectionMode.allCases
    }
}

struct FilterBar: View {
    @Binding var filter: RepoFilter
    @Binding var search: String

    var body: some View {
        HStack(spacing: 8) {
            TextField("Search", text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 120)
            Picker("", selection: $filter) {
                ForEach(RepoFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
    }
}

// MARK: - Menu bar popover

struct MenuBarView: View {
    let controller: ProtectionController
    @Environment(\.openWindow) private var openWindow
    @State private var filter: RepoFilter = .all
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if !controller.pendingRepos.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(controller.pendingRepos.count) repositories in Google Drive are still synced. Nothing has been changed yet. Choose which ones to keep local.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Keep All Local") { ModeChange.keepAllPendingLocal(controller: controller) }
                        Button("Review…") { openSettings() }
                    }
                    .controlSize(.small)
                }
            }

            Divider()

            if controller.config.repos.isEmpty {
                Text(controller.isScanning
                     ? "Looking for git repositories in your Google Drive folders…"
                     : "No git repositories in your Google Drive folders. New ones you create or clone there are kept local automatically.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if controller.config.repos.count > 5 {
                    FilterBar(filter: $filter, search: $search)
                        .controlSize(.small)
                }
                let repos = filteredRepos(controller, filter: filter, search: search)
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(repos) { record in
                            RepoMenuRow(controller: controller, record: record)
                        }
                        if repos.isEmpty {
                            Text("Nothing matches.").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxHeight: 340)
            }

            Divider()

            HStack {
                Button {
                    controller.scan()
                } label: {
                    Label("Scan", systemImage: "arrow.clockwise")
                }
                .disabled(controller.isScanning)
                .help("Look for new repositories now")
                Button {
                    ModeChange.chooseManualFolders(controller: controller)
                } label: {
                    Label("Keep Folder Local…", systemImage: "plus")
                }
                .help("Keep any folder inside Google Drive on this Mac only")
                Spacer()
                Button("Settings…") { openSettings() }
                    .keyboardShortcut(",")
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                }
                .help("Quit DriveIgnore")
                .keyboardShortcut("q")
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 420)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: controller.overallStatus.symbol)
                .font(.title2)
                .foregroundStyle(statusColor)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(controller.statusTitle).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var subtitle: String {
        if controller.isScanning { return "Scanning Google Drive folders…" }
        guard let date = controller.lastScan else { return "Not scanned yet" }
        return "Checked " + date.formatted(.relative(presentation: .named))
    }

    private var statusColor: Color {
        switch controller.overallStatus {
        case .ok: return .green
        case .scanning: return .accentColor
        case .needsDecision, .noDrive: return .orange
        case .error: return .red
        }
    }

    private func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: SettingsView.windowID)
    }
}

struct RepoMenuRow: View {
    let controller: ProtectionController
    let record: RepoRecord

    var body: some View {
        let facts = controller.facts(for: record)
        HStack(alignment: .center, spacing: 8) {
            Circle()
                .fill(dotColor(facts))
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(record.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text(stateText(for: record, controller: controller))
                    .font(.caption)
                    .foregroundStyle(facts.error != nil ? .red : .secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            ModeMenu(controller: controller, record: record)
                .controlSize(.small)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { QuickActions.showInFinder(record.url) }
        .help(locationText(for: record, controller: controller) + "\nDouble-click to show in Finder")
    }

    private func dotColor(_ facts: RepoFacts) -> Color {
        if facts.error != nil { return .red }
        switch record.mode {
        case .none: return .orange
        case .localOnly, .sourceOnly: return .green
        case .sync: return .gray
        }
    }
}

// MARK: - Settings window

struct SettingsView: View {
    static let windowID = "settings"
    let controller: ProtectionController

    var body: some View {
        TabView {
            RepositoriesTab(controller: controller)
                .tabItem { Label("Folders", systemImage: "folder.badge.gearshape") }
            GeneralTab(controller: controller)
                .tabItem { Label("Settings", systemImage: "gearshape") }
            ActivityTab(controller: controller)
                .tabItem { Label("Activity", systemImage: "list.bullet.rectangle") }
        }
        .frame(minWidth: 760, minHeight: 520)
        .onAppear {
            controller.refreshAccounts()
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

struct RepositoriesTab: View {
    let controller: ProtectionController
    @State private var filter: RepoFilter = .all
    @State private var search = ""
    @State private var isDropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if controller.accounts.isEmpty {
                Label("Google Drive for desktop is not running or no account is signed in.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }

            if !controller.pendingRepos.isEmpty {
                pendingBanner
            }

            if !controller.config.repos.isEmpty {
                FilterBar(filter: $filter, search: $search)
            }

            Group {
                if controller.config.repos.isEmpty {
                    emptyState
                } else {
                    let repos = filteredRepos(controller, filter: filter, search: search)
                    List {
                        ForEach(repos) { record in
                            RepoSettingsRow(controller: controller, record: record)
                        }
                    }
                    .listStyle(.inset(alternatesRowBackgrounds: true))
                    .overlay {
                        if repos.isEmpty { Text("Nothing matches.").foregroundStyle(.secondary) }
                    }
                }
            }
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                let folders = urls.filter(\.hasDirectoryPath)
                guard !folders.isEmpty else { return false }
                ModeChange.addManual(folders, controller: controller)
                return true
            } isTargeted: { isDropTargeted = $0 }

            HStack {
                Button {
                    controller.scan()
                } label: {
                    Label(controller.isScanning ? "Scanning…" : "Scan Now", systemImage: "arrow.clockwise")
                }
                .disabled(controller.isScanning)
                Button {
                    ModeChange.chooseManualFolders(controller: controller)
                } label: {
                    Label("Keep a Folder Local…", systemImage: "plus")
                }
                Spacer()
                Text("Drop any folder from Google Drive here to keep it on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .padding()
    }

    private var pendingBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(controller.pendingRepos.count) git repositories in your Google Drive folders wait for your decision.")
                .font(.headline)
            Text("Nothing has been changed yet. Repositories marked In Google Drive are already uploaded: keeping them local moves their Drive copy to Drive's trash. New repositories you create or clone inside Drive are kept local automatically.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Keep All Local") { ModeChange.keepAllPendingLocal(controller: controller) }
                    .buttonStyle(.borderedProminent)
                if controller.isFirstRun {
                    Button("Decide One by One") { controller.finishFirstRun() }
                } else {
                    Button("Show Them") { filter = .pending }
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "icloud.slash")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(controller.isScanning ? "Looking for repositories…" : "No git repositories in your Google Drive folders")
                .font(.headline)
            Text("When you create or clone a repository inside Google Drive, DriveIgnore keeps it on this Mac before Drive uploads it. You can also drop any Drive folder here to keep it local.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct RepoSettingsRow: View {
    let controller: ProtectionController
    let record: RepoRecord

    var body: some View {
        let facts = controller.facts(for: record)
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(record.name).font(.headline)
                    if facts.isInCloud && record.mode != .localOnly { badge("In Google Drive", .blue) }
                    if facts.isInSharedDrive { badge("Shared drive", .purple) }
                    if facts.isLinkedCheckout { badge("Worktree", .gray) }
                    if record.isManual { badge("Added by hand", .teal) }
                }
                Text(locationText(for: record, controller: controller))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text(stateText(for: record, controller: controller))
                    .font(.caption)
                    .foregroundStyle(facts.error != nil ? .red : (record.mode == nil ? .orange : .secondary))
                    .lineLimit(2)
            }
            Spacer()
            Button {
                QuickActions.showInFinder(record.url)
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
            Button {
                QuickActions.openInTerminal(record.url)
            } label: {
                Image(systemName: "terminal")
            }
            .buttonStyle(.borderless)
            .help("Open in Terminal")
            ModeMenu(controller: controller, record: record)
        }
        .padding(.vertical, 3)
        .contextMenu {
            Button("Show in Finder") { QuickActions.showInFinder(record.url) }
            Button("Open in Terminal") { QuickActions.openInTerminal(record.url) }
            Button("Copy Path") { QuickActions.copyPath(record.url) }
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

struct GeneralTab: View {
    let controller: ProtectionController
    @State private var patternsText = ""

    var body: some View {
        Form {
            Section("New repositories") {
                Toggle("Keep new repositories local automatically", isOn: Binding(
                    get: { controller.config.autoProtectNew },
                    set: { value in controller.updateSettings { $0.autoProtectNew = value } }
                ))
                Picker("Mode for new repositories", selection: Binding(
                    get: { controller.config.newRepoMode },
                    set: { value in controller.updateSettings { $0.newRepoMode = value } }
                )) {
                    Text(ProtectionMode.localOnly.title).tag(ProtectionMode.localOnly)
                    Text(ProtectionMode.sourceOnly.title).tag(ProtectionMode.sourceOnly)
                }
                .disabled(!controller.config.autoProtectNew)
                Toggle("Notify me when a new repository is kept local", isOn: Binding(
                    get: { controller.config.notifyOnAutoProtect },
                    set: { value in controller.updateSettings { $0.notifyOnAutoProtect = value } }
                ))
                Text("Applies to repositories that appear inside Google Drive and have not been uploaded yet, for example after git init or git clone. Repositories already in Drive always wait for your OK.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Sync source only") {
                TextField("Also keep local", text: $patternsText, prompt: Text("node_modules, .env, .env.*"))
                    .onSubmit(savePatterns)
                HStack {
                    Text("Comma-separated file or folder names, * and ? allowed. Kept local on top of .git and everything in .gitignore.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Save", action: savePatterns)
                }
            }

            Section("Where to look") {
                Toggle("Include Shared drives", isOn: Binding(
                    get: { controller.config.includeSharedDrives },
                    set: { value in controller.updateSettings { $0.includeSharedDrives = value } }
                ))
                Text("Off by default. Keeping a repository in a Shared drive local removes it for everyone on the team, so those always need your OK.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent("Left out of scans") {
                    Button("Add Folder…", action: chooseSkippedFolder)
                }
                if controller.config.skippedFolders.isEmpty {
                    Text("None").foregroundStyle(.secondary)
                } else {
                    ForEach(controller.config.skippedFolders, id: \.self) { path in
                        HStack {
                            Text(path)
                                .font(.system(size: 11, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                controller.restoreSkipped(path)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Scan this folder again")
                        }
                    }
                }
            }

            Section("Google Drive accounts") {
                if controller.accounts.isEmpty {
                    Text("No signed-in Google Drive account found.").foregroundStyle(.orange)
                } else {
                    ForEach(controller.accounts) { account in
                        LabeledContent(account.email) {
                            Button("Show") { QuickActions.showInFinder(account.myDriveURL) }
                        }
                    }
                }
            }

            Section("System") {
                Toggle("Open DriveIgnore at login", isOn: Binding(
                    get: { controller.config.launchAtLogin },
                    set: { value in controller.updateSettings { $0.launchAtLogin = value } }
                ))
            }
        }
        .formStyle(.grouped)
        .onAppear { patternsText = controller.config.extraLocalPatterns.joined(separator: ", ") }
    }

    private func savePatterns() {
        let patterns = patternsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        controller.updateSettings { $0.extraLocalPatterns = patterns }
    }

    private func chooseSkippedFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose folders DriveIgnore should not scan"
        panel.prompt = "Leave Out"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = controller.accounts.first?.myDriveURL
        if panel.runModal() == .OK { controller.addSkippedFolders(panel.urls) }
    }
}

struct ActivityTab: View {
    let controller: ProtectionController

    var body: some View {
        VStack(alignment: .leading) {
            if controller.activity.isEmpty {
                Text("No activity yet.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(controller.activity) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(entry.date.formatted(date: .omitted, time: .standard))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text(entry.repoName).font(.system(size: 12, weight: .semibold))
                        Text(entry.message)
                            .font(.system(size: 12))
                            .foregroundStyle(entry.isError ? .red : .primary)
                            .textSelection(.enabled)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Clear") { controller.clearActivity() }.disabled(controller.activity.isEmpty)
            }
        }
        .padding()
    }
}
