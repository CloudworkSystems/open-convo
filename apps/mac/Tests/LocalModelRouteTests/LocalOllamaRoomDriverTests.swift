import Darwin
import Foundation
import ParticipantProcess
import Testing
@testable import LocalModelRoute

/// Real loopback HTTP tests against a fake local Ollama server (`127.0.0.1:<port>`) proving
/// Requirements #4 and #6:
/// - Verified local-only model catalog check + `OllamaClient.bind` per-run alias + streaming `/api/chat` + alias delete.
/// - Refusal of `:cloud` / `remote_host` / `remote_model` models BEFORE sending `/api/chat`.
/// - Refusal of silently changed model digest BEFORE sending `/api/chat`.
/// - Prompt budgeting inside `LocalChatCore`'s 262,144-byte limit reserving output headroom while preserving the addressed tail.
/// - 20,000-character reply cap (`replyTooLong`) and Stop cancellation (`stopped`).
@Suite("LocalOllamaRoomDriver loopback HTTP tests (Requirements #4 & #6)")
struct LocalOllamaRoomDriverTests {
    private static let goodDigest = String(repeating: "a", count: 64)
    private static let otherDigest = String(repeating: "b", count: 64)

    /// Minimal POSIX loopback HTTP server emulating Ollama `/api/tags`, `/api/copy`, `/api/chat`, `/api/delete`.
    private final class FakeOllamaServer: @unchecked Sendable {
        struct Behavior {
            var modelsJSON: [[String: Any]]
            var swapAliasDigestTo: String? = nil
            var chatChunks: [String] = ["Hello from local Ollama!"]
            var holdChatBeforeDone = false
        }

        let port: UInt16
        private let listenFd: Int32
        private let lock = NSLock()
        private var stopped = false
        private var behavior: Behavior
        private var _chatRequests: [Data] = []
        private var _deletedAliases: [String] = []
        private var _copiedAliases: [String] = []
        private var activeFds: Set<Int32> = []
        private let queue: DispatchQueue

        var chatRequestCount: Int { lock.withLock { _chatRequests.count } }
        var lastChatBody: String? { lock.withLock { _chatRequests.last.flatMap { String(data: $0, encoding: .utf8) } } }
        var deletedAliases: [String] { lock.withLock { _deletedAliases } }
        var copiedAliases: [String] { lock.withLock { _copiedAliases } }

