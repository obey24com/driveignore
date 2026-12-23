# DriveIgnore: stop Google Drive from syncing git repos and node_modules on Mac

**Google Drive stuck syncing forever? DriveIgnore keeps your code folders on your Mac and out of Google Drive.**

DriveIgnore is a free, open-source macOS menu bar app that finds git repositories inside your Google Drive
folders and tells Google Drive for desktop to leave them alone. Your projects stay exactly where they are
and keep working normally. Drive simply stops uploading `.git`, `node_modules`, build output and `.env`
files, so it stops showing "Syncing 48,213 files" for hours.

**[Download DriveIgnore for Mac](https://github.com/obey24com/driveignore/releases/latest)** (free, for Apple silicon Macs with macOS 15 or newer, see the [easy install guide](#easy-install-no-coding-needed-about-2-minutes))

More about the app, with an example of each mode: [obey24.com/en/driveignore](https://obey24.com/en/driveignore)

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-black) ![Apple silicon](https://img.shields.io/badge/Apple%20silicon-arm64-black) ![Swift 6](https://img.shields.io/badge/Swift-6-orange) ![License: MIT](https://img.shields.io/badge/license-MIT-blue) ![No account needed](https://img.shields.io/badge/account-not%20needed-green)

---

## The problem

If you keep projects in Google Drive, you have probably seen:

- Google Drive **syncing forever** or **stuck on "Syncing…"** after `npm install`, `pnpm install` or `git clone`
- **Google Drive using high CPU** on a Mac while it uploads tens of thousands of tiny files
- **Corrupted git repositories**: `fatal: bad object`, broken refs or `index.lock` errors after Drive synced `.git` between two Macs
- `node_modules` eating your **Google Drive storage quota**
- `.env` files with API keys **uploaded to the cloud** by accident
- Searching for a **Google Drive exclude folder** or **ignore pattern** setting, and finding out there is none

Google Drive for desktop has no `.gitignore`-style exclude list. The usual workarounds are moving projects out
of Drive, symlinking `node_modules` elsewhere, or paying for a third-party sync client.

## The fix

macOS has a built-in way to tell any cloud sync app to skip a folder. DriveIgnore uses it for you,
automatically:

- **Finds your repositories.** Scans My Drive in every signed-in Google account for folders containing `.git`.
  Online-only folders are skipped, so scanning never downloads anything. A full scan takes about 2 seconds.
- **Catches new repositories instantly.** When you `git init` or `git clone` inside Google Drive, DriveIgnore
  keeps the new repository local within a fraction of a second, before Drive starts uploading it.
- **Asks before it removes anything.** Repositories that are already in Google Drive are only listed. You
  decide, one by one or all at once.
- **Lets you choose per repository:**

  | Mode | What Google Drive uploads |
  |---|---|
  | **Local only** | Nothing. The whole repository stays on this Mac. |
  | **Sync source only** | Your code, but not `.git`, anything in `.gitignore`, or your extra patterns (default: `node_modules`, `.env`, `.env.*`). |
  | **Sync everything** | The whole folder, as Drive normally does. |

- **Works for any folder,** not only repositories. Drop a folder onto the window, or use *Keep Folder Local…*
  in the menu bar.

No account, no cloud service, no telemetry. DriveIgnore never talks to the network.

## How it works

Google Drive for desktop on macOS is built on Apple's
[File Provider](https://developer.apple.com/documentation/fileprovider) framework. File Provider skips every
file or folder that carries the extended attribute `com.apple.fileprovider.ignore#P`. DriveIgnore sets and
removes that attribute. You could do the same by hand:

```bash
xattr -w 'com.apple.fileprovider.ignore#P' 1 ~/Library/CloudStorage/GoogleDrive-*/My\ Drive/my-project
```

Tested with Google Drive for desktop on macOS 26:

| Situation | Result |
|---|---|
| Folder flagged **before** Drive uploads it | Never reaches the cloud |
| Folder flagged **after** it was uploaded | Local files stay; the cloud copy moves to Drive's trash (restorable for 30 days) and disappears from your other devices |
| Online-only files inside a flagged folder | Downloaded first, nothing is lost |
| Flag removed | Drive uploads the folder again |

Because flagging an uploaded folder removes the Drive copy for everyone it is shared with, DriveIgnore always
asks first, and Shared drives are off by default.

## Install

### Easy install (no coding needed, about 2 minutes)

You need a Mac with Apple silicon (M1 or newer), macOS 15 Sequoia or newer, and
[Google Drive for desktop](https://www.google.com/drive/download/) installed and signed in.

**Step 1: Download.** Open the [latest release](https://github.com/obey24com/driveignore/releases/latest)
page. Under **Assets**, click **DriveIgnore.zip**. It lands in your Downloads folder.

**Step 2: Unzip.** Open your Downloads folder in Finder and double-click **DriveIgnore.zip**. A file called
**DriveIgnore** (with an app icon) appears next to it.

**Step 3: Move it to Applications.** Drag **DriveIgnore** onto **Applications** in the Finder sidebar.

**Step 4: Open it the first time.** Open **Applications** and double-click **DriveIgnore**. macOS shows a
message that it can't check the app for malicious software. This is normal for free apps that are not sold
through Apple. Click **Done** (not *Move to Bin*), then:

1. Click the Apple menu in the top-left corner and choose **System Settings**.
2. Click **Privacy & Security** in the sidebar.
3. Scroll all the way down. Next to *"DriveIgnore" was blocked*, click **Open Anyway**.
4. Enter your Mac password or use Touch ID, then click **Open Anyway** once more.

You only do this once. After that DriveIgnore opens like any other app.

**Step 5: Allow access to Google Drive.** macOS asks whether DriveIgnore may access files in Google Drive.
Click **Allow**. DriveIgnore needs this to see your Drive folders. It never uploads or sends anything.

**Step 6: Choose what stays local.** A window lists the code projects found in your Google Drive. Nothing has
been changed yet. Click **Keep All Local** to stop Drive syncing all of them, or pick an option for each one.

That's it. DriveIgnore now lives in the menu bar at the top of your screen (the small cloud icon). New
projects you create in Google Drive are kept local automatically. To start DriveIgnore every time you log in,
click the cloud icon, choose **Settings…** and turn on **Open DriveIgnore at login**.

**To uninstall:** click the cloud icon, click the power button to quit, then drag **DriveIgnore** from
Applications to the Bin. Folders you kept local stay local.

<details>
<summary>Shortcut for terminal users</summary>

After unzipping and moving the app to Applications, this removes the download warning instead of steps 4.1 to 4.4:

```bash
xattr -dr com.apple.quarantine /Applications/DriveIgnore.app
```

</details>

### Build from source

No warning appears when you build the app yourself. Requires an Apple silicon Mac, macOS 15 or later and Xcode or the Command Line
Tools (`xcode-select --install`).

```bash
git clone https://github.com/obey24com/driveignore.git
cd driveignore
./build-app.sh --install
```

This builds a release version, installs it to `/Applications` and opens it. Then continue with steps 5 and 6
of the easy install.

## Using DriveIgnore

- **Menu bar:** status, search and filter, a mode menu on every repository, *Show in Finder*,
  *Open in Terminal*, *Copy Path*, *Scan*, and *Keep Folder Local…*. Double-click a repository to open it in
  Finder.
- **Folders window:** the full list with badges (In Google Drive, Shared drive, Worktree, Added by hand),
  and drag and drop to keep any folder local.
- **Settings:**
  - Keep new repositories local automatically, and which mode to use
  - Notification when a new repository is kept local
  - Extra file and folder names to keep local in *Sync source only* mode (`*` and `?` allowed)
  - Folders to leave out of scans
  - Include Shared drives
  - Open at login
- **Activity:** a log of every change DriveIgnore made.

## FAQ

**Does this delete my files?**
No. Files on your Mac are never touched. When you keep a repository local that was already uploaded, Google
Drive moves its cloud copy to Drive's trash, where it stays restorable for 30 days.

**Will my repository still work with git, VS Code, Xcode and npm?**
Yes. Nothing is moved or renamed. The folder simply stops syncing.

**How do I start syncing a repository again?**
Choose *Sync everything* in its menu. DriveIgnore removes the flag and Drive uploads the folder.

**Does it work with Dropbox, OneDrive or iCloud Drive?**
The flag belongs to Apple's File Provider framework, which current Dropbox, OneDrive and iCloud Drive clients
also use, but DriveIgnore currently only looks inside Google Drive folders and is only tested with Google Drive.

**Does it work on Intel Macs?**
No. The download contains only an Apple silicon (arm64) build.

**Does it cover Desktop and Documents, or a mirrored My Drive?**
No. DriveIgnore looks in `~/Library/CloudStorage`, where Google Drive for desktop streams files. Desktop,
Documents and mirrored folders elsewhere on your Mac are not covered.

**What if I uninstall DriveIgnore?**
Folders you kept local stay local. To sync one again, remove the flag:
`xattr -d 'com.apple.fileprovider.ignore#P' <folder>`.

**Why not just move my projects out of Google Drive?**
That works too. DriveIgnore is for people who want their projects inside My Drive without Drive choking on
them.

## Develop

```bash
swift build        # debug build
swift test         # core test suite, uses real temporary git repositories
./build-app.sh     # app bundle in dist/ (BUNDLE_ID and VERSION can be overridden)
```

Layout:

- `Sources/DriveIgnoreCore`: the ignore flag, repository scanner, protection modes, Drive account detection
- `Sources/DriveIgnore`: SwiftUI menu bar app (controller, FSEvents watcher, settings)
- `Tests/DriveIgnoreCoreTests`: tests

Settings are stored in `~/Library/Application Support/DriveIgnore/config.json`.

Contributions are welcome: open an issue with your macOS and Google Drive for desktop versions, or send a pull
request with tests.

## License

[MIT](LICENSE). Free for personal and commercial use.

Google Drive is a trademark of Google LLC. DriveIgnore is an independent project and is not affiliated with or
endorsed by Google.

<!--
Keywords: google drive syncing forever, google drive stuck syncing mac, google drive exclude folder,
google drive ignore node_modules, google drive gitignore, stop google drive syncing folder,
google drive git repository corrupted, google drive high cpu mac, google drive for desktop exclude,
node_modules google drive, keep folder local google drive, file provider ignore, xattr fileprovider ignore
-->
