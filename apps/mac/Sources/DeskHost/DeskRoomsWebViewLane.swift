import Foundation

/// The ONLY six meeting-room operations the Desk WebView may ever invoke, and ONLY
/// when True Convo Test's `EngineJoin` attaches a `DeskRoomsWebViewLane`
/// (docs/plans/engine-join-rooms.md, D3 & Requirement #3).
///
/// In the real shipping app (`roomsLane == nil`), EVERY `rooms.*` operation returns
/// `unknown-operation`. Even in True Convo Test, all twelve native-only room operations
/// (`rooms.delivery.record`, `rooms.resume`, `rooms.create`, `rooms.member.add`,
/// `rooms.member.remove`, `rooms.attach`, `rooms.readFirst.set`, `rooms.label.set`,
/// `rooms.nest.set`, `rooms.lead.set`, `rooms.subthread.decide`, `rooms.importLegacy`)
/// are NOT in this enum and ALWAYS return `unknown-operation` from WebView JavaScript.
public enum DeskRoomsWebViewOperation: String, CaseIterable, Equatable, Sendable {
    case list = "rooms.list"
    case get = "rooms.get"
    case say = "rooms.say"
    case stop = "rooms.stop"
    case deliveryRetry = "rooms.delivery.retry"
    /// Zero-arg signal asking native AppKit to focus `DeskRoomManageWindowController`.
    case manageOpen = "rooms.manageOpen"

    public static let allowedNames: Set<String> = Set(allCases.map(\.rawValue))

    /// Native-only operations that MUST NEVER be reachable from WebView JavaScript.
    public static let forbiddenNativeOnlyNames: Set<String> = [
        "rooms.delivery.record",
        "rooms.resume",
        "rooms.create",
        "rooms.member.add",
        "rooms.member.remove",
        "rooms.attach",
        "rooms.readFirst.set",
        "rooms.label.set",
        "rooms.nest.set",
        "rooms.lead.set",
        "rooms.subthread.decide",
        "rooms.importLegacy",
    ]
}

/// Validated WebView meeting-room request envelope (admitted ONLY for the 6 allowed ops).
public struct DeskRoomsWebViewRequest: Equatable, Sendable {
    public let requestId: UUID
    public let connectionId: String
    public let generation: Int
    public let operation: DeskRoomsWebViewOperation
    public let payload: [String: JSONValue]

    public init(requestId: UUID,
                connectionId: String,
                generation: Int,
                operation: DeskRoomsWebViewOperation,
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

/// Native lane handling the 6 WebView room operations in True Convo Test only.
/// Always `nil` in the real shipping app.
public protocol DeskRoomsWebViewLane: Sendable {
    func handle(_ request: DeskRoomsWebViewRequest) async -> HostResponse
    /// Called on Desk window close, lock, or app quit so active room workers tear down cleanly.
    func handleWindowClosed() async
}

/// Strict envelope decoder for the 6 allowed WebView room operations.
/// Returns `nil` for every non-room or native-only `rooms.*` name so the normal
/// `HostRequest` decoder handles it (and refuses native-only `rooms.*` as `unknown-operation`).
public enum DeskRoomsWebViewRequestDecoder {
    public enum DecodeResult: Equatable, Sendable {
        case request(DeskRoomsWebViewRequest)
        case rejected(HostRequestRejection)
    }

    public static func decodeIfAllowedRoomOperation(_ value: JSONValue) -> DecodeResult? {
        guard case .object(let fields) = value,
              let operationName = fields["operation"]?.stringValue,
              let operation = DeskRoomsWebViewOperation(rawValue: operationName) else {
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
        // D3: `rooms.manageOpen` is strictly zero-argument.
        if operation == .manageOpen, !payload.isEmpty {
            return .rejected(HostRequestRejection(.unknownField, echo: echo))
        }

        return .request(DeskRoomsWebViewRequest(
            requestId: requestId,
            connectionId: connectionId,
            generation: generation,
            operation: operation,
            payload: payload
        ))
    }
}
