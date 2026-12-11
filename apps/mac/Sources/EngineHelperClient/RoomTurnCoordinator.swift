import Darwin
import Foundation
import ParticipantProcess
import ParticipantSupervisorCore

// MARK: - Helper Bridge & Local Model Dispatch Seams

/// Minimal Contract v4 helper surface required by `RoomTurnCoordinator`.
/// Concrete production adapter: `EngineHelperConnectionRoomsBridge`.
public protocol RoomCoordinatorHelperBridging: Sendable {
    func listRooms(domain: String?, parent: String??, cursor: String?, limit: Int?) async throws -> EngineHelperRoomsListReply
    func getRoom(roomId: String, afterSeq: Int?, limit: Int?) async throws -> EngineHelperRoomGetReply
    func sayInRoom(roomId: String, body: String, expectedRevision: Int) async throws -> EngineHelperRoomSayReply
    func removeRoomMember(roomId: String, expectedRevision: Int, name: String) async throws -> EngineHelperRoomMemberRemoveReply
    func retryRoomDelivery(roomId: String, deliveryRequestId: String, expectedRevision: Int) async throws -> EngineHelperRoomDeliveryRetryReply
    func recordRoomDeliverySent(roomId: String,
                                deliveryRequestId: String,
                                messageSeq: Int,
                                seat: String,
                                planRevision: Int,
                                attempt: Int) async throws -> EngineHelperRoomDeliveryRecordReply
    func recordRoomDeliveryDelivered(roomId: String,
                                     deliveryRequestId: String,
                                     messageSeq: Int,
                                     seat: String,
                                     body: String,
                                     attempt: Int) async throws -> EngineHelperRoomDeliveryRecordReply
    func recordRoomDeliveryUnknown(roomId: String,
                                   deliveryRequestId: String,
                                   messageSeq: Int,
                                   seat: String,
                                   attempt: Int,
                                   error: String?,
                                   haltTurn: Bool?) async throws -> EngineHelperRoomDeliveryRecordReply
    func resumeRooms(roomId: String?, activeDeliveryRequestIds: [String]?) async throws -> EngineHelperRoomResumeReply
}

/// Concrete production `RoomCoordinatorHelperBridging` backed by `EngineHelperConnection` (`--contract 4`).
public final class EngineHelperConnectionRoomsBridge: RoomCoordinatorHelperBridging, Sendable {
    private let connection: EngineHelperConnection

    public init(connection: EngineHelperConnection) {
        self.connection = connection
    }

    public func listRooms(domain: String? = nil,
                          parent: String?? = nil,
                          cursor: String? = nil,
                          limit: Int? = nil) async throws -> EngineHelperRoomsListReply {
        try await connection.runRooms { try await $0.listRooms(domain: domain, parent: parent, cursor: cursor, limit: limit) }
    }

    public func getRoom(roomId: String, afterSeq: Int? = nil, limit: Int? = nil) async throws -> EngineHelperRoomGetReply {
        try await connection.runRooms { try await $0.getRoom(roomId: roomId, afterSeq: afterSeq, limit: limit) }
    }

    public func sayInRoom(roomId: String, body: String, expectedRevision: Int) async throws -> EngineHelperRoomSayReply {
        try await connection.runRooms { try await $0.sayInRoom(roomId: roomId, body: body, expectedRevision: expectedRevision) }
    }

    public func removeRoomMember(roomId: String, expectedRevision: Int, name: String) async throws -> EngineHelperRoomMemberRemoveReply {
        try await connection.runRooms { try await $0.removeRoomMember(roomId: roomId, expectedRevision: expectedRevision, name: name) }
    }

    public func retryRoomDelivery(roomId: String,
                                  deliveryRequestId: String,
                                  expectedRevision: Int) async throws -> EngineHelperRoomDeliveryRetryReply {
        try await connection.runRooms {
            try await $0.retryRoomDelivery(roomId: roomId, deliveryRequestId: deliveryRequestId, expectedRevision: expectedRevision)
        }
    }

    public func recordRoomDeliverySent(roomId: String,
                                       deliveryRequestId: String,
                                       messageSeq: Int,
                                       seat: String,
                                       planRevision: Int,
                                       attempt: Int) async throws -> EngineHelperRoomDeliveryRecordReply {
        try await connection.runRooms {
            try await $0.recordRoomDeliverySent(
                roomId: roomId,
                deliveryRequestId: deliveryRequestId,
                messageSeq: messageSeq,
                seat: seat,
                planRevision: planRevision,
                attempt: attempt
            )
        }
    }

    public func recordRoomDeliveryDelivered(roomId: String,
                                            deliveryRequestId: String,
                                            messageSeq: Int,
                                            seat: String,
                                            body: String,
                                            attempt: Int) async throws -> EngineHelperRoomDeliveryRecordReply {
        try await connection.runRooms {
            try await $0.recordRoomDeliveryDelivered(
                roomId: roomId,
                deliveryRequestId: deliveryRequestId,
                messageSeq: messageSeq,
                seat: seat,
                body: body,
                attempt: attempt
            )
        }
    }

    public func recordRoomDeliveryUnknown(roomId: String,
                                          deliveryRequestId: String,
                                          messageSeq: Int,
                                          seat: String,
                                          attempt: Int,
                                          error: String? = nil,
                                          haltTurn: Bool? = nil) async throws -> EngineHelperRoomDeliveryRecordReply {
        try await connection.runRooms {
            try await $0.recordRoomDeliveryUnknown(
                roomId: roomId,
                deliveryRequestId: deliveryRequestId,
                messageSeq: messageSeq,
                seat: seat,
                attempt: attempt,
                error: error,
                haltTurn: haltTurn
            )
        }
    }

    public func resumeRooms(roomId: String? = nil,
                            activeDeliveryRequestIds: [String]? = nil) async throws -> EngineHelperRoomResumeReply {
        try await connection.runRooms {
            try await $0.resumeRooms(roomId: roomId, activeDeliveryRequestIds: activeDeliveryRequestIds)
        }
    }
}

/// Result returned by a toolless local-model runner (`transport: "local-ollama"`).
public enum RoomLocalModelDispatchResult: Equatable, Sendable {
    case replied(String)
    case replyTooLong
    case stopped
    case refused(String)
    case failed(String)
}

/// Seam implemented by `LocalOllamaRoomDriver` (via `ParticipantRoomBridge`) in True Convo Test.
public protocol RoomLocalModelDispatching: Sendable {
    func runTurn(runId: String,
                 sessionId: String,
                 requestedModel: String?,
                 prompt: String) async -> RoomLocalModelDispatchResult
    func cancel(runId: String) async
    func cancelAll() async
}

/// Closure-backed `RoomLocalModelDispatching` adapter so `EngineHelperAppWiring` can receive a
/// local Ollama runner from `VoiceCursorMac` without linking `LocalModelRoute` directly.
public struct ClosureRoomLocalModelDispatcher: RoomLocalModelDispatching, Sendable {
    private let runClosure: @Sendable (String, String, String?, String) async -> RoomLocalModelDispatchResult
    private let cancelClosure: @Sendable (String) async -> Void
    private let cancelAllClosure: @Sendable () async -> Void

