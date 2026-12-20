import Darwin

/// The CLI's command line (contract section 11), shared by the app, which
/// builds it, and the supervisor, which spawns nothing else: exactly these
/// arguments after the binary path, then the build's pinned model. `--bare`
/// and `--fallback-model` never appear. `--strict-mcp-config` (Codex F0
/// answer 10) is passed with no `--mcp-config` at all, so no MCP server
/// configuration is read; `--mcp-config` never appears (its `'{}'` form is
/// fatal in 2.1.283).
public enum CLICommandLineRule {
    /// Every argument before the model value, in order.
    public static let fixedArguments = [
        "-p",
        "--safe-mode",
        "--restricted",
        "--disable-slash-commands",
        "--tools", "",
        "--strict-mcp-config",
        "--no-session-persistence",
        "--output-format", "stream-json",
        "--verbose",
        "--include-partial-messages",
        "--model"
    ]

    /// Section 5: every pin string is nonblank and at most 256 UTF-8 bytes.
    public static let maxModelBytes = 256

    /// The full argument list for `model`, valid or not; `isPinned` and the
    /// spawner refuse an invalid model.
    public static func arguments(model: String) -> [String] {
        fixedArguments + [model]
    }

    /// A model value the CLI can only read as a model: nonblank, at most
    /// 256 UTF-8 bytes, not starting with `-` (so it can never read as a
    /// flag), and without control characters.
    public static func isValidModel(_ model: String) -> Bool {
        guard !model.isEmpty, model.utf8.count <= maxModelBytes, !model.hasPrefix("-") else { return false }
        guard model.unicodeScalars.contains(where: { $0 != " " && $0 != "\t" }) else { return false }
        return !model.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || (0x80...0x9F).contains($0.value) }
    }

    /// True for exactly the pinned list with a valid model.
    public static func isPinned(_ arguments: [String]) -> Bool {
        arguments.count == fixedArguments.count + 1
            && Array(arguments.prefix(fixedArguments.count)) == fixedArguments
            && isValidModel(arguments[fixedArguments.count])
    }
}

/// The CLI's working folder (contract section 11): an empty folder owned by
/// this user with mode 0700. Checked on an open descriptor, so a path that
/// is renamed or replaced after a check cannot point the CLI elsewhere.
public enum WorkingFolderRule {
    /// True when `descriptor` is a directory owned by this user, with mode
    /// exactly 0700 and no entry but `.` and `..`. Anything unreadable is false.
    public static func isPrivateEmptyDirectory(_ descriptor: Int32) -> Bool {
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == getuid(),
              (info.st_mode & 0o7777) == 0o700 else { return false }
        // A copy for reading, so the caller's descriptor stays open.
        let copy = fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else { return false }
        guard let directory = fdopendir(copy) else {
            _ = close(copy)
            return false
        }
        defer { closedir(directory) }
        rewinddir(directory)
        while true {
            errno = 0
            guard let entry = readdir(directory) else { return errno == 0 }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: entry.pointee.d_name) { Array($0.prefix(length)) }
            if name != [0x2E], name != [0x2E, 0x2E] { return false }
        }
    }

    /// The same check on this process's current directory.
    public static func currentDirectoryIsPrivateEmpty() -> Bool {
        let descriptor = open(".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { _ = close(descriptor) }
        return isPrivateEmptyDirectory(descriptor)
    }
}

/// The macOS network block (the owner's D1 decision of October 29, 2026):
/// the system's `sandbox-exec` with a profile that allows everything, then
/// denies every network operation and the lookup of the system services that
/// would resolve a host name or fetch for a process. The Claude sign-in check
/// (`ClaudeNetworkBlock`) and the engine helper use this same text; a test
/// keeps the two equal.
public enum NetworkBlockRule {
    public static let toolPath = "/usr/bin/sandbox-exec"
    public static let deniedServices = ["com.apple.dnssd.service", "com.apple.nsurlsessiond", "com.apple.coreservices.launchservicesd"]
    public static let profile = "(version 1)(allow default)(deny network*)(deny mach-lookup "
        + deniedServices.map { "(global-name \"\($0)\")" }.joined(separator: " ") + ")"
}

