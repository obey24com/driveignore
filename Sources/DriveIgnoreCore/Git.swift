import Foundation

public enum Git {
    static let executable = URL(fileURLWithPath: "/usr/bin/git")

    /// Paths inside a repository that should stay off Drive when only the source code syncs:
    /// `.git` plus everything git ignores (node_modules, build output, .env files and so on).
    /// Ignored folders are returned once, not file by file. Paths are relative and have no trailing slash.
    public static func ignoredPaths(in repository: URL) throws -> [String] {
        let result = try ProcessRunner.run(executable, [
            "-C", repository.path,
            "ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory", "--no-empty-directory"
        ])
        guard result.status == 0 else {
            let message = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "DriveIgnore.Git", code: Int(result.status), userInfo: [
                NSLocalizedDescriptionKey: message.isEmpty ? "git exited with status \(result.status)" : message
            ])
        }
        var paths = [".git"]
        for entry in result.stdout.split(separator: 0) where !entry.isEmpty {
            var path = String(decoding: entry, as: UTF8.self)
            while path.hasSuffix("/") { path.removeLast() }
            if !path.isEmpty, path != ".git" { paths.append(path) }
        }
        return paths
    }
}

/// Runs a short-lived process and captures its output without risking a pipe deadlock.
enum ProcessRunner {
    struct Result {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    static func run(_ executable: URL, _ arguments: [String]) throws -> Result {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_OPTIONAL_LOCKS"] = "0" // never take index locks that could disturb the user's git
        environment["LC_ALL"] = "C"
        process.environment = environment

        // stdout is drained on this thread; stderr goes to a temporary file so no second
        // reader thread is needed (a GCD reader can starve when many callers block at once).
        let errorURL = FileManager.default.temporaryDirectory.appendingPathComponent("driveignore-\(UUID().uuidString).stderr")
        guard FileManager.default.createFile(atPath: errorURL.path, contents: nil),
              let errorHandle = try? FileHandle(forWritingTo: errorURL) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer {
            try? errorHandle.close()
            try? FileManager.default.removeItem(at: errorURL)
        }

        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errorHandle
        process.standardInput = FileHandle.nullDevice

        try process.run()
        // Close our copy of the write end so EOF arrives as soon as the child exits.
        try? outPipe.fileHandleForWriting.close()

        let output = outPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let errors = (try? Data(contentsOf: errorURL)) ?? Data()
        return Result(status: process.terminationStatus, stdout: output, stderr: errors)
    }
}
