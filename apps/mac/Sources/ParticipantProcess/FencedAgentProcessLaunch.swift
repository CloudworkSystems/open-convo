import CryptoKit
import Darwin
import Foundation
import MachO
import ParticipantSupervisorCore

// Fenced agent launch orchestration, installed tool runtime resolver,
// persisted per-provider host approvals, separate in-memory per-launch
// metered-route spend confirmation, concrete ParticipantSupervisor fenced
// spawner, and automatic 30-day snapshot pruning
// (docs/plans/engine-join-fence.md, PR 2b & Build Requirements #5, #6, #10, #12, #15).
//
// Leaves Claude Code's existing `PaidUsageConfirmationOwner` (section 17, "paid
// usage is off") completely separate and untouched, and leaves the real app
// completely untouched.

/// Isolated Contract v3 fence arguments passed to `engine-helper` in True Convo Test.
/// Nil keeps `engine-helper` on Contract v1 (Runs) or Contract v2 (Runs + Memory).
public struct EngineHelperFenceLaunch: Equatable, Sendable {
    public var decisionsDir: String
    public var decisionsStorePath: String
    public var snapshotsDir: String
    public var keysMode: String

    public init(decisionsDir: String,
                decisionsStorePath: String,
                snapshotsDir: String,
                keysMode: String = "test-keychain") {
        self.decisionsDir = decisionsDir
        self.decisionsStorePath = decisionsStorePath
        self.snapshotsDir = snapshotsDir
        self.keysMode = keysMode
    }
}

// MARK: - Requirement #10: Installed Tool Runtime Resolution

/// Resolves and validates the narrow runtime directories needed by an installed
/// CLI binary (for example, a Homebrew Node CLI's own Cellar/libexec folder)
/// without reopening all of `/opt/homebrew` or `/usr/local`, and refusing any
/// path inside real `~/.tca` or broad system/home roots.
public enum FencedToolRuntimeResolver {
    public enum ResolutionError: Error, Equatable, Sendable {
        case invalidBinaryPath
        case binaryNotExecutable
        case refusedRealTcaPath
        case broadRootRefused
    }

    public static func resolveRuntimeDirectories(forBinary binaryPath: String,
                                                 home: String = NSHomeDirectory(),
                                                 fileManager: FileManager = .default) throws -> [String] {
        guard EngineHelperCommandLineRule.isValidPath(binaryPath) else {
            throw ResolutionError.invalidBinaryPath
        }
        guard fileManager.isExecutableFile(atPath: binaryPath) else {
            throw ResolutionError.binaryNotExecutable
        }

        let canonicalHome = FencedPathCanonicalizer.resolveCanonical(home) ?? home
        let resolvedBinary = FencedPathCanonicalizer.resolveCanonical(binaryPath) ?? binaryPath

        if FencedPathCanonicalizer.overlapsRealTca(binaryPath, home: canonicalHome) ||
            FencedPathCanonicalizer.overlapsRealTca(resolvedBinary, home: canonicalHome) {
            throw ResolutionError.refusedRealTcaPath
        }

        let binURL = URL(fileURLWithPath: resolvedBinary)
        let binDir = binURL.deletingLastPathComponent().path
        var candidates: [String] = []

        // Allow ONLY the narrow package root (e.g. `/opt/homebrew/Cellar/<pkg>/<ver>`),
        // never the broad `/opt/homebrew`, `/opt/homebrew/Cellar`, or `/usr/local` root.
        let parentDir = binURL.deletingLastPathComponent().deletingLastPathComponent().path
        if isNarrowPackageRoot(parentDir, home: canonicalHome) {
            candidates.append(parentDir)
        } else if !FencedPathCanonicalizer.isBroadRoot(binDir, home: canonicalHome) {
            candidates.append(binDir)
        }

        if resolvedBinary.contains("/Cellar/") {
            let parts = resolvedBinary.split(separator: "/").map(String.init)
            if let cellarIdx = parts.firstIndex(of: "Cellar"), parts.count > cellarIdx + 2 {
                let pkgRoot = "/" + parts[0...(cellarIdx + 2)].joined(separator: "/")
                if !candidates.contains(pkgRoot) {
                    candidates.append(pkgRoot)
                }
            }
        }

        var validated: [String] = []
        for dir in candidates {
            guard let resolved = FencedPathCanonicalizer.resolveCanonical(dir),
                  EngineHelperCommandLineRule.isValidPath(resolved) else { continue }
            if FencedPathCanonicalizer.overlapsRealTca(resolved, home: canonicalHome) {
                throw ResolutionError.refusedRealTcaPath
            }
            if FencedPathCanonicalizer.isBroadRoot(resolved, home: canonicalHome) {
                throw ResolutionError.broadRootRefused
            }
            if !validated.contains(resolved) {
                validated.append(resolved)
            }
        }
        // Resolve transitive non-system Mach-O shared libraries (e.g. Homebrew node's
        // `/opt/homebrew/opt/libuv/lib/libuv.1.dylib` -> `/opt/homebrew/Cellar/libuv/<ver>`)
        // so dynamically linked Homebrew binaries/interpreters can load their own Cellar deps
        // without reopening broad `/opt/homebrew` or `/usr/local` roots.
        let linkedDirs = try resolveLinkedLibraryRuntimeDirectories(
            forBinary: resolvedBinary,
            home: canonicalHome,
            fileManager: fileManager
        )
        for dir in linkedDirs where !validated.contains(dir) {
            validated.append(dir)
        }
        return validated
    }

    /// Parses Mach-O `LC_LOAD_DYLIB` / `LC_LOAD_WEAK_DYLIB` / `LC_REEXPORT_DYLIB` / `LC_LAZY_LOAD_DYLIB`
    /// and `LC_RPATH` load commands transitively (BFS, capped at 128 images) to discover narrow
    /// Cellar/package directories for non-system shared libraries (skipping `/usr/lib/` and `/System/`).
    public static func resolveLinkedLibraryRuntimeDirectories(forBinary binaryPath: String,
                                                              home: String = NSHomeDirectory(),
                                                              fileManager: FileManager = .default) throws -> [String] {
        let canonicalHome = FencedPathCanonicalizer.resolveCanonical(home) ?? home
        guard let initialExec = FencedPathCanonicalizer.resolveCanonical(binaryPath) else {
            return []
        }
        let execDir = URL(fileURLWithPath: initialExec).deletingLastPathComponent().path
        var queue: [String] = [initialExec]
        var visited = Set<String>([FencedPathCanonicalizer.normalize(initialExec)])
        var runtimeRoots: [String] = []
        var seenRoots = Set<String>()
        let maxImages = 128

        while !queue.isEmpty, visited.count <= maxImages {
            let current = queue.removeFirst()
            let loaderDir = URL(fileURLWithPath: current).deletingLastPathComponent().path
            let (dylibRefs, rpaths) = parseMachOLoadCommands(atPath: current)
            guard !dylibRefs.isEmpty else { continue }

            for rawRef in dylibRefs {
                if rawRef.hasPrefix("/usr/lib/") || rawRef.hasPrefix("/System/") {
                    continue
                }
                let candidatePaths: [String]
                if rawRef.hasPrefix("@rpath/") {
                    let tail = String(rawRef.dropFirst("@rpath/".count))
                    candidatePaths = rpaths.map { rp -> String in
                        let expanded = expandMachOPathToken(rp, executableDir: execDir, loaderDir: loaderDir)
                        return URL(fileURLWithPath: expanded).appendingPathComponent(tail).path
                    }
                } else if rawRef.hasPrefix("@loader_path/") || rawRef.hasPrefix("@executable_path/") {
                    candidatePaths = [expandMachOPathToken(rawRef, executableDir: execDir, loaderDir: loaderDir)]
                } else if rawRef.hasPrefix("/") {
                    candidatePaths = [rawRef]
                } else {
                    continue
                }

                for candidate in candidatePaths {
                    guard fileManager.fileExists(atPath: candidate),
                          let resolvedLib = FencedPathCanonicalizer.resolveCanonical(candidate) else {
                        continue
                    }
                    if resolvedLib.hasPrefix("/usr/lib/") || resolvedLib.hasPrefix("/System/") {
                        break
                    }
                    if FencedPathCanonicalizer.overlapsRealTca(candidate, home: canonicalHome) ||
                        FencedPathCanonicalizer.overlapsRealTca(resolvedLib, home: canonicalHome) {
                        throw ResolutionError.refusedRealTcaPath
                    }
                    // Include narrow Homebrew `.../opt/<pkg>` symlink prefix when present so dyld
                    // can resolve the symlink under Seatbelt default-deny `file-read-data`, without
                    // ever opening broad `/opt/homebrew`, `/opt/homebrew/opt`, or `/usr/local/opt`.
                    if let optPkgRoot = narrowOptPackagePrefix(forRawPath: candidate, home: canonicalHome) {
                        if FencedPathCanonicalizer.overlapsRealTca(optPkgRoot, home: canonicalHome) {
                            throw ResolutionError.refusedRealTcaPath
                        }
                        if !FencedPathCanonicalizer.isBroadRoot(optPkgRoot, home: canonicalHome) {
                            let normOpt = FencedPathCanonicalizer.normalize(optPkgRoot)
                            if seenRoots.insert(normOpt).inserted {
                                runtimeRoots.append(optPkgRoot)
                            }
                        }
                        // Also allow the linked package's own `<prefix>/etc/<pkg>` config folder
                        // when present (e.g. `/opt/homebrew/etc/openssl@3/openssl.cnf`), never `<prefix>/etc`.
                        if let etcPkgDir = narrowEtcPackageDirectory(forOptPrefix: optPkgRoot, home: canonicalHome, fileManager: fileManager) {
                            let normEtc = FencedPathCanonicalizer.normalize(etcPkgDir)
                            if seenRoots.insert(normEtc).inserted {
                                runtimeRoots.append(etcPkgDir)
                            }
                        }
                    }
                    if let pkgRoot = narrowPackageRoot(forFile: resolvedLib, home: canonicalHome) {
                        if FencedPathCanonicalizer.overlapsRealTca(pkgRoot, home: canonicalHome) {
                            throw ResolutionError.refusedRealTcaPath
                        }
                        if !FencedPathCanonicalizer.isBroadRoot(pkgRoot, home: canonicalHome) {
                            let normRoot = FencedPathCanonicalizer.normalize(pkgRoot)
                            if seenRoots.insert(normRoot).inserted {
                                runtimeRoots.append(pkgRoot)
                            }
                        }
                    }
                    let normLib = FencedPathCanonicalizer.normalize(resolvedLib)
                    if visited.count < maxImages, visited.insert(normLib).inserted {
                        queue.append(resolvedLib)
                    }
                    break
                }
            }
        }
        return runtimeRoots
    }

    private static func expandMachOPathToken(_ path: String, executableDir: String, loaderDir: String) -> String {
        if path.hasPrefix("@loader_path") {
            return loaderDir + String(path.dropFirst("@loader_path".count))
        }
        if path.hasPrefix("@executable_path") {
            return executableDir + String(path.dropFirst("@executable_path".count))
        }
        return path
    }

    private static func narrowOptPackagePrefix(forRawPath rawPath: String, home: String) -> String? {
        guard rawPath.hasPrefix("/"), rawPath.contains("/opt/") else { return nil }
        let parts = rawPath.split(separator: "/").map(String.init)
        guard let optIdx = parts.lastIndex(of: "opt"), optIdx > 0, parts.count > optIdx + 1 else {
            return nil
        }
        // Require a prefix before `/opt/` (e.g. `/opt/homebrew/opt/<pkg>` or `/usr/local/opt/<pkg>`),
        // never top-level `/opt/<anything>`.
        let prefix = "/" + parts[0...(optIdx + 1)].joined(separator: "/")
        guard !FencedPathCanonicalizer.isBroadRoot(prefix, home: home) else { return nil }
        return prefix
    }

