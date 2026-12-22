import Foundation

/// How the message mapper (`ChatMessage.init`) reads what this device opened: the app points it at its E2EE engine.
public enum E2eeLookup {
    /// `(conversation, message)` → the payload opened on this device, or nil.
    public static var plain: ((Int64, Int64) -> E2eePayload?)?

    /// The caption of an encrypted message's attachments and contact (the list preview and the bubble's line).
    public static func label(files: [E2eeFile], contact: E2eeContact?) -> String? {
        if let contact { return "👤 \(contact.name)" }
        guard let first = files.first else { return nil }
        if files.count > 1 { return "🖼 Альбом" }
        switch first.kind {
        case "photo": return "🖼 Фото"
        case "video": return "📹 Видео"
        case "voice": return "🎤 Голосовое сообщение"
        default: return "📎 \(first.name ?? "Файл")"
        }
    }
}
