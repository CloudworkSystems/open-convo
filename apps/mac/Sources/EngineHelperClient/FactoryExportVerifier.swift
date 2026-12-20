import CryptoKit
import Darwin
import Foundation

// Exact byte-for-byte Swift port of CONVO-CORE's `computeManifestDigest` and
// `readTree(root, "release", limits)` (tca/bridge/src/factory/diff.ts) plus
// atomic same-volume release publishing via `renameatx_np(..., RENAME_EXCL)`.
// Native Swift verifies `tempPath` returned by `factory.export.begin`, renames
// atomically without copying a second time, and re-hashes `destinationPath`
// before calling `factory.export.finish`.

public enum FactoryExportVerifierError: Error, Equatable, Sendable {
    case unsafeFile(path: String, reason: String)
    case candidateChanged(String)
    case destinationExists(String)
    case emptyRelease
    case limitExceeded(String)
    case crossDeviceRename
    case renameFailed(code: Int32)
}

public struct FactoryManifestEntry: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case file
        case dir
        case symlink
    }

    public let path: String
    public let kind: Kind
    public let mode: Int?
    public let size: Int64?
    public let sha256: String?
    public let target: String?

    public init(path: String,
                kind: Kind,
                mode: Int? = nil,
                size: Int64? = nil,
                sha256: String? = nil,
                target: String? = nil) {
        self.path = path
        self.kind = kind
        self.mode = mode
        self.size = size
        self.sha256 = sha256
        self.target = target
    }
}

public struct FactoryReleaseInventory: Equatable, Sendable {
    public let manifestDigest: String
    public let fileCount: Int
    public let entryCount: Int
    public let totalBytes: Int64
    public let entries: [FactoryManifestEntry]
}

public struct FactoryExportLimits: Equatable, Sendable {
    public var maxBytes: Int64
    public var maxFiles: Int
    public var maxDepth: Int
    public var maxLinkHops: Int

    public static let defaultLimits = FactoryExportLimits(
        maxBytes: 512 * 1024 * 1024,
        maxFiles: 25_000,
        maxDepth: 32,
        maxLinkHops: 40
    )

    public init(maxBytes: Int64 = 512 * 1024 * 1024,
                maxFiles: Int = 25_000,
                maxDepth: Int = 32,
                maxLinkHops: Int = 40) {
        self.maxBytes = maxBytes
        self.maxFiles = maxFiles
        self.maxDepth = maxDepth
        self.maxLinkHops = maxLinkHops
    }
}

public enum FactoryExportVerifier {
    private static let manifestHeader = Data("convo-core.factory.manifest.v1\0".utf8)
    // Darwin's O_NOFOLLOW_ANY (mutually exclusive with O_NOFOLLOW).
    private static let darwinONoFollowAny: Int32 = 0x2000_0000
    private static let readChunkSize = 256 * 1024

    private static let protectedExactNames: Set<String> = [
        ".env",
        ".envrc",
        ".netrc",
        ".npmrc",
        ".pypirc",
        ".pgpass",
        ".git-credentials",
        "id_rsa",
        "id_dsa",
        "id_ecdsa",
        "id_ed25519",
        "credentials",
        "credentials.json",
        "secrets.json",
        "secrets.yaml",
        "secrets.yml",
    ]

    private static let protectedExtensions: Set<String> = [
        "env",
        "pem",
        "key",
        "p12",
        "pfx",
        "jks",
        "keystore",
        "kdbx",
        "keychain",
        "keychain-db",
        "mobileprovision",
    ]

