import Foundation

/// The app and WAV smoke command use the same Character-based reconciliation.
public struct LiveTextSwap: Sendable {
    public let kept: Int
    public let deleted: Int
    public let replacement: String
    public var typed: Int { replacement.count }
    public init(live: String, final: String, trailingSpace: Bool) {
        let trimmed = final.trimmingCharacters(in: .whitespacesAndNewlines)
        kept = zip(live, trimmed).prefix(while: { $0 == $1 }).count
        deleted = live.count - kept
        replacement = String(trimmed.dropFirst(kept)) + (!trimmed.isEmpty && trailingSpace ? " " : "")
    }
}

public enum UnicodeTyping {
    /// A single extended grapheme cannot be split to meet CGEvent's size limit.
    /// Reject that input before posting anything; the caller uses final delivery.
    public static func chunks(_ text: String) throws -> [String] {
        var result: [String] = [], chunk = "", units = 0
        for character in text {
            let value = String(character), count = value.utf16.count
            guard count <= 20 else { throw DictationError.local("A character exceeds the live typing event limit.", code: "live_character_too_long") }
            if units + count > 20 { result.append(chunk); chunk = ""; units = 0 }
            chunk += value; units += count
        }
        if !chunk.isEmpty { result.append(chunk) }
        return result
    }
}
