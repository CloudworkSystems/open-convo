@testable import DeskHost
import Foundation
import Testing

// `firstRun.ask` (participant contract section 22) through DeskHostProtocol,
// with a scripted first-run client. Invented data only; no helper process.

/// Answers from a script and records what it was asked.
final class ScriptedFirstRun: FirstRunAsking, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [(FirstRunRequest, [String: JSONValue])] = []
    let answer: @Sendable (FirstRunRequest, [String: JSONValue]) -> FirstRunAnswer
    /// Awaited before answering, when set.
    let gate: MutationGate?

    init(gate: MutationGate? = nil, answer: @escaping @Sendable (FirstRunRequest, [String: JSONValue]) -> FirstRunAnswer) {
        self.gate = gate
        self.answer = answer
    }

    var calls: [(FirstRunRequest, [String: JSONValue])] { lock.withLock { asked } }

    func ask(_ request: FirstRunRequest, body: [String: JSONValue]) async -> FirstRunAnswer {
        lock.withLock { asked.append((request, body)) }
        if let gate { await gate.wait() }
        return answer(request, body)
    }
}

@Suite("firstRun.ask through the Desk host")
struct FirstRunAskTests {
    static let seven = ["host.capabilities", "workspace.read", "workspace.commitProof", "dictation.bindDraft", "dictation.unbindDraft",
                        "workspace.reconcile", "dictation.receipt"]
    static let five = ["participant.availability", "participant.start", "participant.stop", "participant.status", "participant.events"]

    static let inventedReply: [String: JSONValue] = [
        "intro": .string("Four short questions, invented for this test."),
        "question": .object(["id": .string("q-invented-1"), "ask": .string("What do you do all day?"),
                             "number": .number(1), "total": .number(4)])
    ]

    static func ask(_ harness: HostHarness, _ name: String = "interview.next", body: JSONValue = .object([:])) -> HostRequest {
        harness.request(.firstRunAsk, payload: ["request": .string(name), "body": body])
    }

    @Test("The four lists a page may see: the seven, plus the five, plus firstRun.ask last")
    func advertisedLists() async throws {
        #expect(HostOperation.advertised(withParticipants: false, withFirstRun: false).map(\.rawValue) == Self.seven)
        #expect(HostOperation.advertised(withParticipants: true, withFirstRun: false).map(\.rawValue) == Self.seven + Self.five)
        #expect(HostOperation.advertised(withParticipants: false, withFirstRun: true).map(\.rawValue) == Self.seven + ["firstRun.ask"])
        #expect(HostOperation.advertised(withParticipants: true, withFirstRun: true).map(\.rawValue) == Self.seven + Self.five + ["firstRun.ask"])
        #expect(!HostOperation.firstRunAsk.isParticipant)
        #expect(!HostOperation.firstRunAsk.waitsForOwedParticipantWrites)

        let plain = try HostHarness()
        defer { plain.clean() }
        #expect(!plain.host.acceptsFirstRun)
        #expect(await plain.host.handle(plain.request(.capabilities)).capabilities?["operations"] == .array(Self.seven.map { .string($0) }))

        let wired = try HostHarness(info: HostHarness.info.withFirstRun(ScriptedFirstRun { _, _ in .reply([:]) }))
        defer { wired.clean() }
        #expect(wired.host.acceptsFirstRun)
        #expect(await wired.host.handle(wired.request(.capabilities)).capabilities?["operations"]
                == .array((Self.seven + ["firstRun.ask"]).map { .string($0) }))