/// The engine helper's command line (docs/plans/engine-join-runs.md,
/// "Revision, November 29"; docs/plans/engine-join-memory.md, Contract v2):
/// the supervisor's second and only other launch.
/// The binary is `NetworkBlockRule.toolPath`, and the arguments are either:
/// - Contract v1: `-p <profile> <node> <helper> --db <logbook> [--test-stop-answering]`
/// - Contract v2: `-p <profile> <node> <helper> --contract 2 --db <logbook> --vault <vault> --memory-db <memoryDb> --keys <test-keychain|memory> [--test-stop-answering]`
/// Every path is absolute; the helper ends in `.js` or `.mjs`.
public enum EngineHelperCommandLineRule {
    public static let testStopAnswering = "--test-stop-answering"
    /// Keys modes allowed by the supervisor in Contract v2 (never real `keychain` in Test).
    public static let allowedV2KeysModes = ["test-keychain", "memory"]

    public static func arguments(nodePath: String, helperPath: String, logbookPath: String,
                                 stopAnswering: Bool = false) -> [String] {
        ["-p", NetworkBlockRule.profile, nodePath, helperPath, "--db", logbookPath]
            + (stopAnswering ? [testStopAnswering] : [])
    }

    public static func argumentsV2(nodePath: String, helperPath: String, logbookPath: String,
                                   vaultDir: String, memoryDbPath: String, keysMode: String,
                                   stopAnswering: Bool = false) -> [String] {
        ["-p", NetworkBlockRule.profile, nodePath, helperPath,
         "--contract", "2", "--db", logbookPath,
         "--vault", vaultDir, "--memory-db", memoryDbPath,
         "--keys", keysMode]
            + (stopAnswering ? [testStopAnswering] : [])
    }

    public static func argumentsV3(nodePath: String, helperPath: String, logbookPath: String,
                                   vaultDir: String, memoryDbPath: String,
                                   decisionsDir: String, decisionsStorePath: String, snapshotsDir: String,
                                   keysMode: String, stopAnswering: Bool = false) -> [String] {
        ["-p", NetworkBlockRule.profile, nodePath, helperPath,
         "--contract", "3", "--db", logbookPath,
         "--vault", vaultDir, "--memory-db", memoryDbPath,
         "--decisions-dir", decisionsDir, "--decisions-store", decisionsStorePath,
         "--snapshots-dir", snapshotsDir, "--keys", keysMode]
            + (stopAnswering ? [testStopAnswering] : [])
    }

    public static func argumentsV4(nodePath: String, helperPath: String, logbookPath: String,
                                   vaultDir: String, memoryDbPath: String,
                                   decisionsDir: String, decisionsStorePath: String, snapshotsDir: String,
                                   roomsDir: String, keysMode: String, stopAnswering: Bool = false) -> [String] {
        ["-p", NetworkBlockRule.profile, nodePath, helperPath,
         "--contract", "4", "--db", logbookPath,
         "--vault", vaultDir, "--memory-db", memoryDbPath,
         "--decisions-dir", decisionsDir, "--decisions-store", decisionsStorePath,
         "--snapshots-dir", snapshotsDir, "--rooms-dir", roomsDir, "--keys", keysMode]
            + (stopAnswering ? [testStopAnswering] : [])
    }

    public static func argumentsV5(nodePath: String, helperPath: String, logbookPath: String,
                                   vaultDir: String, memoryDbPath: String,
                                   decisionsDir: String, decisionsStorePath: String, snapshotsDir: String,
                                   roomsDir: String, factoryDir: String, keysMode: String,
                                   stopAnswering: Bool = false) -> [String] {
        ["-p", NetworkBlockRule.profile, nodePath, helperPath,
         "--contract", "5", "--db", logbookPath,
         "--vault", vaultDir, "--memory-db", memoryDbPath,
         "--decisions-dir", decisionsDir, "--decisions-store", decisionsStorePath,
         "--snapshots-dir", snapshotsDir, "--rooms-dir", roomsDir,
         "--factory-dir", factoryDir, "--keys", keysMode]
            + (stopAnswering ? [testStopAnswering] : [])
    }

