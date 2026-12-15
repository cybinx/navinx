import Foundation

/// What a stream or download request got back, when it isn't the song (N88). Navidrome answers HTTP 200 with
/// its Subsonic error (JSON, as the app asks for, or XML) when it can't read a file; taken for the song, the
/// player failed it as a bad file and a download saved it as one.
public enum SongReply {
    /// A content type no song has: JSON or XML (a Subsonic answer) or a web page (a proxy's error page).
    /// No type, or any other, is left to the bytes.
    public static func isNotAudio(mimeType: String?) -> Bool {
        guard let mimeType else { return false }
        let type = mimeType.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        return type == "application/json" || type == "text/json" || type.hasSuffix("+json")
            || type == "application/xml" || type == "text/xml" || type.hasSuffix("+xml")
            || type == "text/html"
    }

    /// The server's message when `head` (the first bytes of a reply) is a Subsonic answer that failed; a
    /// stand-in when it gives none. Nil for anything else, a song's bytes included.
    public static func serverError(in head: Data) -> String? {
        let text = String(decoding: head.prefix(4096), as: UTF8.self)
        let trimmed = text.drop { $0.isWhitespace || $0 == "\u{FEFF}" }
        guard trimmed.hasPrefix("{") || trimmed.hasPrefix("<"), text.contains("subsonic-response") else { return nil }
        if trimmed.hasPrefix("{") {
            guard let data = text.data(using: .utf8), let answer = try? Response<NoPayload>.decode(data, payloadKey: nil),
                  answer.status == "failed" else { return nil }
            return answer.errorMessage ?? standIn
        }
        guard text.contains("status=\"failed\"") else { return nil }
        return attribute("message", in: text) ?? standIn
    }

    static let standIn = "The server couldn't send the song"

    /// An XML attribute's value, in the `error` element's form `message="…"`.
    private static func attribute(_ name: String, in text: String) -> String? {
        guard let start = text.range(of: "\(name)=\"") else { return nil }
        let rest = text[start.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        let value = rest[..<end]
        return value.isEmpty ? nil : String(value)
    }
}