    private static func narrowEtcPackageDirectory(forOptPrefix optPrefix: String,
                                                  home: String,
                                                  fileManager: FileManager) -> String? {
        let parts = optPrefix.split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[parts.count - 2] == "opt" else { return nil }
        let pkgName = parts[parts.count - 1]
        guard !pkgName.isEmpty, pkgName != ".", pkgName != ".." else { return nil }
        let brewPrefix = "/" + parts[0..<(parts.count - 2)].joined(separator: "/")
        let candidate = "\(brewPrefix)/etc/\(pkgName)"
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: candidate, isDirectory: &isDir), isDir.boolValue,
              let canonical = FencedPathCanonicalizer.resolveCanonical(candidate),
              !FencedPathCanonicalizer.isBroadRoot(candidate, home: home),
              !FencedPathCanonicalizer.isBroadRoot(canonical, home: home),
              !FencedPathCanonicalizer.overlapsRealTca(candidate, home: home),
              !FencedPathCanonicalizer.overlapsRealTca(canonical, home: home) else {
            return nil
        }
        return canonical
    }

    private static func narrowPackageRoot(forFile resolvedFile: String, home: String) -> String? {
        if resolvedFile.contains("/Cellar/") {
            let parts = resolvedFile.split(separator: "/").map(String.init)
            if let cellarIdx = parts.firstIndex(of: "Cellar"), parts.count > cellarIdx + 2 {
                let pkgRoot = "/" + parts[0...(cellarIdx + 2)].joined(separator: "/")
                if !FencedPathCanonicalizer.isBroadRoot(pkgRoot, home: home) {
                    return pkgRoot
                }
            }
        }
        let fileURL = URL(fileURLWithPath: resolvedFile)
        let parentDir = fileURL.deletingLastPathComponent().deletingLastPathComponent().path
        if isNarrowPackageRoot(parentDir, home: home) {
            return parentDir
        }
        let dir = fileURL.deletingLastPathComponent().path
        if !FencedPathCanonicalizer.isBroadRoot(dir, home: home) {
            return dir
        }
        return nil
    }

    /// Pure-Swift Mach-O header parser reading only the header + load commands (up to 512 KiB)
    /// to extract linked dylib paths and `LC_RPATH` entries for the host architecture.
    private static func parseMachOLoadCommands(atPath path: String) -> (dylibs: [String], rpaths: [String]) {
        guard let fh = FileHandle(forReadingAtPath: path) else { return ([], []) }
        defer { try? fh.close() }
        guard let initial = try? fh.read(upToCount: 512 * 1024), initial.count >= MemoryLayout<mach_header_64>.size else {
            return ([], [])
        }
        func readUInt32(_ data: Data, at offset: Int) -> UInt32? {
            guard offset >= 0, offset + 4 <= data.count else { return nil }
            return data.withUnsafeBytes { raw in
                raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
            }
        }

        guard let magic = readUInt32(initial, at: 0) else { return ([], []) }
        var sliceOffset = 0
        var headerData = initial

        if magic == FAT_MAGIC || magic == FAT_CIGAM {
            let swap = (magic == FAT_CIGAM)
            guard let rawCount = readUInt32(initial, at: 4) else { return ([], []) }
            let nfat = Int(swap ? rawCount.byteSwapped : rawCount)
            guard nfat > 0, nfat <= 16 else { return ([], []) }
            #if arch(arm64)
            let desiredCpu = UInt32(bitPattern: CPU_TYPE_ARM64)
            #else
            let desiredCpu = UInt32(bitPattern: CPU_TYPE_X86_64)
            #endif
            var chosenOffset: Int?
            for idx in 0..<nfat {
                let entryOff = 8 + idx * 20
                guard let rawCpu = readUInt32(initial, at: entryOff),
                      let rawSliceOff = readUInt32(initial, at: entryOff + 8) else { break }
                let cpu = swap ? rawCpu.byteSwapped : rawCpu
                let off = Int(swap ? rawSliceOff.byteSwapped : rawSliceOff)
                if cpu == desiredCpu {
                    chosenOffset = off
                    break
                }
                if chosenOffset == nil { chosenOffset = off }
            }
            guard let off = chosenOffset, off >= 0 else { return ([], []) }
            if off + 512 * 1024 <= initial.count {
                sliceOffset = off
            } else {
                do {
                    try fh.seek(toOffset: UInt64(off))
                    guard let slice = try fh.read(upToCount: 512 * 1024) else { return ([], []) }
                    headerData = slice
                    sliceOffset = 0
                } catch {
                    return ([], [])
                }
            }
        }

        guard let sliceMagic = readUInt32(headerData, at: sliceOffset),
              sliceMagic == MH_MAGIC_64,
              let ncmds = readUInt32(headerData, at: sliceOffset + 16),
              let sizeofcmds = readUInt32(headerData, at: sliceOffset + 20) else {
            return ([], [])
        }
        let headerSize = MemoryLayout<mach_header_64>.size
        let commandsEnd = min(headerData.count, sliceOffset + headerSize + Int(sizeofcmds))
        var cursor = sliceOffset + headerSize
        var dylibs: [String] = []
        var rpaths: [String] = []

        for _ in 0..<min(Int(ncmds), 4096) {
            guard cursor + 8 <= commandsEnd,
                  let cmd = readUInt32(headerData, at: cursor),
                  let cmdsize = readUInt32(headerData, at: cursor + 4),
                  cmdsize >= 8,
                  cursor + Int(cmdsize) <= commandsEnd else {
                break
            }
            let cmdEnd = cursor + Int(cmdsize)
            if cmd == UInt32(LC_LOAD_DYLIB) || cmd == UInt32(LC_LOAD_WEAK_DYLIB)
                || cmd == UInt32(LC_REEXPORT_DYLIB) || cmd == UInt32(LC_LAZY_LOAD_DYLIB) {
                if let nameOffset = readUInt32(headerData, at: cursor + 8),
                   Int(nameOffset) >= 12,
                   cursor + Int(nameOffset) < cmdEnd {
                    let strStart = cursor + Int(nameOffset)
                    let bytes = headerData[strStart..<cmdEnd]
                    let endIdx = bytes.firstIndex(of: 0) ?? cmdEnd
                    if let s = String(data: headerData[strStart..<endIdx], encoding: .utf8), !s.isEmpty {
                        dylibs.append(s)
                    }
                }
            } else if cmd == UInt32(LC_RPATH) {
                if let pathOffset = readUInt32(headerData, at: cursor + 8),
                   Int(pathOffset) >= 12,
                   cursor + Int(pathOffset) < cmdEnd {
                    let strStart = cursor + Int(pathOffset)
                    let bytes = headerData[strStart..<cmdEnd]
                    let endIdx = bytes.firstIndex(of: 0) ?? cmdEnd
                    if let s = String(data: headerData[strStart..<endIdx], encoding: .utf8), !s.isEmpty {
                        rpaths.append(s)
                    }
                }
            }
            cursor = cmdEnd
        }
        return (dylibs, rpaths)
    }

    public struct InterpreterResolution: Equatable, Sendable {
        public var runtimeDirs: [String]
        public var pathDirs: [String]

        public init(runtimeDirs: [String] = [], pathDirs: [String] = []) {
            self.runtimeDirs = runtimeDirs
            self.pathDirs = pathDirs
        }
    }

    private static let systemBinDirs: Set<String> = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    /// Inspects a script binary's `#!` shebang (for example `#!/usr/bin/env node` on Homebrew/npm CLIs)
    /// and resolves the narrow interpreter runtime directory (e.g. `/opt/homebrew/Cellar/node/22.x`)
    /// plus its narrow `bin` directory so `env` can find the interpreter inside the sandbox without
    /// reopening broad `/opt/homebrew` or `/usr/local` roots.
    public static func resolveShebangInterpreter(forBinary binaryPath: String,
                                                 inheritedEnvironment: [String] = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" },
                                                 home: String = NSHomeDirectory(),
                                                 fileManager: FileManager = .default) throws -> InterpreterResolution {
        guard EngineHelperCommandLineRule.isValidPath(binaryPath),
              fileManager.isExecutableFile(atPath: binaryPath) else {
            return InterpreterResolution()
        }
        let canonicalHome = FencedPathCanonicalizer.resolveCanonical(home) ?? home
        let resolvedBinary = FencedPathCanonicalizer.resolveCanonical(binaryPath) ?? binaryPath
        guard let handle = FileHandle(forReadingAtPath: resolvedBinary) else {
            return InterpreterResolution()
        }
        defer { try? handle.close() }
        let prefixData = (try? handle.read(upToCount: 256)) ?? Data()
        guard prefixData.count >= 3,
              prefixData[0] == 0x23, // '#'
              prefixData[1] == 0x21 else { // '!'
            return InterpreterResolution()
        }
        let lineBytes: Data
        if let nl = prefixData.firstIndex(of: 0x0A) {
            lineBytes = prefixData[prefixData.startIndex..<nl]
        } else {
            lineBytes = prefixData
        }
        guard let rawLine = String(data: lineBytes, encoding: .utf8) else {
            return InterpreterResolution()
        }
        let shebangBody = rawLine.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = shebangBody.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let first = tokens.first, !first.isEmpty else {
            return InterpreterResolution()
        }

        let locatedInterpreter: String?
        let needsEnvPathDir: Bool
        if first == "/usr/bin/env" || first == "/bin/env" {
            needsEnvPathDir = true
            var argIdx = 1
            while argIdx < tokens.count, tokens[argIdx].hasPrefix("-") {
                argIdx += 1
            }
            guard argIdx < tokens.count else { return InterpreterResolution() }
            let interpName = tokens[argIdx]
            // Accept only a plain executable basename (no path separators or control chars).
            guard !interpName.isEmpty,
                  !interpName.contains("/"),
                  !interpName.contains("\u{0}"),
                  interpName != ".", interpName != ".." else {
                return InterpreterResolution()
            }
            var searchDirs: [String] = []
            for entry in inheritedEnvironment {
                if entry.hasPrefix("PATH=") {
                    searchDirs.append(contentsOf: entry.dropFirst(5).split(separator: ":").map(String.init))
                    break
                }
            }
            for fallback in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"] where !searchDirs.contains(fallback) {
                searchDirs.append(fallback)
            }
            var found: String? = nil
            for dir in searchDirs where dir.hasPrefix("/") {
                let candidate = URL(fileURLWithPath: dir).appendingPathComponent(interpName).path
                if fileManager.isExecutableFile(atPath: candidate) {
                    found = candidate
                    break
                }
            }
            locatedInterpreter = found
        } else if first.hasPrefix("/") {
            needsEnvPathDir = false
            locatedInterpreter = fileManager.isExecutableFile(atPath: first) ? first : nil
        } else {
            return InterpreterResolution()
        }

        guard let interpreterPath = locatedInterpreter,
              let resolvedInterp = FencedPathCanonicalizer.resolveCanonical(interpreterPath) else {
            return InterpreterResolution()
        }
        let interpBinDir = URL(fileURLWithPath: resolvedInterp).deletingLastPathComponent().path
        let normBinDir = FencedPathCanonicalizer.normalize(interpBinDir)
        if systemBinDirs.contains(normBinDir) {
            return InterpreterResolution()
        }

        let runtimeDirs = try resolveRuntimeDirectories(forBinary: resolvedInterp, home: canonicalHome, fileManager: fileManager)
        var pathDirs: [String] = []
        if needsEnvPathDir, FencedAgentEnvironmentRule.isSafeExtraPathDir(interpBinDir, realHome: canonicalHome) {
            pathDirs.append(interpBinDir)
        }
        return InterpreterResolution(runtimeDirs: runtimeDirs, pathDirs: pathDirs)
    }

    private static func isNarrowPackageRoot(_ path: String, home: String) -> Bool {
        let norm = FencedPathCanonicalizer.normalize(path)
        guard !FencedPathCanonicalizer.isBroadRoot(path, home: home) else { return false }
        return norm.contains("/cellar/") || norm.contains("/node_modules/") || norm.contains("/libexec/")
    }
}

// MARK: - Persisted Per-Provider Host Approvals (Distinct From Spend Consent)

public struct ProviderHostApprovalRecord: Codable, Equatable, Sendable {
    public var providerId: String
    public var host: String
    public var approvedAt: Date

    public init(providerId: String, host: String, approvedAt: Date) {
        self.providerId = providerId
        self.host = host
        self.approvedAt = approvedAt
    }
}

/// Persisted one-time per-provider host approvals (survives relaunches in an
/// isolated 0600 store file). Fail-closed against symlinked stores and corrupt
/// JSON (never silently overwrites a damaged file, zero 0644 temp-file window,
/// and never mutates in-memory state if persistence fails).
public final class ProviderHostApprovalStore: @unchecked Sendable {
    public enum StoreError: Error, Equatable, Sendable {
        case invalidInput
        case symlinkStoreRefused
        case corruptStoreRefused
        case writeFailed(Int32)
    }