    /// Computes the exact SHA-256 `manifestDigest` matching `diff.ts:computeManifestDigest`.
    public static func computeManifestDigest(entries: [FactoryManifestEntry]) -> String {
        var hasher = SHA256()
        hasher.update(data: manifestHeader)
        let sorted = entries.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        for entry in sorted {
            let modeText = entry.mode.map { String($0, radix: 8) } ?? ""
            let sizeText = entry.size.map { String($0) } ?? ""
            let contentText: String
            switch entry.kind {
            case .symlink:
                contentText = sha256Hex(Data((entry.target ?? "").utf8))
            case .file:
                contentText = entry.sha256 ?? ""
            case .dir:
                contentText = ""
            }
            let record = "\(entry.kind.rawValue)\0\(modeText)\0\(sizeText)\0\(contentText)\0\(entry.path)\0"
            hasher.update(data: Data(record.utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Reads and validates a release directory exactly as Node's `readTree(root, "release", limits)`.
    public static func readReleaseTree(at rootPath: String,
                                       limits: FactoryExportLimits = .defaultLimits) throws -> FactoryReleaseInventory {
        var rootStat = stat()
        guard lstat(rootPath, &rootStat) == 0 else {
            throw FactoryExportVerifierError.candidateChanged("Release directory could not be read.")
        }
        let rootMode = rootStat.st_mode & S_IFMT
        guard rootMode == S_IFDIR else {
            throw FactoryExportVerifierError.unsafeFile(path: ".", reason: "release root is not a real directory")
        }
        guard let rawReal = realpath(rootPath, nil) else {
            throw FactoryExportVerifierError.candidateChanged("Release directory path could not be resolved.")
        }
        defer { free(rawReal) }
        let canonicalRoot = String(cString: rawReal)
        var canonStat = stat()
        guard lstat(canonicalRoot, &canonStat) == 0,
              (canonStat.st_mode & S_IFMT) == S_IFDIR,
              canonStat.st_dev == rootStat.st_dev,
              canonStat.st_ino == rootStat.st_ino else {
            throw FactoryExportVerifierError.unsafeFile(path: ".", reason: "release root changed during resolution")
        }

        var entries: [FactoryManifestEntry] = []
        var totalBytes: Int64 = 0
        var fileCount = 0
        var hardLinkTargets: [String: (nlink: Int, seen: Int, firstPath: String)] = [:]

        func walk(relativeDir: String, depth: Int) throws {
            let absoluteDir = relativeDir.isEmpty ? canonicalRoot : (canonicalRoot as NSString).appendingPathComponent(relativeDir)
            guard let dir = opendir(absoluteDir) else {
                throw FactoryExportVerifierError.unsafeFile(path: relativeDir.isEmpty ? "." : relativeDir,
                                                            reason: "directory unreadable")
            }
            defer { closedir(dir) }

            var names: [String] = []
            while let entryPtr = readdir(dir) {
                let name = withUnsafePointer(to: entryPtr.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                        String(cString: $0)
                    }
                }
                if name == "." || name == ".." { continue }
                names.append(name)
            }
            names.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }

            // Alias collision check per directory runs BEFORE .DS_Store skip.
            var seenFolded = Set<String>()
            for name in names {
                let folded = foldPathComponent(name)
                if !seenFolded.insert(folded).inserted {
                    let rel = relativeDir.isEmpty ? name : "\(relativeDir)/\(name)"
                    throw FactoryExportVerifierError.unsafeFile(path: rel, reason: "case or Unicode alias collision")
                }
            }

            for name in names {
                let relPath = relativeDir.isEmpty ? name : "\(relativeDir)/\(name)"
                let absPath = (canonicalRoot as NSString).appendingPathComponent(relPath)

                var st = stat()
                guard lstat(absPath, &st) == 0 else {
                    throw FactoryExportVerifierError.unsafeFile(path: relPath, reason: "lstat failed")
                }
                let fileType = st.st_mode & S_IFMT

                if name == ".DS_Store" && fileType == S_IFREG {
                    continue
                }

                if let reserved = reservedReason(relPath: relPath, name: name) {
                    throw FactoryExportVerifierError.unsafeFile(path: relPath, reason: reserved)
                }

                if depth > limits.maxDepth {
                    throw FactoryExportVerifierError.limitExceeded("Release exceeds max directory depth \(limits.maxDepth).")
                }
                if entries.count + 1 > limits.maxFiles {
                    throw FactoryExportVerifierError.limitExceeded("Release exceeds max file count \(limits.maxFiles).")
                }

                switch fileType {
                case S_IFDIR:
                    entries.append(FactoryManifestEntry(path: relPath, kind: .dir))
                    try walk(relativeDir: relPath, depth: depth + 1)

                case S_IFLNK:
                    let target = try readLinkTarget(at: absPath, relPath: relPath)
                    try validateRelativeSymlink(rootPath: canonicalRoot,
                                                linkRelPath: relPath,
                                                target: target,
                                                maxHops: limits.maxLinkHops)
                    entries.append(FactoryManifestEntry(path: relPath, kind: .symlink, target: target))

                case S_IFREG:
                    let linkCount = Int(st.st_nlink)
                    if linkCount > 1 {
                        let key = "\(st.st_dev):\(st.st_ino)"
                        if var existing = hardLinkTargets[key] {
                            existing.seen += 1
                            hardLinkTargets[key] = existing
                        } else {
                            hardLinkTargets[key] = (nlink: linkCount, seen: 1, firstPath: relPath)
                        }
                    }
                    let fileSize = Int64(st.st_size)
                    if totalBytes + fileSize > limits.maxBytes {
                        throw FactoryExportVerifierError.limitExceeded("Release exceeds max byte limit \(limits.maxBytes).")
                    }
                    let (bytesRead, digest) = try readRegularFileExactly(absPath: absPath, relPath: relPath, expectedStat: st)
                    totalBytes += bytesRead
                    if totalBytes > limits.maxBytes {
                        throw FactoryExportVerifierError.limitExceeded("Release exceeds max byte limit \(limits.maxBytes).")
                    }
                    let normalizedMode = 0o644 | (Int(st.st_mode) & 0o111)
                    entries.append(FactoryManifestEntry(
                        path: relPath,
                        kind: .file,
                        mode: normalizedMode,
                        size: bytesRead,
                        sha256: digest
                    ))
                    fileCount += 1

                default:
                    throw FactoryExportVerifierError.unsafeFile(path: relPath, reason: "special file not allowed")
                }
            }
        }

        try walk(relativeDir: "", depth: 1)

        // Hard-link completeness check: every multi-linked inode must stay entirely inside the release tree.
        for (_, info) in hardLinkTargets where info.seen != info.nlink {
            throw FactoryExportVerifierError.unsafeFile(path: info.firstPath, reason: "hard link points outside release")
        }

        let sortedEntries = entries.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        let digest = computeManifestDigest(entries: sortedEntries)
        return FactoryReleaseInventory(
            manifestDigest: digest,
            fileCount: fileCount,
            entryCount: sortedEntries.count,
            totalBytes: totalBytes,
            entries: sortedEntries
        )
    }

    /// Verifies `tempPath` against `expectedManifestDigest` (and optional paged `expectedFiles`),
    /// publishes it atomically to `destinationPath` with `renameatx_np(..., RENAME_EXCL)`, and
    /// re-hashes `destinationPath` before returning.
    private static func isNormalizedAbsolutePath(_ path: String) -> Bool {
        let bytes = Array(path.utf8)
        guard bytes.count > 1, bytes[0] == 0x2F, bytes.last != 0x2F else { return false }
        if bytes.contains(0x00) { return false }
        var components: [ArraySlice<UInt8>] = []
        var start = 1
        var i = 1
        while i <= bytes.count {
            if i == bytes.count || bytes[i] == 0x2F {
                let slice = bytes[start..<i]
                if slice.isEmpty { return false } // rejects "//"
                if slice.count == 1 && slice[slice.startIndex] == 0x2E { return false } // rejects "."
                if slice.count == 2 && slice[slice.startIndex] == 0x2E && slice[slice.startIndex + 1] == 0x2E { return false } // rejects ".."
                components.append(slice)
                start = i + 1
            }
            i += 1
        }
        return components.count >= 3
    }

    public static func publishAtomicRelease(tempPath: String,
                                            destinationPath: String,
                                            expectedManifestDigest: String,
                                            expectedFiles: [EngineHelperFactoryExportFile]? = nil,
                                            limits: FactoryExportLimits = .defaultLimits) throws -> FactoryReleaseInventory {
        guard Self.isNormalizedAbsolutePath(destinationPath) else {
            throw FactoryExportVerifierError.unsafeFile(path: destinationPath, reason: "destination path is not in normal form")
        }
        let tempInventory = try readReleaseTree(at: tempPath, limits: limits)
        guard tempInventory.manifestDigest == expectedManifestDigest else {
            throw FactoryExportVerifierError.candidateChanged("Staged release digest does not match approved manifest.")
        }
        if let expectedFiles {
            let actualFiles = tempInventory.entries.filter { $0.kind == .file }
            let sortedExpected = expectedFiles.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
            guard actualFiles.count == sortedExpected.count else {
                throw FactoryExportVerifierError.candidateChanged("Staged file count does not match paged export manifest.")
            }
            for (actual, expected) in zip(actualFiles, sortedExpected) {
                guard actual.path == expected.path,
                      actual.sha256 == expected.sha256,
                      actual.size.map(Int.init) == expected.size,
                      actual.mode == expected.mode else {
                    throw FactoryExportVerifierError.candidateChanged("Staged file metadata does not match paged export manifest.")
                }
            }
        }

        let destURL = URL(fileURLWithPath: destinationPath)
        let releasesParent = destURL.deletingLastPathComponent().path
        let projectRoot = destURL.deletingLastPathComponent().deletingLastPathComponent().path
        var tempStat = stat()
        guard lstat(tempPath, &tempStat) == 0, (tempStat.st_mode & S_IFMT) == S_IFDIR else {
            throw FactoryExportVerifierError.candidateChanged("Temporary staged release folder is missing.")
        }
        var projectStat = stat()
        guard lstat(projectRoot, &projectStat) == 0, (projectStat.st_mode & S_IFMT) == S_IFDIR else {
            throw FactoryExportVerifierError.unsafeFile(path: projectRoot, reason: "project folder is not a real directory")
        }
        guard tempStat.st_dev == projectStat.st_dev else {
            throw FactoryExportVerifierError.crossDeviceRename
        }
        var parentStat = stat()
        if lstat(releasesParent, &parentStat) != 0 {
            guard errno == ENOENT else {
                throw FactoryExportVerifierError.unsafeFile(path: releasesParent, reason: "releases folder could not be inspected")
            }
            if mkdir(releasesParent, 0o755) != 0 && errno != EEXIST {
                throw FactoryExportVerifierError.unsafeFile(path: releasesParent, reason: "releases folder could not be created")
            }
            guard lstat(releasesParent, &parentStat) == 0 else {
                throw FactoryExportVerifierError.unsafeFile(path: releasesParent, reason: "releases folder could not be verified")
            }
        }
        guard (parentStat.st_mode & S_IFMT) == S_IFDIR else {
            throw FactoryExportVerifierError.unsafeFile(path: releasesParent, reason: "releases folder is not a real directory")
        }
        guard tempStat.st_dev == parentStat.st_dev else {
            throw FactoryExportVerifierError.crossDeviceRename
        }

        var existingDestStat = stat()
        if lstat(destinationPath, &existingDestStat) == 0 {
            throw FactoryExportVerifierError.destinationExists(destinationPath)
        } else if errno != ENOENT {
            throw FactoryExportVerifierError.renameFailed(code: errno)
        }

        let renameStatus = tempPath.withCString { src in
            destinationPath.withCString { dst in
                renameatx_np(AT_FDCWD, src, AT_FDCWD, dst, UInt32(RENAME_EXCL))
            }
        }
        if renameStatus != 0 {
            let err = errno
            if err == EEXIST {
                throw FactoryExportVerifierError.destinationExists(destinationPath)
            }
            if err == EXDEV {
                throw FactoryExportVerifierError.crossDeviceRename
            }
            throw FactoryExportVerifierError.renameFailed(code: err)
        }

        let publishedInventory = try readReleaseTree(at: destinationPath, limits: limits)
        guard publishedInventory.manifestDigest == expectedManifestDigest else {
            throw FactoryExportVerifierError.candidateChanged("Published release digest mismatch after atomic rename.")
        }
        return publishedInventory
    }

    // MARK: - Helpers

    /// Mirrors `diff.ts:fold(p)` for APFS case/Unicode alias collision detection.
    static func foldPathComponent(_ input: String) -> String {
        if input.utf8.allSatisfy({ $0 <= 0x7F }) {
            return input.lowercased()
        }
        let nfd = input.decomposedStringWithCanonicalMapping
        var folded = String()
        folded.reserveCapacity(nfd.count)
        for scalar in nfd.unicodeScalars {
            if scalar.value == 0x0131 { // dotless 'ı'
                folded.unicodeScalars.append(scalar)
            } else {
                let s = String(scalar).lowercased().uppercased().lowercased()
                folded.append(s)
            }
        }
        return folded.precomposedStringWithCanonicalMapping
    }

    private static func reservedReason(relPath: String, name: String) -> String? {
        let foldedName = foldPathComponent(name)
        if foldedName == ".git" {
            return ".git folder not allowed in release"
        }
        if !relPath.contains("/") {
            if foldedName == "releases" || foldedName.hasPrefix(".releases-export-") {
                return "reserved releases directory name"
            }
        }
        if isProtectedSecretName(name) || isProtectedSecretName(foldedName) {
            return "protected secret filename not allowed in release"
        }
        return nil
    }

    private static func isProtectedSecretName(_ raw: String) -> Bool {
        let name = raw.precomposedStringWithCanonicalMapping.lowercased()
        if protectedExactNames.contains(name)
            || name.hasPrefix(".env.")
            || name.hasSuffix(".env")
            || name.hasPrefix("id_rsa.")
            || name.hasPrefix("id_ed25519.")
            || (name.hasPrefix("service-account") && name.hasSuffix(".json")) {
            return true
        }
        return protectedExtensions.contains { name.hasSuffix(".\($0)") }
    }

    private static func readLinkTarget(at absPath: String, relPath: String) throws -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = readlink(absPath, &buffer, buffer.count - 1)
        guard length > 0 else {
            throw FactoryExportVerifierError.unsafeFile(path: relPath, reason: "readlink failed")
        }
        buffer[length] = 0
        guard let target = String(validatingUTF8: buffer) else {
            throw FactoryExportVerifierError.unsafeFile(path: relPath, reason: "symlink target is not valid UTF-8")
        }
        return target
    }

    private static func splitUTF8Slashes(_ value: String) -> [String] {
        var result: [String] = []
        var slice: [UInt8] = []
        for byte in value.utf8 {
            if byte == 0x2F { // ASCII '/'
                result.append(String(decoding: slice, as: UTF8.self))
                slice.removeAll(keepingCapacity: true)
            } else {
                slice.append(byte)
            }
        }
        result.append(String(decoding: slice, as: UTF8.self))
        return result
    }

    private static func validateRelativeSymlink(rootPath: String,
                                                linkRelPath: String,
                                                target: String,
                                                maxHops: Int) throws {
        guard !target.isEmpty, target.utf8.first != 0x2F else {
            throw FactoryExportVerifierError.unsafeFile(path: linkRelPath, reason: "absolute symlink target refused")
        }
        var parts = splitUTF8Slashes(linkRelPath)
        parts.removeLast() // start from link's parent directory
        var remaining = splitUTF8Slashes(target)
        var hops = 1 // count the initial symlink itself, matching CONVO-CORE diff.ts
        guard hops <= maxHops else {
            throw FactoryExportVerifierError.unsafeFile(path: linkRelPath, reason: "symlink exceeds max hop limit")
        }
        var sawMissing = false

        while !remaining.isEmpty {
            let segment = remaining.removeFirst()
            if segment.isEmpty || segment == "." { continue }
            if segment == ".." {
                if sawMissing {
                    throw FactoryExportVerifierError.unsafeFile(path: linkRelPath, reason: "symlink traverses .. after missing segment")
                }
                guard !parts.isEmpty else {
                    throw FactoryExportVerifierError.unsafeFile(path: linkRelPath, reason: "symlink escapes release root")
                }
                parts.removeLast()
                continue
            }
            parts.append(segment)
            if sawMissing { continue }

            let candidateRel = parts.joined(separator: "/")
            let candidateAbs = (rootPath as NSString).appendingPathComponent(candidateRel)
            var st = stat()
            if lstat(candidateAbs, &st) != 0 {
                if errno == ENOENT {
                    sawMissing = true
                    continue
                }
                throw FactoryExportVerifierError.unsafeFile(path: linkRelPath, reason: "symlink target lstat failed")
            }
            let type = st.st_mode & S_IFMT
            if type == S_IFLNK {
                hops += 1
                guard hops <= maxHops else {
                    throw FactoryExportVerifierError.unsafeFile(path: linkRelPath, reason: "symlink exceeds max hop limit")
                }
                let nextTarget = try readLinkTarget(at: candidateAbs, relPath: linkRelPath)
                guard !nextTarget.isEmpty, nextTarget.utf8.first != 0x2F else {
                    throw FactoryExportVerifierError.unsafeFile(path: linkRelPath, reason: "chained symlink target is absolute")
                }
                parts.removeLast()
                let nextSegments = splitUTF8Slashes(nextTarget)
                remaining.insert(contentsOf: nextSegments, at: 0)
            } else if type != S_IFDIR && !remaining.isEmpty {
                throw FactoryExportVerifierError.unsafeFile(path: linkRelPath, reason: "symlink traverses non-directory")
            }
        }
    }

    private static func readRegularFileExactly(absPath: String,
                                               relPath: String,
                                               expectedStat: stat) throws -> (Int64, String) {
        let fd = open(absPath, O_RDONLY | O_NONBLOCK | darwinONoFollowAny)
        guard fd >= 0 else {
            throw FactoryExportVerifierError.unsafeFile(path: relPath, reason: "file open refused")
        }
        defer { close(fd) }

        var before = stat()
        guard fstat(fd, &before) == 0,
              (before.st_mode & S_IFMT) == S_IFREG,
              before.st_dev == expectedStat.st_dev,
              before.st_ino == expectedStat.st_ino,
              before.st_nlink == expectedStat.st_nlink else {
            throw FactoryExportVerifierError.unsafeFile(path: relPath, reason: "file changed during open")
        }

        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: readChunkSize)
        var bytesRead: Int64 = 0
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw FactoryExportVerifierError.unsafeFile(path: relPath, reason: "file read failed")
            }
            if n == 0 { break }
            hasher.update(data: buffer[0..<n])
            bytesRead += Int64(n)
        }

        var after = stat()
        guard fstat(fd, &after) == 0,
              after.st_nlink == before.st_nlink,
              bytesRead == Int64(before.st_size),
              after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec,
              after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec else {
            throw FactoryExportVerifierError.candidateChanged("File changed while reading \(relPath).")
        }

        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (bytesRead, hex)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