    public init(run: @escaping @Sendable (String, String, String?, String) async -> RoomLocalModelDispatchResult,
                cancel: @escaping @Sendable (String) async -> Void,
                cancelAll: @escaping @Sendable () async -> Void) {
        self.runClosure = run
        self.cancelClosure = cancel
        self.cancelAllClosure = cancelAll
    }

    public func runTurn(runId: String,
                        sessionId: String,
                        requestedModel: String?,
                        prompt: String) async -> RoomLocalModelDispatchResult {
        await runClosure(runId, sessionId, requestedModel, prompt)
    }

    public func cancel(runId: String) async {
        await cancelClosure(runId)
    }

    public func cancelAll() async {
        await cancelAllClosure()
    }
}

// MARK: - Verified No-History CLI Lane Policy

/// Verified stateless, zero-transcript launch specification for one fenced CLI seat lane.
public struct RoomCLILaneSpec: Equatable, Sendable {
    public var lane: String
    public var binaryPath: String
    /// Arguments guaranteed to disable CLI-local transcript/history persistence (e.g. `--no-session-persistence`, `--ephemeral`).
    public var noHistoryArguments: [String]
    /// Optional flag used to pass a seat's `model` when non-empty (e.g. `"--model"` or `"-m"`).
    public var modelFlag: String?
    /// Provider host verified against Slice 4's D5 `ProviderHostApprovalStore` when `network != "none"`.
    public var providerHost: String?
    /// Chargeable route verified against Slice 4's in-memory `MeteredRouteSpendConfirmationOwner` when `requiresMeteredSpendConfirmation == true`.
    public var meteredChargeableRoute: String?

    public init(lane: String,
                binaryPath: String,
                noHistoryArguments: [String],
                modelFlag: String? = nil,
                providerHost: String? = nil,
                meteredChargeableRoute: String? = nil) {
        self.lane = lane.lowercased()
        self.binaryPath = binaryPath
        self.noHistoryArguments = noHistoryArguments
        self.modelFlag = modelFlag
        self.providerHost = providerHost
        self.meteredChargeableRoute = meteredChargeableRoute
    }

    /// Builds the final worker argument list, always keeping the verified no-history flags intact.
    public func arguments(forModel model: String?) -> [String] {
        var args = noHistoryArguments
        if let modelFlag, let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            args.append(contentsOf: [modelFlag, model])
        }
        return args
    }
}

/// Fail-closed registry of verified no-history CLI lanes.
/// Any lane without a verified stateless launch mode (zero plaintext transcript persistence) is refused BEFORE spawn.
public struct RoomCLILanePolicy: Equatable, Sendable {
    /// Required no-history flags per built-in real CLI lane.
    public static let requiredNoHistoryFlags: [String: String] = [
        "claude": "--no-session-persistence",
        "codex": "--ephemeral",
    ]

    public var specsByLane: [String: RoomCLILaneSpec]

    public init(specs: [RoomCLILaneSpec] = []) {
        var map: [String: RoomCLILaneSpec] = [:]
        for spec in specs {
            map[spec.lane.lowercased()] = spec
        }
        self.specsByLane = map
    }

    public static func defaultVerified(claudeBinary: String? = nil,
                                       codexBinary: String? = nil,
                                       providerHostOverride: String? = nil) -> RoomCLILanePolicy {
        var specs: [RoomCLILaneSpec] = []
        if let claudeBinary, !claudeBinary.isEmpty {
            specs.append(RoomCLILaneSpec(
                lane: "claude",
                binaryPath: claudeBinary,
                noHistoryArguments: ["-p", "--no-session-persistence", "--output-format", "text"],
                modelFlag: "--model",
                providerHost: providerHostOverride ?? "api.anthropic.com",
                meteredChargeableRoute: nil
            ))
        }
        if let codexBinary, !codexBinary.isEmpty {
            specs.append(RoomCLILaneSpec(
                lane: "codex",
                binaryPath: codexBinary,
                noHistoryArguments: ["exec", "--ephemeral", "-"],
                modelFlag: "-m",
                providerHost: providerHostOverride ?? "api.openai.com",
                meteredChargeableRoute: nil
            ))
        }
        return RoomCLILanePolicy(specs: specs)
    }

    /// Returns the verified no-history `RoomCLILaneSpec` for `lane`, or `nil` if unsupported
    /// or missing its required no-history flag.
    public func verifiedSpec(for lane: String) -> RoomCLILaneSpec? {
        let key = lane.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let spec = specsByLane[key],
              EngineHelperCommandLineRule.isValidPath(spec.binaryPath),
              !spec.noHistoryArguments.isEmpty else {
            return nil
        }
        if let requiredFlag = Self.requiredNoHistoryFlags[key],
           !spec.noHistoryArguments.contains(requiredFlag) {
            return nil
        }
        return spec
    }
}

// MARK: - Per-Job Loopback Proxy Sidecar (`strictAllowedTargets`)

public struct RoomAllowedProxyTarget: Hashable, Equatable, Sendable {
    public var host: String
    public var port: Int

    public init(host: String, port: Int) {
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.port = port
    }
}

public enum LoopbackRoomProxyError: Error, Equatable, Sendable {
    case emptyStrictAllowedTargets
    case invalidTarget(String)
    case socketFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
}

/// Pure-Darwin-socket per-job loopback HTTP proxy sidecar (`127.0.0.1:0`) enforcing
/// `strictAllowedTargets`. Every HTTP or `CONNECT` target outside `strictAllowedTargets`
/// is rejected immediately with `403 Forbidden` and zero outbound sockets/DNS lookups.
public final class LoopbackRoomProxySidecar: @unchecked Sendable {
    public let port: Int
    public let strictAllowedTargets: Set<RoomAllowedProxyTarget>

    private let listenFd: Int32
    private let stateLock = NSLock()
    private var stopped = false
    private var activeClientFds: Set<Int32> = []
    private let acceptQueue: DispatchQueue
    private let workerQueue: DispatchQueue
    private var acceptSource: DispatchSourceRead?
    private var _rejectedCount = 0
    private var _forwardedCount = 0

    public var rejectedCount: Int {
        stateLock.withLock { _rejectedCount }
    }

    public var forwardedCount: Int {
        stateLock.withLock { _forwardedCount }
    }

