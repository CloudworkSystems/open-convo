import Foundation
import ParticipantProcess
import ParticipantSupervisorCore

// Native build-job execution coordinator for Contract v5 (docs/plans/engine-join-factory.md).
// Enforces one active build at a time on this Mac, uses a dedicated writable builder CLI policy
// separate from consultation-only `RoomCLILanePolicy`, runs registered offline test runners
// strictly under `network: "none"`, binds every phase launch to a single-attempt
// `FactoryPhaseSpendAuthorization`, terminates workers locally on Stop Build without blocking on
// serialized helper stdio, and settles two-stage atomic exports across all three engine outcomes.

public enum FactoryBuilderLaneError: Error, Equatable, Sendable {
    case localOllamaUnsupported
    case unsupportedLane(String)
    case missingBinary(String)
    case forbiddenBypassFlag(String)
    case missingNoHistoryFlag(String)
}

/// Separate builder/checker CLI policy for Join Slice 6 builds (never weakens consultation-only
/// `RoomCLILanePolicy`). Excludes `local-ollama` seats because they have no file tools in V1.
public struct FactoryBuilderCLILaneSpec: Equatable, Sendable {
    public let lane: String
    public let binaryPath: String
    public let builderArguments: [String]
    public let checkerArguments: [String]
    public let modelFlag: String?
    public let providerHost: String
    public let meteredChargeableRoute: String?
    public let baseURLEnvName: String?
    public let placeholderKeyEnvName: String?

    public init(lane: String,
                binaryPath: String,
                builderArguments: [String],
                checkerArguments: [String],
                modelFlag: String?,
                providerHost: String,
                meteredChargeableRoute: String? = nil,
                baseURLEnvName: String? = nil,
                placeholderKeyEnvName: String? = nil) {
        self.lane = lane
        self.binaryPath = binaryPath
        self.builderArguments = builderArguments
        self.checkerArguments = checkerArguments
        self.modelFlag = modelFlag
        self.providerHost = providerHost
        self.meteredChargeableRoute = meteredChargeableRoute
        self.baseURLEnvName = baseURLEnvName
        self.placeholderKeyEnvName = placeholderKeyEnvName
    }

    public func arguments(writable: Bool, model: String?) -> [String] {
        var args = writable ? builderArguments : checkerArguments
        if let flag = modelFlag, let trimmed = model?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            args.append(contentsOf: [flag, trimmed])
        }
        return args
    }
}

public struct FactoryBuilderCLILanePolicy: Equatable, Sendable {
    public static let requiredNoHistoryFlags: [String: String] = [
        "claude": "--no-session-persistence",
        "codex": "--ephemeral",
    ]
    public static let forbiddenBypassFlags: Set<String> = [
        "--dangerously-skip-permissions",
        "--allow-dangerously-skip-permissions",
        "--dangerously-bypass-approvals-and-sandbox",
    ]

    public var specs: [String: FactoryBuilderCLILaneSpec]

    public init(specs: [String: FactoryBuilderCLILaneSpec] = [:]) {
        self.specs = specs
    }

    public static func defaultVerified(claudeBinary: String?,
                                       codexBinary: String?,
                                       providerHostOverride: String? = nil) -> FactoryBuilderCLILanePolicy {
        var specs: [String: FactoryBuilderCLILaneSpec] = [:]
        if let claudeBinary, !claudeBinary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            specs["claude"] = FactoryBuilderCLILaneSpec(
                lane: "claude",
                binaryPath: claudeBinary.trimmingCharacters(in: .whitespacesAndNewlines),
                builderArguments: ["-p", "--no-session-persistence", "--output-format", "text",
                                   "--tools", "Read,Glob,Grep,Edit,Write", "--permission-mode", "acceptEdits"],
                checkerArguments: ["-p", "--no-session-persistence", "--output-format", "text",
                                   "--tools", "Read,Glob,Grep", "--permission-mode", "dontAsk"],
                modelFlag: "--model",
                providerHost: providerHostOverride ?? "api.anthropic.com",
                meteredChargeableRoute: nil,
                baseURLEnvName: "ANTHROPIC_BASE_URL",
                placeholderKeyEnvName: "ANTHROPIC_API_KEY"
            )
        }
        if let codexBinary, !codexBinary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            specs["codex"] = FactoryBuilderCLILaneSpec(
                lane: "codex",
                binaryPath: codexBinary.trimmingCharacters(in: .whitespacesAndNewlines),
                builderArguments: ["exec", "--ephemeral", "--skip-git-repo-check", "-s", "workspace-write", "-"],
                checkerArguments: ["exec", "--ephemeral", "--skip-git-repo-check", "-s", "read-only", "--disable", "shell_tool", "-"],
                modelFlag: "-m",
                providerHost: providerHostOverride ?? "api.openai.com",
                meteredChargeableRoute: nil,
                baseURLEnvName: "OPENAI_BASE_URL",
                placeholderKeyEnvName: "OPENAI_API_KEY"
            )
        }
        return FactoryBuilderCLILanePolicy(specs: specs)
    }

    public func verifiedSpec(for lane: String) throws -> FactoryBuilderCLILaneSpec {
        let lower = lane.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "ollama" || lower == "local-ollama" {
            throw FactoryBuilderLaneError.localOllamaUnsupported
        }
        guard let spec = specs[lower] else {
            throw FactoryBuilderLaneError.unsupportedLane(lower)
        }
        guard spec.binaryPath.hasPrefix("/") else {
            throw FactoryBuilderLaneError.missingBinary(spec.binaryPath)
        }
        for flag in spec.builderArguments + spec.checkerArguments {
            if Self.forbiddenBypassFlags.contains(flag) {
                throw FactoryBuilderLaneError.forbiddenBypassFlag(flag)
            }
        }
        if let required = Self.requiredNoHistoryFlags[lower] {
            if !spec.builderArguments.contains(required) || !spec.checkerArguments.contains(required) {
                throw FactoryBuilderLaneError.missingNoHistoryFlag(required)
            }
        }
        return spec
    }
}