        let pin = try #require(ParticipantPin(id: "claude-code", label: "Claude Code", model: "invented-pinned-model", executionHost: "this-mac"))
        let both = try HostHarness(participants: ParticipantHostConfiguration(pin: pin),
                                   info: HostHarness.info.withFirstRun(ScriptedFirstRun { _, _ in .reply([:]) }))
        defer { both.clean() }
        #expect(await both.host.handle(both.request(.capabilities)).capabilities?["operations"]
                == .array((Self.seven + Self.five + ["firstRun.ask"]).map { .string($0) }))
    }

    @Test("Without the first-run helper the name is an unknown operation, on the byte path and the typed path, before anything else")
    func unknownWithoutHelper() async throws {
        let harness = try HostHarness()
        defer { harness.clean() }
        let typed = Self.ask(harness)
        #expect(await harness.host.handle(typed) == .refused(.unknownOperation, echo: typed.echo))
        #expect(await harness.host.handleFirstRun(typed) == .refused(.unknownOperation, echo: typed.echo))
        let bytes = envelopeJSON(["operation": "\"firstRun.ask\"", "connectionId": "\"guessed\"", "generation": "9"],
                                 extra: ["path": "\"/tmp\""])
        #expect(await harness.host.handle(data: bytes).reason == .unknownOperation, "refused before the connection and envelope-key checks")
        #expect(throws: HostRequestRejection.self) { try HostRequest.decode(bytes) }
    }

    @Test("A round trip: the request and body reach the client as sent, and its reply comes back under `reply`")
    func roundTrip() async throws {
        let client = ScriptedFirstRun { _, _ in .reply(Self.inventedReply) }
        let harness = try HostHarness(info: HostHarness.info.withFirstRun(client))
        defer { harness.clean() }
        let body: JSONValue = .object(["questionId": .string("q-invented-1"), "answer": .string("I bake invented bread.")])
        let request = Self.ask(harness, "interview.answer", body: body)
        let reply = await harness.host.handle(request)
        #expect(reply == .ok(request.echo, ["reply": .object(Self.inventedReply)]))
        #expect(Set(reply.jsonValue.objectValue.map { Array($0.keys) } ?? []) == HostResponse.baseKeys.union(["reply"]))
        #expect(client.calls.count == 1)
        #expect(client.calls.first?.0 == .interviewAnswer && client.calls.first.map { JSONValue.object($0.1) } == body)

        // The byte path, as the page sends it.
        let id = UUID().canonicalString
        let bytes = envelopeJSON(["requestId": "\"\(id)\"", "connectionId": "\"\(harness.connection.id)\"",
                                  "generation": "\(harness.connection.generation)", "operation": "\"firstRun.ask\"",
                                  "payload": "{\"request\":\"setup.check\",\"body\":{\"again\":true}}"])
        let byteReply = await harness.host.handle(data: bytes)
        #expect(byteReply.outcome == .ok && byteReply.requestId == id && byteReply.fields["reply"] == .object(Self.inventedReply))
        #expect(client.calls.last?.0 == .setupCheck && client.calls.last?.1 == ["again": .bool(true)])
        #expect(try harness.store.read().revision == 0, "nothing touches the workspace store")
    }

    @Test("Refusals: the helper's own reason, each of the host's four, and the payload's fixed reasons")
    func refusals() async throws {
        let reasons = ["invalid-payload", "no-room-tools"] + FirstRunRefusal.allCases.map(\.rawValue)
        #expect(FirstRunRefusal.allCases.map(\.rawValue) == ["first-run-off", "first-run-stopped", "first-run-timeout", "first-run-busy"])
        for reason in reasons {
            let harness = try HostHarness(info: HostHarness.info.withFirstRun(ScriptedFirstRun { _, _ in .refused(reason) }))
            defer { harness.clean() }
            let request = Self.ask(harness, "room.ask", body: .object(["question": .string("Invented?")]))
            let reply = await harness.host.handle(request)
            #expect(reply.outcome == .refused && reply.fields == ["reason": .string(reason)], "\(reason)")
            #expect(reply.echo == request.echo)
        }

        let client = ScriptedFirstRun { _, _ in .reply([:]) }
        let harness = try HostHarness(info: HostHarness.info.withFirstRun(client))
        defer { harness.clean() }
        let cases: [([String: JSONValue], HostRefusal)] = [
            (["request": .string("interview.next"), "body": .object([:]), "extra": .bool(true)], .unknownField),
            (["request": .string("interview.next")], .malformedEnvelope),
            (["body": .object([:])], .malformedEnvelope),
            (["request": .string("hello"), "body": .object([:])], .malformedEnvelope),
            (["request": .string("bye"), "body": .object([:])], .malformedEnvelope),
            (["request": .string("interview.next"), "body": .array([])], .malformedEnvelope),
            (["request": .number(1), "body": .object([:])], .malformedEnvelope),
            ([:], .malformedEnvelope)
        ]
        for (payload, reason) in cases {
            let request = harness.request(.firstRunAsk, payload: payload)
            #expect(await harness.host.handle(request) == .refused(reason, echo: request.echo), "\(payload)")
        }
        let stale = harness.request(.firstRunAsk, payload: ["request": .string("interview.next"), "body": .object([:])],
                                    generation: harness.connection.generation + 1)
        #expect(await harness.host.handle(stale).reason == .staleGeneration)
        let guessed = harness.request(.firstRunAsk, payload: ["request": .string("interview.next"), "body": .object([:])],
                                      connection: HostConnection(id: "guessed", generation: harness.connection.generation))
        #expect(await harness.host.handle(guessed).reason == .unknownConnection)
        let long = harness.request(.firstRunAsk, payload: [
            "request": .string("interview.answer"),
            "body": .object(["answer": .string(String(repeating: "x", count: ProofLimits.textItemBytes + 1))])
        ])
        #expect(await harness.host.handle(long).reason == .textTooLarge)
        #expect(client.calls.isEmpty, "no refused request reaches the helper")
    }

    @Test("It never waits behind the workspace barrier: answered while a commit holds it")
    func notBehindTheBarrier() async throws {
        let executor = GatedExecutor()
        let client = ScriptedFirstRun { _, _ in .reply(Self.inventedReply) }
        let harness = try HostHarness(executor: executor, info: HostHarness.info.withFirstRun(client))
        defer { harness.clean() }
        let commit = Task { await harness.commit("held", expectedRevision: 0) }
        await executor.gate.waitForArrival()
        #expect(await harness.host.outstandingMutation != nil, "the commit holds the barrier")
        let request = Self.ask(harness)
        #expect(await harness.host.handle(request).outcome == .ok)
        #expect(await harness.host.handleFirstRun(request).outcome == .ok)
        await executor.gate.open()
        #expect(await commit.value.outcome == .ok)
    }

    @Test("A long helper request holds nothing: other requests are answered meanwhile")
    func longRequestHoldsNothing() async throws {
        let gate = MutationGate()
        let client = ScriptedFirstRun(gate: gate) { _, _ in .reply([:]) }
        let harness = try HostHarness(info: HostHarness.info.withFirstRun(client))
        defer { harness.clean() }
        let asking = Task { await harness.host.handle(Self.ask(harness, "room.ask", body: .object(["question": .string("Invented?")]))) }
        await gate.waitForArrival()
        #expect(await harness.host.handle(harness.readRequest()).outcome == .ok)
        #expect(await harness.commit("meanwhile", expectedRevision: 0).outcome == .ok)
        await gate.open()
        #expect(await asking.value.outcome == .ok)
    }
}