    private let fileURL: URL
    private let lock = NSLock()
    private var records: [String: ProviderHostApprovalRecord] = [:]
    private var unreadableCorruptFile = false

    public init(fileURL: URL) {
        self.fileURL = fileURL
        let loaded = Self.load(from: fileURL)
        self.records = loaded.records
        self.unreadableCorruptFile = loaded.unreadable
    }

    public var isUnreadable: Bool {
        lock.lock(); defer { lock.unlock() }
        return unreadableCorruptFile
    }

    public func isApproved(providerId: String, host: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !unreadableCorruptFile else { return false }
        return records[Self.key(providerId: providerId, host: host)] != nil
    }

    public func approval(providerId: String, host: String) -> ProviderHostApprovalRecord? {
        lock.lock(); defer { lock.unlock() }
        guard !unreadableCorruptFile else { return nil }
        return records[Self.key(providerId: providerId, host: host)]
    }

    public func approvedHosts(for providerId: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard !unreadableCorruptFile else { return [] }
        let norm = providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return records.values
            .filter { $0.providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == norm }
            .map(\.host)
            .sorted()
    }

    @discardableResult
    public func approve(providerId: String, host: String, at date: Date = Date()) throws -> ProviderHostApprovalRecord {
        let cleanProvider = providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanProvider.isEmpty, !cleanHost.isEmpty else {
            throw StoreError.invalidInput
        }
        let record = ProviderHostApprovalRecord(providerId: cleanProvider, host: cleanHost, approvedAt: date)
        lock.lock()
        defer { lock.unlock() }
        guard !unreadableCorruptFile else { throw StoreError.corruptStoreRefused }
        var candidate = records
        candidate[Self.key(providerId: cleanProvider, host: cleanHost)] = record
        try persistLocked(candidate)
        records = candidate
        return record
    }

    public func withdraw(providerId: String, host: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !unreadableCorruptFile else { throw StoreError.corruptStoreRefused }
        var candidate = records
        candidate.removeValue(forKey: Self.key(providerId: providerId, host: host))
        try persistLocked(candidate)
        records = candidate
    }

    private static func key(providerId: String, host: String) -> String {
        let p = providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(p)::\(h)"
    }

    private static func isLeafSymlink(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFLNK
    }

    private static func load(from url: URL) -> (records: [String: ProviderHostApprovalRecord], unreadable: Bool) {
        if isLeafSymlink(url.path) {
            return ([:], true)
        }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return ([:], false) }
            return ([:], true)
        }
        defer { _ = close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            return ([:], true)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = handle.readDataToEndOfFile()
        guard let decoded = try? JSONDecoder().decode([ProviderHostApprovalRecord].self, from: data) else {
            return ([:], true)
        }
        var map: [String: ProviderHostApprovalRecord] = [:]
        for rec in decoded {
            map[Self.key(providerId: rec.providerId, host: rec.host)] = rec
        }
        return (map, false)
    }

    private func persistLocked(_ nextRecords: [String: ProviderHostApprovalRecord]) throws {
        if Self.isLeafSymlink(fileURL.path) {
            throw StoreError.symlinkStoreRefused
        }
        let parent = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let sorted = nextRecords.values.sorted {
            ($0.providerId, $0.host) < ($1.providerId, $1.host)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(sorted)

        let tempURL = parent.appendingPathComponent(".tmp-\(UUID().uuidString).json")
        let fd = open(tempURL.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StoreError.writeFailed(errno) }

        var writeErr: Int32 = 0
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            while written < rawBuf.count {
                let n = write(fd, base + written, rawBuf.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    writeErr = errno
                    break
                }
            }
        }
        if writeErr == 0 {
            _ = fsync(fd)
        }
        _ = close(fd)

        if writeErr != 0 {
            _ = unlink(tempURL.path)
            throw StoreError.writeFailed(writeErr)
        }
        if Self.isLeafSymlink(fileURL.path) {
            _ = unlink(tempURL.path)
            throw StoreError.symlinkStoreRefused
        }
        if rename(tempURL.path, fileURL.path) != 0 {
            let err = errno
            _ = unlink(tempURL.path)
            throw StoreError.writeFailed(err)
        }
    }
}

// MARK: - Requirement #15: Separate In-Memory Per-Launch Metered-Route Spend Confirmation

public struct MeteredRouteIdentifier: Hashable, Equatable, Sendable {
    public var providerId: String
    public var chargeableRoute: String

    public init(providerId: String, chargeableRoute: String) {
        self.providerId = providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.chargeableRoute = chargeableRoute.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

public struct MeteredRouteSpendConfirmation: Equatable, Sendable {
    public let route: MeteredRouteIdentifier
    public let confirmedAt: Date
    public let automaticFallbackAllowed: Bool

    fileprivate init(route: MeteredRouteIdentifier, confirmedAt: Date) {
        self.route = route
        self.confirmedAt = confirmedAt
        self.automaticFallbackAllowed = false
    }
}

/// Strictly **in-memory per-launch** spend consent for metered/chargeable cloud routes
/// (e.g. metered Gemini or Muse keys).
///
/// - Completely separate from Claude's section 17 `PaidUsageConfirmationOwner` ("paid usage
///   is off" verification): an active Claude confirmation NEVER satisfies a metered route.
/// - Never persisted to disk, UserDefaults, or Keychain (cleared automatically on relaunch).
/// - Revoked immediately on macOS lock, sleep, screens-sleep, session-resign, and logout/power-off
///   via the same `PaidUsageEndSignals` notification names.
/// - Never fires or succeeds on an automatic fallback (`isAutomaticFallback == true` is always refused).
public final class MeteredRouteSpendConfirmationOwner: @unchecked Sendable {
    private let lock = NSLock()
    private var activeConfirmations: [MeteredRouteIdentifier: MeteredRouteSpendConfirmation] = [:]
    private let distributedCenter: NotificationCenter
    private let workspaceCenter: NotificationCenter
    private var tokens: [NSObjectProtocol] = []
    private var relay: Relay?
    private var observing = false

    /// `workspaceCenter` is required (pass `NSWorkspace.shared.notificationCenter` in the app)
    /// so an isolated default center can never silently swallow lock/sleep/logout signals.
    public init(distributedCenter: NotificationCenter = DistributedNotificationCenter.default(),
                workspaceCenter: NotificationCenter) {
        self.distributedCenter = distributedCenter
        self.workspaceCenter = workspaceCenter
    }

    deinit {
        stopEndSignals()
    }

    public func startEndSignals() {
        lock.lock(); defer { lock.unlock() }
        guard !observing else { return }
        observing = true
        let relay = Relay { [weak self] in self?.revokeAll(reason: .lock) }
        if let distributed = distributedCenter as? DistributedNotificationCenter {
            distributed.addObserver(relay, selector: #selector(Relay.fire(_:)),
                                    name: PaidUsageEndSignals.screenLocked, object: nil,
                                    suspensionBehavior: .deliverImmediately)
        } else {
            distributedCenter.addObserver(relay, selector: #selector(Relay.fire(_:)),
                                          name: PaidUsageEndSignals.screenLocked, object: nil)
        }
        self.relay = relay
        for (name, end) in PaidUsageEndSignals.workspaceEnds {
            tokens.append(workspaceCenter.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.revokeAll(reason: end)
            })
        }
    }

    public func stopEndSignals() {
        lock.lock()
        let relay = self.relay
        let tokens = self.tokens
        self.relay = nil
        self.tokens = []
        observing = false
        lock.unlock()
        for token in tokens { workspaceCenter.removeObserver(token) }
        if let relay { distributedCenter.removeObserver(relay) }
    }

    @discardableResult
    public func confirmExplicitly(providerId: String,
                                  chargeableRoute: String,
                                  isAutomaticFallback: Bool = false,
                                  at date: Date = Date()) -> MeteredRouteSpendConfirmation? {
        guard !isAutomaticFallback else { return nil }
        let route = MeteredRouteIdentifier(providerId: providerId, chargeableRoute: chargeableRoute)
        guard !route.providerId.isEmpty, !route.chargeableRoute.isEmpty else { return nil }
        let record = MeteredRouteSpendConfirmation(route: route, confirmedAt: date)
        lock.lock(); defer { lock.unlock() }
        activeConfirmations[route] = record
        return record
    }

    public func isConfirmed(providerId: String,
                            chargeableRoute: String,
                            isAutomaticFallback: Bool = false) -> Bool {
        guard !isAutomaticFallback else { return false }
        let route = MeteredRouteIdentifier(providerId: providerId, chargeableRoute: chargeableRoute)
        guard !route.providerId.isEmpty, !route.chargeableRoute.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        return activeConfirmations[route] != nil
    }

    public func revoke(providerId: String, chargeableRoute: String) {
        let route = MeteredRouteIdentifier(providerId: providerId, chargeableRoute: chargeableRoute)
        lock.lock(); defer { lock.unlock() }
        activeConfirmations.removeValue(forKey: route)
    }

    public func revokeAll(reason: ParticipantConfirmationEnd) {
        _ = reason
        lock.lock(); defer { lock.unlock() }
        activeConfirmations.removeAll()
    }

    private final class Relay: NSObject {
        let action: @Sendable () -> Void
        init(_ action: @escaping @Sendable () -> Void) { self.action = action }
        @objc func fire(_ notification: Notification) { action() }
    }
}

// MARK: - Fenced Agent Process Launch & Lifecycle Orchestrator

public enum FencedAgentWorkerKind: Equatable, Sendable {
    /// Any real provider CLI worker (e.g. "claude", "codex", "gemini", "muse").
    /// Unfenced override is ALWAYS refused before spawn in True Convo Test.
    case realProvider(id: String)
    /// Closed allowlist of direct non-shell offline test runners (`swift-test`, `node-test`, `pytest`).
    /// Unfenced override and any non-`none` network setting are ALWAYS refused before spawn.
    case registeredTestRunner(id: String)
    /// Isolated simulated/fake worker for Test-mode unfenced override proof only.
    case simulatedTestWorker

    public static let allowedTestRunnerIds: Set<String> = ["swift-test", "node-test", "pytest"]

    var providerIdForGates: String {
        switch self {
        case .realProvider(let id): return id
        case .registeredTestRunner(let id): return "runner:\(id)"
        case .simulatedTestWorker: return "simulated-test"
        }
    }
}

/// Single-attempt spend authorization binding one build phase attempt to one provider,
/// route, and call ceiling (docs/plans/engine-join-factory.md). Never reused across phases.
public struct FactoryPhaseSpendAuthorization: Equatable, Sendable {
    public let authorizationId: String
    public let jobId: String
    public let phase: String
    public let attempt: Int
    public let providerId: String
    public let chargeableRoute: String
    public let callCeiling: Int

    public init(authorizationId: String,
                jobId: String,
                phase: String,
                attempt: Int,
                providerId: String,
                chargeableRoute: String,
                callCeiling: Int) {
        self.authorizationId = authorizationId
        self.jobId = jobId
        self.phase = phase
        self.attempt = attempt
        self.providerId = providerId
        self.chargeableRoute = chargeableRoute
        self.callCeiling = callCeiling
    }
}

/// In-memory single-use registry ensuring each `FactoryPhaseSpendAuthorization` can authorize
/// at most one phase launch and is cleared on sleep, lock, or teardown.
public actor FactoryPhaseSpendRegistry {
    private var authorized: [String: FactoryPhaseSpendAuthorization] = [:]
    private var consumed: Set<String> = []

    public init() {}

    @discardableResult
    public func register(_ authorization: FactoryPhaseSpendAuthorization) -> Bool {
        guard !authorization.authorizationId.isEmpty,
              authorization.callCeiling >= 1,
              !consumed.contains(authorization.authorizationId),
              authorized[authorization.authorizationId] == nil else {
            return false
        }
        authorized[authorization.authorizationId] = authorization
        return true
    }

    public func consume(_ authorization: FactoryPhaseSpendAuthorization,
                        providerId: String,
                        chargeableRoute: String?) throws {
        let id = authorization.authorizationId
        if consumed.contains(id) {
            throw FencedAgentLaunchError.factoryPhaseSpendAlreadyConsumed
        }
        guard let registered = authorized[id],
              registered == authorization,
              registered.callCeiling >= 1,
              registered.providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                == providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            throw FencedAgentLaunchError.factoryPhaseSpendNotAuthorized
        }
        if let chargeableRoute {
            guard registered.chargeableRoute.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                == chargeableRoute.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
                throw FencedAgentLaunchError.factoryPhaseSpendNotAuthorized
            }
        }
        authorized.removeValue(forKey: id)
        consumed.insert(id)
    }

    public func revokeAll() {
        authorized.removeAll()
    }

    public func revoke(jobId: String) {
        authorized = authorized.filter { $0.value.jobId != jobId }
    }
}