    /// An absolute path the helper's command line can only read as a path:
    /// starts with `/`, at most 1,024 UTF-8 bytes, no `..` component, and no
    /// control characters.
    public static func isValidPath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.utf8.count <= 1_024 else { return false }
        guard !path.split(separator: "/", omittingEmptySubsequences: false).contains("..") else { return false }
        return !path.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || (0x80...0x9F).contains($0.value) }
    }

    /// True for exactly the pinned binary and argument list (Contract v1, v2, v3, v4, or v5), with valid paths.
    public static func isPinned(binary: String, arguments: [String]) -> Bool {
        guard binary == NetworkBlockRule.toolPath, arguments.count >= 6 else { return false }
        guard arguments[0] == "-p", arguments[1] == NetworkBlockRule.profile else { return false }
        let node = arguments[2], helper = arguments[3]
        guard isValidPath(node), isValidPath(helper),
              helper.hasSuffix(".js") || helper.hasSuffix(".mjs") else { return false }

        if arguments.count == 6 || arguments.count == 7 {
            guard arguments[4] == "--db", isValidPath(arguments[5]) else { return false }
            return arguments.count == 6 || arguments[6] == testStopAnswering
        }
        if arguments.count == 14 || arguments.count == 15 {
            guard arguments[4] == "--contract", arguments[5] == "2",
                  arguments[6] == "--db", isValidPath(arguments[7]),
                  arguments[8] == "--vault", isValidPath(arguments[9]),
                  arguments[10] == "--memory-db", isValidPath(arguments[11]),
                  arguments[12] == "--keys", allowedV2KeysModes.contains(arguments[13]) else { return false }
            return arguments.count == 14 || arguments[14] == testStopAnswering
        }
        if arguments.count == 20 || arguments.count == 21 {
            guard arguments[4] == "--contract", arguments[5] == "3",
                  arguments[6] == "--db", isValidPath(arguments[7]),
                  arguments[8] == "--vault", isValidPath(arguments[9]),
                  arguments[10] == "--memory-db", isValidPath(arguments[11]),
                  arguments[12] == "--decisions-dir", isValidPath(arguments[13]),
                  arguments[14] == "--decisions-store", isValidPath(arguments[15]),
                  arguments[16] == "--snapshots-dir", isValidPath(arguments[17]),
                  arguments[18] == "--keys", allowedV2KeysModes.contains(arguments[19]) else { return false }
            return arguments.count == 20 || arguments[20] == testStopAnswering
        }
        if arguments.count == 22 || arguments.count == 23 {
            guard arguments[4] == "--contract", arguments[5] == "4",
                  arguments[6] == "--db", isValidPath(arguments[7]),
                  arguments[8] == "--vault", isValidPath(arguments[9]),
                  arguments[10] == "--memory-db", isValidPath(arguments[11]),
                  arguments[12] == "--decisions-dir", isValidPath(arguments[13]),
                  arguments[14] == "--decisions-store", isValidPath(arguments[15]),
                  arguments[16] == "--snapshots-dir", isValidPath(arguments[17]),
                  arguments[18] == "--rooms-dir", isValidPath(arguments[19]),
                  arguments[20] == "--keys", allowedV2KeysModes.contains(arguments[21]) else { return false }
            return arguments.count == 22 || arguments[22] == testStopAnswering
        }
        if arguments.count == 24 || arguments.count == 25 {
            guard arguments[4] == "--contract", arguments[5] == "5",
                  arguments[6] == "--db", isValidPath(arguments[7]),
                  arguments[8] == "--vault", isValidPath(arguments[9]),
                  arguments[10] == "--memory-db", isValidPath(arguments[11]),
                  arguments[12] == "--decisions-dir", isValidPath(arguments[13]),
                  arguments[14] == "--decisions-store", isValidPath(arguments[15]),
                  arguments[16] == "--snapshots-dir", isValidPath(arguments[17]),
                  arguments[18] == "--rooms-dir", isValidPath(arguments[19]),
                  arguments[20] == "--factory-dir", isValidPath(arguments[21]),
                  arguments[22] == "--keys", allowedV2KeysModes.contains(arguments[23]) else { return false }
            return arguments.count == 24 || arguments[24] == testStopAnswering
        }
        return false
    }
}
