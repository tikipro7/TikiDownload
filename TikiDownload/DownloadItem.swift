import Foundation

/// Bilingual helper. Reads the same persisted choice as AppSettings
/// ("auto" / "en" / "es" under td.language) so non-View code
/// (DownloadManager, archive, torrent, uploads) speaks the chosen language.
/// Only user-visible text goes through here; download logic is untouched.
enum L10n {
    static var effectiveLanguage: String {
        switch UserDefaults.standard.string(forKey: "td.language") ?? "auto" {
        case "en": return "en"
        case "es": return "es"
        default:
            let preferred = Locale.preferredLanguages.first ?? "en"
            return preferred.lowercased().hasPrefix("es") ? "es" : "en"
        }
    }
    static var isEnglish: Bool { effectiveLanguage == "en" }
    static func t(_ spanish: String, _ english: String) -> String {
        isEnglish ? english : spanish
    }
}

struct DownloadItem: Identifiable, Codable {
    enum State: String, Codable {
        case queued, downloading, paused, verifying, completed, failed
    }

    let id: UUID
    var sourceURL: URL
    var fileName: String
    var state: State
    var progress: Double
    var receivedBytes: Int64
    var expectedBytes: Int64?
    var localFileName: String?
    var errorMessage: String?
    var speedBytesPerSecond: Double?
    var estimatedSecondsRemaining: Int?

    init(url: URL, fileName: String? = nil) {
        id = UUID()
        sourceURL = url
        self.fileName = fileName ?? (url.lastPathComponent.isEmpty ? "download" : url.lastPathComponent)
        state = .queued
        progress = 0
        receivedBytes = 0
        expectedBytes = nil
        localFileName = nil
        errorMessage = nil
        speedBytesPerSecond = nil
        estimatedSecondsRemaining = nil
    }

    var formattedSpeed: String {
        guard let speed = speedBytesPerSecond, speed > 0 else { return L10n.t("Calculando velocidad…", "Calculating speed…") }
        return ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s"
    }

    var formattedETA: String {
        guard let seconds = estimatedSecondsRemaining else { return L10n.t("Calculando tiempo…", "Calculating time…") }
        if seconds <= 0 { return L10n.t("Casi listo", "Almost done") }
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remainingSeconds = seconds % 60
        if hours > 0 { return L10n.t("Quedan \(hours) h \(minutes) min", "\(hours) h \(minutes) min left") }
        if minutes > 0 { return L10n.t("Quedan \(minutes) min \(remainingSeconds) s", "\(minutes) min \(remainingSeconds) s left") }
        return L10n.t("Quedan \(remainingSeconds) s", "\(remainingSeconds) s left")
    }

    var formattedProgress: String {
        guard let expectedBytes, expectedBytes > 0 else { return ByteCountFormatter.string(fromByteCount: receivedBytes, countStyle: .file) }
        return "\(ByteCountFormatter.string(fromByteCount: receivedBytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: expectedBytes, countStyle: .file))"
    }
}