        init(behavior: Behavior) throws {
            self.behavior = behavior
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw NSError(domain: "FakeOllama", code: Int(errno)) }
            var reuse: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0, Darwin.listen(fd, 16) == 0 else {
                _ = Darwin.close(fd)
                throw NSError(domain: "FakeOllama", code: Int(errno))
            }
            var actual = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &actual) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.getsockname(fd, $0, &len)
                }
            }
            self.port = UInt16(bigEndian: actual.sin_port)
            self.listenFd = fd
            self.queue = DispatchQueue(label: "fake-ollama-\(self.port)", attributes: .concurrent)
            startAccepting()
        }

        deinit { stop() }

        func stop() {
            let fds: [Int32] = lock.withLock {
                if stopped { return [] }
                stopped = true
                let list = Array(activeFds)
                activeFds.removeAll()
                return list
            }
            _ = Darwin.shutdown(listenFd, SHUT_RDWR)
            _ = Darwin.close(listenFd)
            for fd in fds {
                _ = Darwin.shutdown(fd, SHUT_RDWR)
                _ = Darwin.close(fd)
            }
        }

        private func startAccepting() {
            queue.async { [weak self] in
                guard let self else { return }
                while !self.lock.withLock({ self.stopped }) {
                    var caddr = sockaddr_in()
                    var clen = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let cfd = withUnsafeMutablePointer(to: &caddr) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            Darwin.accept(self.listenFd, $0, &clen)
                        }
                    }
                    if cfd < 0 { break }
                    var noSig: Int32 = 1
                    _ = setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &noSig, socklen_t(MemoryLayout<Int32>.size))
                    self.lock.withLock { _ = self.activeFds.insert(cfd) }
                    self.queue.async { [weak self] in self?.serve(cfd) }
                }
            }
        }

        private func serve(_ fd: Int32) {
            defer {
                lock.withLock { _ = activeFds.remove(fd) }
                _ = Darwin.close(fd)
            }
            guard let req = readRequest(fd) else { return }
            let path = req.path
            let body = req.body

            if path == "/api/tags" {
                let models: [[String: Any]] = lock.withLock { behavior.modelsJSON }
                let payload = (try? JSONSerialization.data(withJSONObject: ["models": models])) ?? Data("{\"models\":[]}".utf8)
                writeHTTP(fd, status: "200 OK", body: payload)
                return
            }
            if path == "/api/copy" {
                if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                   let source = obj["source"] as? String,
                   let dest = obj["destination"] as? String {
                    lock.withLock {
                        _copiedAliases.append(dest)
                        if let existing = behavior.modelsJSON.first(where: { ($0["name"] as? String) == source }) {
                            var copy = existing
                            copy["name"] = dest
                            if let swapped = behavior.swapAliasDigestTo {
                                copy["digest"] = swapped
                            }
                            behavior.modelsJSON.append(copy)
                        }
                    }
                }
                writeHTTP(fd, status: "200 OK", body: Data())
                return
            }
            if path == "/api/delete" {
                if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                   let model = obj["model"] as? String {
                    lock.withLock {
                        _deletedAliases.append(model)
                        behavior.modelsJSON.removeAll { ($0["name"] as? String) == model }
                    }
                }
                writeHTTP(fd, status: "200 OK", body: Data())
                return
            }
            if path == "/api/chat" {
                let (chunks, hold) = lock.withLock { () -> ([String], Bool) in
                    _chatRequests.append(body)
                    return (behavior.chatChunks, behavior.holdChatBeforeDone)
                }
                let header = "HTTP/1.1 200 OK\r\nContent-Type: application/x-ndjson\r\nConnection: close\r\n\r\n"
                writeAll(fd, Data(header.utf8))
                for chunk in chunks {
                    let obj: [String: Any] = ["message": ["role": "assistant", "content": chunk], "done": false]
                    if let line = try? JSONSerialization.data(withJSONObject: obj) {
                        writeAll(fd, line + Data([0x0A]))
                    }
                }
                if hold {
                    // Hold stream open until client cancels/closes socket or server stops.
                    for _ in 0..<100 {
                        if lock.withLock({ stopped }) { return }
                        usleep(50_000)
                    }
                    return
                }
                let doneObj: [String: Any] = ["message": ["role": "assistant", "content": ""], "done": true]
                if let doneLine = try? JSONSerialization.data(withJSONObject: doneObj) {
                    writeAll(fd, doneLine + Data([0x0A]))
                }
                return
            }
            writeHTTP(fd, status: "404 Not Found", body: Data())
        }

        private func readRequest(_ fd: Int32) -> (path: String, body: Data)? {
            var tv = timeval(tv_sec: 5, tv_usec: 0)
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 16_384)
            let sep = Data("\r\n\r\n".utf8)
            var headerEnd: Int? = nil
            var contentLength = 0
            while data.count < 512 * 1024 {
                let n = Darwin.read(fd, &buf, buf.count)
                if n > 0 {
                    data.append(contentsOf: buf[0..<n])
                    if headerEnd == nil, let r = data.range(of: sep) {
                        headerEnd = r.upperBound
                        if let text = String(data: data[..<r.lowerBound], encoding: .utf8) {
                            for line in text.components(separatedBy: "\r\n").dropFirst() {
                                if line.lowercased().hasPrefix("content-length:") {
                                    contentLength = Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces)) ?? 0
                                }
                            }
                        }
                    }
                    if let end = headerEnd, data.count >= end + contentLength { break }
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            guard let end = headerEnd,
                  let header = String(data: data[..<(end - 4)], encoding: .utf8),
                  let first = header.components(separatedBy: "\r\n").first else { return nil }
            let parts = first.split(separator: " ")
            guard parts.count >= 2 else { return nil }
            return (String(parts[1]), Data(data[end..<min(data.count, end + contentLength)]))
        }

        private func writeHTTP(_ fd: Int32, status: String, body: Data) {
            let head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            writeAll(fd, Data(head.utf8) + body)
        }

        private func writeAll(_ fd: Int32, _ data: Data) {
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                    if n > 0 { offset += n } else if n < 0 && errno == EINTR { continue } else { break }
                }
            }
        }
    }

    @Test("Real loopback HTTP round-trip verifies catalog, binds per-run alias, streams chat, and deletes alias")
    func localModelRoundTripSucceeds() async throws {
        let server = try FakeOllamaServer(behavior: .init(
            modelsJSON: [[
                "name": "llama3.2:latest",
                "digest": Self.goodDigest,
                "capabilities": ["completion"],
            ]],
            chatChunks: ["Draft ", "complete."]
        ))
        defer { server.stop() }

        let driver = LocalOllamaRoomDriver(endpoint: OllamaEndpoint(port: server.port))
        let runId = UUID().uuidString.lowercased()
        let outcome = await driver.runTurn(
            runId: runId,
            sessionId: "room-1",
            requestedModel: "llama3.2:latest@\(Self.goodDigest)",
            prompt: "Summarize the brief."
        )
        #expect(outcome == .replied("Draft complete."))
        #expect(server.chatRequestCount == 1)
        #expect(server.copiedAliases.count == 1)
        // Wait briefly for detached alias cleanup task to hit DELETE /api/delete.
        try await Task.sleep(for: .milliseconds(150))
        #expect(server.deletedAliases == server.copiedAliases)
    }

    @Test("Cloud-backed or remote Ollama models are refused BEFORE sending /api/chat")
    func refusesCloudAndRemoteModels() async throws {
        let server = try FakeOllamaServer(behavior: .init(
            modelsJSON: [
                [
                    "name": "qwen3:cloud",
                    "digest": Self.goodDigest,
                    "capabilities": ["completion"],
                ],
                [
                    "name": "remote-mirror:latest",
                    "digest": Self.goodDigest,
                    "capabilities": ["completion"],
                    "remote_host": "https://ollama.com",
                ],
            ]
        ))
        defer { server.stop() }

        let driver = LocalOllamaRoomDriver(endpoint: OllamaEndpoint(port: server.port))
        let cloudRes = await driver.runTurn(
            runId: UUID().uuidString.lowercased(),
            sessionId: "room-1",
            requestedModel: "qwen3:cloud",
            prompt: "Hello"
        )
        let remoteRes = await driver.runTurn(
            runId: UUID().uuidString.lowercased(),
            sessionId: "room-1",
            requestedModel: "remote-mirror:latest",
            prompt: "Hello"
        )
        #expect(cloudRes == .refused(reason: "local-model-cloud-refused"))
        #expect(remoteRes == .refused(reason: "local-model-cloud-refused"))
        #expect(server.chatRequestCount == 0)
    }

    @Test("Silently changed model digest is refused BEFORE sending /api/chat (catalog and bind checks)")
    func refusesChangedModelDigest() async throws {
        // 1. Catalog digest differs from pinned model@digest
        let server1 = try FakeOllamaServer(behavior: .init(
            modelsJSON: [[
                "name": "llama3.2:latest",
                "digest": Self.otherDigest,
                "capabilities": ["completion"],
            ]]
        ))
        defer { server1.stop() }
        let driver1 = LocalOllamaRoomDriver(endpoint: OllamaEndpoint(port: server1.port))
        let res1 = await driver1.runTurn(
            runId: UUID().uuidString.lowercased(),
            sessionId: "room-1",
            requestedModel: "llama3.2:latest@\(Self.goodDigest)",
            prompt: "Hello"
        )
        #expect(res1 == .refused(reason: "local-model-changed"))
        #expect(server1.chatRequestCount == 0)

        // 2. Digest swaps between catalog read and alias bind
        let server2 = try FakeOllamaServer(behavior: .init(
            modelsJSON: [[
                "name": "llama3.2:latest",
                "digest": Self.goodDigest,
                "capabilities": ["completion"],
            ]],
            swapAliasDigestTo: Self.otherDigest
        ))
        defer { server2.stop() }
        let driver2 = LocalOllamaRoomDriver(endpoint: OllamaEndpoint(port: server2.port))
        let res2 = await driver2.runTurn(
            runId: UUID().uuidString.lowercased(),
            sessionId: "room-1",
            requestedModel: "llama3.2:latest",
            prompt: "Hello"
        )
        #expect(res2 == .refused(reason: "local-model-changed"))
        #expect(server2.chatRequestCount == 0)
    }

    @Test("Long room history is trimmed inside 262,144-byte budget reserving output headroom and keeping addressed message")
    func promptBudgetReservesOutputHeadroomAndRetainsAddressedTail() async throws {
        let server = try FakeOllamaServer(behavior: .init(
            modelsJSON: [[
                "name": "llama3.2:latest",
                "digest": Self.goodDigest,
                "capabilities": ["completion"],
            ]],
            chatChunks: ["Tail acknowledged."]
        ))
        defer { server.stop() }

        let driver = LocalOllamaRoomDriver(endpoint: OllamaEndpoint(port: server.port), reservedOutputBytes: 65_536)
        let hugeHistory = String(repeating: "OLD-HISTORY-LINE ", count: 20_000) // ~340 KB > 262,144
        let addressed = "ADDRESSED-MESSAGE-CANARY: please answer this exact question."
        let outcome = await driver.runTurn(
            runId: UUID().uuidString.lowercased(),
            sessionId: "room-1",
            requestedModel: "llama3.2:latest",
            prompt: hugeHistory + "\n" + addressed
        )
        #expect(outcome == .replied("Tail acknowledged."))
        let sentBody = try #require(server.lastChatBody)
        #expect(sentBody.contains(addressed))
        #expect(sentBody.contains("Earlier room history trimmed"))
        #expect(sentBody.utf8.count <= LocalChatLimits.contract.maxContextInputOutputBytes - 60_000)
    }

    @Test("Reply over 20,000 characters returns replyTooLong; cancel(runId:) stops in-flight stream")
    func replyTooLongAndCancel() async throws {
        let longServer = try FakeOllamaServer(behavior: .init(
            modelsJSON: [[
                "name": "llama3.2:latest",
                "digest": Self.goodDigest,
                "capabilities": ["completion"],
            ]],
            chatChunks: [String(repeating: "x", count: 12_000), String(repeating: "y", count: 10_000)]
        ))
        defer { longServer.stop() }
        let longDriver = LocalOllamaRoomDriver(endpoint: OllamaEndpoint(port: longServer.port))
        let tooLong = await longDriver.runTurn(
            runId: UUID().uuidString.lowercased(),
            sessionId: "room-1",
            requestedModel: "llama3.2:latest",
            prompt: "Write a novel"
        )
        #expect(tooLong == .replyTooLong)

        let slowServer = try FakeOllamaServer(behavior: .init(
            modelsJSON: [[
                "name": "llama3.2:latest",
                "digest": Self.goodDigest,
                "capabilities": ["completion"],
            ]],
            chatChunks: ["Working..."],
            holdChatBeforeDone: true
        ))
        defer { slowServer.stop() }
        let slowDriver = LocalOllamaRoomDriver(endpoint: OllamaEndpoint(port: slowServer.port))
        let runId = UUID().uuidString.lowercased()
        let task = Task {
            await slowDriver.runTurn(
                runId: runId,
                sessionId: "room-1",
                requestedModel: "llama3.2:latest",
                prompt: "Take your time"
            )
        }
        try await Task.sleep(for: .milliseconds(150))
        await slowDriver.cancel(runId: runId)
        let stoppedOutcome = await task.value
        #expect(stoppedOutcome == .stopped)
    }
}
