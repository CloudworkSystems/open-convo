import Foundation

// `firstRun.ask` (docs/desk-native-participant-contract.md section 22): the
// first-run screens' one host operation. The page names one of the first-run
// helper's requests and its body; the host hands both to the helper
// (contract v2, docs/engine-helper-contract-v2.md) and gives back the
// helper's reply, or a refusal. Nothing here starts a process: the helper's
// client is given to the host through `HostInfo.firstRun`, in True Convo
// Test only.

/// The helper requests a page may name: every v2 operation except `hello`
/// and `bye`, which only the app sends.
public enum FirstRunRequest: String, CaseIterable, Sendable {
    case setupCheck = "setup.check"
    case interviewNext = "interview.next"
    case interviewAnswer = "interview.answer"
    case interviewSkip = "interview.skip"
    case interviewStop = "interview.stop"
    case factDecide = "fact.decide"
    case factsShare = "facts.share"
    case roomAsk = "room.ask"
    case laterNext = "later.next"
    case laterAnswer = "later.answer"
    case laterSkip = "later.skip"
    case laterSet = "later.set"
}

/// The host's own reasons when the helper gives no answer of its own.
public enum FirstRunRefusal: String, CaseIterable, Sendable {
    /// Not True Convo Test, or the settings are missing or refused.
    case off = "first-run-off"
    /// The helper isn't running, crashed, sent a bad reply or speaks another version.
    case stopped = "first-run-stopped"
    /// No reply within the request's waiting time; the helper was ended.
    case timeout = "first-run-timeout"
    /// A request is already running.
    case busy = "first-run-busy"
}

/// What the helper's client answers.
public enum FirstRunAnswer: Equatable, Sendable {
    /// The helper's `ok` reply with `v`, `requestId`, `operation` and
    /// `outcome` removed.
    case reply([String: JSONValue])
    /// The helper's own refusal reason, or a `FirstRunRefusal` raw value.
    case refused(String)

    public static func refused(_ reason: FirstRunRefusal) -> FirstRunAnswer { .refused(reason.rawValue) }
}

/// The first-run helper's client, as the host sees it.
public protocol FirstRunAsking: Sendable {
    func ask(_ request: FirstRunRequest, body: [String: JSONValue]) async -> FirstRunAnswer
}

/// The operation's own steps, after the envelope decoded with first-run
/// names accepted.
public enum FirstRunAsk {
    public static let payloadKeys: Set<String> = ["request", "body"]

    /// v1's preflight (depth, connection and generation, longest text
    /// item), then the payload: a key other than `request` and `body` is
    /// `unknown-field`; a missing key, a `request` that isn't one of
    /// `FirstRunRequest`'s names, or a `body` that isn't an object is
    /// `malformed-envelope`. Then the helper is asked. Never takes the
    /// workspace barrier and never touches the store.
    public static func handle(_ request: HostRequest, connections: ConnectionRegistry,
                              asker: any FirstRunAsking) async -> HostResponse {
        let echo = request.echo
        if let refusal = HostPreflight.check(request, connections: connections) { return .refused(refusal, echo: echo) }
        guard Set(request.payload.keys).isSubset(of: payloadKeys) else { return .refused(.unknownField, echo: echo) }
        guard let name = request.payload["request"]?.stringValue, let helperRequest = FirstRunRequest(rawValue: name),
              let body = request.payload["body"]?.objectValue else {
            return .refused(.malformedEnvelope, echo: echo)
        }
        switch await asker.ask(helperRequest, body: body) {
        case .reply(let reply):
            return .ok(echo, ["reply": .object(reply)])
        case .refused(let reason):
            return HostResponse(echo: echo, outcome: .refused, fields: ["reason": .string(reason)])
        }
    }
}