/// Closed offline non-shell test runner allowlist (`swift-test`, `node-test`, `pytest`).
public enum FactoryRegisteredTestRunnerPolicy {
    public static func resolvedBinary(for runnerId: EngineHelperFactoryRunnerId,
                                      overrides: [EngineHelperFactoryRunnerId: String] = [:]) -> String? {
        if let explicit = overrides[runnerId] {
            return explicit.hasPrefix("/") ? explicit : nil
        }
        let candidates: [String]
        switch runnerId {
        case .swiftTest:
            candidates = ["/usr/bin/swift", "/Library/Developer/CommandLineTools/usr/bin/swift"]
        case .nodeTest:
            candidates = ["/opt/homebrew/bin/node", "/usr/local/bin/node"]
        case .pytest:
            candidates = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func checkedAdd(_ a: Int, _ b: Int) -> Int? {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? nil : sum
    }

    private static func parseOptionalInt(pattern: String, in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return 0
        }
        guard let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Int(text[range])
    }

    private static func stripANSI(_ text: String) -> String {
        guard text.utf8.contains(0x1B) else { return text }
        let bytes = Array(text.utf8)
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x1B, i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "[") {
                var j = i + 2
                while j < bytes.count {
                    let b = bytes[j]
                    if (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9")) || b == UInt8(ascii: ";") {
                        j += 1
                    } else {
                        break
                    }
                }
                if j < bytes.count,
                   (bytes[j] >= UInt8(ascii: "A") && bytes[j] <= UInt8(ascii: "Z"))
                    || (bytes[j] >= UInt8(ascii: "a") && bytes[j] <= UInt8(ascii: "z")) {
                    i = j + 1
                    continue
                }
            }
            result.append(bytes[i])
            i += 1
        }
        return String(decoding: result, as: UTF8.self)
    }

    private static func trimTrailingHorizontalWhitespace(_ s: Substring) -> Substring {
        var end = s.endIndex
        while end > s.startIndex {
            let prev = s.index(before: end)
            let ch = s[prev]
            if ch == " " || ch == "\t" || ch == "\r" {
                end = prev
            } else {
                break
            }
        }
        return s[..<end]
    }

    private static func trimHorizontalWhitespace(_ s: Substring) -> Substring {
        let start = s.drop(while: { $0 == " " || $0 == "\t" })
        return trimTrailingHorizontalWhitespace(start)
    }

    private static func isAllASCIIDigits(_ s: Substring) -> Bool {
        !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func parseStrictNonNegativeInt(_ s: Substring) -> Int? {
        guard isAllASCIIDigits(s) else { return nil }
        return Int(s)
    }

    private static func parseNodeSummaryMetric(_ line: Substring) -> (key: Substring, value: Substring)? {
        let trimmed = trimTrailingHorizontalWhitespace(line)
        guard trimmed.hasPrefix("ℹ") || trimmed.hasPrefix("#") else { return nil }
        let afterMarker = trimmed.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
        guard let sep = afterMarker.firstIndex(where: { $0 == " " || $0 == "\t" }) else { return nil }
        let key = afterMarker[..<sep]
        let value = trimHorizontalWhitespace(afterMarker[sep...])
        guard !value.isEmpty else { return nil }
        switch key {
        case "tests", "suites", "pass", "fail", "cancelled", "skipped", "todo", "duration_ms":
            return (key, value)
        default:
            return nil
        }
    }

    private static func parseNodeTestCounts(output: String) -> (run: Int, passed: Int)? {
        let cleaned = stripANSI(output)
        let lines = cleaned.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var lastTestsIdx: Int?
        var lastTestsValue: Substring = ""
        for idx in lines.indices.reversed() {
            if let metric = parseNodeSummaryMetric(lines[idx]),
               metric.key == "tests",
               isAllASCIIDigits(metric.value) {
                lastTestsIdx = idx
                lastTestsValue = metric.value
                break
            }
        }
        guard let startIdx = lastTestsIdx,
              let tests = parseStrictNonNegativeInt(lastTestsValue) else {
            return nil
        }
        var pass: Int?
        var fail = 0
        var skipped = 0
        var todo = 0
        var sawKeys: Set<Substring> = ["tests"]
        var j = startIdx + 1
        while j < lines.count {
            guard let metric = parseNodeSummaryMetric(lines[j]) else { break }
            if metric.key == "tests" { break }
            if sawKeys.contains(metric.key) { return nil }
            sawKeys.insert(metric.key)
            if metric.key == "duration_ms" {
                j += 1
                continue
            }
            guard let parsed = parseStrictNonNegativeInt(metric.value) else {
                if isAllASCIIDigits(metric.value) { return nil }
                break
            }
            switch metric.key {
            case "pass": pass = parsed
            case "fail": fail = parsed
            case "skipped": skipped = parsed
            case "todo": todo = parsed
            default: break
            }
            j += 1
        }
        guard let passed = pass,
              let notRun = checkedAdd(skipped, todo) else {
            return nil
        }
        let effectiveRun = max(0, tests - notRun)
        guard passed <= effectiveRun else { return nil }
        if fail > 0 && effectiveRun > 0 && passed == effectiveRun {
            return nil
        }
        return (run: effectiveRun, passed: passed)
    }

    private static func extractPytestFullSummaryCore(_ trimmed: Substring) -> Substring? {
        let core: Substring
        if trimmed.hasPrefix("=") {
            guard trimmed.hasSuffix("=") else { return nil }
            let strippedStart = trimmed.drop(while: { $0 == "=" })
            var end = strippedStart.endIndex
            while end > strippedStart.startIndex {
                let prev = strippedStart.index(before: end)
                if strippedStart[prev] == "=" {
                    end = prev
                } else {
                    break
                }
            }
            core = trimHorizontalWhitespace(strippedStart[..<end])
        } else {
            core = trimmed
        }
        guard let inRange = core.range(of: " in ", options: .backwards) else { return nil }
        let itemsPart = trimHorizontalWhitespace(core[..<inRange.lowerBound])
        let timePart = trimHorizontalWhitespace(core[inRange.upperBound...])
        guard !itemsPart.isEmpty, !timePart.isEmpty else { return nil }

        let timeTokenEnd = timePart.firstIndex(where: { $0 == " " || $0 == "\t" }) ?? timePart.endIndex
        let timeToken = timePart[..<timeTokenEnd]
        guard timeToken.hasSuffix("s") else { return nil }
        let duration = timeToken.dropLast()
        guard !duration.isEmpty,
              duration.contains(where: { $0.isASCII && $0.isNumber }),
              duration.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." }) else {
            return nil
        }
        if timeTokenEnd < timePart.endIndex {
            let remainder = trimHorizontalWhitespace(timePart[timeTokenEnd...])
            guard remainder.hasPrefix("(") && remainder.hasSuffix(")") else { return nil }
        }

        let segments = itemsPart.split(separator: ",", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return nil }
        for rawSeg in segments {
            let seg = trimHorizontalWhitespace(rawSeg)
            guard !seg.isEmpty else { return nil }
            if seg == "no tests ran" { continue }
            guard let sep = seg.firstIndex(where: { $0 == " " || $0 == "\t" }) else { return nil }
            let num = seg[..<sep]
            let label = seg[sep...].drop(while: { $0 == " " || $0 == "\t" })
            guard isAllASCIIDigits(num) else { return nil }
            switch label {
            case "passed", "failed", "error", "errors", "skipped", "deselected",
                 "xfailed", "xpassed", "warning", "warnings", "rerun", "reruns":
                continue
            default:
                return nil
            }
        }
        return itemsPart
    }

    private static func parsePytestCounts(output: String) -> (run: Int, passed: Int)? {
        let cleaned = stripANSI(output)
        let metricPattern = #"(?<!\d)\d+[ \t]+(?:passed|failed|errors?|skipped|xfailed|xpassed)\b"#
        guard let metricRegex = try? NSRegularExpression(pattern: metricPattern) else {
            return nil
        }
        let lines = cleaned.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
        var fallbackLine: String?
        for rawLine in lines.reversed() {
            let trimmed = trimHorizontalWhitespace(rawLine)
            guard !trimmed.isEmpty else { continue }
            if let itemsPart = extractPytestFullSummaryCore(trimmed) {
                var passed = 0
                var failed = 0
                var errors = 0
                var skipped = 0
                var deselected = 0
                var sawNoTestsRan = false
                var sawKeys: Set<String> = []
                for rawSeg in itemsPart.split(separator: ",", omittingEmptySubsequences: false) {
                    let seg = trimHorizontalWhitespace(rawSeg)
                    if seg == "no tests ran" {
                        if !sawKeys.insert("no_tests_ran").inserted { return nil }
                        sawNoTestsRan = true
                        continue
                    }
                    guard let sep = seg.firstIndex(where: { $0 == " " || $0 == "\t" }) else { return nil }
                    guard let value = parseStrictNonNegativeInt(seg[..<sep]) else { return nil }
                    let label = seg[sep...].drop(while: { $0 == " " || $0 == "\t" })
                    let canonicalKey: String
                    switch label {
                    case "passed": canonicalKey = "passed"
                    case "failed": canonicalKey = "failed"
                    case "error", "errors": canonicalKey = "error"
                    case "skipped": canonicalKey = "skipped"
                    case "deselected": canonicalKey = "deselected"
                    case "xfailed": canonicalKey = "xfailed"
                    case "xpassed": canonicalKey = "xpassed"
                    case "warning", "warnings": canonicalKey = "warning"
                    case "rerun", "reruns": canonicalKey = "rerun"
                    default: return nil
                    }
                    if !sawKeys.insert(canonicalKey).inserted { return nil }
                    switch canonicalKey {
                    case "passed": passed = value
                    case "failed": failed = value
                    case "error":
                        guard let nextErrors = checkedAdd(errors, value) else { return nil }
                        errors = nextErrors
                    case "skipped": skipped = value
                    case "deselected": deselected = value
                    default: break
                    }
                }
                guard let partial = checkedAdd(passed, failed),
                      let total = checkedAdd(partial, errors) else {
                    return nil
                }
                if total > 0 {
                    return (run: total, passed: passed)
                }
                if sawNoTestsRan || skipped > 0 || deselected > 0 {
                    return (run: 0, passed: 0)
                }
                return nil
            }
            if fallbackLine == nil {
                let candidate = String(trimmed)
                let range = NSRange(candidate.startIndex..., in: candidate)
                if candidate.contains("no tests ran") || metricRegex.firstMatch(in: candidate, range: range) != nil {
                    fallbackLine = candidate
                }
            }
        }
        guard let summaryLine = fallbackLine else { return nil }
        guard let passed = parseOptionalInt(pattern: #"(?<!\d)(\d+)[ \t]+passed\b"#, in: summaryLine),
              let failed = parseOptionalInt(pattern: #"(?<!\d)(\d+)[ \t]+failed\b"#, in: summaryLine),
              let errors = parseOptionalInt(pattern: #"(?<!\d)(\d+)[ \t]+errors?\b"#, in: summaryLine),
              let skipped = parseOptionalInt(pattern: #"(?<!\d)(\d+)[ \t]+skipped\b"#, in: summaryLine),
              let deselected = parseOptionalInt(pattern: #"(?<!\d)(\d+)[ \t]+deselected\b"#, in: summaryLine) else {
            return nil
        }
        guard let partial = checkedAdd(passed, failed),
              let total = checkedAdd(partial, errors) else {
            return nil
        }
        if total > 0 {
            return (run: total, passed: passed)
        }
        if summaryLine.contains("no tests ran") || skipped > 0 || deselected > 0 {
            return (run: 0, passed: 0)
        }
        return nil
    }

    private struct SwiftTestingExtractedEvent {
        let body: Substring
        let symbol: Character?
        let isExplicitIcon: Bool
        let isGlued: Bool
    }

    private struct SwiftTestingBlockCounts {
        var iconPassed = 0
        var iconFailed = 0
        var iconSkipped = 0
        var otherPassed = 0
        var otherFailed = 0
        var otherSkipped = 0
    }

    private static let swiftTestingExplicitSymbols: [Character] = ["➜", "✘", "✔", "━", "◇", "⚠︎", "⚠"]
    private static let swiftTestingGluedMarkers: [(symbol: Character, text: String)] = [
        ("➜", "➜ Test "),
        ("✘", "✘ Test "),
        ("✔", "✔ Test "),
        ("━", "━ Test "),
        ("◇", "◇ Test "),
        ("⚠︎", "⚠︎ Test "),
        ("⚠", "⚠ Test ")
    ]

    private static func isValidSwiftTestingEventBody(_ candidate: Substring) -> Bool {
        candidate.hasPrefix("Test ")
            && !candidate.hasPrefix("Test Suite ")
            && !candidate.hasPrefix("Test Case ")
            && !candidate.hasPrefix("Test case ")
            && !candidate.hasPrefix("Test run with ")
            && !candidate.hasPrefix("Test run started")
    }

    private static func stripEventSymbolPrefix(_ line: Substring) -> Substring {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        if let first = trimmed.unicodeScalars.first,
           !first.isASCII || (!CharacterSet.alphanumerics.contains(first) && first != "\"") {
            if let prefixEnd = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }) {
                let prefix = trimmed[..<prefixEnd]
                let scalars = prefix.unicodeScalars
                if scalars.count <= 8 && scalars.allSatisfy({ !CharacterSet.alphanumerics.contains($0) && $0 != "\"" }) {
                    return trimmed[prefixEnd...].drop(while: { $0 == " " || $0 == "\t" })
                }
            }
        }
        return trimmed
    }

    private static func hasExplicitRunnerBoundary(_ rawLine: Substring) -> Bool {
        let trimmedStart = rawLine.drop(while: { $0 == " " || $0 == "\t" })
        if let first = trimmedStart.first, swiftTestingExplicitSymbols.contains(first) {
            let afterSym = trimmedStart.dropFirst()
            if afterSym.first == " " || afterSym.first == "\t" {
                let rest = afterSym.drop(while: { $0 == " " || $0 == "\t" })
                if rest.hasPrefix("Test ") || rest.hasPrefix("Suite ") {
                    return true
                }
            }
        }
        if trimmedStart.hasPrefix("↳ ") {
            let afterArrow = trimmedStart.dropFirst(2)
            if afterArrow.hasPrefix("Testing Library Version:") || afterArrow.hasPrefix("Target Platform:") {
                return true
            }
        }
        if trimmedStart.hasPrefix("Test Suite '")
            || trimmedStart.hasPrefix("Test Case '")
            || trimmedStart.hasPrefix("Note: Some test targets reported failures:") {
            return true
        }
        for marker in swiftTestingGluedMarkers where rawLine.contains(marker.text) {
            return true
        }
        return rawLine.contains("✔ Test run with")
            || rawLine.contains("✘ Test run with")
            || rawLine.contains("━ Test run with")
    }

    private static func extractTestEventLine(from rawLine: Substring) -> SwiftTestingExtractedEvent? {
        let trimmedStart = rawLine.drop(while: { $0 == " " || $0 == "\t" })
        if let first = trimmedStart.first, swiftTestingExplicitSymbols.contains(first) {
            let afterSym = trimmedStart.dropFirst()
            if afterSym.first == " " || afterSym.first == "\t" {
                let rest = afterSym.drop(while: { $0 == " " || $0 == "\t" })
                if isValidSwiftTestingEventBody(rest) {
                    return SwiftTestingExtractedEvent(
                        body: trimTrailingHorizontalWhitespace(rest),
                        symbol: first,
                        isExplicitIcon: true,
                        isGlued: false
                    )
                }
            }
        }
        var rightmost: (symbol: Character, range: Range<Substring.Index>)?
        for marker in swiftTestingGluedMarkers {
            if let range = rawLine.range(of: marker.text, options: .backwards) {
                if rightmost == nil || range.lowerBound > rightmost!.range.lowerBound {
                    rightmost = (marker.symbol, range)
                }
            }
        }
        if let matched = rightmost {
            let testStart = rawLine.index(matched.range.upperBound, offsetBy: -5)
            let candidate = rawLine[testStart...]
            if isValidSwiftTestingEventBody(candidate) {
                return SwiftTestingExtractedEvent(
                    body: trimTrailingHorizontalWhitespace(candidate),
                    symbol: matched.symbol,
                    isExplicitIcon: false,
                    isGlued: true
                )
            }
        }
        let bare = stripEventSymbolPrefix(rawLine)
        if isValidSwiftTestingEventBody(bare) {
            return SwiftTestingExtractedEvent(
                body: trimTrailingHorizontalWhitespace(bare),
                symbol: nil,
                isExplicitIcon: false,
                isGlued: false
            )
        }
        return nil
    }

    private static func stripParameterizedTestCasesPrefix(_ status: Substring) -> Substring {
        guard status.hasPrefix("with ") else { return status }
        let afterWith = status.dropFirst("with ".count)
        let digitsEnd = afterWith.prefix(while: { $0.isASCII && $0.isNumber }).endIndex
        guard digitsEnd > afterWith.startIndex else { return status }
        let rest = afterWith[digitsEnd...]
        if rest.hasPrefix(" test cases ") {
            return rest.dropFirst(" test cases ".count)
        }
        if rest.hasPrefix(" test case ") {
            return rest.dropFirst(" test case ".count)
        }
        return status
    }

    private static func isCompleteAfterClause(_ rest: Substring, allowQuotedReason: Bool) -> Bool {
        guard let spaceIdx = rest.firstIndex(of: " ") else { return false }
        let duration = rest[..<spaceIdx]
        guard !duration.isEmpty,
              duration.allSatisfy({ ch in
                  (ch.isASCII && ch.isNumber) || ch == "." || ch == "<" || ch == "e" || ch == "E" || ch == "+" || ch == "-"
              }) else {
            return false
        }
        let afterDuration = rest[rest.index(after: spaceIdx)...]
        let tail: Substring
        if afterDuration.hasPrefix("seconds") {
            tail = afterDuration.dropFirst("seconds".count)
        } else if afterDuration.hasPrefix("second") {
            tail = afterDuration.dropFirst("second".count)
        } else {
            return false
        }
        if tail.isEmpty || tail == "." {
            return true
        }
        if allowQuotedReason && tail.hasPrefix(": \"") {
            return true
        }
        return !tail.contains("\"") && tail.hasPrefix(" with ")
    }

    /// Classifies the event verb immediately following a Swift Testing test name:
    /// `0` = passed, `1` = failed, `2` = skipped/cancelled, `3` = non-terminal, `-1` = unrecognized.
    private static func classifySwiftTestingStatus(_ rawStatus: Substring, eventSymbol: Character?) -> Int {
        let status = stripParameterizedTestCasesPrefix(rawStatus)
        let allowPassed = (eventSymbol == nil || eventSymbol == "✔" || eventSymbol == "━")
        let allowFailed = (eventSymbol == nil || eventSymbol == "✘")
        let allowSkipped = (eventSymbol == nil || eventSymbol == "➜")
        let allowCancelled = (eventSymbol == nil || eventSymbol == "➜" || eventSymbol == "◇")
        let allowNonTerminal = (eventSymbol == nil || eventSymbol == "◇" || eventSymbol == "✘" || eventSymbol == "━" || eventSymbol == "⚠︎" || eventSymbol == "⚠")
        if allowSkipped && (status == "skipped" || status == "skipped." || status.hasPrefix("skipped:")) {
            return 2
        }
        if allowCancelled && status.hasPrefix("was cancelled after ") {
            return isCompleteAfterClause(status.dropFirst("was cancelled after ".count), allowQuotedReason: true) ? 2 : -1
        }
        if allowCancelled && status.hasPrefix("was canceled after ") {
            return isCompleteAfterClause(status.dropFirst("was canceled after ".count), allowQuotedReason: true) ? 2 : -1
        }
        if allowFailed && status.hasPrefix("failed after ") {
            return isCompleteAfterClause(status.dropFirst("failed after ".count), allowQuotedReason: false) ? 1 : -1
        }
        if allowPassed && status.hasPrefix("passed after ") {
            return isCompleteAfterClause(status.dropFirst("passed after ".count), allowQuotedReason: false) ? 0 : -1
        }
        if allowNonTerminal && (status == "started."
            || status == "started"
            || status.hasPrefix("recorded an issue at ")
            || status.hasPrefix("recorded an issue with ")
            || status.hasPrefix("recorded an issue:")
            || status.hasPrefix("recorded a known issue at ")
            || status.hasPrefix("recorded a known issue with ")
            || status.hasPrefix("recorded a known issue:")
            || status.hasPrefix("recorded a warning at ")
            || status.hasPrefix("recorded a warning with ")
            || status.hasPrefix("recorded a warning:")) {
            return 3
        }
        return -1
    }

    private static func scanQuotedStatus(in text: Substring, startingAt start: Substring.Index, eventSymbol: Character?) -> Int {
        var idx = start
        var lastVerdict = -1
        while idx < text.endIndex {
            if text[idx] == "\"" {
                let next = text.index(after: idx)
                if next < text.endIndex && text[next] == " " {
                    let status = text[text.index(after: next)...]
                    let verdict = classifySwiftTestingStatus(status, eventSymbol: eventSymbol)
                    if verdict != -1 {
                        if eventSymbol == "➜" && verdict == 2 {
                            return 2
                        }
                        if !(lastVerdict == 2 && verdict == 3) {
                            lastVerdict = verdict
                        }
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return lastVerdict
    }

    private static func classifySwiftTestingBlock(_ block: Substring) -> SwiftTestingBlockCounts? {
        var counts = SwiftTestingBlockCounts()
        let lines = block.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
        var i = 0
        while i < lines.count {
            defer { i += 1 }
            guard let event = extractTestEventLine(from: lines[i]) else { continue }
            let afterTest = event.body.dropFirst("Test ".count)
            guard let firstChar = afterTest.first else { continue }
            let verdict: Int
            if firstChar != "\"" {
                guard let firstSpace = afterTest.firstIndex(of: " ") else { continue }
                let status = afterTest[afterTest.index(after: firstSpace)...]
                verdict = classifySwiftTestingStatus(status, eventSymbol: event.symbol)
            } else {
                let inlineVerdict = scanQuotedStatus(in: afterTest, startingAt: afterTest.index(after: afterTest.startIndex), eventSymbol: event.symbol)
                if inlineVerdict != -1 {
                    verdict = inlineVerdict
                } else {
                    var matchedVerdict = -1
                    var stoppedAtBoundary = false
                    var j = i + 1
                    while j < lines.count {
                        let contLine = trimTrailingHorizontalWhitespace(lines[j])
                        if hasExplicitRunnerBoundary(contLine) {
                            i = j - 1
                            stoppedAtBoundary = true
                            break
                        }
                        let contVerdict = scanQuotedStatus(in: contLine, startingAt: contLine.startIndex, eventSymbol: event.symbol)
                        if contVerdict != -1 {
                            matchedVerdict = contVerdict
                            i = j
                            break
                        }
                        j += 1
                    }
                    if matchedVerdict == -1 && !stoppedAtBoundary {
                        i = lines.count - 1
                    }
                    if matchedVerdict == -1 && event.isExplicitIcon {
                        return nil
                    }
                    verdict = matchedVerdict
                }
            }
            if event.isExplicitIcon {
                switch verdict {
                case 0: counts.iconPassed += 1
                case 1: counts.iconFailed += 1
                case 2: counts.iconSkipped += 1
                default: break
                }
            } else {
                switch verdict {
                case 0: counts.otherPassed += 1
                case 1: counts.otherFailed += 1
                case 2: counts.otherSkipped += 1
                default: break
                }
            }
        }
        return counts
    }

    private static func countCandidateSwiftTestingSummaries(in cleaned: String) -> Int {
        guard let candidateRegex = try? NSRegularExpression(pattern: #"Test run with[ \t]+\d+[ \t]+tests?\b"#) else {
            return 0
        }
        var total = 0
        for rawLine in cleaned.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            guard rawLine.contains("Test run with") else { continue }
            let trimmedStart = rawLine.drop(while: { $0 == " " || $0 == "\t" })
            var isTestEventLine = false
            if let first = trimmedStart.first, swiftTestingExplicitSymbols.contains(first) {
                let afterSym = trimmedStart.dropFirst()
                if afterSym.first == " " || afterSym.first == "\t" {
                    let rest = afterSym.drop(while: { $0 == " " || $0 == "\t" })
                    if rest.hasPrefix("Test ") && !rest.hasPrefix("Test run with") {
                        isTestEventLine = true
                    }
                }
            }
            let hasGluedSummary = rawLine.contains("✔ Test run with")
                || rawLine.contains("✘ Test run with")
                || rawLine.contains("━ Test run with")
            if isTestEventLine && !hasGluedSummary {
                continue
            }
            let lineStr = String(rawLine)
            total += candidateRegex.numberOfMatches(in: lineStr, range: NSRange(lineStr.startIndex..., in: lineStr))
        }
        return total
    }

    private static func countXCTestFailedCases(in block: Substring) -> Int {
        var failedCases = 0
        for rawLine in block.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let line = trimHorizontalWhitespace(rawLine)
            if line.hasPrefix("Test Case '"),
               line.contains("' failed ("),
               (line.hasSuffix("seconds).") || line.hasSuffix("seconds)") || line.hasSuffix("second).") || line.hasSuffix("second)")) {
                failedCases += 1
            }
        }
        return failedCases
    }

    /// Parses exact `(testsRun, testsPassed)` counts from runner stdout/stderr so zero-test suites
    /// fail closed with `zero-tests-ran`.
    public static func parseCounts(runnerId: EngineHelperFactoryRunnerId, output: String) -> (run: Int, passed: Int)? {
        switch runnerId {
        case .nodeTest:
            return parseNodeTestCounts(output: output)
        case .swiftTest:
            let cleaned = stripANSI(output)
            let fullRange = NSRange(cleaned.startIndex..., in: cleaned)

            var startedTopLevelCount = 0
            let startedXCTestPattern = #"(?m)Test Suite '(?:All|Selected) tests' started\b"#
            if let startedRegex = try? NSRegularExpression(pattern: startedXCTestPattern) {
                startedTopLevelCount = startedRegex.numberOfMatches(in: cleaned, range: fullRange)
            }

            var xcRun = 0
            var xcPassed = 0
            var xcFound = false
            let topLevelXCTestPattern = #"(?m)^[ \t]*Test Suite '(?:All|Selected) tests' (?:passed|failed)[^\n]*\r?\n[ \t]*Executed[ \t]+(\d+)[ \t]+tests?,[ \t]+with[ \t]+(?:(\d+)[ \t]+tests?[ \t]+skipped[ \t]+and[ \t]+)?(\d+)[ \t]+failures?\b"#
            if let regex = try? NSRegularExpression(pattern: topLevelXCTestPattern) {
                let matches = regex.matches(in: cleaned, range: fullRange)
                if startedTopLevelCount > matches.count {
                    return nil
                }
                var xcBlockStart = cleaned.startIndex
                for match in matches {
                    guard let matchRange = Range(match.range, in: cleaned),
                          let executed = intGroup(1, in: match, text: cleaned),
                          let assertionFailures = intGroup(3, in: match, text: cleaned) else {
                        return nil
                    }
                    let skipped: Int
                    if match.range(at: 2).location != NSNotFound {
                        guard let parsedSkipped = intGroup(2, in: match, text: cleaned) else {
                            return nil
                        }
                        skipped = parsedSkipped
                    } else {
                        skipped = 0
                    }
                    let xcBlock = cleaned[xcBlockStart..<matchRange.lowerBound]
                    xcBlockStart = matchRange.upperBound
                    let run = max(0, executed - skipped)
                    let failedCaseLines = countXCTestFailedCases(in: xcBlock)
                    let failedTests: Int
                    if failedCaseLines > 0 {
                        failedTests = min(run, failedCaseLines)
                    } else if assertionFailures > 0 {
                        failedTests = min(run, assertionFailures)
                    } else {
                        failedTests = 0
                    }
                    guard let nextRun = checkedAdd(xcRun, run),
                          let nextPassed = checkedAdd(xcPassed, max(0, run - failedTests)) else {
                        return nil
                    }
                    xcRun = nextRun
                    xcPassed = nextPassed
                    xcFound = true
                }
            }
            if startedTopLevelCount == 0 && !xcFound {
                let fallbackXCTestPattern = #"Executed[ \t]+(\d+)[ \t]+tests?,[ \t]+with[ \t]+(?:(\d+)[ \t]+tests?[ \t]+skipped[ \t]+and[ \t]+)?(\d+)[ \t]+failures?\b"#
                if let regex = try? NSRegularExpression(pattern: fallbackXCTestPattern),
                   let match = regex.matches(in: cleaned, range: fullRange).last {
                    guard let executed = intGroup(1, in: match, text: cleaned),
                          let assertionFailures = intGroup(3, in: match, text: cleaned) else {
                        return nil
                    }
                    let skipped: Int
                    if match.range(at: 2).location != NSNotFound {
                        guard let parsedSkipped = intGroup(2, in: match, text: cleaned) else {
                            return nil
                        }
                        skipped = parsedSkipped
                    } else {
                        skipped = 0
                    }
                    let run = max(0, executed - skipped)
                    let failedCaseLines = countXCTestFailedCases(in: cleaned[...])
                    let failedTests: Int
                    if failedCaseLines > 0 {
                        failedTests = min(run, failedCaseLines)
                    } else if assertionFailures > 0 {
                        failedTests = min(run, assertionFailures)
                    } else {
                        failedTests = 0
                    }
                    xcRun = run
                    xcPassed = max(0, run - failedTests)
                    xcFound = true
                }
            }

            let startedSwiftTestingPattern = #"(?m)Test run started\.?[ \t\r]*$"#
            let startedSwiftTestingCount: Int
            if let startedSTRegex = try? NSRegularExpression(pattern: startedSwiftTestingPattern) {
                startedSwiftTestingCount = startedSTRegex.numberOfMatches(in: cleaned, range: fullRange)
            } else {
                startedSwiftTestingCount = 0
            }

            let testingLibVersionPattern = #"(?m)^[ \t]*↳[ \t]+Testing Library Version:"#
            let testingLibVersionCount: Int
            if let versionRegex = try? NSRegularExpression(pattern: testingLibVersionPattern) {
                testingLibVersionCount = versionRegex.numberOfMatches(in: cleaned, range: fullRange)
            } else {
                testingLibVersionCount = 0
            }

            let candidateTestRunCount = countCandidateSwiftTestingSummaries(in: cleaned)

            var stRun = 0
            var stPassed = 0
            var stFound = false
            var stSawZeroTestFailure = false
            let swiftTestingPattern = #"(?m)^[ \t]*(?:[^\sA-Za-z0-9]{1,8}[ \t]+)?Test run with[ \t]+(\d+)[ \t]+tests?(?:[ \t]+in[ \t]+\d+[ \t]+suites?)?[ \t]+(passed|failed)[ \t]+after[ \t]+\S+[ \t]+seconds?(?:[ \t]+with[ \t]+(\d+)[ \t]+(?:known[ \t]+issues?|issues?|warnings?)(?:[ \t]*\([^)\r\n]*\))?)?\.?[ \t]*$"#
            if let summaryRegex = try? NSRegularExpression(pattern: swiftTestingPattern) {
                let matches = summaryRegex.matches(in: cleaned, range: fullRange)
                if candidateTestRunCount != matches.count
                    || max(startedSwiftTestingCount, testingLibVersionCount) > matches.count {
                    return nil
                }
                var blockStart = cleaned.startIndex
                for match in matches {
                    guard let matchRange = Range(match.range, in: cleaned),
                          let count = intGroup(1, in: match, text: cleaned),
                          let verdictRange = Range(match.range(at: 2), in: cleaned) else {
                        return nil
                    }
                    let issues: Int?
                    if match.range(at: 3).location != NSNotFound {
                        guard let parsedIssues = intGroup(3, in: match, text: cleaned) else {
                            return nil
                        }
                        issues = parsedIssues
                    } else {
                        issues = nil
                    }
                    let verdict = String(cleaned[verdictRange])
                    let block = cleaned[blockStart..<matchRange.lowerBound]
                    blockStart = matchRange.upperBound
                    guard let blockCounts = classifySwiftTestingBlock(block) else {
                        return nil
                    }
                    let iconTotal = blockCounts.iconPassed + blockCounts.iconFailed + blockCounts.iconSkipped
                    if iconTotal > count {
                        return nil
                    }
                    let resolvedFailed: Int
                    let resolvedSkipped: Int
                    if iconTotal == count {
                        resolvedFailed = blockCounts.iconFailed
                        resolvedSkipped = blockCounts.iconSkipped
                    } else {
                        let otherTotal = blockCounts.otherPassed + blockCounts.otherFailed + blockCounts.otherSkipped
                        if iconTotal + otherTotal > count {
                            return nil
                        }
                        resolvedFailed = blockCounts.iconFailed + blockCounts.otherFailed
                        resolvedSkipped = blockCounts.iconSkipped + blockCounts.otherSkipped
                    }
                    let effectiveRun = max(0, count - resolvedSkipped)
                    stFound = true
                    if verdict == "passed" {
                        guard let nextRun = checkedAdd(stRun, effectiveRun),
                              let nextPassed = checkedAdd(stPassed, effectiveRun) else {
                            return nil
                        }
                        stRun = nextRun
                        stPassed = nextPassed
                    } else if effectiveRun == 0 {
                        stSawZeroTestFailure = true
                    } else {
                        let failedTests = resolvedFailed > 0 ? min(effectiveRun, resolvedFailed) : min(effectiveRun, max(1, issues ?? 1))
                        guard let nextRun = checkedAdd(stRun, effectiveRun),
                              let nextPassed = checkedAdd(stPassed, max(0, effectiveRun - failedTests)) else {
                            return nil
                        }
                        stRun = nextRun
                        stPassed = nextPassed
                    }
                }
            } else if candidateTestRunCount > 0 || max(startedSwiftTestingCount, testingLibVersionCount) > 0 {
                return nil
            }

            guard xcFound || stFound else { return nil }
            guard let totalRun = checkedAdd(xcRun, stRun),
                  var totalPassed = checkedAdd(xcPassed, stPassed) else {
                return nil
            }
            if stSawZeroTestFailure && totalRun > 0 && totalPassed == totalRun {
                totalPassed = max(0, totalRun - 1)
            }
            if totalRun > 0 && totalPassed == totalRun,
               cleaned.contains("Note: Some test targets reported failures:") {
                return nil
            }
            return (run: totalRun, passed: totalPassed)
        case .pytest:
            return parsePytestCounts(output: output)
        }
    }

    private static func intGroup(_ group: Int, in match: NSTextCheckingResult, text: String) -> Int? {
        guard group < match.numberOfRanges,
              let range = Range(match.range(at: group), in: text) else {
            return nil
        }
        return Int(text[range])
    }
}

public protocol FactoryJobHelperBridging: Sendable {
    func startJob(jobId: String, expectedRevision: Int, workOrderDigest: String, stagingRoot: String) async throws -> EngineHelperFactoryStartReply
    func nextStep(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryNextReply
    func claimPhase(jobId: String, expectedRevision: Int, phase: String, attempt: Int, planRevision: Int, coordinatorPid: Int) async throws -> EngineHelperFactoryPhaseClaimReply
    func registerWorkers(jobId: String, expectedRevision: Int, phase: String, attempt: Int, planRevision: Int, coordinatorPid: Int, workerPids: [Int]) async throws -> EngineHelperFactoryPhaseClaimReply
    func recordPhase(jobId: String, expectedRevision: Int, phase: String, attempt: Int, status: EngineHelperFactoryPhaseRecordStatus, failureCode: String?, findings: [EngineHelperFactoryFinding]?, disputes: [EngineHelperFactoryDispute]?, testsRun: Int?, testsPassed: Int?, summary: String?) async throws -> EngineHelperFactoryPhaseRecordReply
    func stopJob(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryTransition
    func reconcile() async throws -> EngineHelperFactoryReconcileReply
    func beginExport(jobId: String, expectedRevision: Int, decisionId: String) async throws -> EngineHelperFactoryExportBeginReply
    func getExportFiles(jobId: String, afterCursor: String?, limit: Int?) async throws -> EngineHelperFactoryExportFilesReply
    func finishExport(jobId: String, expectedRevision: Int, exportAttemptId: String, claimId: String, outcome: EngineHelperFactoryExportOutcome, destinationManifestDigest: String?) async throws -> EngineHelperFactoryExportFinishReply
    func getJobPosition(jobId: String) async throws -> EngineHelperFactoryJobPosition?
}

public extension FactoryJobHelperBridging {
    func getJobPosition(jobId: String) async throws -> EngineHelperFactoryJobPosition? {
        nil
    }
}

public final class EngineHelperConnectionFactoryBridge: FactoryJobHelperBridging, Sendable {
    private let connection: EngineHelperConnection

    public init(connection: EngineHelperConnection) {
        self.connection = connection
    }

    public func startJob(jobId: String, expectedRevision: Int, workOrderDigest: String, stagingRoot: String) async throws -> EngineHelperFactoryStartReply {
        try await connection.runFactory { try await $0.startJob(jobId: jobId, expectedRevision: expectedRevision, workOrderDigest: workOrderDigest, stagingRoot: stagingRoot) }
    }

    public func nextStep(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryNextReply {
        try await connection.runFactory { try await $0.nextStep(jobId: jobId, expectedRevision: expectedRevision) }
    }

    public func claimPhase(jobId: String, expectedRevision: Int, phase: String, attempt: Int, planRevision: Int, coordinatorPid: Int) async throws -> EngineHelperFactoryPhaseClaimReply {
        try await connection.runFactory { try await $0.claimPhase(jobId: jobId, expectedRevision: expectedRevision, phase: phase, attempt: attempt, planRevision: planRevision, coordinatorPid: coordinatorPid) }
    }

    public func registerWorkers(jobId: String, expectedRevision: Int, phase: String, attempt: Int, planRevision: Int, coordinatorPid: Int, workerPids: [Int]) async throws -> EngineHelperFactoryPhaseClaimReply {
        try await connection.runFactory { try await $0.registerWorkers(jobId: jobId, expectedRevision: expectedRevision, phase: phase, attempt: attempt, planRevision: planRevision, coordinatorPid: coordinatorPid, workerPids: workerPids) }
    }

    public func recordPhase(jobId: String, expectedRevision: Int, phase: String, attempt: Int, status: EngineHelperFactoryPhaseRecordStatus, failureCode: String?, findings: [EngineHelperFactoryFinding]?, disputes: [EngineHelperFactoryDispute]?, testsRun: Int?, testsPassed: Int?, summary: String?) async throws -> EngineHelperFactoryPhaseRecordReply {
        try await connection.runFactory {
            try await $0.recordPhase(jobId: jobId, expectedRevision: expectedRevision, phase: phase, attempt: attempt, status: status, failureCode: failureCode, findings: findings, disputes: disputes, testsRun: testsRun, testsPassed: testsPassed, summary: summary)
        }
    }

    public func stopJob(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryTransition {
        try await connection.runFactory { try await $0.stopJob(jobId: jobId, expectedRevision: expectedRevision) }
    }

    public func reconcile() async throws -> EngineHelperFactoryReconcileReply {
        try await connection.runFactory { try await $0.reconcile() }
    }

    public func beginExport(jobId: String, expectedRevision: Int, decisionId: String) async throws -> EngineHelperFactoryExportBeginReply {
        try await connection.runFactory { try await $0.beginExport(jobId: jobId, expectedRevision: expectedRevision, decisionId: decisionId) }
    }

    public func getExportFiles(jobId: String, afterCursor: String?, limit: Int?) async throws -> EngineHelperFactoryExportFilesReply {
        try await connection.runFactory { try await $0.getExportFiles(jobId: jobId, afterCursor: afterCursor, limit: limit) }
    }

    public func finishExport(jobId: String, expectedRevision: Int, exportAttemptId: String, claimId: String, outcome: EngineHelperFactoryExportOutcome, destinationManifestDigest: String?) async throws -> EngineHelperFactoryExportFinishReply {
        try await connection.runFactory { try await $0.finishExport(jobId: jobId, expectedRevision: expectedRevision, exportAttemptId: exportAttemptId, claimId: claimId, outcome: outcome, destinationManifestDigest: destinationManifestDigest) }
    }

    public func getJobPosition(jobId: String) async throws -> EngineHelperFactoryJobPosition? {
        let reply = try await connection.runFactory { try await $0.getJobWebView(jobId: jobId) }
        return EngineHelperFactoryJobPosition(
            jobId: reply.job.jobId,
            status: reply.job.status,
            jobRevision: reply.job.jobRevision
        )
    }
}

public enum FactoryCoordinatorError: Error, Equatable, Sendable {
    case jobAlreadyActive(String)
    case jobAlreadyEnded(status: EngineHelperFactoryJobStatus, jobRevision: Int)
    case launcherUnavailable
    case missingPlan
    case exportSettlementFailed(String)
    case cancelledBeforeLaunch
    case workerRegistrationRefused
    case deadlineExceeded
    case invalidClaimReply(String)
    case outputTruncated
}

private final class CoordinatorLockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func set() {
        lock.withLock { flag = true }
    }

    var isSet: Bool {
        lock.withLock { flag }
    }
}

private final class CoordinatorRegistrationTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var failed = false
    private var tasks: [Task<Void, Never>] = []

    func add(_ task: Task<Void, Never>) {
        lock.withLock { tasks.append(task) }
    }

    func markFailed() {
        lock.withLock { failed = true }
    }

    var hasFailed: Bool {
        lock.withLock { failed }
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

public enum FactoryExportSettlement: Equatable, Sendable {
    case exported(EngineHelperFactoryExportFinishReply)
    case waitingApproval(EngineHelperFactoryExportFinishReply)
    case unknown(EngineHelperFactoryExportFinishReply)
}

public actor FactoryJobCoordinator {
    public static let agentPhaseStdoutLimitBytes = 256 * 1024
    public static let testRunnerStdoutLimitBytes = 512 * 1024

    private let helper: any FactoryJobHelperBridging
    private let spendRegistry: FactoryPhaseSpendRegistry
    private let fencedLauncherProvider: @Sendable () async -> FencedAgentLauncher?
    private var cliPolicy: FactoryBuilderCLILanePolicy
    private let runnerOverrides: [EngineHelperFactoryRunnerId: String]
    private var strictProxyTargets: [RoomAllowedProxyTarget]
    private let uploadGatekeeper: (any RoomProxyUploadGatekeeping)?
    private let stagingRoot: String
    private let scratchParent: URL
    private let workspaceCenter: NotificationCenter
    private let exportPublisher: @Sendable (_ tempPath: String, _ destinationPath: String, _ expectedManifestDigest: String, _ expectedFiles: [EngineHelperFactoryExportFile]) throws -> FactoryReleaseInventory
    private let coordinatorPid: Int
    private let now: @Sendable () -> Date

    private struct PausedClaim {
        let expectedRevision: Int
        let phase: String
        let attempt: Int
        let planRevision: Int
        let claim: EngineHelperFactoryPhaseClaimReply
    }

    private var activeJobId: String?
    private var activeSnapshotJobId: String?
    private var activeRevision: Int?
    private var activeSlotToken: UInt64 = 0
    private var activeSidecar: LoopbackRoomProxySidecar?
    private var teardownEpoch: UInt64 = 0
    private var stopEpochs: [String: UInt64] = [:]
    private var activeStopCounts: [String: Int] = [:]
    private var stoppedJobs: Set<String> = []
    private var tornDownJobs: Set<String> = []
    private var knownJobIds: Set<String> = []
    private var terminalJobStates: [String: (status: EngineHelperFactoryJobStatus, jobRevision: Int)] = [:]
    private var latestKnownRevisions: [String: Int] = [:]
    private var pendingPlans: [String: (revision: Int, plan: EngineHelperFactoryPhasePlan)] = [:]
    private var pausedClaims: [String: PausedClaim] = [:]
    private var inFlightPhaseExecutions: [String: Int] = [:]
    private var inFlightRevisionOps: [String: Int] = [:]
    private var pendingStopContinuations: [String: [CheckedContinuation<EngineHelperFactoryTransition?, Never>]] = [:]
    private var pendingRevisionOpWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var recentStopSettlements: [String: (epoch: UInt64, transition: EngineHelperFactoryTransition)] = [:]
    private var sleepObserver: NSObjectProtocol?

    public init(helper: any FactoryJobHelperBridging,
                spendRegistry: FactoryPhaseSpendRegistry,
                fencedLauncherProvider: @escaping @Sendable () async -> FencedAgentLauncher?,
                cliPolicy: FactoryBuilderCLILanePolicy = .init(),
                runnerOverrides: [EngineHelperFactoryRunnerId: String] = [:],
                strictProxyTargets: [RoomAllowedProxyTarget] = [],
                uploadGatekeeper: (any RoomProxyUploadGatekeeping)? = nil,
                stagingRoot: String,
                scratchParent: URL,
                workspaceCenter: NotificationCenter,
                coordinatorPid: Int = Int(getpid()),
                now: @escaping @Sendable () -> Date = { Date() },
                exportPublisher: @escaping @Sendable (String, String, String, [EngineHelperFactoryExportFile]) throws -> FactoryReleaseInventory = { tempPath, destPath, digest, files in
                    try FactoryExportVerifier.publishAtomicRelease(
                        tempPath: tempPath,
                        destinationPath: destPath,
                        expectedManifestDigest: digest,
                        expectedFiles: files
                    )
                }) {
        self.helper = helper
        self.spendRegistry = spendRegistry
        self.fencedLauncherProvider = fencedLauncherProvider
        self.cliPolicy = cliPolicy
        self.runnerOverrides = runnerOverrides
        self.strictProxyTargets = strictProxyTargets
        self.uploadGatekeeper = uploadGatekeeper
        self.stagingRoot = stagingRoot
        self.scratchParent = scratchParent
        self.workspaceCenter = workspaceCenter
        self.coordinatorPid = coordinatorPid
        self.now = now
        self.exportPublisher = exportPublisher
    }

    /// Decodes bounded stdout from a completed build/check/test phase, failing closed on truncation
    /// or invalid UTF-8 so incomplete reports are never treated as valid evidence.
    public static func decodeCapturedOutput(_ outcome: FencedAgentRunOutcome) throws -> String {
        guard !outcome.stdoutLimitReached else {
            throw FactoryCoordinatorError.outputTruncated
        }
        guard let text = String(data: outcome.stdout, encoding: .utf8) else {
            throw FactoryCoordinatorError.invalidClaimReply("worker output was not valid UTF-8")
        }
        return text
    }

    private static func parseDeadline(_ raw: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: raw) {
            return date
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }

    private func stopSidecarIfCurrent(_ sidecar: LoopbackRoomProxySidecar?) {
        guard let sidecar else { return }
        sidecar.stop()
        if activeSidecar === sidecar {
            activeSidecar = nil
        }
    }

    public func configureCLI(policy: FactoryBuilderCLILanePolicy) {
        cliPolicy = policy
    }

    public func configureStrictProxyTargets(_ targets: [RoomAllowedProxyTarget]) {
        strictProxyTargets = targets
    }

    public var currentActiveJobId: String? { activeJobId }

    public func startSleepObserver() {
        guard sleepObserver == nil else { return }
        sleepObserver = workspaceCenter.addObserver(
            forName: PaidUsageEndSignals.willSleep,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.tearDownActiveBuild(reason: "system-sleep") }
        }
    }

    public func stopSleepObserver() {
        if let token = sleepObserver {
            workspaceCenter.removeObserver(token)
            sleepObserver = nil
        }
    }

    /// Reconciles interrupted builds and exports on startup without auto-resending or auto-exporting.
    @discardableResult
    public func reconcileOnHelperStart() async throws -> EngineHelperFactoryReconcileReply {
        startSleepObserver()
        let reply = try await helper.reconcile()
        for item in reply.reconciled {
            knownJobIds.insert(item.jobId)
            noteKnownRevision(jobId: item.jobId, revision: item.jobRevision)
            noteTerminalIfEnded(jobId: item.jobId, status: item.to, revision: item.jobRevision)
        }
        for activeId in reply.activeJobs {
            knownJobIds.insert(activeId)
        }
        return reply
    }

    private static func isRevisionConflict(_ error: Error) -> Bool {
        switch error {
        case let EngineHelperV5Error.refused(reason, _, _):
            return reason == "revision-conflict"
        case let EngineHelperError.refused(reason):
            return reason == "revision-conflict"
        default:
            return false
        }
    }

    private static func isInvalidTransition(_ error: Error) -> Bool {
        switch error {
        case let EngineHelperV5Error.refused(reason, _, _):
            return reason == "invalid-transition"
        case let EngineHelperError.refused(reason):
            return reason == "invalid-transition"
        default:
            return false
        }
    }

    private func noteKnownRevision(jobId: String, revision: Int) {
        latestKnownRevisions[jobId] = max(latestKnownRevisions[jobId] ?? 0, revision)
    }

    private func noteTerminalIfEnded(jobId: String, status: EngineHelperFactoryJobStatus, revision: Int) {
        // Record only genuinely ended non-stopped statuses; never treat `draft`, `running`,
        // `stopping`, `exporting`, or `stopped` as ended.
        switch status {
        case .waitingApproval, .exported, .declined, .failed, .unknown, .disputed, .discarded:
            if let existing = terminalJobStates[jobId], existing.jobRevision > revision {
                return
            }
            terminalJobStates[jobId] = (status: status, jobRevision: revision)
        case .draft, .running, .stopping, .exporting, .stopped:
            if let existing = terminalJobStates[jobId], existing.jobRevision > revision {
                return
            }
            terminalJobStates.removeValue(forKey: jobId)
        }
    }

    private static func isResumableApprovalRefusal(_ error: Error) -> Bool {
        switch error {
        case FencedAgentLaunchError.providerHostNotApproved,
             FencedAgentLaunchError.meteredSpendNotConfirmed:
            return true
        default:
            return false
        }
    }

    private func releaseActiveJobIfOwned(jobId: String, expectedToken: UInt64) {
        guard activeJobId == jobId, activeSlotToken == expectedToken else { return }
        activeSlotToken &+= 1
        activeSidecar?.stop()
        activeSidecar = nil
        activeJobId = nil
        activeSnapshotJobId = nil
        activeRevision = nil
        pendingPlans.removeValue(forKey: jobId)
        pausedClaims.removeValue(forKey: jobId)
    }

    private func recordStopSettlement(jobId: String, epoch: UInt64, transition: EngineHelperFactoryTransition) {
        let effectiveEpoch = max(epoch, stopEpochs[jobId, default: 0])
        let existingEpoch = recentStopSettlements[jobId]?.epoch ?? 0
        if effectiveEpoch >= existingEpoch {
            recentStopSettlements[jobId] = (epoch: effectiveEpoch, transition: transition)
        }
        noteKnownRevision(jobId: jobId, revision: transition.jobRevision)
        let waiters = pendingStopContinuations.removeValue(forKey: jobId) ?? []
        for waiter in waiters {
            waiter.resume(returning: transition)
        }
    }

    /// Immediately terminates any active worker/test process group locally BEFORE awaiting
    /// `factory.stop` on the helper's serialized stdio pipe. Scopes revocation strictly to `jobId`.
    @discardableResult
    public func stopBuild(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryTransition {
        let targetEpoch = stopEpochs[jobId, default: 0] &+ 1
        stopEpochs[jobId] = targetEpoch
        activeStopCounts[jobId, default: 0] += 1
        stoppedJobs.insert(jobId)
        pendingPlans.removeValue(forKey: jobId)
        pausedClaims.removeValue(forKey: jobId)
        let hadInFlightExecution = (inFlightPhaseExecutions[jobId, default: 0] > 0)
        let capturedToken: UInt64? = (activeJobId == jobId) ? activeSlotToken : nil
        let capturedSnapId: String? = (activeJobId == jobId) ? activeSnapshotJobId : nil
        if activeJobId == jobId {
            activeSidecar?.stop()
            activeSidecar = nil
        }
        defer {
            let remaining = activeStopCounts[jobId, default: 1] - 1
            if remaining <= 0 {
                activeStopCounts.removeValue(forKey: jobId)
            } else {
                activeStopCounts[jobId] = remaining
            }
            if let capturedToken {
                releaseActiveJobIfOwned(jobId: jobId, expectedToken: capturedToken)
            }
        }
        await spendRegistry.revoke(jobId: jobId)
        if let snapId = capturedSnapId {
            if let launcher = await fencedLauncherProvider() {
                _ = await launcher.cancelJob(jobId: snapId)
            }
        }
        if let settled = recentStopSettlements[jobId], settled.epoch >= targetEpoch {
            return settled.transition
        }
        var attemptRev = expectedRevision
        var attempts = 0
        while true {
            attempts += 1
            do {
                let transition = try await helper.stopJob(jobId: jobId, expectedRevision: attemptRev)
                recordStopSettlement(jobId: jobId, epoch: targetEpoch, transition: transition)
                return transition
            } catch {
                guard Self.isRevisionConflict(error) || Self.isInvalidTransition(error) else {
                    throw error
                }
                if case let EngineHelperV5Error.refused(_, _, details) = error, let pos = details?.job {
                    noteKnownRevision(jobId: jobId, revision: pos.jobRevision)
                    noteTerminalIfEnded(jobId: jobId, status: pos.status, revision: pos.jobRevision)
                    switch pos.status {
                    case .waitingApproval, .exported, .declined, .failed, .unknown, .disputed, .discarded:
                        throw FactoryCoordinatorError.jobAlreadyEnded(status: pos.status, jobRevision: pos.jobRevision)
                    case .draft, .exporting:
                        throw error
                    case .running, .stopping, .stopped:
                        break
                    }
                }
                if let settled = recentStopSettlements[jobId], settled.epoch >= targetEpoch {
                    return settled.transition
                }
                if (hadInFlightExecution || inFlightPhaseExecutions[jobId, default: 0] > 0),
                   inFlightPhaseExecutions[jobId, default: 0] > 0 {
                    let awaited = await withCheckedContinuation { (cont: CheckedContinuation<EngineHelperFactoryTransition?, Never>) in
                        pendingStopContinuations[jobId, default: []].append(cont)
                    }
                    if let awaited {
                        return awaited
                    }
                    if let settled = recentStopSettlements[jobId], settled.epoch >= targetEpoch {
                        return settled.transition
                    }
                }
                if inFlightRevisionOps[jobId, default: 0] > 0 {
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        pendingRevisionOpWaiters[jobId, default: []].append(cont)
                    }
                    if let settled = recentStopSettlements[jobId], settled.epoch >= targetEpoch {
                        return settled.transition
                    }
                }
                if Self.isInvalidTransition(error) {
                    if let terminal = terminalJobStates[jobId], terminal.jobRevision == attemptRev {
                        throw FactoryCoordinatorError.jobAlreadyEnded(status: terminal.status, jobRevision: terminal.jobRevision)
                    }
                    if let existing = terminalJobStates[jobId], existing.jobRevision <= attemptRev {
                        terminalJobStates.removeValue(forKey: jobId)
                    }
                    if let pos = try? await helper.getJobPosition(jobId: jobId) {
                        noteKnownRevision(jobId: jobId, revision: pos.jobRevision)
                        noteTerminalIfEnded(jobId: jobId, status: pos.status, revision: pos.jobRevision)
                        switch pos.status {
                        case .waitingApproval, .exported, .declined, .failed, .unknown, .disputed, .discarded:
                            throw FactoryCoordinatorError.jobAlreadyEnded(status: pos.status, jobRevision: pos.jobRevision)
                        case .draft, .exporting:
                            throw error
                        case .running, .stopping, .stopped:
                            break
                        }
                    }
                    throw error
                }
                if attempts < 4, let known = latestKnownRevisions[jobId], known > attemptRev {
                    attemptRev = known
                    continue
                }
                if let terminal = terminalJobStates[jobId], terminal.jobRevision <= attemptRev {
                    terminalJobStates.removeValue(forKey: jobId)
                }
                throw error
            }
        }
    }

    /// Terminates active build workers and revokes pending spend authorizations on quit/sleep/lock.
    public func tearDownActiveBuild(reason: String) async {
        _ = reason
        teardownEpoch &+= 1
        let capturedToken = activeSlotToken
        let capturedJobId = activeJobId
        let capturedSnapId = activeSnapshotJobId
        if let capturedJobId {
            tornDownJobs.insert(capturedJobId)
        }
        tornDownJobs.formUnion(knownJobIds)
        for jobId in inFlightPhaseExecutions.keys {
            tornDownJobs.insert(jobId)
        }
        for jobId in inFlightRevisionOps.keys {
            tornDownJobs.insert(jobId)
        }
        let capturedPausedClaims = Array(pausedClaims.values)
        activeSidecar?.stop()
        activeSidecar = nil
        pendingPlans.removeAll()
        pausedClaims.removeAll()
        await spendRegistry.revokeAll()
        if let snapId = capturedSnapId, let launcher = await fencedLauncherProvider() {
            _ = await launcher.cancelJob(jobId: snapId)
        }
        if let capturedJobId {
            releaseActiveJobIfOwned(jobId: capturedJobId, expectedToken: capturedToken)
        }
        guard reason != "app-quit" else { return }
        for paused in capturedPausedClaims {
            if let reply = try? await helper.recordPhase(
                jobId: paused.claim.jobId,
                expectedRevision: paused.claim.jobRevision,
                phase: paused.phase,
                attempt: paused.attempt,
                status: .unknown,
                failureCode: nil,
                findings: nil,
                disputes: nil,
                testsRun: nil,
                testsPassed: nil,
                summary: nil
            ) {
                noteKnownRevision(jobId: paused.claim.jobId, revision: reply.jobRevision)
                noteTerminalIfEnded(jobId: paused.claim.jobId, status: reply.status, revision: reply.jobRevision)
            }
        }
    }

    /// Releases the coordinator's single-active-job slot when a build is no longer running.
    public func releaseActiveJob(jobId: String) {
        guard activeJobId == jobId else { return }
        activeSlotToken &+= 1
        activeSidecar?.stop()
        activeSidecar = nil
        activeJobId = nil
        activeSnapshotJobId = nil
        activeRevision = nil
        pendingPlans.removeValue(forKey: jobId)
        pausedClaims.removeValue(forKey: jobId)
    }

    /// Fetches the next step for a build job, clearing the active slot if the build has ended.
    public func nextStep(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryNextReply {
        knownJobIds.insert(jobId)
        inFlightRevisionOps[jobId, default: 0] += 1
        defer {
            let remaining = inFlightRevisionOps[jobId, default: 1] - 1
            if remaining <= 0 {
                inFlightRevisionOps.removeValue(forKey: jobId)
                let waiters = pendingRevisionOpWaiters.removeValue(forKey: jobId) ?? []
                for waiter in waiters {
                    waiter.resume()
                }
            } else {
                inFlightRevisionOps[jobId] = remaining
            }
        }
        let reply = try await helper.nextStep(jobId: jobId, expectedRevision: expectedRevision)
        switch reply {
        case .ended(let transition, _):
            noteKnownRevision(jobId: jobId, revision: transition.jobRevision)
            noteTerminalIfEnded(jobId: jobId, status: transition.status, revision: transition.jobRevision)
            pendingPlans.removeValue(forKey: jobId)
            pausedClaims.removeValue(forKey: jobId)
            releaseActiveJob(jobId: jobId)
        case .phase(_, let rev, let plan):
            noteKnownRevision(jobId: jobId, revision: rev)
            pendingPlans[jobId] = (revision: rev, plan: plan)
            pausedClaims.removeValue(forKey: jobId)
            if activeJobId == jobId {
                activeRevision = rev
            }
        case .inProgress(_, let rev, _, _):
            noteKnownRevision(jobId: jobId, revision: rev)
            pendingPlans.removeValue(forKey: jobId)
            if activeJobId == jobId {
                activeRevision = rev
            }
        }
        return reply
    }

    /// Records the outcome of a claimed phase attempt, clearing the active slot when the job leaves `.running`.
    public func recordPhase(jobId: String,
                            expectedRevision: Int,
                            phase: String,
                            attempt: Int,
                            status: EngineHelperFactoryPhaseRecordStatus,
                            failureCode: String? = nil,
                            findings: [EngineHelperFactoryFinding]? = nil,
                            disputes: [EngineHelperFactoryDispute]? = nil,
                            testsRun: Int? = nil,
                            testsPassed: Int? = nil,
                            summary: String? = nil) async throws -> EngineHelperFactoryPhaseRecordReply {
        knownJobIds.insert(jobId)
        inFlightRevisionOps[jobId, default: 0] += 1
        defer {
            let remaining = inFlightRevisionOps[jobId, default: 1] - 1
            if remaining <= 0 {
                inFlightRevisionOps.removeValue(forKey: jobId)
                let waiters = pendingRevisionOpWaiters.removeValue(forKey: jobId) ?? []
                for waiter in waiters {
                    waiter.resume()
                }
            } else {
                inFlightRevisionOps[jobId] = remaining
            }
        }
        let reply = try await helper.recordPhase(
            jobId: jobId,
            expectedRevision: expectedRevision,
            phase: phase,
            attempt: attempt,
            status: status,
            failureCode: failureCode,
            findings: findings,
            disputes: disputes,
            testsRun: testsRun,
            testsPassed: testsPassed,
            summary: summary
        )
        noteKnownRevision(jobId: jobId, revision: reply.jobRevision)
        noteTerminalIfEnded(jobId: jobId, status: reply.status, revision: reply.jobRevision)
        pendingPlans.removeValue(forKey: jobId)
        pausedClaims.removeValue(forKey: jobId)
        if reply.status != .running {
            releaseActiveJob(jobId: jobId)
        } else if activeJobId == jobId {
            activeRevision = reply.jobRevision
        }
        return reply
    }

    /// Begins a single active build and executes the current claimed step once (never looping across
    /// unconfirmed steps without checking `factory.next`).
    public func startAndRunSinglePhase(jobId: String,
                                       expectedRevision: Int,
                                       workOrderDigest: String) async throws -> EngineHelperFactoryStartReply {
        knownJobIds.insert(jobId)
        if let current = activeJobId, current != jobId {
            throw FactoryCoordinatorError.jobAlreadyActive(current)
        }
        if inFlightPhaseExecutions[jobId, default: 0] > 0 || inFlightRevisionOps[jobId, default: 0] > 0 {
            throw FactoryCoordinatorError.jobAlreadyActive(jobId)
        }
        if activeStopCounts[jobId, default: 0] > 0 {
            throw FactoryCoordinatorError.cancelledBeforeLaunch
        }
        inFlightRevisionOps[jobId, default: 0] += 1
        defer {
            let remaining = inFlightRevisionOps[jobId, default: 1] - 1
            if remaining <= 0 {
                inFlightRevisionOps.removeValue(forKey: jobId)
                let waiters = pendingRevisionOpWaiters.removeValue(forKey: jobId) ?? []
                for waiter in waiters {
                    waiter.resume()
                }
            } else {
                inFlightRevisionOps[jobId] = remaining
            }
        }
        let startTeardown = teardownEpoch
        let startStop = stopEpochs[jobId, default: 0]
        let startReply = try await helper.startJob(
            jobId: jobId,
            expectedRevision: expectedRevision,
            workOrderDigest: workOrderDigest,
            stagingRoot: stagingRoot
        )
        noteKnownRevision(jobId: jobId, revision: startReply.jobRevision)
        let stoppedDuringStart = (stopEpochs[jobId, default: 0] != startStop || activeStopCounts[jobId, default: 0] > 0)
        let tornDownDuringStart = (teardownEpoch != startTeardown)
        if stoppedDuringStart {
            let settledEpoch = stopEpochs[jobId, default: 0]
            if (recentStopSettlements[jobId]?.epoch ?? 0) < settledEpoch {
                if let transition = try? await helper.stopJob(jobId: jobId, expectedRevision: startReply.jobRevision) {
                    recordStopSettlement(jobId: jobId, epoch: settledEpoch, transition: transition)
                }
            }
            throw FactoryCoordinatorError.cancelledBeforeLaunch
        }
        if tornDownDuringStart {
            tornDownJobs.insert(jobId)
            throw FactoryCoordinatorError.cancelledBeforeLaunch
        }
        if let current = activeJobId, current != jobId {
            throw FactoryCoordinatorError.jobAlreadyActive(current)
        }
        stoppedJobs.remove(jobId)
        tornDownJobs.remove(jobId)
        terminalJobStates.removeValue(forKey: jobId)
        pausedClaims.removeValue(forKey: jobId)
        pendingPlans[jobId] = (revision: startReply.jobRevision, plan: startReply.plan)
        activeSlotToken &+= 1
        activeJobId = jobId
        activeRevision = startReply.jobRevision
        return startReply
    }

    /// Claims and executes one phase attempt with a fresh `fc-*` snapshot ID and single-attempt
    /// `FactoryPhaseSpendAuthorization`, validating full claim/snapshot/spend identity, enforcing
    /// Stop/lock/sleep epochs and `deadlineAt`, capturing bounded stdout, setting `allowedExecBinary`,
    /// and terminating the worker immediately if worker PID registration is refused.
    public func claimAndExecutePhase(jobId: String,
                                     expectedRevision: Int,
                                     phase: String,
                                     attempt: Int,
                                     planRevision: Int,
                                     plan preflightPlanOverride: EngineHelperFactoryPhasePlan? = nil) async throws -> FencedAgentRunOutcome {
        knownJobIds.insert(jobId)
        if let current = activeJobId, current != jobId {
            throw FactoryCoordinatorError.jobAlreadyActive(current)
        }
        if inFlightPhaseExecutions[jobId, default: 0] > 0 || inFlightRevisionOps[jobId, default: 0] > 0 {
            throw FactoryCoordinatorError.jobAlreadyActive(jobId)
        }
        if activeStopCounts[jobId, default: 0] > 0 || stoppedJobs.contains(jobId) || tornDownJobs.contains(jobId) {
            throw FactoryCoordinatorError.cancelledBeforeLaunch
        }
        let ownedExistingSlot = (activeJobId == jobId)
        let executionToken: UInt64
        if ownedExistingSlot {
            executionToken = activeSlotToken
        } else {
            activeSlotToken &+= 1
            activeJobId = jobId
            executionToken = activeSlotToken
        }
        inFlightPhaseExecutions[jobId, default: 0] += 1
        defer {
            let remaining = inFlightPhaseExecutions[jobId, default: 1] - 1
            if remaining <= 0 {
                inFlightPhaseExecutions.removeValue(forKey: jobId)
                let waiters = pendingStopContinuations.removeValue(forKey: jobId) ?? []
                for waiter in waiters {
                    waiter.resume(returning: nil)
                }
            } else {
                inFlightPhaseExecutions[jobId] = remaining
            }
        }
        let startTeardown = teardownEpoch
        let startStop = stopEpochs[jobId, default: 0]
        func isCancelled() -> Bool {
            teardownEpoch != startTeardown
                || stopEpochs[jobId, default: 0] != startStop
                || activeStopCounts[jobId, default: 0] > 0
                || stoppedJobs.contains(jobId)
                || tornDownJobs.contains(jobId)
        }
        func settleInterrupted(revision: Int) async {
            // `planner.ts:2395` requires `failureCode` to be omitted when `status` is `unknown`;
            // the engine assigns `interrupted` itself.
            if let reply = try? await helper.recordPhase(
                jobId: jobId,
                expectedRevision: revision,
                phase: phase,
                attempt: attempt,
                status: .unknown,
                failureCode: nil,
                findings: nil,
                disputes: nil,
                testsRun: nil,
                testsPassed: nil,
                summary: nil
            ) {
                noteKnownRevision(jobId: jobId, revision: reply.jobRevision)
                noteTerminalIfEnded(jobId: jobId, status: reply.status, revision: reply.jobRevision)
            }
        }
        func settleCancelled(revision: Int) async {
            if stopEpochs[jobId, default: 0] != startStop || activeStopCounts[jobId, default: 0] > 0 || stoppedJobs.contains(jobId) {
                let settledEpoch = stopEpochs[jobId, default: 0]
                if let settled = recentStopSettlements[jobId], settled.epoch >= settledEpoch {
                    return
                }
                if let transition = try? await helper.stopJob(jobId: jobId, expectedRevision: revision) {
                    recordStopSettlement(jobId: jobId, epoch: settledEpoch, transition: transition)
                }
            } else {
                await settleInterrupted(revision: revision)
            }
        }
        func settleBudgetExceeded(revision: Int) async {
            if let reply = try? await helper.recordPhase(
                jobId: jobId,
                expectedRevision: revision,
                phase: phase,
                attempt: attempt,
                status: .fail,
                failureCode: EngineHelperFactoryFailureCode.budgetExceeded.rawValue,
                findings: nil,
                disputes: nil,
                testsRun: nil,
                testsPassed: nil,
                summary: nil
            ) {
                noteKnownRevision(jobId: jobId, revision: reply.jobRevision)
                noteTerminalIfEnded(jobId: jobId, status: reply.status, revision: reply.jobRevision)
            }
        }

        guard let launcher = await fencedLauncherProvider() else {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            throw FactoryCoordinatorError.launcherUnavailable
        }
        if isCancelled() {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            throw FactoryCoordinatorError.cancelledBeforeLaunch
        }
        func preflightApprovalsIfApplicable(for candidatePlan: EngineHelperFactoryPhasePlan) async throws {
            guard candidatePlan.test == nil, let seat = candidatePlan.seat else { return }
            guard let spec = try? cliPolicy.verifiedSpec(for: seat.providerId) else { return }
            let requiresHost = candidatePlan.fencePlan.network != .none || candidatePlan.fencePlan.requiresProviderHostApproval
            let requiresMetered = candidatePlan.spend?.chargeableRoute == .metered || candidatePlan.fencePlan.requiresMeteredSpendConfirmation
            let meteredRoute: String? = requiresMetered ? (spec.meteredChargeableRoute ?? "\(seat.providerId)-metered") : nil
            try await launcher.checkPreLaunchApprovals(
                providerId: seat.providerId,
                providerHost: spec.providerHost,
                network: candidatePlan.fencePlan.network.rawValue,
                requiresProviderHostApproval: requiresHost,
                meteredChargeableRoute: meteredRoute
            )
        }

        let claim: EngineHelperFactoryPhaseClaimReply
        if let paused = pausedClaims[jobId] {
            let revisionMatches = (expectedRevision == paused.expectedRevision && planRevision == paused.planRevision)
                || (expectedRevision == paused.claim.jobRevision && (planRevision == paused.planRevision || planRevision == paused.claim.jobRevision))
            guard paused.phase == phase, paused.attempt == attempt, revisionMatches else {
                // Keep `pausedClaims[jobId]` and `activeJobId` intact on stale/mismatched retries.
                throw EngineHelperV5Error.refused(
                    reason: "revision-conflict",
                    operation: "factory.phase.claim",
                    details: EngineHelperFactoryRefusalDetails(
                        message: "A claimed step is paused waiting for approval at revision \(paused.claim.jobRevision).",
                        job: EngineHelperFactoryJobPosition(
                            jobId: jobId,
                            status: .running,
                            jobRevision: paused.claim.jobRevision
                        ),
                        ledgerPending: nil,
                        recoveryPending: nil,
                        path: nil
                    )
                )
            }
            if let pausedPlan = paused.claim.plan {
                do {
                    try await preflightApprovalsIfApplicable(for: pausedPlan)
                } catch {
                    if isCancelled() {
                        releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                        await settleCancelled(revision: paused.claim.jobRevision)
                        throw FactoryCoordinatorError.cancelledBeforeLaunch
                    }
                    throw error
                }
            }
            if isCancelled() {
                releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                await settleCancelled(revision: paused.claim.jobRevision)
                throw FactoryCoordinatorError.cancelledBeforeLaunch
            }
            pausedClaims.removeValue(forKey: jobId)
            claim = paused.claim
        } else {
            var preflightPlan: EngineHelperFactoryPhasePlan?
            if let override = preflightPlanOverride,
               override.jobId == jobId,
               override.phase == phase,
               override.attempt == attempt,
               override.planRevision == planRevision {
                preflightPlan = override
            } else if let cached = pendingPlans[jobId],
                      cached.revision == planRevision,
                      cached.plan.jobId == jobId,
                      cached.plan.phase == phase,
                      cached.plan.attempt == attempt {
                preflightPlan = cached.plan
            } else if let fetched = try? await helper.nextStep(jobId: jobId, expectedRevision: expectedRevision) {
                switch fetched {
                case .phase(_, let fetchedRev, let fetchedPlan):
                    noteKnownRevision(jobId: jobId, revision: fetchedRev)
                    if fetchedPlan.jobId == jobId,
                       fetchedPlan.phase == phase,
                       fetchedPlan.attempt == attempt,
                       fetchedRev == planRevision {
                        preflightPlan = fetchedPlan
                        pendingPlans[jobId] = (revision: fetchedRev, plan: fetchedPlan)
                    }
                case .ended(let transition, _):
                    noteKnownRevision(jobId: jobId, revision: transition.jobRevision)
                    noteTerminalIfEnded(jobId: jobId, status: transition.status, revision: transition.jobRevision)
                    pendingPlans.removeValue(forKey: jobId)
                    pausedClaims.removeValue(forKey: jobId)
                    releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                    throw FactoryCoordinatorError.jobAlreadyEnded(status: transition.status, jobRevision: transition.jobRevision)
                case .inProgress(_, let fetchedRev, _, _):
                    noteKnownRevision(jobId: jobId, revision: fetchedRev)
                }
            }
            if isCancelled() {
                releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                throw FactoryCoordinatorError.cancelledBeforeLaunch
            }
            if let preflightPlan {
                do {
                    try await preflightApprovalsIfApplicable(for: preflightPlan)
                } catch {
                    if isCancelled() {
                        releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                        throw FactoryCoordinatorError.cancelledBeforeLaunch
                    }
                    throw error
                }
            }
            if isCancelled() {
                releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                throw FactoryCoordinatorError.cancelledBeforeLaunch
            }
            do {
                claim = try await helper.claimPhase(
                    jobId: jobId,
                    expectedRevision: expectedRevision,
                    phase: phase,
                    attempt: attempt,
                    planRevision: planRevision,
                    coordinatorPid: coordinatorPid
                )
            } catch {
                if isCancelled() {
                    releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                    throw FactoryCoordinatorError.cancelledBeforeLaunch
                }
                if !(ownedExistingSlot && Self.isRevisionConflict(error)) {
                    releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                }
                throw error
            }
            pendingPlans.removeValue(forKey: jobId)
        }
        noteKnownRevision(jobId: jobId, revision: claim.jobRevision)
        if isCancelled() {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleCancelled(revision: claim.jobRevision)
            throw FactoryCoordinatorError.cancelledBeforeLaunch
        }
        guard let plan = claim.plan else {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            throw FactoryCoordinatorError.missingPlan
        }
        guard plan.jobId == jobId, plan.phase == phase, plan.attempt == attempt else {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            throw FactoryCoordinatorError.invalidClaimReply("plan identity mismatch")
        }
        let expectedSnapshotId = FencedAgentLauncher.factorySnapshotId(jobId: jobId, phase: phase, attempt: attempt)
        let snapshotId = plan.fencePlan.snapshotId
        guard snapshotId == expectedSnapshotId else {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleInterrupted(revision: claim.jobRevision)
            throw FactoryCoordinatorError.invalidClaimReply("snapshotId mismatch")
        }
        guard let deadlineDate = Self.parseDeadline(plan.deadlineAt) else {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleInterrupted(revision: claim.jobRevision)
            throw FactoryCoordinatorError.invalidClaimReply("invalid deadlineAt")
        }
        if deadlineDate.timeIntervalSince(now()) <= 0 {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleBudgetExceeded(revision: claim.jobRevision)
            throw FactoryCoordinatorError.deadlineExceeded
        }

        if activeSlotToken == executionToken {
            activeJobId = jobId
            activeSnapshotJobId = snapshotId
            activeRevision = claim.jobRevision
        }
        defer {
            if activeSlotToken == executionToken, activeSnapshotJobId == snapshotId {
                activeSnapshotJobId = nil
            }
        }

        let jobScratch = scratchParent.appendingPathComponent("factory-\(snapshotId)", isDirectory: true)
        let workDir = jobScratch.appendingPathComponent("work", isDirectory: true)
        let toolHome = jobScratch.appendingPathComponent("tool-home", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(at: toolHome, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleInterrupted(revision: claim.jobRevision)
            throw error
        }
        defer { try? FileManager.default.removeItem(at: jobScratch) }

        let helperBridge = helper
        let coordPid = coordinatorPid
        let registrationTracker = CoordinatorRegistrationTracker()
        let timedOutFlag = CoordinatorLockedFlag()
        var startedSidecar: LoopbackRoomProxySidecar?
        defer {
            if let sidecar = startedSidecar {
                sidecar.stop()
                if activeSidecar === sidecar {
                    activeSidecar = nil
                }
            }
        }

        func makePgidCallback(sidecar: LoopbackRoomProxySidecar?) -> @Sendable (Int32) async -> Void {
            { pgid in
                let regTask = Task {
                    do {
                        _ = try await helperBridge.registerWorkers(
                            jobId: jobId,
                            expectedRevision: claim.jobRevision,
                            phase: phase,
                            attempt: attempt,
                            planRevision: claim.jobRevision,
                            coordinatorPid: coordPid,
                            workerPids: [Int(pgid)]
                        )
                    } catch {
                        registrationTracker.markFailed()
                        _ = await launcher.cancelJob(jobId: snapshotId)
                        sidecar?.stop()
                    }
                }
                registrationTracker.add(regTask)
                await regTask.value
            }
        }

        func startDeadlineTask(sidecar: LoopbackRoomProxySidecar?) -> Task<Void, Never>? {
            let remaining = deadlineDate.timeIntervalSince(now())
            guard remaining > 0 else { return nil }
            return Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(remaining))
                    timedOutFlag.set()
                    _ = await launcher.cancelJob(jobId: snapshotId)
                    await self?.stopSidecarIfCurrent(sidecar)
                } catch {}
            }
        }

        if let testPlan = plan.test {
            guard let binary = FactoryRegisteredTestRunnerPolicy.resolvedBinary(for: testPlan.runnerId, overrides: runnerOverrides) else {
                releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                await settleInterrupted(revision: claim.jobRevision)
                throw FencedAgentLaunchError.unsupportedTestRunner(id: testPlan.runnerId.rawValue)
            }
            if isCancelled() {
                releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                await settleCancelled(revision: claim.jobRevision)
                throw FactoryCoordinatorError.cancelledBeforeLaunch
            }
            if deadlineDate.timeIntervalSince(now()) <= 0 {
                releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                await settleBudgetExceeded(revision: claim.jobRevision)
                throw FactoryCoordinatorError.deadlineExceeded
            }
            let req = FencedAgentJobRequest(
                jobId: snapshotId,
                workerKind: .registeredTestRunner(id: testPlan.runnerId.rawValue),
                workerBinary: binary,
                workerArguments: testPlan.args,
                workDir: plan.fencePlan.workDir ?? workDir.path,
                readOnly: plan.fencePlan.readOnly,
                toolHome: toolHome.path,
                providerHost: nil,
                meteredChargeableRoute: nil,
                network: "none",
                proxyPorts: [],
                denySubprocessExec: plan.fencePlan.denySubprocessExec,
                allowedExecBinary: plan.fencePlan.denySubprocessExec ? binary : nil,
                writable: plan.fencePlan.writable,
                maxCapturedStdoutBytes: Self.testRunnerStdoutLimitBytes,
                runnerEnvironment: testPlan.env,
                onWorkerPgidDiscovered: makePgidCallback(sidecar: nil)
            )
            guard let deadlineTask = startDeadlineTask(sidecar: nil) else {
                releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                await settleBudgetExceeded(revision: claim.jobRevision)
                throw FactoryCoordinatorError.deadlineExceeded
            }
            defer { deadlineTask.cancel() }
            let outcome: FencedAgentRunOutcome
            do {
                outcome = try await launcher.run(req)
            } catch {
                await registrationTracker.waitAll()
                releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                if isCancelled() {
                    await settleCancelled(revision: claim.jobRevision)
                    throw FactoryCoordinatorError.cancelledBeforeLaunch
                }
                if registrationTracker.hasFailed {
                    await settleInterrupted(revision: claim.jobRevision)
                    throw FactoryCoordinatorError.workerRegistrationRefused
                }
                if timedOutFlag.isSet {
                    await settleBudgetExceeded(revision: claim.jobRevision)
                    throw FactoryCoordinatorError.deadlineExceeded
                }
                await settleInterrupted(revision: claim.jobRevision)
                throw error
            }
            await registrationTracker.waitAll()
            if isCancelled() || outcome.interruptedBySleep {
                releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                await settleCancelled(revision: claim.jobRevision)
                throw FactoryCoordinatorError.cancelledBeforeLaunch
            }
            if registrationTracker.hasFailed {
                releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                await settleInterrupted(revision: claim.jobRevision)
                throw FactoryCoordinatorError.workerRegistrationRefused
            }
            if timedOutFlag.isSet {
                releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                await settleBudgetExceeded(revision: claim.jobRevision)
                throw FactoryCoordinatorError.deadlineExceeded
            }
            return outcome
        }

        guard let seat = plan.seat else {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleInterrupted(revision: claim.jobRevision)
            throw FactoryCoordinatorError.missingPlan
        }
        guard let auth = claim.authorization else {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleInterrupted(revision: claim.jobRevision)
            throw FencedAgentLaunchError.factoryPhaseSpendNotAuthorized
        }
        let seatProviderNorm = seat.providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let authProviderNorm = auth.providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard auth.jobId == jobId,
              auth.phase == phase,
              auth.attempt == attempt,
              authProviderNorm == seatProviderNorm,
              auth.callCeiling >= 1 else {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleInterrupted(revision: claim.jobRevision)
            throw FactoryCoordinatorError.invalidClaimReply("authorization identity mismatch")
        }
        guard let spend = plan.spend else {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleInterrupted(revision: claim.jobRevision)
            throw FactoryCoordinatorError.invalidClaimReply("missing spend descriptor")
        }
        let spendProviderNorm = spend.providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard authProviderNorm == spendProviderNorm,
              auth.chargeableRoute == spend.chargeableRoute,
              auth.callCeiling == spend.callCeiling else {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleInterrupted(revision: claim.jobRevision)
            throw FactoryCoordinatorError.invalidClaimReply("authorization spend mismatch")
        }
        let spec: FactoryBuilderCLILaneSpec
        do {
            spec = try cliPolicy.verifiedSpec(for: seat.providerId)
        } catch {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleInterrupted(revision: claim.jobRevision)
            throw error
        }

        var proxyPorts: [Int] = []
        var baseURLOverrides: [String: String] = [:]
        var placeholderBindings: [String: String] = [:]
        if plan.fencePlan.network == .proxy {
            let sidecar: LoopbackRoomProxySidecar
            do {
                sidecar = try LoopbackRoomProxySidecar(
                    strictAllowedTargets: strictProxyTargets,
                    defaultBrokerTarget: strictProxyTargets.first,
                    jobId: snapshotId,
                    uploadGatekeeper: uploadGatekeeper
                )
            } catch {
                releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                await settleInterrupted(revision: claim.jobRevision)
                throw error
            }
            startedSidecar = sidecar
            activeSidecar = sidecar
            proxyPorts = [sidecar.port]
            if let baseURLEnv = spec.baseURLEnvName, !baseURLEnv.isEmpty {
                baseURLOverrides[baseURLEnv] = "http://127.0.0.1:\(sidecar.port)"
            }
            if let keyEnv = spec.placeholderKeyEnvName, !keyEnv.isEmpty {
                placeholderBindings[keyEnv] = "\(FencedAgentEnvironmentRule.placeholderPrefix)\(snapshotId)"
            }
        }
        if isCancelled() {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleCancelled(revision: claim.jobRevision)
            throw FactoryCoordinatorError.cancelledBeforeLaunch
        }

        let singleUse = FactoryPhaseSpendAuthorization(
            authorizationId: auth.authorizationId,
            jobId: auth.jobId,
            phase: auth.phase,
            attempt: auth.attempt,
            providerId: auth.providerId,
            chargeableRoute: auth.chargeableRoute.rawValue,
            callCeiling: auth.callCeiling
        )
        guard await spendRegistry.register(singleUse) else {
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleInterrupted(revision: claim.jobRevision)
            throw FencedAgentLaunchError.factoryPhaseSpendNotAuthorized
        }
        if isCancelled() {
            await spendRegistry.revoke(jobId: jobId)
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleCancelled(revision: claim.jobRevision)
            throw FactoryCoordinatorError.cancelledBeforeLaunch
        }
        if deadlineDate.timeIntervalSince(now()) <= 0 {
            await spendRegistry.revoke(jobId: jobId)
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleBudgetExceeded(revision: claim.jobRevision)
            throw FactoryCoordinatorError.deadlineExceeded
        }

        let effectiveRoute = auth.chargeableRoute
        let meteredRoute: String? = (effectiveRoute == .metered || plan.fencePlan.requiresMeteredSpendConfirmation)
            ? (spec.meteredChargeableRoute ?? "\(seat.providerId)-metered")
            : nil
        let req = FencedAgentJobRequest(
            jobId: snapshotId,
            workerKind: .realProvider(id: seat.providerId),
            workerBinary: spec.binaryPath,
            workerArguments: spec.arguments(writable: plan.fencePlan.writable, model: seat.modelId),
            workDir: plan.fencePlan.workDir ?? workDir.path,
            readOnly: plan.fencePlan.readOnly,
            toolHome: toolHome.path,
            providerHost: spec.providerHost,
            meteredChargeableRoute: meteredRoute,
            network: plan.fencePlan.network.rawValue,
            proxyPorts: proxyPorts,
            denySubprocessExec: plan.fencePlan.denySubprocessExec,
            allowedExecBinary: plan.fencePlan.denySubprocessExec ? spec.binaryPath : nil,
            writable: plan.fencePlan.writable,
            stdinData: Data((plan.prompt ?? "").utf8),
            maxCapturedStdoutBytes: Self.agentPhaseStdoutLimitBytes,
            baseURLOverrides: baseURLOverrides,
            placeholderBindings: placeholderBindings,
            factoryPhaseSpend: singleUse,
            onWorkerPgidDiscovered: makePgidCallback(sidecar: startedSidecar)
        )
        guard let deadlineTask = startDeadlineTask(sidecar: startedSidecar) else {
            await spendRegistry.revoke(jobId: jobId)
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleBudgetExceeded(revision: claim.jobRevision)
            throw FactoryCoordinatorError.deadlineExceeded
        }
        defer { deadlineTask.cancel() }
        let outcome: FencedAgentRunOutcome
        do {
            outcome = try await launcher.run(req)
        } catch {
            await registrationTracker.waitAll()
            await spendRegistry.revoke(jobId: jobId)
            if isCancelled() {
                releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
                await settleCancelled(revision: claim.jobRevision)
                throw FactoryCoordinatorError.cancelledBeforeLaunch
            }
            if Self.isResumableApprovalRefusal(error) {
                // Keep the build paused in `running` without settling `unknown` or releasing the slot.
                pausedClaims[jobId] = PausedClaim(
                    expectedRevision: expectedRevision,
                    phase: phase,
                    attempt: attempt,
                    planRevision: planRevision,
                    claim: claim
                )
                throw error
            }
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            if registrationTracker.hasFailed {
                await settleInterrupted(revision: claim.jobRevision)
                throw FactoryCoordinatorError.workerRegistrationRefused
            }
            if timedOutFlag.isSet {
                await settleBudgetExceeded(revision: claim.jobRevision)
                throw FactoryCoordinatorError.deadlineExceeded
            }
            await settleInterrupted(revision: claim.jobRevision)
            throw error
        }
        await registrationTracker.waitAll()
        if isCancelled() || outcome.interruptedBySleep {
            await spendRegistry.revoke(jobId: jobId)
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleCancelled(revision: claim.jobRevision)
            throw FactoryCoordinatorError.cancelledBeforeLaunch
        }
        if registrationTracker.hasFailed {
            await spendRegistry.revoke(jobId: jobId)
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleInterrupted(revision: claim.jobRevision)
            throw FactoryCoordinatorError.workerRegistrationRefused
        }
        if timedOutFlag.isSet {
            await spendRegistry.revoke(jobId: jobId)
            releaseActiveJobIfOwned(jobId: jobId, expectedToken: executionToken)
            await settleBudgetExceeded(revision: claim.jobRevision)
            throw FactoryCoordinatorError.deadlineExceeded
        }
        return outcome
    }

    /// Two-stage atomic export: calls `factory.export.begin`, paginates `export-files`, verifies
    /// `tempPath`, publishes via `renameatx_np(..., RENAME_EXCL)` with post-rename re-hash, and
    /// ALWAYS settles via `factory.export.finish` on any post-begin failure, returning all three
    /// possible engine-settled outcomes (`exported`, `waitingApproval`, `unknown`).
    public func exportRelease(jobId: String,
                              expectedRevision: Int,
                              decisionId: String) async throws -> FactoryExportSettlement {
        knownJobIds.insert(jobId)
        let beginReply = try await helper.beginExport(
            jobId: jobId,
            expectedRevision: expectedRevision,
            decisionId: decisionId
        )
        var allFiles = beginReply.files
        var cursor = beginReply.filesTruncated ? beginReply.nextFileCursor : nil
        var seenCursors = Set<String>()
        var pages = 0

        let finishOutcome: EngineHelperFactoryExportOutcome
        let destinationDigest: String?
        do {
            while let activeCursor = cursor {
                guard pages < 25_000 else {
                    throw FactoryCoordinatorError.exportSettlementFailed("Export file pagination exceeded maximum page limit.")
                }
                guard seenCursors.insert(activeCursor).inserted else {
                    throw FactoryCoordinatorError.exportSettlementFailed("Export file pagination returned a duplicate cursor.")
                }
                let page = try await helper.getExportFiles(jobId: jobId, afterCursor: activeCursor, limit: 200)
                allFiles.append(contentsOf: page.files)
                cursor = page.filesTruncated ? page.nextFileCursor : nil
                pages += 1
            }
            guard allFiles.count == beginReply.fileCount else {
                throw FactoryCoordinatorError.exportSettlementFailed("Export file list count did not match expected fileCount.")
            }
            let published = try exportPublisher(
                beginReply.tempPath,
                beginReply.destinationPath,
                beginReply.manifestDigest,
                allFiles
            )
            finishOutcome = .done
            destinationDigest = published.manifestDigest
        } catch {
            // Post-begin failure MUST settle the open export first before offering recovery.
            finishOutcome = .failed
            destinationDigest = nil
        }

        let settled = try await helper.finishExport(
            jobId: jobId,
            expectedRevision: beginReply.jobRevision,
            exportAttemptId: beginReply.exportAttemptId,
            claimId: beginReply.claimId,
            outcome: finishOutcome,
            destinationManifestDigest: destinationDigest
        )
        noteKnownRevision(jobId: jobId, revision: settled.jobRevision)
        noteTerminalIfEnded(jobId: jobId, status: settled.status, revision: settled.jobRevision)
        switch settled.status {
        case .exported:
            releaseActiveJob(jobId: jobId)
            return .exported(settled)
        case .waitingApproval:
            return .waitingApproval(settled)
        default:
            releaseActiveJob(jobId: jobId)
            return .unknown(settled)
        }
    }
}