public struct FencedAgentUnfencedOverrideApproval: Equatable, Sendable {
    public var decisionId: String
    public var actionId: String
    public var digest: String

    public init(decisionId: String, actionId: String, digest: String) {
        self.decisionId = decisionId
        self.actionId = actionId
        self.digest = digest
    }
}

public struct FencedAgentJobRequest: Equatable, Sendable {
    public var jobId: String
    public var workerKind: FencedAgentWorkerKind
    public var workerBinary: String
    public var workerArguments: [String]
    public var workDir: String
    public var readOnly: [String]
    public var toolHome: String?
    public var providerHost: String?
    public var meteredChargeableRoute: String?
    public var isAutomaticFallback: Bool
    public var network: String
    public var proxyPorts: [Int]
    public var denySubprocessExec: Bool
    public var allowedExecBinary: String?
    public var unfencedOverride: FencedAgentUnfencedOverrideApproval?
    public var writable: Bool
    /// Bytes written to the worker's stdin before closing it cleanly (EOF).
    public var stdinData: Data
    /// Optional bounded stdout capture cap (in bytes). Nil preserves unlimited/default spawner behavior
    /// for non-room build/test workers; room turns set e.g. `256 * 1024` to enforce reply bounds.
    public var maxCapturedStdoutBytes: Int?
    /// Optional streaming UTF-16 code-unit cap (e.g. `20_000` for rooms) enforced as output arrives,
    /// terminating the worker process group immediately once exceeded while keeping `maxCapturedStdoutBytes`
    /// as a separate byte safeguard.
    public var maxCapturedStdoutUTF16Units: Int?
    /// Optional loopback-only provider base URL overrides (e.g. `ANTHROPIC_BASE_URL`, `OPENAI_BASE_URL`)
    /// validated by `FencedAgentEnvironmentRule.build`.
    public var baseURLOverrides: [String: String]
    /// Optional `tca-placeholder-*` key bindings validated by `FencedAgentEnvironmentRule.build`.
    public var placeholderBindings: [String: String]
    /// Optional single-attempt spend authorization required for factory build/check phases.
    public var factoryPhaseSpend: FactoryPhaseSpendAuthorization?
    /// Optional runner-specific environment allowlist (only `PYTHONDONTWRITEBYTECODE=1` for registered test runners).
    public var runnerEnvironment: [String: String]
    /// Optional callback invoked when `ParticipantSupervisor` discovers the worker PGID.
    public var onWorkerPgidDiscovered: (@Sendable (Int32) async -> Void)?

    public static func == (lhs: FencedAgentJobRequest, rhs: FencedAgentJobRequest) -> Bool {
        lhs.jobId == rhs.jobId
            && lhs.workerKind == rhs.workerKind
            && lhs.workerBinary == rhs.workerBinary
            && lhs.workerArguments == rhs.workerArguments
            && lhs.workDir == rhs.workDir
            && lhs.readOnly == rhs.readOnly
            && lhs.toolHome == rhs.toolHome
            && lhs.providerHost == rhs.providerHost
            && lhs.meteredChargeableRoute == rhs.meteredChargeableRoute
            && lhs.isAutomaticFallback == rhs.isAutomaticFallback
            && lhs.network == rhs.network
            && lhs.proxyPorts == rhs.proxyPorts
            && lhs.denySubprocessExec == rhs.denySubprocessExec
            && lhs.allowedExecBinary == rhs.allowedExecBinary
            && lhs.unfencedOverride == rhs.unfencedOverride
            && lhs.writable == rhs.writable
            && lhs.stdinData == rhs.stdinData
            && lhs.maxCapturedStdoutBytes == rhs.maxCapturedStdoutBytes
            && lhs.maxCapturedStdoutUTF16Units == rhs.maxCapturedStdoutUTF16Units
            && lhs.baseURLOverrides == rhs.baseURLOverrides
            && lhs.placeholderBindings == rhs.placeholderBindings
            && lhs.factoryPhaseSpend == rhs.factoryPhaseSpend
            && lhs.runnerEnvironment == rhs.runnerEnvironment
    }

    public init(jobId: String,
                workerKind: FencedAgentWorkerKind,
                workerBinary: String,
                workerArguments: [String] = [],
                workDir: String,
                readOnly: [String] = [],
                toolHome: String? = nil,
                providerHost: String? = nil,
                meteredChargeableRoute: String? = nil,
                isAutomaticFallback: Bool = false,
                network: String = "proxy",
                proxyPorts: [Int] = [],
                denySubprocessExec: Bool = false,
                allowedExecBinary: String? = nil,
                unfencedOverride: FencedAgentUnfencedOverrideApproval? = nil,
                writable: Bool = true,
                stdinData: Data = Data(),
                maxCapturedStdoutBytes: Int? = nil,
                maxCapturedStdoutUTF16Units: Int? = nil,
                baseURLOverrides: [String: String] = [:],
                placeholderBindings: [String: String] = [:],
                factoryPhaseSpend: FactoryPhaseSpendAuthorization? = nil,
                runnerEnvironment: [String: String] = [:],
                onWorkerPgidDiscovered: (@Sendable (Int32) async -> Void)? = nil) {
        self.jobId = jobId
        self.workerKind = workerKind
        self.workerBinary = workerBinary
        self.workerArguments = workerArguments
        self.workDir = workDir
        self.readOnly = readOnly
        self.toolHome = toolHome
        self.providerHost = providerHost
        self.meteredChargeableRoute = meteredChargeableRoute
        self.isAutomaticFallback = isAutomaticFallback
        self.network = network
        self.proxyPorts = proxyPorts
        self.denySubprocessExec = denySubprocessExec
        self.allowedExecBinary = allowedExecBinary
        self.unfencedOverride = unfencedOverride
        self.writable = writable
        self.stdinData = stdinData
        self.maxCapturedStdoutBytes = maxCapturedStdoutBytes
        self.maxCapturedStdoutUTF16Units = maxCapturedStdoutUTF16Units
        self.baseURLOverrides = baseURLOverrides
        self.placeholderBindings = placeholderBindings
        self.factoryPhaseSpend = factoryPhaseSpend
        self.runnerEnvironment = runnerEnvironment
        self.onWorkerPgidDiscovered = onWorkerPgidDiscovered
    }
}

public enum FencedAgentLaunchError: Error, Equatable, Sendable {
    /// Requirement #5: Real provider workers are refused unfenced override before spawn.
    case realProviderUnfencedOverrideRefused(providerId: String)
    case invalidRequestPath(String)
    case toolRuntimeResolutionFailed(String)
    case providerHostNotApproved(providerId: String, host: String)
    case meteredSpendNotConfirmed(providerId: String, route: String)
    case automaticFallbackSpendRefused(providerId: String, route: String)
    case unfencedClaimFailed(String)
    case workspaceBusy(String)
    case snapshotCreateFailed(String)
    case profilePlanFailed(String)
    case profileMismatch(String)
    case sbplValidationFailed(FencedSeatbeltError)
    case commandLinePinFailed
    case environmentBuildFailed
    case spawnFailed(String)
    /// Requirement #6: Worker process group did not clear before lock release.
    case processGroupUncleared(jobId: String)
    /// F5: Production `SupervisedFencedAgentSpawner` never runs unfenced jobs; refuse BEFORE claiming approval.
    case unfencedSpawnerUnsupported
    /// F3: A read-only job (`writable: false`) must place its project in `readOnly` outside scratch `workDir`.
    case readOnlyJobRequiresDisjointReadOnlyFolder
    /// Slice 6: Only `swift-test`, `node-test`, and `pytest` are permitted registered test runners.
    case unsupportedTestRunner(id: String)
    /// Slice 6: Registered test runners must stay strictly offline with zero proxy/env credentials.
    case registeredTestRunnerRequiresOfflineNetwork
    /// Slice 6: Single-attempt factory phase spend authorization is missing, mismatched, or revoked.
    case factoryPhaseSpendNotAuthorized
    /// Slice 6: Single-attempt factory phase spend authorization was already consumed.
    case factoryPhaseSpendAlreadyConsumed
}

public struct FencedAgentSpawnSpec: Equatable, Sendable {
    public var jobId: String
    public var fenced: Bool
    public var binary: String
    public var arguments: [String]
    public var workDir: String
    public var environment: [String]
    public var compiledSBPL: String?
    /// Written to worker stdin and then closed (EOF) so stdin-reading CLIs never hang.
    public var stdinData: Data
    /// Optional bounded stdout capture cap (in bytes); nil leaves stdout uncaptured/unterminated for non-room workers.
    public var maxCapturedStdoutBytes: Int?
    /// Optional streaming UTF-16 code-unit cap enforced as stdout chunks arrive.
    public var maxCapturedStdoutUTF16Units: Int?

    public init(jobId: String,
                fenced: Bool,
                binary: String,
                arguments: [String],
                workDir: String,
                environment: [String],
                compiledSBPL: String?,
                stdinData: Data = Data(),
                maxCapturedStdoutBytes: Int? = nil,
                maxCapturedStdoutUTF16Units: Int? = nil) {
        self.jobId = jobId
        self.fenced = fenced
        self.binary = binary
        self.arguments = arguments
        self.workDir = workDir
        self.environment = environment
        self.compiledSBPL = compiledSBPL
        self.stdinData = stdinData
        self.maxCapturedStdoutBytes = maxCapturedStdoutBytes
        self.maxCapturedStdoutUTF16Units = maxCapturedStdoutUTF16Units
    }
}

public struct FencedAgentRunExit: Equatable, Sendable {
    public var cleanExit: Bool
    /// True ONLY when `ParticipantSupervisor` confirmed the entire worker process group
    /// (not merely the leader PID) is empty and reaped.
    public var groupCleared: Bool
    /// Bounded UTF-8/raw stdout captured from the fenced worker (empty when unused).
    public var stdout: Data
    /// True when the worker exceeded the bounded stdout capture limit.
    public var stdoutLimitReached: Bool

    public init(cleanExit: Bool,
                groupCleared: Bool,
                stdout: Data = Data(),
                stdoutLimitReached: Bool = false) {
        self.cleanExit = cleanExit
        self.groupCleared = groupCleared
        self.stdout = stdout
        self.stdoutLimitReached = stdoutLimitReached
    }
}

public protocol FencedAgentRunningHandle: AnyObject, Sendable {
    /// Supervisor PID overseeing the worker's process group when backed by `ParticipantSupervisor`.
    var supervisorPid: pid_t? { get }
    /// Invoked once the supervisor confirms the worker child has spawned in its own process group.
    func setOnWorkerProcessGroup(_ handler: (@Sendable (pid_t) -> Void)?)
    func waitForExit() async -> FencedAgentRunExit
    func terminateGroup() async -> Bool
}

public extension FencedAgentRunningHandle {
    var supervisorPid: pid_t? { nil }
    func setOnWorkerProcessGroup(_ handler: (@Sendable (pid_t) -> Void)?) {}
}

public protocol FencedAgentSpawning: Sendable {
    /// True ONLY for simulated trial/test spawners capable of executing a simulated-only unfenced job.
    /// Production `SupervisedFencedAgentSpawner` returns `false` so unfenced runs are rejected
    /// BEFORE consuming any single-use approval claim.
    var supportsSimulatedUnfencedOverride: Bool { get }
    func spawn(_ spec: FencedAgentSpawnSpec) async throws -> any FencedAgentRunningHandle
}

public extension FencedAgentSpawning {
    var supportsSimulatedUnfencedOverride: Bool { false }
}

/// Concrete production `FencedAgentSpawning` backed by `ParticipantProcessSpawner`
/// and `ParticipantSupervisor`, bridging `.control(.exit)` + `.control(.cleared)`
/// directly to `FencedAgentRunExit(cleanExit:groupCleared:)`.
public final class SupervisedFencedAgentSpawner: FencedAgentSpawning, @unchecked Sendable {
    private let spawner: ParticipantProcessSpawner
    private let supervisorPath: String
    private let home: String