    public init(strictAllowedTargets: [RoomAllowedProxyTarget]) throws {
        guard !strictAllowedTargets.isEmpty else {
            throw LoopbackRoomProxyError.emptyStrictAllowedTargets
        }
        var allowed = Set<RoomAllowedProxyTarget>()
        for target in strictAllowedTargets {
            guard !target.host.isEmpty, (1...65535).contains(target.port) else {
                throw LoopbackRoomProxyError.invalidTarget("\(target.host):\(target.port)")
            }
            allowed.insert(target)
        }
        self.strictAllowedTargets = allowed

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LoopbackRoomProxyError.socketFailed(errno) }
        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            throw LoopbackRoomProxyError.bindFailed(err)
        }
        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            throw LoopbackRoomProxyError.listenFailed(err)
        }

        var actualAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actualAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.getsockname(fd, sa, &addrLen)
            }
        }
        let currentFlags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK)
        self.port = Int(UInt16(bigEndian: actualAddr.sin_port))
        self.listenFd = fd
        self.acceptQueue = DispatchQueue(label: "room-loopback-proxy-accept-\(self.port)")
        self.workerQueue = DispatchQueue(label: "room-loopback-proxy-work-\(self.port)", attributes: .concurrent)
        startAcceptLoop()
    }

    deinit {
        stop()
    }

    public func stop() {
        let (fdsToShutdown, source): ([Int32], DispatchSourceRead?) = stateLock.withLock {
            if stopped { return ([], nil) }
            stopped = true
            let s = acceptSource
            acceptSource = nil
            return (Array(activeClientFds), s)
        }
        // Cancel the DispatchSourceRead so its cancel handler closes `listenFd` on macOS
        // without relying on `shutdown()` unblocking a blocking `accept()` (which returns ENOTCONN).
        // For active client sockets, only `shutdown()` here; `handleClient`'s `defer` is the sole closer.
        source?.cancel()
        for cfd in fdsToShutdown {
            _ = Darwin.shutdown(cfd, SHUT_RDWR)
        }
    }

    private func startAcceptLoop() {
        let fd = self.listenFd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.drainPendingAccepts()
        }
        source.setCancelHandler {
            _ = Darwin.close(fd)
        }
        stateLock.withLock {
            acceptSource = source
        }
        source.resume()
    }

    private func drainPendingAccepts() {
        while true {
            if stateLock.withLock({ stopped }) { break }
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(self.listenFd, sa, &clientLen)
                }
            }
            if clientFd < 0 {
                if errno == EINTR { continue }
                // EAGAIN / EWOULDBLOCK: no more pending connections right now.
                break
            }
            let shouldRejectPostStop: Bool = stateLock.withLock {
                if stopped { return true }
                _ = activeClientFds.insert(clientFd)
                return false
            }
            if shouldRejectPostStop {
                _ = Darwin.close(clientFd)
                break
            }
            _ = fcntl(clientFd, F_SETFD, FD_CLOEXEC)
            // Ensure client socket is blocking (it inherits O_NONBLOCK from listenFd on some BSDs).
            let cflags = fcntl(clientFd, F_GETFL)
            if cflags >= 0 && (cflags & O_NONBLOCK) != 0 {
                _ = fcntl(clientFd, F_SETFL, cflags & ~O_NONBLOCK)
            }
            var noSigPipe: Int32 = 1
            _ = setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            workerQueue.async { [weak self] in
                self?.handleClient(clientFd)
            }
        }
    }

    private func handleClient(_ clientFd: Int32) {
        defer {
            stateLock.withLock { _ = activeClientFds.remove(clientFd) }
            _ = Darwin.close(clientFd)
        }
        guard let readReq = Self.readHTTPRequest(from: clientFd),
              let parsed = Self.parseHTTPRequestTarget(headerData: readReq.headerData, bodyOrTail: readReq.tailData) else {
            Self.writeAll(clientFd, Data("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            return
        }
        let target = RoomAllowedProxyTarget(host: parsed.host, port: parsed.port)
        guard strictAllowedTargets.contains(target) else {
            stateLock.withLock { _rejectedCount += 1 }
            Self.writeAll(clientFd, Data("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            return
        }
        guard let upstreamFd = Self.connectUpstream(host: target.host, port: target.port) else {
            Self.writeAll(clientFd, Data("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            return
        }
        defer { _ = Darwin.close(upstreamFd) }
        stateLock.withLock { _forwardedCount += 1 }

        if parsed.method.uppercased() == "CONNECT" {
            // Clear the 5s header-read timeout so long-lived TLS/LLM CONNECT tunnels do not die while thinking.
            var zeroTimeout = timeval(tv_sec: 0, tv_usec: 0)
            _ = setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &zeroTimeout, socklen_t(MemoryLayout<timeval>.size))
            Self.writeAll(clientFd, Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8))
            // Forward any client bytes that arrived pipelined right after `\r\n\r\n`.
            if !readReq.tailData.isEmpty {
                Self.writeAll(upstreamFd, readReq.tailData)
            }
            Self.relayBidirectional(clientFd, upstreamFd)
            return
        }

        // Rewrite absolute-form request target (`http://host:port/path`) to origin-form (`/path`),
        // pin `Host:` to the strictly verified target, and force `Connection: close`.
        let rewritten = Self.rewriteProxyRequest(
            headerData: readReq.headerData,
            bodyData: readReq.tailData,
            originPath: parsed.originPath,
            canonicalHostHeader: Self.formatHostHeader(host: target.host, port: target.port)
        )
        Self.writeAll(upstreamFd, rewritten)
        var buf = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n = Darwin.read(upstreamFd, &buf, buf.count)
            if n > 0 {
                Self.writeAll(clientFd, Data(buf[0..<n]))
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
    }

    private struct ReadHTTPRequest {
        let headerData: Data
        let tailData: Data
    }

    private struct ParsedTarget {
        let method: String
        let host: String
        let port: Int
        let originPath: String
    }

    private static func readHTTPRequest(from fd: Int32) -> ReadHTTPRequest? {
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 8_192)
        let headerSep = Data("\r\n\r\n".utf8)
        var headerEnd: Int? = nil
        var isConnect = false
        var contentLength = 0

        while data.count < 512 * 1024 {
            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 {
                data.append(contentsOf: buf[0..<n])
                if headerEnd == nil, let range = data.range(of: headerSep) {
                    headerEnd = range.upperBound
                    guard let headerText = String(data: data[..<range.lowerBound], encoding: .utf8) else {
                        return nil
                    }
                    let lines = headerText.components(separatedBy: "\r\n")
                    guard let firstLine = lines.first else { return nil }
                    isConnect = firstLine.uppercased().hasPrefix("CONNECT ")
                    var seenContentLength = false
                    for line in lines.dropFirst() {
                        let lower = line.lowercased()
                        // Reject Transfer-Encoding to eliminate CL/TE request smuggling.
                        if lower.hasPrefix("transfer-encoding:") {
                            return nil
                        }
                        if lower.hasPrefix("content-length:") {
                            if seenContentLength { return nil } // duplicate Content-Length refused
                            seenContentLength = true
                            let raw = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                            guard !raw.isEmpty, raw.allSatisfy({ $0.isASCII && $0.isNumber }), let parsedLen = Int(raw), parsedLen >= 0 else {
                                return nil
                            }
                            contentLength = parsedLen
                        }
                    }
                    if isConnect && contentLength > 0 {
                        return nil
                    }
                }
                if let end = headerEnd {
                    if isConnect {
                        return ReadHTTPRequest(headerData: Data(data[..<(end - 4)]), tailData: Data(data[end...]))
                    }
                    let bodyCount = data.count - end
                    if bodyCount > contentLength {
                        // Reject excess pipelined bytes past Content-Length.
                        return nil
                    }
                    if bodyCount == contentLength {
                        return ReadHTTPRequest(headerData: Data(data[..<(end - 4)]), tailData: Data(data[end...]))
                    }
                }
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        if let end = headerEnd, !isConnect, (data.count - end) == contentLength {
            return ReadHTTPRequest(headerData: Data(data[..<(end - 4)]), tailData: Data(data[end...]))
        }
        return nil
    }

    private static func parseHostAndPort(_ authority: String, defaultPort: Int?) -> (host: String, port: Int)? {
        let trimmed = authority.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains("@") else { return nil }
        if trimmed.hasPrefix("[") {
            guard let closeIdx = trimmed.firstIndex(of: "]") else { return nil }
            let ipv6Host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx]).lowercased()
            guard !ipv6Host.isEmpty else { return nil }
            let rest = trimmed[trimmed.index(after: closeIdx)...]
            if rest.isEmpty {
                guard let defaultPort else { return nil }
                return (ipv6Host, defaultPort)
            }
            guard rest.hasPrefix(":"), let port = Int(rest.dropFirst()), (1...65535).contains(port) else {
                return nil
            }
            return (ipv6Host, port)
        }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 1 {
            guard let defaultPort else { return nil }
            return (String(parts[0]).lowercased(), defaultPort)
        }
        if parts.count == 2, let port = Int(parts[1]), (1...65535).contains(port), !parts[0].isEmpty {
            return (String(parts[0]).lowercased(), port)
        }
        return nil
    }

    private static func formatHostHeader(host: String, port: Int) -> String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    private static func parseHTTPRequestTarget(headerData: Data, bodyOrTail: Data) -> ParsedTarget? {
        _ = bodyOrTail
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3 else { return nil }
        let method = String(parts[0])
        let rawTarget = String(parts[1])

        // Extract single Host header if present (reject duplicate Host headers).
        var hostHeaderValue: String?
        for line in lines.dropFirst() {
            if line.lowercased().hasPrefix("host:") {
                if hostHeaderValue != nil { return nil }
                hostHeaderValue = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            }
        }

        if method.uppercased() == "CONNECT" {
            guard let hp = parseHostAndPort(rawTarget, defaultPort: nil) else { return nil }
            if let hh = hostHeaderValue {
                guard let parsedHost = parseHostAndPort(hh, defaultPort: hp.port),
                      parsedHost.host == hp.host && parsedHost.port == hp.port else {
                    return nil
                }
            }
            return ParsedTarget(method: method, host: hp.host, port: hp.port, originPath: "/")
        }

        if rawTarget.lowercased().hasPrefix("http://") || rawTarget.lowercased().hasPrefix("https://"),
           let url = URL(string: rawTarget),
           let rawHost = url.host?.lowercased() {
            let cleanHost = rawHost.hasPrefix("[") && rawHost.hasSuffix("]")
                ? String(rawHost.dropFirst().dropLast())
                : rawHost
            let defaultPort = (url.scheme?.lowercased() == "https") ? 443 : 80
            let port = url.port ?? defaultPort
            if let hh = hostHeaderValue {
                guard let parsedHost = parseHostAndPort(hh, defaultPort: defaultPort),
                      parsedHost.host == cleanHost && parsedHost.port == port else {
                    return nil
                }
            }
            var originPath = url.path.isEmpty ? "/" : url.path
            if let query = url.query { originPath += "?\(query)" }
            return ParsedTarget(method: method, host: cleanHost, port: port, originPath: originPath)
        }

        // Origin-form request: require a valid Host header.
        guard let hh = hostHeaderValue, let hp = parseHostAndPort(hh, defaultPort: 80) else {
            return nil
        }
        return ParsedTarget(method: method, host: hp.host, port: hp.port, originPath: rawTarget)
    }

    private static func rewriteProxyRequest(headerData: Data,
                                            bodyData: Data,
                                            originPath: String,
                                            canonicalHostHeader: String) -> Data {
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            return headerData + Data("\r\n\r\n".utf8) + bodyData
        }
        var lines = headerText.components(separatedBy: "\r\n")
        guard let first = lines.first else { return headerData + Data("\r\n\r\n".utf8) + bodyData }
        let parts = first.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 3 else { return headerData + Data("\r\n\r\n".utf8) + bodyData }
        lines[0] = "\(parts[0]) \(originPath) \(parts[2])"
        lines = lines.filter { line in
            let lower = line.lowercased()
            return !lower.hasPrefix("proxy-connection:")
                && !lower.hasPrefix("connection:")
                && !lower.hasPrefix("host:")
        }
        lines.insert("Host: \(canonicalHostHeader)", at: 1)
        lines.append("Connection: close")
        var out = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        out.append(bodyData)
        return out
    }

    private static func connectUpstream(host: String, port: Int) -> Int32? {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else { return nil }
        defer { freeaddrinfo(res) }
        let fd = Darwin.socket(first.pointee.ai_family, first.pointee.ai_socktype, first.pointee.ai_protocol)
        guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        guard Darwin.connect(fd, first.pointee.ai_addr, first.pointee.ai_addrlen) == 0 else {
            _ = Darwin.close(fd)
            return nil
        }
        return fd
    }

    private static func relayBidirectional(_ a: Int32, _ b: Int32) {
        let group = DispatchGroup()
        let copy: (Int32, Int32) -> Void = { src, dst in
            var buf = [UInt8](repeating: 0, count: 16_384)
            while true {
                let n = Darwin.read(src, &buf, buf.count)
                if n > 0 {
                    Self.writeAll(dst, Data(buf[0..<n]))
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    _ = Darwin.shutdown(dst, SHUT_WR)
                    break
                }
            }
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            copy(a, b)
            group.leave()
        }
        copy(b, a)
        group.wait()
    }

    private static func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }
}

// MARK: - RoomTurnCoordinator

public enum RoomTurnCoordinatorError: Error, Equatable, Sendable {
    case unsupportedNoHistoryLane(String)
    case localModelRunnerUnavailable
    case fencedLauncherUnavailable
    case proxySidecarFailed(String)
}

/// Coordinates per-room multi-seat turns across fenced CLI seats and local-only Ollama seats
/// (docs/plans/engine-join-rooms.md, Requirements #4 & #6).
///
/// Key invariants enforced here:
/// - **Atomic stored-revision & cross-process interrupt/remove:** `say` and `removeMember` submit
///   to `engine-helper` FIRST and stop any superseded local worker ONLY after `outcome: "ok"`.
/// - **Single-winner pre-dispatch claim:** `rooms.delivery.record(status: "sent", planRevision:, attempt:)`
///   runs BEFORE spawning any CLI or sending any Ollama HTTP request; workers launch ONLY when
///   `recorded == true`.
/// - **Strict read-only fenced isolation:** `writable: false`, fresh per-job `0700` scratch `workDir`
///   and ephemeral `0700` `toolHome` (wiped on teardown), isolated empty `0700` read-only dir when
///   `fencePlan.needsIsolatedReadOnlyDir == true`, verified no-history CLI flags, per-job loopback
///   proxy sidecar (`strictAllowedTargets`), and Slice 4's `FencedAgentLauncher` (D5 host approval,
///   separate in-memory metered spend consent, and `--rooms-dir` in `requiredProtectedStorePaths`).
/// - **Stop during active run OR pre-dispatch retry approval:** cancels local workers or pending
///   approvals, invalidates late approvals, and durably records `unknown` with `attempt` + `haltTurn: true`
///   so multi-seat rooms stay paused across relaunch.
/// - **Helper-restart vs. app-crash ownership:** tracks active local workers independently of
///   `engine-helper`'s PID and passes `activeDeliveryRequestIds` on helper-only restarts so live
///   supervised turns never become prematurely retryable.
public actor RoomTurnCoordinator {
    public struct ActiveDeliverySnapshot: Equatable, Sendable {
        public let roomId: String
        public let deliveryRequestId: String
        public let messageSeq: Int
        public let seat: String
        public let attempt: Int
        public let jobId: String
        public let transport: EngineHelperRoomSeatTransport
        public let isPendingRetryApproval: Bool
    }

    private struct ActiveDelivery {
        let roomId: String
        let deliveryRequestId: String
        /// Fresh lowercase UUIDv4 per attempt for `OllamaAlias.name(forRunId:)` & retry-isolated cancellation.
        let localRunId: String
        let messageSeq: Int
        let seat: String
        let attempt: Int
        let jobId: String
        let transport: EngineHelperRoomSeatTransport
        let isRetry: Bool
        var isPendingRetryApproval: Bool
        var sentRecorded: Bool
    }

    private static let roomWorkerStdoutLimitBytes = 256 * 1024

    private let helper: any RoomCoordinatorHelperBridging
    private let fencedLauncherProvider: @Sendable () async -> FencedAgentLauncher?
    private let localModelRunner: (any RoomLocalModelDispatching)?
    private var cliPolicy: RoomCLILanePolicy
    private let scratchParent: URL
    private var strictProxyTargets: [RoomAllowedProxyTarget]
    private let retryApprovalGate: (@Sendable (EngineHelperRoomDeliveryPlan) async -> Bool)?
    private let workspaceCenter: NotificationCenter?
    private let log: @Sendable (_ event: String, _ detail: String) -> Void

    private var activeDeliveries: [String: ActiveDelivery] = [:]
    private var roomTasks: [String: Task<Void, Never>] = [:]
    private var roomStopEpoch: [String: UInt64] = [:]
    private var haltedAttempts: Set<String> = []
    private var supersededAttempts: Set<String> = []
    private var invalidatedRetryApprovals: Set<String> = []
    private var sleepObserver: NSObjectProtocol?
    private var activeSidecars: [String: LoopbackRoomProxySidecar] = [:]

    public init(helper: any RoomCoordinatorHelperBridging,
                fencedLauncher: FencedAgentLauncher? = nil,
                fencedLauncherProvider: (@Sendable () async -> FencedAgentLauncher?)? = nil,
                localModelRunner: (any RoomLocalModelDispatching)? = nil,
                cliPolicy: RoomCLILanePolicy = RoomCLILanePolicy(),
                scratchParent: URL,
                strictProxyTargets: [RoomAllowedProxyTarget] = [],
                retryApprovalGate: (@Sendable (EngineHelperRoomDeliveryPlan) async -> Bool)? = nil,
                workspaceCenter: NotificationCenter? = nil,
                log: @escaping @Sendable (_ event: String, _ detail: String) -> Void = { _, _ in }) {
        self.helper = helper
        self.fencedLauncherProvider = fencedLauncherProvider ?? { fencedLauncher }
        self.localModelRunner = localModelRunner
        self.cliPolicy = cliPolicy
        self.scratchParent = scratchParent
        self.strictProxyTargets = strictProxyTargets
        self.retryApprovalGate = retryApprovalGate
        self.workspaceCenter = workspaceCenter
        self.log = log
    }

    /// Updates the verified no-history CLI lane policy for subsequent fenced room turns.
    public func configureCLI(policy: RoomCLILanePolicy) {
        self.cliPolicy = policy
    }

    /// Updates the strict allowed loopback proxy targets for subsequent proxied fenced room turns.
    public func configureStrictProxyTargets(_ targets: [RoomAllowedProxyTarget]) {
        self.strictProxyTargets = targets
    }

    // MARK: Lifecycle Observers & Reconciliation

    public func startSleepObserver() {
        guard sleepObserver == nil, let workspaceCenter else { return }
        sleepObserver = workspaceCenter.addObserver(
            forName: PaidUsageEndSignals.willSleep,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.tearDownAllWorkers(reason: "system-sleep") }
        }
    }

    public func stopSleepObserver() {
        if let token = sleepObserver, let workspaceCenter {
            workspaceCenter.removeObserver(token)
            sleepObserver = nil
        }
    }

    /// Returns currently live delivery request IDs owned by this coordinator process
    /// (independent of `engine-helper`'s PID).
    public func activeDeliveryRequestIds() -> [String] {
        activeDeliveries.values
            .filter { $0.sentRecorded && !$0.isPendingRetryApproval }
            .map(\.deliveryRequestId)
            .sorted()
    }

    public func activeDelivery(in roomId: String) -> ActiveDeliverySnapshot? {
        guard let active = activeDeliveries[roomId] else { return nil }
        return ActiveDeliverySnapshot(
            roomId: active.roomId,
            deliveryRequestId: active.deliveryRequestId,
            messageSeq: active.messageSeq,
            seat: active.seat,
            attempt: active.attempt,
            jobId: active.jobId,
            transport: active.transport,
            isPendingRetryApproval: active.isPendingRetryApproval
        )
    }

    /// Reconciles dangling room deliveries without ever auto-resending.
    /// - On fresh app startup (`isHelperRestart == false`): passes `nil` so crashed prior-app
    ///   deliveries become `unknown` (preserving any other live process's lease).
    /// - On helper-only restart (`isHelperRestart == true`): passes `activeDeliveryRequestIds()`
    ///   so supervised workers still running in this process remain active and non-retryable.
    @discardableResult
    public func reconcileOnHelperStart(roomId: String? = nil,
                                       isHelperRestart: Bool = false) async throws -> EngineHelperRoomResumeReply {
        let liveIds: [String]? = isHelperRestart ? activeDeliveryRequestIds() : nil
        return try await helper.resumeRooms(roomId: roomId, activeDeliveryRequestIds: liveIds)
    }

    /// Awaits completion of any in-flight turn loop in `roomId` (primarily for deterministic tests).
    public func waitForRoomIdle(_ roomId: String) async {
        while let task = roomTasks[roomId] {
            await task.value
            if roomTasks[roomId] == task { break }
        }
    }

    // MARK: Owner Commands (Atomic Stored-Revision & Cross-Process Safe)

    /// Submits an owner message against `expectedRevision` FIRST.
    /// Only if `engine-helper` returns `outcome: "ok"` does this coordinator stop a superseded
    /// local worker in `roomId` and begin executing `reply.nextDeliveryPlan`.
    public func say(roomId: String, body: String, expectedRevision: Int) async throws -> EngineHelperRoomSayReply {
        let reply = try await helper.sayInRoom(roomId: roomId, body: body, expectedRevision: expectedRevision)
        // `outcome: "ok"` confirmed! Stop any local superseded worker in this room before starting the next plan.
        if let existing = activeDeliveries[roomId] {
            await cancelSupersededLocalDelivery(existing)
        }
        if let nextPlan = reply.nextDeliveryPlan {
            schedulePlanLoop(nextPlan, isRetry: false)
        }
        return reply
    }

    /// Removes a seat against `expectedRevision` FIRST.
    /// Only if `engine-helper` returns `outcome: "ok"` does this coordinator stop an active local
    /// worker belonging to the removed seat (leaving unrelated or stale-revision turns untouched).
    public func removeMember(roomId: String,
                             expectedRevision: Int,
                             name: String) async throws -> EngineHelperRoomMemberRemoveReply {
        let reply = try await helper.removeRoomMember(roomId: roomId, expectedRevision: expectedRevision, name: name)
        if let existing = activeDeliveries[roomId], existing.seat == name {
            await cancelSupersededLocalDelivery(existing)
        }
        return reply
    }

    /// Requests an explicit owner retry of an interrupted delivery (`rooms.delivery.retry`).
    public func retryDelivery(roomId: String,
                              deliveryRequestId: String,
                              expectedRevision: Int) async throws -> EngineHelperRoomDeliveryRetryReply {
        let reply = try await helper.retryRoomDelivery(
            roomId: roomId,
            deliveryRequestId: deliveryRequestId,
            expectedRevision: expectedRevision
        )
        schedulePlanLoop(reply.nextDeliveryPlan, isRetry: true)
        return reply
    }

    /// Stops an active turn OR a queued/pre-dispatch retry waiting on approval in `roomId`,
    /// tearing down the local worker/proxy and durably recording `unknown` with `haltTurn: true`
    /// so any remaining addressed seats stay paused across relaunch.
    @discardableResult
    public func stopRoom(_ roomId: String) async -> Bool {
        roomStopEpoch[roomId] = (roomStopEpoch[roomId] ?? 0) &+ 1
        guard let active = activeDeliveries[roomId] else {
            return false
        }
        let key = Self.attemptKey(deliveryRequestId: active.deliveryRequestId, attempt: active.attempt)
        haltedAttempts.insert(key)
        if active.isPendingRetryApproval {
            invalidatedRetryApprovals.insert(active.deliveryRequestId)
        }

        // Cancel the local worker or proxy sidecar before recording terminal unknown.
        if !active.isPendingRetryApproval {
            await stopLocalExecution(for: active)
        }
        activeSidecars.removeValue(forKey: active.jobId)?.stop()

        // If `sent` is already recorded on the helper OR this is a pre-dispatch `retry-pending`,
        // record `unknown(haltTurn: true)` immediately. If `recordRoomDeliverySent` is still in-flight,
        // `runPlanLoop` will observe `haltedAttempts` / `roomStopEpoch` and record `unknown(haltTurn: true)`
        // as soon as `sent` returns `recorded == true`, avoiding any dangling `"sent"` delivery.
        if active.sentRecorded || active.isPendingRetryApproval || active.isRetry {
            _ = try? await helper.recordRoomDeliveryUnknown(
                roomId: active.roomId,
                deliveryRequestId: active.deliveryRequestId,
                messageSeq: active.messageSeq,
                seat: active.seat,
                attempt: active.attempt,
                error: "stopped-by-owner",
                haltTurn: true
            )
            if activeDeliveries[roomId]?.deliveryRequestId == active.deliveryRequestId,
               activeDeliveries[roomId]?.attempt == active.attempt {
                activeDeliveries.removeValue(forKey: roomId)
            }
        }
        return true
    }

    /// Tears down all active workers and pending retry approvals across every room
    /// (called on window close, `NSWorkspace.willSleepNotification`, and app quit).
    public func tearDownAllWorkers(reason: String = "app-shutdown") async {
        let snapshot = Array(activeDeliveries.values)
        for active in snapshot {
            roomStopEpoch[active.roomId] = (roomStopEpoch[active.roomId] ?? 0) &+ 1
            let key = Self.attemptKey(deliveryRequestId: active.deliveryRequestId, attempt: active.attempt)
            haltedAttempts.insert(key)
            if active.isPendingRetryApproval {
                invalidatedRetryApprovals.insert(active.deliveryRequestId)
            } else {
                await stopLocalExecution(for: active)
            }
            activeSidecars.removeValue(forKey: active.jobId)?.stop()
            if active.sentRecorded || active.isPendingRetryApproval || active.isRetry {
                _ = try? await helper.recordRoomDeliveryUnknown(
                    roomId: active.roomId,
                    deliveryRequestId: active.deliveryRequestId,
                    messageSeq: active.messageSeq,
                    seat: active.seat,
                    attempt: active.attempt,
                    error: reason,
                    haltTurn: false
                )
            }
            activeDeliveries.removeValue(forKey: active.roomId)
        }
        await localModelRunner?.cancelAll()
    }

    // MARK: Turn Execution Loop

    private func schedulePlanLoop(_ plan: EngineHelperRoomDeliveryPlan, isRetry: Bool) {
        let roomId = plan.roomId
        let startStopEpoch = roomStopEpoch[roomId] ?? 0
        let localRunId = UUID().uuidString.lowercased()
        // Synchronously register the queued delivery BEFORE returning from `say`/`retryDelivery`
        // so an immediate `stopRoom(roomId)` always sees it and never misses the turn.
        activeDeliveries[roomId] = ActiveDelivery(
            roomId: plan.roomId,
            deliveryRequestId: plan.deliveryRequestId,
            localRunId: localRunId,
            messageSeq: plan.messageSeq,
            seat: plan.seat,
            attempt: plan.attempt,
            jobId: plan.jobId,
            transport: plan.fencePlan.transport,
            isRetry: isRetry,
            isPendingRetryApproval: isRetry && retryApprovalGate != nil,
            sentRecorded: false
        )
        let previousTask = roomTasks[roomId]
        let task = Task { [weak self] in
            await previousTask?.value
            await self?.runPlanLoop(
                initialPlan: plan,
                initialLocalRunId: localRunId,
                isRetry: isRetry,
                startStopEpoch: startStopEpoch
            )
        }
        roomTasks[roomId] = task
    }

    private func runPlanLoop(initialPlan: EngineHelperRoomDeliveryPlan,
                             initialLocalRunId: String,
                             isRetry: Bool,
                             startStopEpoch: UInt64) async {
        var currentPlan: EngineHelperRoomDeliveryPlan? = initialPlan
        var currentLocalRunId = initialLocalRunId
        var currentIsRetry = isRetry

        while let plan = currentPlan {
            let key = Self.attemptKey(deliveryRequestId: plan.deliveryRequestId, attempt: plan.attempt)
            if haltedAttempts.contains(key)
                || supersededAttempts.contains(key)
                || (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch {
                clearActiveIfMatching(plan)
                break
            }

            let active = ActiveDelivery(
                roomId: plan.roomId,
                deliveryRequestId: plan.deliveryRequestId,
                localRunId: currentLocalRunId,
                messageSeq: plan.messageSeq,
                seat: plan.seat,
                attempt: plan.attempt,
                jobId: plan.jobId,
                transport: plan.fencePlan.transport,
                isRetry: currentIsRetry,
                isPendingRetryApproval: currentIsRetry && retryApprovalGate != nil,
                sentRecorded: false
            )
            activeDeliveries[plan.roomId] = active

            // 1. Optional pre-dispatch retry approval gate (supports Stop during `retry-pending`,
            //    invalidating any late approval so it can never claim `"sent"` or launch a worker).
            if currentIsRetry, let gate = retryApprovalGate {
                let approved = await gate(plan)
                if invalidatedRetryApprovals.remove(plan.deliveryRequestId) != nil
                    || haltedAttempts.contains(key)
                    || supersededAttempts.contains(key)
                    || (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch {
                    clearActiveIfMatching(plan)
                    break
                }
                if !approved {
                    _ = try? await helper.recordRoomDeliveryUnknown(
                        roomId: plan.roomId,
                        deliveryRequestId: plan.deliveryRequestId,
                        messageSeq: plan.messageSeq,
                        seat: plan.seat,
                        attempt: plan.attempt,
                        error: "approval-denied",
                        haltTurn: false
                    )
                    clearActiveIfMatching(plan)
                    break
                }
                activeDeliveries[plan.roomId]?.isPendingRetryApproval = false
            }

            // 2. Single-winner pre-dispatch claim: `rooms.delivery.record(status: "sent", planRevision:, attempt:)`.
            //    Launch a worker or send an Ollama request ONLY when `recorded == true`.
            let claimReply: EngineHelperRoomDeliveryRecordReply
            do {
                claimReply = try await helper.recordRoomDeliverySent(
                    roomId: plan.roomId,
                    deliveryRequestId: plan.deliveryRequestId,
                    messageSeq: plan.messageSeq,
                    seat: plan.seat,
                    planRevision: plan.roomRevision,
                    attempt: plan.attempt
                )
            } catch {
                log("rooms.delivery.sent-refused", "room=\(plan.roomId) seat=\(plan.seat)")
                clearActiveIfMatching(plan)
                break
            }
            guard claimReply.recorded else {
                log("rooms.delivery.not-recorded", "room=\(plan.roomId) seat=\(plan.seat)")
                clearActiveIfMatching(plan)
                break
            }
            if activeDeliveries[plan.roomId]?.deliveryRequestId == plan.deliveryRequestId,
               activeDeliveries[plan.roomId]?.attempt == plan.attempt {
                activeDeliveries[plan.roomId]?.sentRecorded = true
            }

            // Close the in-flight `sent` stop race: if Stop arrived while `recordRoomDeliverySent` was
            // suspended, durably close the newly recorded `"sent"` with `unknown(haltTurn: true)` now!
            if haltedAttempts.contains(key) || (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch {
                _ = try? await helper.recordRoomDeliveryUnknown(
                    roomId: plan.roomId,
                    deliveryRequestId: plan.deliveryRequestId,
                    messageSeq: plan.messageSeq,
                    seat: plan.seat,
                    attempt: plan.attempt,
                    error: "stopped-by-owner",
                    haltTurn: true
                )
                clearActiveIfMatching(plan)
                break
            }
            if supersededAttempts.contains(key) {
                clearActiveIfMatching(plan)
                break
            }

            // 3. Execute seat turn on the authorized transport (`fenced-cli` or `local-ollama`).
            let outcome = await executePlan(plan, localRunId: currentLocalRunId)

            // 4. If Stop or an atomic interrupting `say`/`removeMember` already closed this attempt,
            //    do NOT overwrite its terminal status and do NOT advance to `nextDeliveryPlan`.
            if haltedAttempts.contains(key)
                || supersededAttempts.contains(key)
                || (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch {
                clearActiveIfMatching(plan)
                break
            }

            // 5. Report attempt-bound terminal outcome (`delivered` or `unknown`).
            switch outcome {
            case .replied(let body):
                let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    _ = try? await helper.recordRoomDeliveryUnknown(
                        roomId: plan.roomId,
                        deliveryRequestId: plan.deliveryRequestId,
                        messageSeq: plan.messageSeq,
                        seat: plan.seat,
                        attempt: plan.attempt,
                        error: "empty-reply",
                        haltTurn: false
                    )
                    clearActiveIfMatching(plan)
                    currentPlan = nil
                } else if trimmed.count > EngineHelperContractV4.maxBodyChars {
                    _ = try? await helper.recordRoomDeliveryUnknown(
                        roomId: plan.roomId,
                        deliveryRequestId: plan.deliveryRequestId,
                        messageSeq: plan.messageSeq,
                        seat: plan.seat,
                        attempt: plan.attempt,
                        error: "reply-too-long",
                        haltTurn: false
                    )
                    clearActiveIfMatching(plan)
                    currentPlan = nil
                } else {
                    do {
                        let delivered = try await helper.recordRoomDeliveryDelivered(
                            roomId: plan.roomId,
                            deliveryRequestId: plan.deliveryRequestId,
                            messageSeq: plan.messageSeq,
                            seat: plan.seat,
                            body: trimmed,
                            attempt: plan.attempt
                        )
                        clearActiveIfMatching(plan)
                        // Close the in-flight `delivered` stop race: never advance to Seat 2 if Stop arrived!
                        if (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch || haltedAttempts.contains(key) {
                            currentPlan = nil
                        } else {
                            currentPlan = delivered.nextDeliveryPlan
                            currentLocalRunId = UUID().uuidString.lowercased()
                            currentIsRetry = false
                        }
                    } catch {
                        clearActiveIfMatching(plan)
                        currentPlan = nil
                    }
                }

            case .replyTooLong:
                _ = try? await helper.recordRoomDeliveryUnknown(
                    roomId: plan.roomId,
                    deliveryRequestId: plan.deliveryRequestId,
                    messageSeq: plan.messageSeq,
                    seat: plan.seat,
                    attempt: plan.attempt,
                    error: "reply-too-long",
                    haltTurn: false
                )
                clearActiveIfMatching(plan)
                currentPlan = nil

            case .stopped:
                clearActiveIfMatching(plan)
                currentPlan = nil

            case .failed(let reason):
                _ = try? await helper.recordRoomDeliveryUnknown(
                    roomId: plan.roomId,
                    deliveryRequestId: plan.deliveryRequestId,
                    messageSeq: plan.messageSeq,
                    seat: plan.seat,
                    attempt: plan.attempt,
                    error: reason,
                    haltTurn: false
                )
                clearActiveIfMatching(plan)
                currentPlan = nil
            }
        }
    }

    private enum ExecutionOutcome {
        case replied(String)
        case replyTooLong
        case stopped
        case failed(String)
    }

    private func executePlan(_ plan: EngineHelperRoomDeliveryPlan, localRunId: String) async -> ExecutionOutcome {
        switch plan.fencePlan.transport {
        case .localOllama:
            return await executeLocalOllama(plan, localRunId: localRunId)
        case .fencedCLI:
            return await executeFencedCLI(plan)
        }
    }

    private func executeLocalOllama(_ plan: EngineHelperRoomDeliveryPlan, localRunId: String) async -> ExecutionOutcome {
        guard let runner = localModelRunner else {
            return .failed("local-model-unavailable")
        }
        switch await runner.runTurn(
            runId: localRunId,
            sessionId: plan.roomId,
            requestedModel: plan.model,
            prompt: plan.prompt
        ) {
        case .replied(let body):
            return body.count > EngineHelperContractV4.maxBodyChars ? .replyTooLong : .replied(body)
        case .replyTooLong:
            return .replyTooLong
        case .stopped:
            return .stopped
        case .refused(let reason):
            return .failed(reason)
        case .failed(let reason):
            return .failed(reason)
        }
    }

    private func executeFencedCLI(_ plan: EngineHelperRoomDeliveryPlan) async -> ExecutionOutcome {
        guard let launcher = await fencedLauncherProvider() else {
            return .failed("fenced-launcher-unavailable")
        }
        // 1. Require a verified no-history CLI launch spec for this lane BEFORE touching disk or spawning.
        guard let spec = cliPolicy.verifiedSpec(for: plan.lane) else {
            return .failed("unsupported-no-history-lane")
        }

        // 2. Provision per-job private 0700 scratch workDir, ephemeral toolHome, and (for folderless rooms)
        //    an isolated empty 0700 read-only directory. Always wipe them on teardown after the worker exits.
        let jobScratchRoot = scratchParent.appendingPathComponent("room-job-\(UUID().uuidString.lowercased())", isDirectory: true)
        let workDirURL = jobScratchRoot.appendingPathComponent("work", isDirectory: true)
        let toolHomeURL = jobScratchRoot.appendingPathComponent("tool-home", isDirectory: true)
        let isolatedReadOnlyURL = jobScratchRoot.appendingPathComponent("empty-ro", isDirectory: true)

        do {
            try Self.createPrivateDirectory(scratchParent)
            try Self.createPrivateDirectory(jobScratchRoot)
            try Self.createPrivateDirectory(workDirURL)
            try Self.createPrivateDirectory(toolHomeURL)
            if plan.fencePlan.needsIsolatedReadOnlyDir {
                try Self.createPrivateDirectory(isolatedReadOnlyURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: jobScratchRoot)
            return .failed("scratch-setup-failed")
        }

        defer {
            try? FileManager.default.removeItem(at: jobScratchRoot)
        }

        let readOnlyDirs: [String]
        if plan.fencePlan.needsIsolatedReadOnlyDir {
            readOnlyDirs = [isolatedReadOnlyURL.path]
        } else {
            readOnlyDirs = plan.fencePlan.readOnly
        }

        // 3. When network == .proxy, spin up a per-job loopback proxy sidecar targeting strictly
        //    `strictProxyTargets` (zero public internet calls in Test mode) and tear it down on exit.
        var proxyPorts: [Int] = []
        var sidecar: LoopbackRoomProxySidecar?
        if plan.fencePlan.network == .proxy {
            do {
                let started = try LoopbackRoomProxySidecar(strictAllowedTargets: strictProxyTargets)
                sidecar = started
                activeSidecars[plan.jobId] = started
                proxyPorts = [started.port]
            } catch {
                return .failed("proxy-sidecar-failed")
            }
        }
        defer {
            activeSidecars.removeValue(forKey: plan.jobId)?.stop()
            sidecar?.stop()
        }

        // 4. Build strict read-only `FencedAgentJobRequest` with unique per-attempt `plan.jobId`
        //    and stateless prompt piped via stdin (never persisted to CLI session history).
        let workerKind: FencedAgentWorkerKind = .realProvider(id: plan.fencePlan.tool.rawValue)
        let providerHost = plan.fencePlan.requiresProviderHostApproval ? spec.providerHost : nil
        let meteredRoute = plan.fencePlan.requiresMeteredSpendConfirmation
            ? (spec.meteredChargeableRoute ?? "\(plan.lane)-metered")
            : nil

        let request = FencedAgentJobRequest(
            jobId: plan.jobId,
            workerKind: workerKind,
            workerBinary: spec.binaryPath,
            workerArguments: spec.arguments(forModel: plan.model),
            workDir: workDirURL.path,
            readOnly: readOnlyDirs,
            toolHome: toolHomeURL.path,
            providerHost: providerHost,
            meteredChargeableRoute: meteredRoute,
            isAutomaticFallback: false,
            network: plan.fencePlan.network.rawValue,
            proxyPorts: proxyPorts,
            denySubprocessExec: plan.fencePlan.denySubprocessExec,
            allowedExecBinary: plan.fencePlan.denySubprocessExec ? spec.binaryPath : nil,
            unfencedOverride: nil,
            writable: false,
            stdinData: Data(plan.prompt.utf8),
            maxCapturedStdoutBytes: Self.roomWorkerStdoutLimitBytes
        )

        do {
            let outcome = try await launcher.run(request)
            if outcome.interruptedBySleep {
                return .failed("interrupted-by-sleep")
            }
            if outcome.stdoutLimitReached {
                return .replyTooLong
            }
            guard outcome.snapshotStatus == "completed" else {
                return .failed("worker-interrupted")
            }
            guard let text = String(data: outcome.stdout, encoding: .utf8) else {
                return .failed("worker-invalid-utf8")
            }
            if text.count > EngineHelperContractV4.maxBodyChars {
                return .replyTooLong
            }
            return .replied(text)
        } catch let launchErr as FencedAgentLaunchError {
            switch launchErr {
            case .providerHostNotApproved:
                return .failed("provider-host-not-approved")
            case .meteredSpendNotConfirmed:
                return .failed("metered-spend-not-confirmed")
            case .automaticFallbackSpendRefused:
                return .failed("automatic-fallback-refused")
            default:
                return .failed("fenced-launch-failed")
            }
        } catch {
            return .failed("fenced-launch-failed")
        }
    }

    // MARK: Cancellation Helpers

    private func cancelSupersededLocalDelivery(_ existing: ActiveDelivery) async {
        let key = Self.attemptKey(deliveryRequestId: existing.deliveryRequestId, attempt: existing.attempt)
        supersededAttempts.insert(key)
        if existing.isPendingRetryApproval {
            invalidatedRetryApprovals.insert(existing.deliveryRequestId)
        } else {
            await stopLocalExecution(for: existing)
        }
        activeSidecars.removeValue(forKey: existing.jobId)?.stop()
        if activeDeliveries[existing.roomId]?.deliveryRequestId == existing.deliveryRequestId,
           activeDeliveries[existing.roomId]?.attempt == existing.attempt {
            activeDeliveries.removeValue(forKey: existing.roomId)
        }
    }

    private func stopLocalExecution(for active: ActiveDelivery) async {
        switch active.transport {
        case .fencedCLI:
            if let launcher = await fencedLauncherProvider() {
                _ = await launcher.cancelJob(jobId: active.jobId)
            }
        case .localOllama:
            await localModelRunner?.cancel(runId: active.localRunId)
        }
    }

    private func clearActiveIfMatching(_ plan: EngineHelperRoomDeliveryPlan) {
        if activeDeliveries[plan.roomId]?.deliveryRequestId == plan.deliveryRequestId,
           activeDeliveries[plan.roomId]?.attempt == plan.attempt {
            activeDeliveries.removeValue(forKey: plan.roomId)
        }
    }

    private static func attemptKey(deliveryRequestId: String, attempt: Int) -> String {
        "\(deliveryRequestId)#\(attempt)"
    }

    private static func createPrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: 0o700)]
        )
        _ = chmod(url.path, 0o700)
    }
}
