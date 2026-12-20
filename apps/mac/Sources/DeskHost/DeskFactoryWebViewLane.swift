import Foundation

/// The ONLY four build-safe (factory) operations the Desk WebView may ever invoke, and ONLY
/// when True Convo Test's `EngineJoin` attaches a `DeskFactoryWebViewLane`
/// (docs/plans/engine-join-factory.md).
///
/// In the real shipping app (`factoryLane == nil`), EVERY `factory.*` operation returns
/// `unknown-operation`. Even in True Convo Test, all eleven native-only build operations
/// (`factory.prepare`, `factory.start`, `factory.next`, `factory.phase.claim`,
/// `factory.phase.record`, `factory.reconcile`, `factory.approval.reissue`,
/// `factory.export.decide`, `factory.export.begin`, `factory.export.finish`,
/// `factory.discard`) are NOT in this enum and ALWAYS return `unknown-operation` from
/// WebView JavaScript.
public enum DeskFactoryWebViewOperation: String, CaseIterable, Equatable, Sendable {
    case list = "factory.list"
    case get = "factory.get"
    case stop = "factory.stop"
    /// Zero-side-effect UI signal asking native AppKit to focus the Work Order sheet.
    case workOrderOpen = "factory.workOrderOpen"

    public static let allowedNames: Set<String> = Set(allCases.map(\.rawValue))

    /// Native-only operations that MUST NEVER be reachable from WebView JavaScript.
    public static let forbiddenNativeOnlyNames: Set<String> = [
        "factory.prepare",
        "factory.start",
        "factory.next",
        "factory.phase.claim",
        "factory.phase.record",
        "factory.reconcile",
        "factory.approval.reissue",
        "factory.export.decide",
        "factory.export.begin",
        "factory.export.finish",
        "factory.discard",
    ]
}

/// Validated WebView build-safe request envelope (admitted ONLY for the 4 allowed ops).
public struct DeskFactoryWebViewRequest: Equatable, Sendable {
    public let requestId: UUID
    public let connectionId: String
    public let generation: Int
    public let operation: DeskFactoryWebViewOperation
    public let payload: [String: JSONValue]

    public init(requestId: UUID,
                connectionId: String,
                generation: Int,
                operation: DeskFactoryWebViewOperation,
                payload: [String: JSONValue]) {
        self.requestId = requestId
        self.connectionId = connectionId
        self.generation = generation
        self.operation = operation
        self.payload = payload
    }

    public var requestIdString: String { requestId.canonicalString }

    public var echo: HostEcho {
        HostEcho(
            requestId: requestIdString,
            connectionId: connectionId,
            generation: generation,
            operation: operation.rawValue
        )
    }
}

/// Native lane handling the 4 WebView build-safe operations in True Convo Test only.
/// Always `nil` in the real shipping app.
public protocol DeskFactoryWebViewLane: Sendable {
    func handle(_ request: DeskFactoryWebViewRequest) async -> HostResponse
    /// Same handler with a MainActor liveness check evaluated right before UI side effects.
    func handle(_ request: DeskFactoryWebViewRequest,
                isStillActive: @escaping @MainActor @Sendable () -> Bool) async -> HostResponse
    /// Called on Desk window close, lock, or app quit so active build workers tear down cleanly.
    func handleWindowClosed() async
}

public extension DeskFactoryWebViewLane {
    func handle(_ request: DeskFactoryWebViewRequest,
                isStillActive: @escaping @MainActor @Sendable () -> Bool) async -> HostResponse {
        _ = isStillActive
        return await handle(request)
    }
}

/// Strict envelope decoder for the 4 allowed WebView build-safe operations.
/// Returns `nil` for every non-factory or native-only `factory.*` name so the normal
/// `HostRequest` decoder handles it (and refuses native-only `factory.*` as `unknown-operation`).
public enum DeskFactoryWebViewRequestDecoder {
    public static let workOrderOpenPayloadKeys: Set<String> = ["jobId", "roomId", "proposalId"]

    public enum DecodeResult: Equatable, Sendable {
        case request(DeskFactoryWebViewRequest)
        case rejected(HostRequestRejection)
    }

    public static func decodeIfAllowedFactoryOperation(_ value: JSONValue) -> DecodeResult? {
        guard case .object(let fields) = value,
              let operationName = fields["operation"]?.stringValue,
              let operation = DeskFactoryWebViewOperation(rawValue: operationName) else {
            return nil
        }

        var echo = HostEcho()
        if let requestId = fields["requestId"]?.stringValue, requestId.utf8.count <= HostRequest.maxEchoedStringBytes {
            echo.requestId = requestId
        }
        if let connectionId = fields["connectionId"]?.stringValue, connectionId.utf8.count <= HostRequest.maxConnectionIdBytes {
            echo.connectionId = connectionId
        }
        if let generation = fields["generation"]?.safeIntegerValue { echo.generation = generation }
        if operationName.utf8.count <= HostRequest.maxEchoedStringBytes {
            echo.operation = operationName
        }

        guard fields["v"]?.safeIntegerValue == DeskHost.protocolVersion else {
            return .rejected(HostRequestRejection(.unsupportedVersion, echo: echo))
        }
        guard let requestId = fields["requestId"]?.canonicalUUIDv4Value else {
            return .rejected(HostRequestRejection(.invalidIdentity, echo: echo))
        }
        guard let connectionId = fields["connectionId"]?.stringValue, !connectionId.isEmpty,
              connectionId.utf8.count <= HostRequest.maxConnectionIdBytes else {
            return .rejected(HostRequestRejection(.invalidIdentity, echo: echo))
        }
        guard let generation = fields["generation"]?.safeIntegerValue else {
            return .rejected(HostRequestRejection(.malformedEnvelope, echo: echo))
        }
        guard Set(fields.keys).isSubset(of: HostRequest.envelopeKeys) else {
            return .rejected(HostRequestRejection(.unknownField, echo: echo))
        }
        guard let payload = fields["payload"]?.objectValue else {
            return .rejected(HostRequestRejection(.malformedEnvelope, echo: echo))
        }
        if operation == .workOrderOpen {
            guard Set(payload.keys).isSubset(of: workOrderOpenPayloadKeys) else {
                return .rejected(HostRequestRejection(.unknownField, echo: echo))
            }
            for (_, val) in payload {
                guard val.stringValue != nil else {
                    return .rejected(HostRequestRejection(.malformedEnvelope, echo: echo))
                }
            }
        }

        return .request(DeskFactoryWebViewRequest(
            requestId: requestId,
            connectionId: connectionId,
            generation: generation,
            operation: operation,
            payload: payload
        ))
    }
}
