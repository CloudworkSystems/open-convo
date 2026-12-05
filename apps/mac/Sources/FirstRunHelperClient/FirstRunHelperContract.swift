import DeskHost
import Foundation

// The first-run helper's wire, contract v2 (docs/engine-helper-contract-v2.md).
// The app checks only the envelope of each reply: a JSON object that echoes
// the request's `v`, `requestId` and `operation`, with `outcome` `ok` or
// `refused`. What an `ok` reply holds is handed to the Desk as it is.

public enum FirstRunHelperContract {
    public static let version = 2
    /// Every operation the app sends. A helper whose `hello` leaves one out
    /// isn't kept: setup would start and then break at that step.
    public static let operations: Set<String> = Set(FirstRunRequest.allCases.map(\.rawValue)).union(["hello", "bye"])

    /// Whether a `hello` reply's `operations` lists every operation the app
    /// sends. Names the app doesn't know are allowed.
    static func offersEveryOperation(_ value: JSONValue?) -> Bool {
        guard case .array(let listed)? = value else { return false }
        return operations.isSubset(of: Set(listed.compactMap(\.stringValue)))
    }
    /// Longest reply line read, in bytes: the helper's 1 MiB limit plus
    /// 64 KiB. Anything longer is a bad reply.
    public static let maxReplyBytes = 1_048_576 + 65_536
    /// Longest request line sent, newline included: the helper refuses a
    /// longer one without reading it, so the app never sends one.
    public static let maxRequestBytes = 65_536
    /// The helper's own refusal reasons. A refused reply with any other
    /// reason is a bad reply.
    public static let refusalReasons: Set<String> = [
        "malformed-envelope", "unsupported-version", "unknown-operation", "unknown-field", "invalid-payload",
        "payload-too-large", "unknown-question", "unknown-fact", "no-room-tools", "memory-locked"
    ]
}

/// How long the app waits for each reply (the contract's "Waiting Times").
public struct FirstRunHelperWaits: Equatable, Sendable {
    /// `hello`, `bye` and every request that doesn't ask an AI tool.
    public var short: Duration
    /// `setup.check`.
    public var setup: Duration
    /// `interview.answer`, `later.answer` and `room.ask`, which ask an AI tool.
    public var asksAI: Duration

    public init(short: Duration = .seconds(5), setup: Duration = .seconds(30), asksAI: Duration = .seconds(240)) {
        self.short = short
        self.setup = setup
        self.asksAI = asksAI
    }

    public func wait(for request: FirstRunRequest) -> Duration {
        switch request {
        case .setupCheck: return setup
        case .interviewAnswer, .laterAnswer, .roomAsk: return asksAI
        case .interviewNext, .interviewSkip, .interviewStop, .factDecide, .factsShare, .laterNext, .laterSkip, .laterSet:
            return short
        }
    }
}

/// One reply, as far as the app reads it.
enum FirstRunHelperReply: Equatable {
    /// The `ok` fields beyond the envelope.
    case ok([String: JSONValue])
    /// The helper's own reason, one of `refusalReasons`.
    case refused(String)
    /// Not the contract's envelope.
    case bad
}

enum FirstRunHelperCodec {
    static let echoKeys: Set<String> = ["v", "requestId", "operation", "outcome"]

    static func requestLine(id: String, operation: String, payload: [String: JSONValue]) -> Data {
        var line = JSONValue.object([
            "v": .number(Double(FirstRunHelperContract.version)), "requestId": .string(id),
            "operation": .string(operation), "payload": .object(payload)
        ]).canonicalData()
        line.append(0x0A)
        return line
    }

    /// Reads one reply line against the request it answers.
    static func read(_ line: Data, id: String, operation: String) -> FirstRunHelperReply {
        guard let value = try? JSONValue.decode(line), var object = value.objectValue,
              object["v"]?.safeIntegerValue == FirstRunHelperContract.version,
              object["requestId"]?.stringValue == id, object["operation"]?.stringValue == operation else { return .bad }
        switch object["outcome"]?.stringValue {
        case "ok":
            for key in echoKeys { object.removeValue(forKey: key) }
            return .ok(object)
        case "refused":
            guard Set(object.keys) == echoKeys.union(["reason"]), let reason = object["reason"]?.stringValue,
                  FirstRunHelperContract.refusalReasons.contains(reason) else { return .bad }
            return .refused(reason)
        default:
            return .bad
        }
    }
}