    public init(supervisorPath: String,
                limits: ParticipantProcessLimits = ParticipantProcessLimits(),
                home: String = NSHomeDirectory()) {
        self.spawner = ParticipantProcessSpawner(limits: limits)
        self.supervisorPath = supervisorPath
        self.home = home
    }

    public func spawn(_ spec: FencedAgentSpawnSpec) async throws -> any FencedAgentRunningHandle {
        let spawned = try spawner.spawn(spec, supervisorPath: supervisorPath, home: home)
        return SupervisedFencedAgentHandle(
            spawned: spawned,
            maxCapturedStdoutBytes: spec.maxCapturedStdoutBytes,
            maxCapturedStdoutUTF16Units: spec.maxCapturedStdoutUTF16Units
        )
    }
}

private struct StreamingUTF16Counter {
    private var pending: [UInt8] = []
    private(set) var utf16Units: Int = 0

    mutating func append(_ chunk: Data) {
        if pending.isEmpty {
            process(Array(chunk))
        } else {
            pending.append(contentsOf: chunk)
            let bytes = pending
            pending.removeAll(keepingCapacity: true)
            process(bytes)
        }
    }

    private mutating func process(_ bytes: [UInt8]) {
        var i = 0
        let n = bytes.count
        while i < n {
            let b0 = bytes[i]
            if b0 < 0x80 {
                utf16Units += 1
                i += 1
            } else if b0 >= 0xC2 && b0 <= 0xDF {
                if i + 1 >= n {
                    pending = Array(bytes[i..<n])
                    return
                }
                if (bytes[i + 1] & 0xC0) == 0x80 {
                    utf16Units += 1
                    i += 2
                } else {
                    utf16Units += 1
                    i += 1
                }
            } else if b0 >= 0xE0 && b0 <= 0xEF {
                if i + 2 >= n {
                    pending = Array(bytes[i..<n])
                    return
                }
                if (bytes[i + 1] & 0xC0) == 0x80 && (bytes[i + 2] & 0xC0) == 0x80 {
                    utf16Units += 1
                    i += 3
                } else {
                    utf16Units += 1
                    i += 1
                }
            } else if b0 >= 0xF0 && b0 <= 0xF4 {
                if i + 3 >= n {
                    pending = Array(bytes[i..<n])
                    return
                }
                if (bytes[i + 1] & 0xC0) == 0x80 && (bytes[i + 2] & 0xC0) == 0x80 && (bytes[i + 3] & 0xC0) == 0x80 {
                    // Valid 4-byte UTF-8 supplementary scalar encodes as a UTF-16 surrogate pair (2 code units).
                    utf16Units += 2
                    i += 4
                } else {
                    utf16Units += 1
                    i += 1
                }
            } else {
                utf16Units += 1
                i += 1
            }
        }
    }
}

private final class FencedPgidCallbackCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [Task<Void, Never>] = []

    func add(_ task: Task<Void, Never>) {
        lock.withLock { tasks.append(task) }
    }

    func waitAll() async {
        while true {
            let batch: [Task<Void, Never>] = lock.withLock {
                let current = tasks
                tasks.removeAll()
                return current
            }
            if batch.isEmpty { return }
            for task in batch {
                await task.value
            }
        }
    }
}

private final class SupervisedFencedAgentHandle: FencedAgentRunningHandle, @unchecked Sendable {
    private let spawned: SpawnedParticipant
    private let lock = NSLock()
    private var discoveredWorkerPgid: pid_t?
    private var onWorkerPgid: (@Sendable (pid_t) -> Void)?
    private var exitTask: Task<FencedAgentRunExit, Never>!

    init(spawned: SpawnedParticipant,
         maxCapturedStdoutBytes: Int?,
         maxCapturedStdoutUTF16Units: Int?) {
        self.spawned = spawned
        self.exitTask = Task { [weak self] in
            var exitStatus: Int32?
            var sawCleared = false
            var capturedStdout = Data()
            var stdoutLimitReached = false
            var utf16Counter = StreamingUTF16Counter()
            for await event in spawned.events {
                switch event {
                case .control(.spawned):
                    if let pgid = Self.discoverWorkerProcessGroup(supervisorPid: spawned.supervisorProcessID) {
                        self?.notifyWorkerProcessGroup(pgid)
                    }
                case .stdout(let chunk):
                    if (maxCapturedStdoutBytes != nil || maxCapturedStdoutUTF16Units != nil), !stdoutLimitReached {
                        if let byteLimit = maxCapturedStdoutBytes {
                            let remaining = byteLimit - capturedStdout.count
                            if chunk.count <= remaining {
                                capturedStdout.append(chunk)
                            } else {
                                if remaining > 0 {
                                    capturedStdout.append(chunk.prefix(remaining))
                                }
                                stdoutLimitReached = true
                                spawned.sendStop()
                            }
                        } else {
                            capturedStdout.append(chunk)
                        }
                        if !stdoutLimitReached, let utf16Limit = maxCapturedStdoutUTF16Units {
                            utf16Counter.append(chunk)
                            if utf16Counter.utf16Units > utf16Limit {
                                stdoutLimitReached = true
                                spawned.sendStop()
                            }
                        }
                    }
                case .stdoutLimitReached:
                    if maxCapturedStdoutBytes != nil || maxCapturedStdoutUTF16Units != nil {
                        stdoutLimitReached = true
                        spawned.sendStop()
                    }
                case .control(.exit(let status)):
                    exitStatus = status
                case .control(.cleared):
                    sawCleared = true
                default:
                    break
                }
            }
            let clean = (exitStatus == 0)
            return FencedAgentRunExit(
                cleanExit: clean,
                groupCleared: sawCleared,
                stdout: capturedStdout,
                stdoutLimitReached: stdoutLimitReached
            )
        }
    }

    var supervisorPid: pid_t? {
        spawned.supervisorProcessID
    }

    func setOnWorkerProcessGroup(_ handler: (@Sendable (pid_t) -> Void)?) {
        let alreadyFound: pid_t? = lock.withLock {
            onWorkerPgid = handler
            return discoveredWorkerPgid
        }
        if let alreadyFound, let handler {
            handler(alreadyFound)
        }
    }

    private func notifyWorkerProcessGroup(_ pgid: pid_t) {
        let handler: (@Sendable (pid_t) -> Void)? = lock.withLock {
            discoveredWorkerPgid = pgid
            return onWorkerPgid
        }
        handler?(pgid)
    }

    /// Queries the kernel for `supervisorPid`'s spawned worker child PID (`proc_listchildpids`).
    /// `ParticipantSupervisor` spawns exactly one child with `POSIX_SPAWN_SETPGROUP`, so the
    /// child's PID is the worker process group ID (`getpgid(child) == child`).
    private static func discoverWorkerProcessGroup(supervisorPid: pid_t) -> pid_t? {
        FencedWorkerProcessRegistry.discoverChildProcessGroup(parentPid: supervisorPid)
    }

    func waitForExit() async -> FencedAgentRunExit {
        await exitTask.value
    }

    func terminateGroup() async -> Bool {
        spawned.sendStop()
        let result = await exitTask.value
        return result.groupCleared
    }
}

public protocol FencedAgentHelperBridging: Sendable {
    func claimDecision(decisionId: String, actionId: String, digest: String) async throws -> String
    func finishDecision(decisionId: String, claimId: String, outcome: String) async throws
    func createSnapshot(jobId: String, workDir: String) async throws
    func finishSnapshot(jobId: String, status: String) async throws
    func listActiveSnapshotJobIds() async throws -> [String]
    func pruneSnapshots(retentionDays: Int) async throws -> Int
    func planProfile(jobId: String,
                     workDir: String,
                     readOnly: [String],
                     tool: String,
                     toolHome: String?,
                     network: String,
                     proxyPorts: [Int],
                     denySubprocessExec: Bool,
                     allowedExecBinary: String?,
                     runtimeDirs: [String]) async throws -> FencedSeatbeltProfile
}

public struct FencedAgentRunOutcome: Equatable, Sendable {
    public var jobId: String
    public var fenced: Bool
    public var snapshotStatus: String
    public var interruptedBySleep: Bool
    public var groupCleared: Bool
    /// Bounded stdout captured from the worker process.
    public var stdout: Data
    /// True when the worker exceeded the bounded stdout capture cap.
    public var stdoutLimitReached: Bool

    public init(jobId: String,
                fenced: Bool,
                snapshotStatus: String,
                interruptedBySleep: Bool,
                groupCleared: Bool,
                stdout: Data = Data(),
                stdoutLimitReached: Bool = false) {
        self.jobId = jobId
        self.fenced = fenced
        self.snapshotStatus = snapshotStatus
        self.interruptedBySleep = interruptedBySleep
        self.groupCleared = groupCleared
        self.stdout = stdout
        self.stdoutLimitReached = stdoutLimitReached
    }
}

/// Orchestrates fenced worker runs with mandatory pre-launch APFS snapshot creation,
/// exclusive writable-workspace locking, real-worker unfenced-override refusal,
/// strict `fence.profile.plan` cross-checking + Swift-side SBPL compilation/verification,
/// `NSWorkspace.willSleepNotification` race-free worker teardown (`sleepEpoch`),
/// `groupCleared`-gated finish, and crash recovery of interrupted active jobs.
/// Private `0700` per-job PID/PGID registry so startup crash recovery can verify that a
/// prior fenced worker's supervisor and process group are actually dead before marking an
/// `"active"` Undo snapshot `"interrupted"` and releasing the workspace lock (Requirement #6).
/// Records host `bootTimeSec` and supervisor `proc_pidinfo` start time so a reused PID before
/// or after a reboot can never falsely keep Undo stuck `"active"`.
public final class FencedWorkerProcessRegistry: Sendable {
    public struct ProcessStartTime: Equatable, Codable, Sendable {
        public var sec: UInt64
        public var usec: UInt64

        public init(sec: UInt64, usec: UInt64) {
            self.sec = sec
            self.usec = usec
        }
    }

    private struct Record: Codable {
        var jobId: String
        var supervisorPid: Int32
        var workerPgid: Int32?
        var supervisorStartTime: ProcessStartTime?
        var bootTimeSec: Int64?
    }

    private let directoryURL: URL
    private let processStartTime: @Sendable (pid_t) -> ProcessStartTime?
    private let currentBootTimeSec: @Sendable () -> Int64?
    private let groupMembers: @Sendable (pid_t) -> [pid_t]?

