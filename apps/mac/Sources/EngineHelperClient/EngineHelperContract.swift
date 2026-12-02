import Foundation

// The engine helper's wire, contract v1 (docs/engine-helper-contract.md).
// These types are the only shapes the app accepts: a reply that doesn't fit
// them is a bad reply, never a guess.

public enum EngineHelperContract {
    public static let version = 1
    public static let operations = ["hello", "runs.list", "runs.get", "bye"]
    /// Longest reply line read, in bytes: the helper's 1 MiB limit plus
    /// 64 KiB. Anything longer is a bad reply.
    public static let maxReplyBytes = 1_048_576 + 65_536
}

/// What `hello` answers.
public struct EngineHelperHello: Equatable, Sendable, Decodable {
    public let name: String
    public let helperVersion: String
    public let contractVersion: Int
    public let operations: [String]
    /// `ready`, `missing` or `unreadable`.
    public let logbook: String
}

public struct EngineHelperStepCount: Equatable, Sendable, Decodable {
    public let total: Int
    public let passed: Int
    public let failed: Int
}

/// One run, as `runs.list` lists it and `runs.get` heads it.
public struct EngineHelperRunSummary: Equatable, Sendable, Decodable, Identifiable {
    public let runId: String
    public let kind: String?
    /// The job's short title, at most 200 characters.
    public let task: String?
    public let status: String?
    public let failure: String?
    public let lanes: [String: String]
    public let startedAt: String?
    public let endedAt: String?
    public let steps: EngineHelperStepCount

    public var id: String { runId }
}

public struct EngineHelperRunList: Equatable, Sendable, Decodable {
    /// `ready` or `missing` (no logbook yet: the list is empty).
    public let logbook: String
    public let runs: [EngineHelperRunSummary]
    /// True when the helper's limits left runs out.
    public let truncated: Bool

    /// The Runs screen's line for a cut list.
    public static let truncatedNote = "Some jobs aren't shown."
}

public struct EngineHelperCheckItem: Equatable, Sendable, Decodable {
    public let item: String?
    public let ok: Bool
    public let note: String?
}

public struct EngineHelperCheck: Equatable, Sendable, Decodable {
    public let gate: String?
    public let attempt: Int?
    public let passed: Bool
    public let items: [EngineHelperCheckItem]
    public let at: String?
}

public struct EngineHelperStep: Equatable, Sendable, Decodable {
    public let name: String?
    public let kind: String?
    public let owner: String?
    public let status: String?
    public let attempt: Int
    public let error: String?
    public let startedAt: String?
    public let endedAt: String?
    public let checks: [EngineHelperCheck]
}

/// An event's outline: never its stored payload.
public struct EngineHelperEvent: Equatable, Sendable, Decodable {
    public let type: String?
    public let name: String?
    public let step: String?
    public let at: String?
    public let durationMs: Int?
}

public struct EngineHelperRunDetail: Equatable, Sendable, Decodable {
    public let run: EngineHelperRunSummary
    public let steps: [EngineHelperStep]
    public let events: [EngineHelperEvent]
    /// True when the helper's limits left steps, checks or events out.
    public let truncated: Bool

    /// The Runs screen's line for a cut job.
    public static let truncatedNote = "Some steps of this job aren't shown."
}

/// The envelope fields every reply carries.
struct EngineHelperReplyHead: Decodable {
    let v: Int
    let requestId: String?
    let operation: String?
    let outcome: String
    let reason: String?
}

/// Why a request didn't give an answer. Each has plain words for the screen.
public enum EngineHelperError: Error, Equatable, Sendable {
    /// The helper isn't running (not started, stopped, or refused to start).
    case notRunning
    /// No reply within the time limit: the helper was ended.
    case stuck
    /// The helper ended while a request waited.
    case stopped
    /// The helper refused the request, with its reason.
    case refused(String)
    /// A reply that isn't the contract's shape.
    case badReply

    public var plainWords: String {
        switch self {
        case .notRunning: return "The engine isn't running."
        case .stuck: return "The engine stopped answering, so it was closed. You can try again."
        case .stopped: return "The engine stopped. You can try again."
        case .refused: return "The engine couldn't answer that."
        case .badReply: return "The engine sent something this app doesn't understand, so it was closed."
        }
    }
}

/// Builds request lines and reads reply lines.
enum EngineHelperCodec {
    static func requestLine(id: String, operation: String, payload: [String: Any]) -> Data? {
        let object: [String: Any] = ["v": EngineHelperContract.version, "requestId": id, "operation": operation, "payload": payload]
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        data.append(0x0A)
        return data
    }

    /// The reply's head, checked against the request it answers.
    static func head(_ line: Data, id: String, operation: String) -> Result<EngineHelperReplyHead, EngineHelperError> {
        guard let head = try? JSONDecoder().decode(EngineHelperReplyHead.self, from: line), head.v == 1,
              head.requestId == id, head.operation == operation else { return .failure(.badReply) }
        switch head.outcome {
        case "ok": return .success(head)
        case "refused": return .failure(.refused(head.reason ?? "unknown"))
        default: return .failure(.badReply)
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ line: Data, id: String, operation: String) -> Result<T, EngineHelperError> {
        switch head(line, id: id, operation: operation) {
        case .failure(let error): return .failure(error)
        case .success:
            guard let value = try? JSONDecoder().decode(type, from: line) else { return .failure(.badReply) }
            return .success(value)
        }
    }
}