    public static func systemProcessStartTime(pid: pid_t) -> ProcessStartTime? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let expected = Int32(MemoryLayout<proc_bsdinfo>.size)
        let n = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expected)
        guard n == expected else { return nil }
        return ProcessStartTime(sec: info.pbi_start_tvsec, usec: info.pbi_start_tvusec)
    }

    /// Queries the kernel for `parentPid`'s first live child process group using `proc_listchildpids`.
    /// Note: on macOS `proc_listchildpids` returns the **count of PIDs** (not a byte count!).
    public static func discoverChildProcessGroup(parentPid: pid_t) -> pid_t? {
        guard parentPid > 0 else { return nil }
        var children = [pid_t](repeating: 0, count: 16)
        let count = Int(proc_listchildpids(parentPid, &children, Int32(children.count * MemoryLayout<pid_t>.size)))
        guard count > 0 else { return nil }
        for idx in 0..<min(count, children.count) {
            let child = children[idx]
            guard child > 0 else { continue }
            let pgid = getpgid(child)
            if pgid > 0 { return pgid }
            return child
        }
        return nil
    }

    public static func systemBootTimeSec() -> Int64? {
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0 else { return nil }
        return Int64(tv.tv_sec)
    }

    public init(directoryURL: URL,
                processStartTime: @escaping @Sendable (pid_t) -> ProcessStartTime? = { pid in
                    FencedWorkerProcessRegistry.systemProcessStartTime(pid: pid)
                },
                currentBootTimeSec: @escaping @Sendable () -> Int64? = {
                    FencedWorkerProcessRegistry.systemBootTimeSec()
                },
                groupMembers: @escaping @Sendable (pid_t) -> [pid_t]? = { pgid in
                    ProcessGroupProbe.members(of: pgid)
                }) {
        self.directoryURL = directoryURL
        self.processStartTime = processStartTime
        self.currentBootTimeSec = currentBootTimeSec
        self.groupMembers = groupMembers
    }

    private func ensurePrivateDirectory() -> Bool {
        var info = stat()
        if lstat(directoryURL.path, &info) == 0 {
            return (info.st_mode & S_IFMT) == S_IFDIR && info.st_uid == getuid()
        }
        return mkdir(directoryURL.path, 0o700) == 0
    }

    private func recordURL(forJobId jobId: String) -> URL? {
        guard FencedSeatbeltCompiler.isValidJobId(jobId) else { return nil }
        return directoryURL.appendingPathComponent("\(jobId).pid")
    }

    public func record(jobId: String, supervisorPid: pid_t, workerPgid: pid_t? = nil) {
        guard supervisorPid > 0, ensurePrivateDirectory(), let target = recordURL(forJobId: jobId) else { return }
        let rec = Record(
            jobId: jobId,
            supervisorPid: supervisorPid,
            workerPgid: workerPgid,
            supervisorStartTime: processStartTime(supervisorPid),
            bootTimeSec: currentBootTimeSec()
        )
        guard let data = try? JSONEncoder().encode(rec) else { return }
        let tmp = directoryURL.appendingPathComponent(".\(jobId).\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        let wrote = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let n = write(fd, base.advanced(by: offset), raw.count - offset)
                if n > 0 { offset += n } else if n < 0, errno == EINTR { continue } else { return false }
            }
            return true
        }
        _ = close(fd)
        guard wrote, rename(tmp.path, target.path) == 0 else {
            _ = unlink(tmp.path)
            return
        }
    }

    public func clear(jobId: String) {
        guard let target = recordURL(forJobId: jobId) else { return }
        _ = unlink(target.path)
    }

    /// Returns `true` if the recorded supervisor PID (matching its recorded start time and
    /// host boot time) or recorded worker process group is still alive — or if the marker file
    /// is a symlink/unreadable/corrupt (fail closed so crash recovery never releases a workspace
    /// while a worker may still be writing).
    public func isJobStillAlive(_ jobId: String) -> Bool {
        guard let target = recordURL(forJobId: jobId) else { return true }
        var info = stat()
        if lstat(target.path, &info) != 0 {
            return errno != ENOENT
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid() else {
            return true
        }
        let fd = open(target.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return true }
        defer { _ = close(fd) }
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = read(fd, &buf, buf.count)
        guard n > 0, n < buf.count else { return true }
        guard let rec = try? JSONDecoder().decode(Record.self, from: Data(buf[0..<n])),
              rec.jobId == jobId, rec.supervisorPid > 0 else {
            return true
        }
        // A large bootTimeSec delta (> 10s) confirms a real host reboot (small NTP/sleep clock steps
        // within ±10s do not falsely invalidate a live process).
        if let recordedBoot = rec.bootTimeSec,
           let nowBoot = currentBootTimeSec(),
           abs(recordedBoot - nowBoot) > 10 {
            return false
        }
        if let liveStart = processStartTime(rec.supervisorPid) {
            if let recordedStart = rec.supervisorStartTime {
                if liveStart == recordedStart {
                    return true
                }
                // Mismatched start time -> PID was reused by an unrelated process; supervisor is dead.
            } else {
                return true
            }
        }
        if let pgid = rec.workerPgid, pgid > 0 {
            guard let members = groupMembers(pgid) else {
                // Probe failure -> fail closed.
                return true
            }
            if !members.isEmpty {
                return true
            }
        }
        return false
    }
}

public actor FencedAgentLauncher {
    private let helper: any FencedAgentHelperBridging
    private let spawner: any FencedAgentSpawning
    private let hostApprovals: ProviderHostApprovalStore
    private let meteredSpend: MeteredRouteSpendConfirmationOwner
    private let workspaceCenter: NotificationCenter
    private let allowUnfilteredNetwork: Bool
    private let home: String
    private let expectedFenceCode: String?
    private var requiredProtectedStorePaths: [String]
    private let processRegistry: FencedWorkerProcessRegistry?
    private let factorySpendRegistry: FactoryPhaseSpendRegistry?
    private let runtimeDirResolver: @Sendable (String, String) throws -> [String]

    public func updateRequiredProtectedStorePaths(_ paths: [String]) {
        requiredProtectedStorePaths = paths
    }

    /// Non-mutating pre-flight check for provider-host approval and metered-route spend consent.
    /// Allows coordinators to pause a `running` build BEFORE claiming a phase when approval is missing.
    public func checkPreLaunchApprovals(providerId: String,
                                        providerHost: String?,
                                        network: String,
                                        requiresProviderHostApproval: Bool = false,
                                        meteredChargeableRoute: String?) throws {
        if network != "none" || requiresProviderHostApproval {
            let trimmedHost = (providerHost ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedHost.isEmpty, hostApprovals.isApproved(providerId: providerId, host: trimmedHost) else {
                throw FencedAgentLaunchError.providerHostNotApproved(providerId: providerId, host: trimmedHost)
            }
        }
        if let rawRoute = meteredChargeableRoute {
            let route = rawRoute.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !route.isEmpty,
                  meteredSpend.isConfirmed(providerId: providerId, chargeableRoute: route, isAutomaticFallback: false) else {
                throw FencedAgentLaunchError.meteredSpendNotConfirmed(providerId: providerId, route: route)
            }
        }
    }

    /// Generates the internal per-phase snapshot ID (`fc-<sha256(jobId:phase:attempt).prefix(24)>`).
    public nonisolated static func factorySnapshotId(jobId: String, phase: String, attempt: Int) -> String {
        let digest = SHA256.hash(data: Data("\(jobId):\(phase):\(attempt)".utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "fc-" + hex.prefix(24)
    }

    /// True for internal factory staging snapshots filtered out of owner-facing Undo Jobs.
    public nonisolated static func isInternalFactorySnapshotId(_ jobId: String) -> Bool {
        jobId.lowercased().hasPrefix("fc-")
    }

    /// Canonical writable folders currently locked by an active or uncleared worker.
    private var lockedWorkDirs: [String: String] = [:] // jobId -> canonicalWorkDir
    private var activeHandles: [String: any FencedAgentRunningHandle] = [:]
    private var sleepInterruptedJobs: Set<String> = []
    private var cancelledJobs: Set<String> = []
    private var sleepEpoch: UInt64 = 0
    private var sleepObserver: NSObjectProtocol?

    /// `workspaceCenter` is required (pass `NSWorkspace.shared.notificationCenter` in the app).
    public init(helper: any FencedAgentHelperBridging,
                spawner: any FencedAgentSpawning,
                hostApprovals: ProviderHostApprovalStore,
                meteredSpend: MeteredRouteSpendConfirmationOwner,
                workspaceCenter: NotificationCenter,
                allowUnfilteredNetwork: Bool = false,
                home: String = NSHomeDirectory(),
                expectedFenceCode: String? = nil,
                requiredProtectedStorePaths: [String] = [],
                processRegistry: FencedWorkerProcessRegistry? = nil,
                factorySpendRegistry: FactoryPhaseSpendRegistry? = nil,
                runtimeDirResolver: @escaping @Sendable (String, String) throws -> [String] = { bin, h in
                    try FencedToolRuntimeResolver.resolveRuntimeDirectories(forBinary: bin, home: h)
                }) {
        self.helper = helper
        self.spawner = spawner
        self.hostApprovals = hostApprovals
        self.meteredSpend = meteredSpend
        self.workspaceCenter = workspaceCenter
        self.allowUnfilteredNetwork = allowUnfilteredNetwork
        self.home = home
        self.expectedFenceCode = expectedFenceCode
        self.requiredProtectedStorePaths = requiredProtectedStorePaths
        self.processRegistry = processRegistry
        self.factorySpendRegistry = factorySpendRegistry
        self.runtimeDirResolver = runtimeDirResolver
    }

    public func startSleepObserver() {
        guard sleepObserver == nil else { return }
        sleepObserver = workspaceCenter.addObserver(
            forName: PaidUsageEndSignals.willSleep,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.handleSystemSleep() }
        }
    }

    public func stopSleepObserver() {
        if let token = sleepObserver {
            workspaceCenter.removeObserver(token)
            sleepObserver = nil
        }
    }

    /// Terminates all active workers on macOS sleep and bumps `sleepEpoch` so any
    /// worker mid-spawn is also terminated immediately upon returning from `spawn`.
    public func handleSystemSleep() async {
        sleepEpoch &+= 1
        await factorySpendRegistry?.revokeAll()
        let running = activeHandles
        for (jobId, handle) in running {
            sleepInterruptedJobs.insert(jobId)
            _ = await handle.terminateGroup()
        }
    }

    /// Startup crash recovery: marks dead `"active"` snapshots as `"interrupted"` so
    /// post-crash edits are protected until the owner confirms Undo.
    @discardableResult
    public func recoverInterruptedActiveSnapshots(isJobStillAlive: @Sendable (String) -> Bool = { _ in false }) async throws -> [String] {
        let activeIds = try await helper.listActiveSnapshotJobIds()
        var recovered: [String] = []
        for jobId in activeIds where !isJobStillAlive(jobId) {
            try await helper.finishSnapshot(jobId: jobId, status: "interrupted")
            recovered.append(jobId)
        }
        return recovered
    }

    /// Terminates a single active fenced job's process group cleanly (Stop / interrupt / removal)
    /// and returns `true` when the process group was cleared.
    @discardableResult
    public func cancelJob(jobId: String) async -> Bool {
        cancelledJobs.insert(jobId)
        guard let handle = activeHandles[jobId] else {
            return true
        }
        return await handle.terminateGroup()
    }

    public func isWorkspaceLocked(forJobId jobId: String) -> Bool {
        lockedWorkDirs[jobId] != nil
    }

    /// Launches and supervises one fenced (or simulated-only unfenced) job end-to-end.
    public func run(_ request: FencedAgentJobRequest,
                    inheritedEnvironment: [String] = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }) async throws -> FencedAgentRunOutcome {
        let startSleepEpoch = sleepEpoch

        // 1. Requirement #5 & F5: Real provider and registered test runner workers are ALWAYS refused
        //    unfenced override BEFORE spawn, and unsupported spawners are refused BEFORE claiming.
        if case .registeredTestRunner(let runnerId) = request.workerKind {
            guard FencedAgentWorkerKind.allowedTestRunnerIds.contains(runnerId) else {
                throw FencedAgentLaunchError.unsupportedTestRunner(id: runnerId)
            }
            if request.unfencedOverride != nil {
                throw FencedAgentLaunchError.realProviderUnfencedOverrideRefused(providerId: "runner:\(runnerId)")
            }
            guard request.network == "none",
                  request.proxyPorts.isEmpty,
                  request.baseURLOverrides.isEmpty,
                  request.placeholderBindings.isEmpty,
                  request.meteredChargeableRoute == nil else {
                throw FencedAgentLaunchError.registeredTestRunnerRequiresOfflineNetwork
            }
        }
        if request.unfencedOverride != nil {
            if case .realProvider(let providerId) = request.workerKind {
                throw FencedAgentLaunchError.realProviderUnfencedOverrideRefused(providerId: providerId)
            }
            guard spawner.supportsSimulatedUnfencedOverride else {
                throw FencedAgentLaunchError.unfencedSpawnerUnsupported
            }
        }

        // 2. Validate request paths BEFORE snapshot creation, host/spend checks, or simulated spawn.
        try validateRequestPaths(request)

        // 3. Provider host approval, separate in-memory metered-route spend consent (Requirement #15),
        //    and single-attempt factory phase spend authorization (Slice 6).
        if case .realProvider(let providerId) = request.workerKind, request.network != "none" {
            let trimmedHost = (request.providerHost ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedHost.isEmpty, hostApprovals.isApproved(providerId: providerId, host: trimmedHost) else {
                throw FencedAgentLaunchError.providerHostNotApproved(providerId: providerId, host: trimmedHost)
            }
        }
        if let rawRoute = request.meteredChargeableRoute {
            let providerId = request.workerKind.providerIdForGates
            let route = rawRoute.trimmingCharacters(in: .whitespacesAndNewlines)
            if request.isAutomaticFallback {
                throw FencedAgentLaunchError.automaticFallbackSpendRefused(providerId: providerId, route: route)
            }
            guard !route.isEmpty,
                  meteredSpend.isConfirmed(providerId: providerId, chargeableRoute: route, isAutomaticFallback: false) else {
                throw FencedAgentLaunchError.meteredSpendNotConfirmed(providerId: providerId, route: route)
            }
        }
        if !request.runnerEnvironment.isEmpty {
            guard case .registeredTestRunner = request.workerKind,
                  request.runnerEnvironment.allSatisfy({ $0.key == "PYTHONDONTWRITEBYTECODE" && $0.value == "1" }) else {
                throw FencedAgentLaunchError.environmentBuildFailed
            }
        }
        if case .realProvider = request.workerKind,
           Self.isInternalFactorySnapshotId(request.jobId),
           request.factoryPhaseSpend == nil {
            throw FencedAgentLaunchError.factoryPhaseSpendNotAuthorized
        }
        if let spendAuth = request.factoryPhaseSpend {
            guard let registry = factorySpendRegistry else {
                throw FencedAgentLaunchError.factoryPhaseSpendNotAuthorized
            }
            let actualChargeableRoute: String
            if request.meteredChargeableRoute != nil {
                actualChargeableRoute = "metered"
            } else if request.network == "none" {
                actualChargeableRoute = "none"
            } else {
                actualChargeableRoute = "subscription"
            }
            try await registry.consume(
                spendAuth,
                providerId: request.workerKind.providerIdForGates,
                chargeableRoute: actualChargeableRoute
            )
        }

        // 4. Requirement #10: Resolve and validate installed tool runtime directories (plus any
        //    non-system `#!` shebang interpreter such as Homebrew `node`) for fenced runs.
        var resolvedToolRuntimeDirs: [String] = []
        var resolvedInterpreterPathDirs: [String] = []
        if request.unfencedOverride == nil {
            do {
                resolvedToolRuntimeDirs = try runtimeDirResolver(request.workerBinary, home)
                let interp = try FencedToolRuntimeResolver.resolveShebangInterpreter(
                    forBinary: request.workerBinary,
                    inheritedEnvironment: inheritedEnvironment,
                    home: home
                )
                for dir in interp.runtimeDirs where !resolvedToolRuntimeDirs.contains(dir) {
                    resolvedToolRuntimeDirs.append(dir)
                }
                resolvedInterpreterPathDirs = interp.pathDirs
            } catch {
                throw FencedAgentLaunchError.toolRuntimeResolutionFailed(String(describing: error))
            }
        }

        // 5. Exclusive writable-folder isolation (blocks concurrent writers AND uncleared-group locks).
        //    Because canonical Seatbelt SBPL always grants `file-write*` to `workDir`, EVERY launch
        //    locks AND snapshots `workDir`. For `writable == false`, the target project must sit in
        //    `readOnly` strictly disjoint from scratch `workDir` (F3).
        guard let canonicalWork = FencedPathCanonicalizer.resolveCanonical(request.workDir) else {
            throw FencedAgentLaunchError.invalidRequestPath(request.workDir)
        }
        if !request.writable {
            guard !request.readOnly.isEmpty else {
                throw FencedAgentLaunchError.readOnlyJobRequiresDisjointReadOnlyFolder
            }
            for ro in request.readOnly {
                guard let canonicalRO = FencedPathCanonicalizer.resolveCanonical(ro),
                      !FencedPathCanonicalizer.pathsOverlap(canonicalWork, canonicalRO) else {
                    throw FencedAgentLaunchError.readOnlyJobRequiresDisjointReadOnlyFolder
                }
            }
        }
        for (_, existingWork) in lockedWorkDirs where FencedPathCanonicalizer.pathsOverlap(canonicalWork, existingWork) {
            throw FencedAgentLaunchError.workspaceBusy(request.workDir)
        }
        lockedWorkDirs[request.jobId] = canonicalWork

        var releaseLockOnExit = true
        defer {
            if releaseLockOnExit {
                lockedWorkDirs.removeValue(forKey: request.jobId)
            }
            activeHandles.removeValue(forKey: request.jobId)
            sleepInterruptedJobs.remove(request.jobId)
            cancelledJobs.remove(request.jobId)
        }

        // 6. Consume single-use unfenced override claim (simulated test worker ONLY).
        var claimedOverride: (decisionId: String, claimId: String)?
        if let overrideApproval = request.unfencedOverride {
            do {
                let claimId = try await helper.claimDecision(
                    decisionId: overrideApproval.decisionId,
                    actionId: overrideApproval.actionId,
                    digest: overrideApproval.digest
                )
                claimedOverride = (overrideApproval.decisionId, claimId)
            } catch {
                throw FencedAgentLaunchError.unfencedClaimFailed(String(describing: error))
            }
        }

        // 7. Mandatory pre-launch APFS snapshot creation before EVERY launch whose `workDir` is writable in Seatbelt (F3).
        do {
            try await helper.createSnapshot(jobId: request.jobId, workDir: request.workDir)
        } catch {
            if let claimed = claimedOverride {
                try? await helper.finishDecision(decisionId: claimed.decisionId, claimId: claimed.claimId, outcome: "failed")
            }
            throw FencedAgentLaunchError.snapshotCreateFailed(String(describing: error))
        }

        // 8. Plan, cross-check against request, and compile/verify canonical Seatbelt SBPL.
        let spec: FencedAgentSpawnSpec
        if request.unfencedOverride == nil {
            let toolName: String
            switch request.workerKind {
            case .realProvider(let id): toolName = id
            case .registeredTestRunner, .simulatedTestWorker: toolName = "none"
            }
            let plannedProfile: FencedSeatbeltProfile
            do {
                plannedProfile = try await helper.planProfile(
                    jobId: request.jobId,
                    workDir: request.workDir,
                    readOnly: request.readOnly,
                    tool: toolName,
                    toolHome: request.toolHome,
                    network: request.network,
                    proxyPorts: request.proxyPorts,
                    denySubprocessExec: request.denySubprocessExec,
                    allowedExecBinary: request.allowedExecBinary,
                    runtimeDirs: resolvedToolRuntimeDirs
                )
            } catch {
                try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
                throw FencedAgentLaunchError.profilePlanFailed(String(describing: error))
            }

            // Cross-check every security-critical field of the helper's reply against `request`,
            // `expectedFenceCode`, `requiredProtectedStorePaths`, and `resolvedToolRuntimeDirs` (F1 + F2),
            // and ensure trusted resolved runtime roots reach the compiled SBPL.
            let compiledProfile: FencedSeatbeltProfile
            do {
                compiledProfile = try verifyAndFinalizePlannedProfile(
                    plannedProfile,
                    matches: request,
                    resolvedRuntimeDirs: resolvedToolRuntimeDirs
                )
            } catch let mismatch as FencedAgentLaunchError {
                try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
                throw mismatch
            }

            let sbpl: String
            do {
                sbpl = try FencedSeatbeltCompiler.compile(compiledProfile, allowUnfilteredNetwork: allowUnfilteredNetwork)
            } catch let sbplErr as FencedSeatbeltError {
                try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
                throw FencedAgentLaunchError.sbplValidationFailed(sbplErr)
            } catch {
                try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
                throw FencedAgentLaunchError.profilePlanFailed(String(describing: error))
            }

            guard let env = FencedAgentEnvironmentRule.build(
                inherited: inheritedEnvironment,
                workDir: request.workDir,
                toolHome: request.toolHome,
                proxyPort: request.proxyPorts.first,
                extraPathDirs: resolvedInterpreterPathDirs,
                baseURLOverrides: request.baseURLOverrides,
                placeholderBindings: request.placeholderBindings,
                runnerEnvironment: request.runnerEnvironment,
                realHome: home
            ) else {
                try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
                throw FencedAgentLaunchError.environmentBuildFailed
            }

            let execWorkerBinary = FencedPathCanonicalizer.resolveCanonical(request.workerBinary) ?? request.workerBinary
            let args = FencedAgentCommandLineRule.arguments(
                sbpl: sbpl,
                workerBinary: execWorkerBinary,
                workerArguments: request.workerArguments
            )
            guard FencedAgentCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: args, realHome: home) else {
                try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
                throw FencedAgentLaunchError.commandLinePinFailed
            }

            spec = FencedAgentSpawnSpec(
                jobId: request.jobId,
                fenced: true,
                binary: NetworkBlockRule.toolPath,
                arguments: args,
                workDir: request.workDir,
                environment: env,
                compiledSBPL: sbpl,
                stdinData: request.stdinData,
                maxCapturedStdoutBytes: request.maxCapturedStdoutBytes,
                maxCapturedStdoutUTF16Units: request.maxCapturedStdoutUTF16Units
            )
        } else {
            // Simulated unfenced override (exclusively `.simulatedTestWorker`).
            guard let env = FencedAgentEnvironmentRule.build(
                inherited: inheritedEnvironment,
                workDir: request.workDir,
                toolHome: request.toolHome,
                proxyPort: request.proxyPorts.first,
                extraPathDirs: resolvedInterpreterPathDirs,
                baseURLOverrides: request.baseURLOverrides,
                placeholderBindings: request.placeholderBindings,
                runnerEnvironment: request.runnerEnvironment,
                realHome: home
            ) else {
                try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
                if let claimed = claimedOverride {
                    try? await helper.finishDecision(decisionId: claimed.decisionId, claimId: claimed.claimId, outcome: "failed")
                }
                throw FencedAgentLaunchError.environmentBuildFailed
            }
            spec = FencedAgentSpawnSpec(
                jobId: request.jobId,
                fenced: false,
                binary: request.workerBinary,
                arguments: request.workerArguments,
                workDir: request.workDir,
                environment: env,
                compiledSBPL: nil,
                stdinData: request.stdinData,
                maxCapturedStdoutBytes: request.maxCapturedStdoutBytes,
                maxCapturedStdoutUTF16Units: request.maxCapturedStdoutUTF16Units
            )
        }

        // 9. Spawn supervised worker (with pre-spawn sleepEpoch AND explicit cancelJob race checks).
        if sleepEpoch != startSleepEpoch || cancelledJobs.contains(request.jobId) {
            let sleepHit = (sleepEpoch != startSleepEpoch)
            try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
            if let claimed = claimedOverride {
                try? await helper.finishDecision(decisionId: claimed.decisionId, claimId: claimed.claimId, outcome: "failed")
            }
            return FencedAgentRunOutcome(
                jobId: request.jobId,
                fenced: spec.fenced,
                snapshotStatus: "interrupted",
                interruptedBySleep: sleepHit,
                groupCleared: true
            )
        }

        let handle: any FencedAgentRunningHandle
        do {
            handle = try await spawner.spawn(spec)
        } catch {
            try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
            if let claimed = claimedOverride {
                try? await helper.finishDecision(decisionId: claimed.decisionId, claimId: claimed.claimId, outcome: "failed")
            }
            throw FencedAgentLaunchError.spawnFailed(String(describing: error))
        }
        activeHandles[request.jobId] = handle
        let pgidCallbacks = FencedPgidCallbackCollector()
        if let supPid = handle.supervisorPid {
            let registry = processRegistry
            let jobId = request.jobId
            let onPgid = request.onWorkerPgidDiscovered
            registry?.record(jobId: jobId, supervisorPid: supPid)
            handle.setOnWorkerProcessGroup { workerPgid in
                registry?.record(jobId: jobId, supervisorPid: supPid, workerPgid: workerPgid)
                if let onPgid {
                    let task = Task { await onPgid(workerPgid) }
                    pgidCallbacks.add(task)
                }
            }
        } else if let onPgid = request.onWorkerPgidDiscovered {
            handle.setOnWorkerProcessGroup { workerPgid in
                let task = Task { await onPgid(workerPgid) }
                pgidCallbacks.add(task)
            }
        }

        // Close actor-reentrancy gap: if macOS sleep or an explicit cancel arrived while
        // `spawner.spawn` was suspended, terminate the freshly spawned group immediately.
        if sleepEpoch != startSleepEpoch {
            sleepInterruptedJobs.insert(request.jobId)
            _ = await handle.terminateGroup()
        } else if cancelledJobs.contains(request.jobId) {
            _ = await handle.terminateGroup()
        }

        // 10. Wait for exit & REQUIRE `groupCleared == true` before calling finish or releasing workspace lock (Req #6).
        let exit = await handle.waitForExit()
        await pgidCallbacks.waitAll()
        let interruptedBySleep = sleepInterruptedJobs.contains(request.jobId)
        let wasCancelled = cancelledJobs.contains(request.jobId)

        guard exit.groupCleared else {
            releaseLockOnExit = false
            if let claimed = claimedOverride {
                try? await helper.finishDecision(decisionId: claimed.decisionId, claimId: claimed.claimId, outcome: "unknown")
            }
            throw FencedAgentLaunchError.processGroupUncleared(jobId: request.jobId)
        }
        processRegistry?.clear(jobId: request.jobId)

        let finalSnapshotStatus = (exit.cleanExit && !interruptedBySleep && !wasCancelled && !exit.stdoutLimitReached) ? "completed" : "interrupted"
        let decisionOutcome = (exit.cleanExit && !interruptedBySleep && !wasCancelled && !exit.stdoutLimitReached) ? "done" : "failed"

        var snapshotFinishError: Error?
        do {
            try await helper.finishSnapshot(jobId: request.jobId, status: finalSnapshotStatus)
        } catch {
            snapshotFinishError = error
        }
        if let claimed = claimedOverride {
            try? await helper.finishDecision(decisionId: claimed.decisionId, claimId: claimed.claimId, outcome: decisionOutcome)
        }
        if let snapshotFinishError {
            throw snapshotFinishError
        }

        return FencedAgentRunOutcome(
            jobId: request.jobId,
            fenced: spec.fenced,
            snapshotStatus: finalSnapshotStatus,
            interruptedBySleep: interruptedBySleep,
            groupCleared: true,
            stdout: exit.stdout,
            stdoutLimitReached: exit.stdoutLimitReached
        )
    }

    private func validateRequestPaths(_ request: FencedAgentJobRequest) throws {
        func requireSafeNarrowPath(_ path: String) throws {
            guard EngineHelperCommandLineRule.isValidPath(path),
                  !FencedPathCanonicalizer.isBroadRoot(path, home: home),
                  !FencedPathCanonicalizer.overlapsRealTca(path, home: home) else {
                throw FencedAgentLaunchError.invalidRequestPath(path)
            }
        }
        try requireSafeNarrowPath(request.workDir)
        for ro in request.readOnly { try requireSafeNarrowPath(ro) }
        if let th = request.toolHome { try requireSafeNarrowPath(th) }
        guard EngineHelperCommandLineRule.isValidPath(request.workerBinary),
              !FencedPathCanonicalizer.overlapsRealTca(request.workerBinary, home: home) else {
            throw FencedAgentLaunchError.invalidRequestPath(request.workerBinary)
        }
        if let execBin = request.allowedExecBinary {
            guard EngineHelperCommandLineRule.isValidPath(execBin),
                  !FencedPathCanonicalizer.overlapsRealTca(execBin, home: home) else {
                throw FencedAgentLaunchError.invalidRequestPath(execBin)
            }
        }
    }

    private func verifyAndFinalizePlannedProfile(_ planned: FencedSeatbeltProfile,
                                                 matches request: FencedAgentJobRequest,
                                                 resolvedRuntimeDirs: [String]) throws -> FencedSeatbeltProfile {
        func norm(_ path: String) -> String {
            FencedPathCanonicalizer.normalize(FencedPathCanonicalizer.resolveCanonical(path) ?? path)
        }
        guard planned.jobId == request.jobId else {
            throw FencedAgentLaunchError.profileMismatch("jobId")
        }
        guard norm(planned.workDir) == norm(request.workDir) else {
            throw FencedAgentLaunchError.profileMismatch("workDir")
        }
        guard Set(planned.readOnly.map(norm)) == Set(request.readOnly.map(norm)) else {
            throw FencedAgentLaunchError.profileMismatch("readOnly")
        }
        guard planned.toolHome.map(norm) == request.toolHome.map(norm) else {
            throw FencedAgentLaunchError.profileMismatch("toolHome")
        }
        guard planned.network == request.network else {
            throw FencedAgentLaunchError.profileMismatch("network")
        }
        guard planned.proxyPorts == request.proxyPorts else {
            throw FencedAgentLaunchError.profileMismatch("proxyPorts")
        }
        guard planned.denySubprocessExec == request.denySubprocessExec else {
            throw FencedAgentLaunchError.profileMismatch("denySubprocessExec")
        }
        guard planned.allowedExecBinary.map(norm) == request.allowedExecBinary.map(norm) else {
            throw FencedAgentLaunchError.profileMismatch("allowedExecBinary")
        }
        // Every writable toolDir MUST sit strictly inside request.toolHome (or be empty when toolHome is nil).
        if let reqToolHome = request.toolHome {
            guard let canonicalToolHome = FencedPathCanonicalizer.resolveCanonical(reqToolHome) else {
                throw FencedAgentLaunchError.profileMismatch("toolHome")
            }
            for dir in planned.toolDirs {
                guard let canonicalDir = FencedPathCanonicalizer.resolveCanonical(dir),
                      FencedPathCanonicalizer.isSameOrInside(canonicalDir, directory: canonicalToolHome),
                      !FencedPathCanonicalizer.overlapsRealTca(canonicalDir, home: home) else {
                    throw FencedAgentLaunchError.profileMismatch("toolDirs")
                }
            }
        } else {
            guard planned.toolDirs.isEmpty else {
                throw FencedAgentLaunchError.profileMismatch("toolDirs")
            }
        }

        // F1: Verify `fenceCode` matches the pinned helper's own `tools/fence` when configured, and never overlaps ~/.tca.
        if FencedPathCanonicalizer.overlapsRealTca(planned.fenceCode, home: home) {
            throw FencedAgentLaunchError.profileMismatch("fenceCode")
        }
        if let expectedFenceCode, norm(planned.fenceCode) != norm(expectedFenceCode) {
            throw FencedAgentLaunchError.profileMismatch("fenceCode")
        }

        // F1: Verify EVERY required app/helper store path is covered by `planned.protectedDirs`
        //     (decisions dir/store/journal, trace.db + WAL/SHM, memory.db + WAL/SHM, vault, snapshotsDir).
        let canonicalProtectedDirs = planned.protectedDirs.compactMap { FencedPathCanonicalizer.resolveCanonical($0) }
        for reqStore in requiredProtectedStorePaths {
            guard let canonicalReq = FencedPathCanonicalizer.resolveCanonical(reqStore) else {
                throw FencedAgentLaunchError.profileMismatch("protectedDirs")
            }
            let covered = canonicalProtectedDirs.contains { FencedPathCanonicalizer.isSameOrInside(canonicalReq, directory: $0) }
            guard covered else {
                throw FencedAgentLaunchError.profileMismatch("protectedDirs")
            }
        }

        // F1 + F2: Validate resolved tool runtime dirs and refuse ANY helper-invented untrusted runtimeDir
        //          or any runtimeDir overlapping workDir, protectedDirs, broad roots, or ~/.tca.
        //          Trusted helper runtime dirs are strictly limited to resolved tool runtime roots
        //          plus the canonical `RUNTIME_HOME_DIRS` under `home` (never e.g. `~/Documents`).
        let canonicalWorkDir = FencedPathCanonicalizer.resolveCanonical(planned.workDir) ?? planned.workDir
        var trustedRuntimeNorms = Set<String>()
        for rel in FencedSeatbeltCompiler.canonicalRuntimeHomeDirs {
            let candidate = "\(home)/\(rel)"
            if let canonicalCandidate = FencedPathCanonicalizer.resolveCanonical(candidate),
               !FencedPathCanonicalizer.isBroadRoot(canonicalCandidate, home: home),
               !FencedPathCanonicalizer.overlapsRealTca(canonicalCandidate, home: home),
               !FencedPathCanonicalizer.pathsOverlap(canonicalCandidate, canonicalWorkDir),
               !canonicalProtectedDirs.contains(where: { FencedPathCanonicalizer.pathsOverlap(canonicalCandidate, $0) }) {
                trustedRuntimeNorms.insert(FencedPathCanonicalizer.normalize(canonicalCandidate))
            }
        }
        var mergedRuntimeDirs: [String] = []
        var seenMergedNorms = Set<String>()
        for dir in resolvedRuntimeDirs {
            guard let canonicalDir = FencedPathCanonicalizer.resolveCanonical(dir),
                  !FencedPathCanonicalizer.isBroadRoot(dir, home: home),
                  !FencedPathCanonicalizer.isBroadRoot(canonicalDir, home: home),
                  !FencedPathCanonicalizer.overlapsRealTca(dir, home: home),
                  !FencedPathCanonicalizer.overlapsRealTca(canonicalDir, home: home),
                  !FencedPathCanonicalizer.pathsOverlap(canonicalDir, canonicalWorkDir),
                  !canonicalProtectedDirs.contains(where: { FencedPathCanonicalizer.pathsOverlap(canonicalDir, $0) }) else {
                throw FencedAgentLaunchError.toolRuntimeResolutionFailed(dir)
            }
            let n = FencedPathCanonicalizer.normalize(canonicalDir)
            let rawNorm = FencedPathCanonicalizer.normalize(dir)
            trustedRuntimeNorms.insert(n)
            trustedRuntimeNorms.insert(rawNorm)
            // Preserve narrow symlink prefixes (e.g. `/opt/homebrew/opt/libuv`) alongside canonical
            // Cellar roots so Seatbelt `file-read-data` permits dyld to resolve symlinked dylibs.
            if seenMergedNorms.insert(rawNorm).inserted {
                mergedRuntimeDirs.append(dir)
            }
            if rawNorm != n, seenMergedNorms.insert(n).inserted {
                mergedRuntimeDirs.append(canonicalDir)
            }
        }
        for dir in planned.runtimeDirs {
            guard let canonicalDir = FencedPathCanonicalizer.resolveCanonical(dir),
                  !FencedPathCanonicalizer.isBroadRoot(dir, home: home),
                  !FencedPathCanonicalizer.isBroadRoot(canonicalDir, home: home),
                  !FencedPathCanonicalizer.overlapsRealTca(dir, home: home),
                  !FencedPathCanonicalizer.overlapsRealTca(canonicalDir, home: home),
                  !FencedPathCanonicalizer.pathsOverlap(canonicalDir, canonicalWorkDir),
                  !canonicalProtectedDirs.contains(where: { FencedPathCanonicalizer.pathsOverlap(canonicalDir, $0) }) else {
                throw FencedAgentLaunchError.profileMismatch("runtimeDirs")
            }
            let n = FencedPathCanonicalizer.normalize(canonicalDir)
            // Every helper-returned runtimeDir must belong to the trusted allowlist (resolved tool
            // runtime dirs or canonical RUNTIME_HOME_DIRS) so a buggy/tampered helper reply can NEVER
            // widen read access to e.g. ~/Documents!
            guard trustedRuntimeNorms.contains(n) else {
                throw FencedAgentLaunchError.profileMismatch("runtimeDirs")
            }
            if seenMergedNorms.insert(n).inserted {
                mergedRuntimeDirs.append(canonicalDir)
            }
        }

        var finalized = planned
        finalized.runtimeDirs = mergedRuntimeDirs
        // Canonicalize `allowedExecBinary` consistently with `execWorkerBinary` so symlinked
        // Homebrew binaries (e.g. `/opt/homebrew/bin/codex`) match `FencedAgentCommandLineRule.isPinned`.
        finalized.allowedExecBinary = planned.allowedExecBinary.map {
            FencedPathCanonicalizer.resolveCanonical($0) ?? $0
        }
        return finalized
    }
}

// MARK: - Automatic Startup + 24-Hour 30-Day Snapshot Prune Scheduler

public actor FencedSnapshotPruneScheduler {
    public static let defaultRetentionDays = 30
    public static let defaultInterval: Duration = .seconds(24 * 60 * 60)

    private let helper: any FencedAgentHelperBridging
    private let retentionDays: Int
    private let interval: Duration
    private var loopTask: Task<Void, Never>?
    public private(set) var pruneRuns = 0
    public private(set) var totalRemoved = 0

    public init(helper: any FencedAgentHelperBridging,
                retentionDays: Int = defaultRetentionDays,
                interval: Duration = defaultInterval) {
        self.helper = helper
        self.retentionDays = retentionDays
        self.interval = interval
    }

    /// Runs one immediate startup prune and schedules periodic 24-hour prunes while active.
    public func start() async {
        guard loopTask == nil else { return }
        await runPruneOnce()
        let sleepInterval = interval
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: sleepInterval)
                guard !Task.isCancelled, let self else { return }
                await self.runPruneOnce()
            }
        }
    }

    public func stop() {
        loopTask?.cancel()
        loopTask = nil
    }

    @discardableResult
    public func runPruneOnce() async -> Int {
        do {
            let removed = try await helper.pruneSnapshots(retentionDays: retentionDays)
            pruneRuns += 1
            totalRemoved += removed
            return removed
        } catch {
            return 0
        }
    }
}
