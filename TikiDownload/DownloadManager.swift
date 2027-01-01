import Foundation
import SwiftUI
import UserNotifications
import ActivityKit
import Darwin
import os

// Actual filesystem free bytes; do not count purgeable iOS storage as guaranteed.
enum StorageGuard {
    static let reserve:Int64 = 512 * 1024 * 1024
    static func free(_ url:URL) -> Int64? {
        guard let attrs=try? FileManager.default.attributesOfFileSystem(forPath:url.path),
              let bytes=attrs[.systemFreeSize] as? NSNumber else { return nil }
        return max(0,bytes.int64Value)
    }
    static func insufficient(_ url:URL, extra:Int64=0) -> Bool {
        guard let available=free(url) else { return false }
        return available < reserve || max(0,extra) > available-reserve
    }
    static func format(_ bytes:Int64)->String {
        ByteCountFormatter.string(fromByteCount:max(0,bytes),countStyle:.file)
    }
}

/// Confirmación de duplicado (2.5.11). Solo se muestra ANTES de encolar una
/// descarga nueva o antes de arrancar una recién agregada; nunca pausa ni
/// toca una descarga viva con avance o segmentos guardados.
struct DuplicatePrompt: Identifiable {
    let id = UUID()
    let message: String
}

@MainActor
final class DownloadManager: NSObject, ObservableObject {
    @Published private(set) var items: [DownloadItem] = []
    let performance = PerformanceMonitor()
    @Published var urlText = ""
    @Published var lastMessage: String?
    @Published var duplicatePrompt: DuplicatePrompt?
    // Acción pendiente tras confirmar un duplicado: agregar de todos modos o
    // arrancar la recién agregada. Cancelar no borra nada.
    private var pendingDuplicateAction: (() -> Void)?
    private var allowDuplicateIDs: Set<UUID> = []

    private let sessionIdentifier = "com.tiki.TikiDownload.background"
    private var session: URLSession!
    private struct TaskInfo { let itemID: UUID; let segment: Int }
    private var taskInfo: [Int: TaskInfo] = [:]
    // Último totalBytesWritten de CADA tarea: evita que el progreso de 4 hilos retroceda.
    private var taskReceivedBytes: [UUID: [Int: Int64]] = [:]
    private struct ProgressSample { var date: Date; var bytes: Int64 }
    private var speedWindows: [UUID: [ProgressSample]] = [:]
    private var restoringTasks = true
    private var progressSamples: [UUID: ProgressSample] = [:]
    private var expectedByID: [UUID: Int64] = [:]
    private var segmentCountByID: [UUID: Int] = [:]
    private var segmentRangesByID: [UUID: [Int: (Int64, Int64)]] = [:]
    private var finishedSegments: [UUID: [Int: URL]] = [:]
    // Cached byte count avoids repeated filesystem stat calls on every progress callback.
    private var completedSegmentBytesByID: [UUID: Int64] = [:]
    private var pendingSegments: [UUID: Int] = [:]
    private struct RecoveryRecord: Codable {
        // `etag` is retained as the stored value for backwards compatibility with
        // recovery manifests created by older builds. It may contain either a
        // strong ETag or an HTTP Last-Modified date, identified by validatorHeader.
        let etag: String
        let validatorHeader: String
        let total: Int64
        let count: Int
        let url: String

        private enum CodingKeys: String, CodingKey {
            case etag, validatorHeader, total, count, url
        }

        init(etag: String, validatorHeader: String = "ETag", total: Int64, count: Int, url: String) {
            self.etag = etag
            self.validatorHeader = validatorHeader
            self.total = total
            self.count = count
            self.url = url
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            etag = try values.decode(String.self, forKey: .etag)
            validatorHeader = try values.decodeIfPresent(String.self, forKey: .validatorHeader) ?? "ETag"
            total = try values.decode(Int64.self, forKey: .total)
            count = try values.decode(Int.self, forKey: .count)
            url = try values.decode(String.self, forKey: .url)
        }
    }
    private var validators: [UUID: String] = [:]
    private var validatorHeaders: [UUID: String] = [:]
    private func recoveryURL(_ id: UUID) -> URL { downloadsDirectory.appendingPathComponent(".\(id.uuidString).recovery.json") }
    private func recoveryRecord(_ id: UUID) -> RecoveryRecord? {
        guard let data = try? Data(contentsOf: recoveryURL(id)) else { return nil }
        return try? JSONDecoder().decode(RecoveryRecord.self, from: data)
    }
    private var assembling = Set<UUID>()
    private var reservedNames = Set<String>()
    private var preparing = Set<UUID>()
    private var pauseTransition = Set<UUID>()
    private var requestHeadersByID: [UUID: [String: String]] = [:]
    private let metadataURL: URL
    private var rateLimitRetries: [UUID: Int] = [:]
    private var rangeFallbackIDs: Set<UUID> = []
    private var rangeFallbackInProgress: Set<UUID> = []
    private var retryScheduled = Set<UUID>()
    private var networkRetries: [UUID: Int] = [:]
    private var rangeConcurrency: [UUID: Int] = [:]
    private var rangeRetryUntil: [UUID: [Int: Date]] = [:]
    // Coalesce simultaneous 429 responses into one concurrency reduction, without
    // blocking healthy ranges or applying a download-wide retry delay.
    private var rateLimitAdjustmentUntil: [UUID: Date] = [:]
    private var rangeFailures: [UUID: [Int: Int]] = [:]
    private var smartHTTP: [UUID: TDHTTPPolicy] = [:]
    @Published private(set) var targetThreadsByID: [UUID: Int] = [:]
    private var hostPreferences = UserDefaults.standard.dictionary(forKey: "td.smartHTTP.hosts.v1") as? [String: Int] ?? [:]

    private func hostKey(_ id: UUID) -> String? {
        guard let url = items.first(where: { $0.id == id })?.sourceURL, let host = url.host?.lowercased() else { return nil }
        return host + (url.port.map { ":\($0)" } ?? "")
    }

    private func initializeSmartHTTP(_ id: UUID, maximum: Int) {
        let preferred = hostKey(id).flatMap { hostPreferences[$0] } ?? maximum
        let policy = TDHTTPPolicyMake(Int32(maximum), Int32(clamping: preferred), ProcessInfo.processInfo.systemUptime)
        smartHTTP[id] = policy
        rangeConcurrency[id] = Int(policy.target)
        targetThreadsByID[id] = Int(policy.target)
    }

    private func publishSmartHTTP(_ id: UUID, policy: TDHTTPPolicy) {
        let target = Int(policy.target)
        if rangeConcurrency[id] != target {
            transferLog.notice("Smart HTTP: concurrency target \(target)")
        }
        rangeConcurrency[id] = target
        if targetThreadsByID[id] != target { targetThreadsByID[id] = target }
    }

    // Called while the app runs, on the existing two-second monitor.
    // Do not infer performance from the tail of a transfer or from draining tasks.
    fileprivate func tickSmartHTTP() {
        guard !restoringTasks else { return }
        let now = ProcessInfo.processInfo.systemUptime
        for id in Array(smartHTTP.keys) {
            guard let item = items.first(where: { $0.id == id }), item.state == .downloading,
                  var policy = smartHTTP[id], let pending = pendingSegments[id], pending > 0 else { continue }
            let maximum = requestedThreadCount(for: expectedByID[id] ?? 0, downloadID: id)
            TDHTTPPolicyLimit(&policy, Int32(maximum), now)
            let active = taskInfo.values.filter { $0.itemID == id }.count
            TDHTTPPolicyStep(&policy, now, item.receivedBytes, Int32(active), Int32(pending), connectionMode == "auto")
            if policy.learned > 0 {
                if let host = hostKey(id), hostPreferences[host] != Int(policy.learned) {
                    if hostPreferences.count >= 128 && hostPreferences[host] == nil {
                        if let old = hostPreferences.keys.sorted().first { hostPreferences.removeValue(forKey: old) }
                    }
                    hostPreferences[host] = Int(policy.learned)
                    UserDefaults.standard.set(hostPreferences, forKey: "td.smartHTTP.hosts.v1")
                }
                policy.learned = 0
            }
            smartHTTP[id] = policy
            publishSmartHTTP(id, policy: policy)
            scheduleRanges(id)
        }
    }

    private func resetSmartHTTPSample(_ id: UUID) {
        guard var policy = smartHTTP[id] else { return }
        TDHTTPPolicyResetSample(&policy)
        smartHTTP[id] = policy
    }
    private let transferLog = Logger(subsystem: "com.tiki.TikiDownload", category: "HTTP")
    @Published private(set) var destinationDisplayName = "Downloads"
    @Published private(set) var cacheBytes: Int64 = 0
    @Published var connectionMode: String = UserDefaults.standard.string(forKey: "td.connectionMode") ?? "auto"
    @Published private(set) var activeThreadsByID: [UUID: Int] = [:]
    private var selectedFolderURL: URL?
    private var selectedFolderAccessActive = false
    private var lastNotificationUpdate: [UUID: Date] = [:]
    private var lastNotifiedPercent: [UUID: Int] = [:]
    private var liveActivities: [UUID: Any] = [:]
    private var lastLiveActivityUpdate: [UUID: Date] = [:]

    override init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        metadataURL = documents.appendingPathComponent("downloads.json")
        super.init()
        if !UserDefaults.standard.bool(forKey: "td.adaptive16Migration222") {
            connectionMode = "auto"
            UserDefaults.standard.set("auto", forKey: "td.connectionMode")
            UserDefaults.standard.set(true, forKey: "td.adaptive16Migration222")
        }
        let config = URLSessionConfiguration.background(withIdentifier: sessionIdentifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.waitsForConnectivity = true
        config.httpMaximumConnectionsPerHost = 16
        config.timeoutIntervalForResource = 60 * 60 * 24 * 7
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        loadItems()
        if #available(iOS 16.2, *) { restoreLiveActivities() }
        prepareDefaultDownloadsDirectory()
        restoreSelectedFolder()
        recoverAlreadySavedFiles()
        refreshCacheSize()
        restoreRunningTasks()
        performance.start(manager: self)
    }

    /// Crea automáticamente Documents/Downloads al primer inicio.
    /// Con UIFileSharingEnabled y LSSupportsOpeningDocumentsInPlace,
    /// aparece en Archivos > En mi iPhone > TikiDownload > Downloads.

    func selectDownloadsFolder(_ url: URL) throws {
        guard assembling.isEmpty else { throw NSError(domain: "TikiDownload", code: 40, userInfo: [NSLocalizedDescriptionKey: L10n.t("Espera a que termine el ensamblado.", "Wait for assembly to finish.")]) }
        // Keep the security-scoped grant alive for as long as this destination is selected.
        let didStartAccess = url.startAccessingSecurityScopedResource()

        do {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                throw NSError(domain: "TikiDownload", code: 21,
                              userInfo: [NSLocalizedDescriptionKey: L10n.t("La ubicación seleccionada no es una carpeta.", "The selected location is not a folder.")])
            }

            // Verify that the app can actually write to the selected folder.
            let probe = url.appendingPathComponent(".tikidownload_access_test")
            try Data("ok".utf8).write(to: probe, options: .atomic)
            try FileManager.default.removeItem(at: probe)

            let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)

            if selectedFolderAccessActive, let oldURL = selectedFolderURL {
                oldURL.stopAccessingSecurityScopedResource()
            }

            selectedFolderURL = url
            selectedFolderAccessActive = didStartAccess
            UserDefaults.standard.set(bookmark, forKey: "td.downloadFolderBookmark")
            destinationDisplayName = url.lastPathComponent
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            refreshCacheSize()
            lastMessage = L10n.t("Carpeta de descargas establecida: \(url.lastPathComponent)", "Download folder set: \(url.lastPathComponent)")
        } catch {
            if didStartAccess { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    private func restoreSelectedFolder() {
        guard let bookmark = UserDefaults.standard.data(forKey: "td.downloadFolderBookmark") else { return }
        var stale = false
        do {
            let url = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            selectedFolderURL = url
            selectedFolderAccessActive = url.startAccessingSecurityScopedResource()
            destinationDisplayName = url.lastPathComponent
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if stale {
                let refreshed = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
                UserDefaults.standard.set(refreshed, forKey: "td.downloadFolderBookmark")
            }
        } catch {
            UserDefaults.standard.removeObject(forKey: "td.downloadFolderBookmark")
            selectedFolderURL = nil
            selectedFolderAccessActive = false
            destinationDisplayName = "Downloads"
        }
    }

    func ensureDownloadsFolder() {
        if selectedFolderURL == nil {
            prepareDefaultDownloadsDirectory()
        } else if let selectedFolderURL {
            try? FileManager.default.createDirectory(at: selectedFolderURL, withIntermediateDirectories: true)
        }
        refreshCacheSize()
    }

    func resetDownloadsFolder() {
        guard assembling.isEmpty else { return }
        if selectedFolderAccessActive, let selectedFolderURL {
            selectedFolderURL.stopAccessingSecurityScopedResource()
        }
        selectedFolderURL = nil
        selectedFolderAccessActive = false
        destinationDisplayName = "Downloads"
        UserDefaults.standard.removeObject(forKey: "td.downloadFolderBookmark")
        prepareDefaultDownloadsDirectory()
        refreshCacheSize()
    }

    private func prepareDefaultDownloadsDirectory() {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            destinationDisplayName = "Downloads"
        } catch {
            lastMessage = L10n.t("No se pudo crear la carpeta Downloads: \(error.localizedDescription)", "Could not create the Downloads folder: \(error.localizedDescription)")
        }
    }

    /// Tamaño de temporales recuperables; no incluye archivos finales del usuario.
    func refreshCacheSize() {
        let fm = FileManager.default
        let root = downloadsDirectory
        var total: Int64 = 0
        if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                          options: []) {
            for case let url as URL in enumerator {
                let name = url.lastPathComponent
                let isIncoming = url.path.contains("/.incoming/")
                let isPart = name.hasPrefix(".") && name.contains(".part")
                guard isIncoming || isPart else { continue }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                total += Int64(size)
            }
        }
        cacheBytes = total
    }

    @Published private(set) var recoveryReport = ""
    @Published private(set) var recoveryReadyIDs: [UUID] = []

    private func localParts(_ item: DownloadItem) -> [Int: URL]? {
        guard let total = item.expectedBytes, total > 0,
              let record = recoveryRecord(item.id),
              record.total == total, record.count > 1, record.count <= 128,
              record.url == item.sourceURL.absoluteString, !record.etag.isEmpty else { return nil }

        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: downloadsDirectory,
                                                  includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])) ?? []
        let prefix = ".\(item.id.uuidString).part"
        let chunk = total / Int64(record.count)
        guard chunk > 0 else { return nil }
        var parts: [Int: URL] = [:]

        for file in files where file.lastPathComponent.hasPrefix(prefix) {
            guard let n = Int(file.lastPathComponent.dropFirst(prefix.count)),
                  n >= 0, n < record.count else { continue }
            let expectedLength = n == record.count - 1 ? total - Int64(n) * chunk : chunk
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  Int64(values.fileSize ?? -1) == expectedLength else { continue }
            // Validate the ZIP signature only when segment zero is present. Other
            // completed ranges are still useful and must not be discarded because
            // an earlier range has not finished yet.
            if n == 0 && (isHTMLFile(at: file) || !hasValidZipSignature(at: file, fileName: item.fileName)) {
                continue
            }
            parts[n] = file
        }
        return parts.isEmpty ? nil : parts
    }

    func scanRecovery() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TikiDownloadIncoming")
        var lines: [String] = []
        recoveryReadyIDs = []
        for root in [downloadsDirectory, support] {
            lines.append(L10n.t("Carpeta: \(root.path)", "Folder: \(root.path)"))
            if let entries = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
                for case let file as URL in entries {
                    guard let v = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
                    let name = file.lastPathComponent
                    guard root == support || name.hasPrefix(".") || file.path.contains("/.incoming/") else { continue }
                    lines.append("\(file.path) | \(v.fileSize ?? 0) bytes")
                }
            }
        }
        for item in items where item.state == .paused || item.state == .failed {
            let parts = localParts(item) ?? [:]
            let record = recoveryRecord(item.id)
            let ready = !parts.isEmpty
            if ready { recoveryReadyIDs.append(item.id) }
            let expectedParts = record?.count ?? 0
            lines.append(L10n.t("\(item.fileName) | \(item.id) | segmentos completos recuperables: \(parts.count)/\(expectedParts) | identidad ETag registrada: \(record != nil ? "sí" : "no")", "\(item.fileName) | \(item.id) | recoverable complete segments: \(parts.count)/\(expectedParts) | ETag identity recorded: \(record != nil ? "yes" : "no")"))
        }
        recoveryReport = lines.joined(separator: "\n")
        refreshCacheSize()
    }

    func recoverFromDisk(_ id: UUID) {
        guard taskInfo.isEmpty, preparing.isEmpty, activeCount == 0,
              !items.contains(where: { $0.state == .verifying }) else {
            lastMessage = L10n.t("Espera a que terminen o se pausen las otras tareas antes de recuperar.", "Wait for the other tasks to finish or pause before recovering.")
            return
        }
        guard recoverCompleteSegments(id) else {
            lastMessage = L10n.t("No hay segmentos completos verificables. Se conservan los archivos existentes.", "There are no verifiable complete segments. Existing files are kept.")
            return
        }
        scanRecovery()
    }

    var formattedCacheSize: String {
        ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file)
    }

    /// Borra solo temporales/segmentos; nunca toca descargas terminadas.
    /// Se bloquea mientras haya transferencias activas para no borrar archivos en uso.
    func clearCache() {
        guard activeCount == 0, preparing.isEmpty, taskInfo.isEmpty, !items.contains(where: { $0.state == .verifying || (($0.state == .paused || $0.state == .failed) && $0.receivedBytes > 0) }) else {
            lastMessage = L10n.t("Pausa o termina las descargas antes de limpiar la caché.", "Pause or finish downloads before clearing the cache.")
            return
        }
        let fm = FileManager.default
        let root = downloadsDirectory
        let incoming = root.appendingPathComponent(".incoming", isDirectory: true)
        do {
            if fm.fileExists(atPath: incoming.path) {
                try fm.removeItem(at: incoming)
                try fm.createDirectory(at: incoming, withIntermediateDirectories: true)
            }
            // Solo segmentos de completadas; pausadas/fallidas se conservan siempre.
            // pero conserva todos los archivos finales y el historial.
            for item in items where item.state == .completed {
                cleanSegments(item.id)
            }
            refreshCacheSize()
            lastMessage = L10n.t("Caché limpiada. Tus archivos descargados y el historial se conservaron.", "Cache cleared. Your downloaded files and history were kept.")
        } catch {
            refreshCacheSize()
            lastMessage = L10n.t("No se pudo limpiar toda la caché: \(error.localizedDescription)", "Could not clear the whole cache: \(error.localizedDescription)")
        }
    }

    var connectionModeLabel: String {
        switch connectionMode {
        case "1": return L10n.t("1 hilo", "1 thread")
        case "2": return L10n.t("2 hilos", "2 threads")
        case "4": return L10n.t("4 hilos", "4 threads")
        case "8": return L10n.t("8 hilos", "8 threads")
        case "16": return L10n.t("16 hilos", "16 threads")
        default: return L10n.t("Automático", "Automatic")
        }
    }

    func setConnectionMode(_ mode: String) {
        let allowed = ["auto", "1", "2", "4", "8", "16"]
        connectionMode = allowed.contains(mode) ? mode : "auto"
        UserDefaults.standard.set(connectionMode, forKey: "td.connectionMode")
    }

    @Published private(set) var perDownloadModes: [String: String] = UserDefaults.standard.dictionary(forKey: "td.perDownloadModes") as? [String: String] ?? [:]

    func downloadConnectionMode(_ id: UUID) -> String {
        perDownloadModes[id.uuidString] ?? "default"
    }

    func setDownloadConnectionMode(_ id: UUID, _ mode: String) {
        guard ["default", "auto", "1", "2", "4", "8", "16"].contains(mode) else { return }
        perDownloadModes[id.uuidString] = mode == "default" ? nil : mode
        UserDefaults.standard.set(perDownloadModes, forKey: "td.perDownloadModes")
    }

    private func requestedThreadCount(for totalBytes: Int64, downloadID: UUID? = nil) -> Int {
        let configured: Int
        let mode = connectionMode
        switch mode {
        case "1": configured = 1
        case "2": configured = 2
        case "4": configured = 4
        case "8": configured = 8
        case "16": configured = 16
        default:
            configured = 16
        }

        // A 429 means this origin is rate-limiting parallel requests.
        // Back off progressively, then allow the normal policy again after a clean completion.
        let retries = downloadID.flatMap { rateLimitRetries[$0] } ?? 0
        let ceiling = [16, 8, 4, 2, 1][min(4, max(0, retries))]
        return min(configured, ceiling, Int(clamping: max(1, totalBytes / 4_194_304)))
    }

    var activeCount: Int { items.filter { $0.state == .downloading }.count }

    private func requestDownloadNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private func notificationIdentifier(for id: UUID) -> String {
        "tikidownload.progress.\(id.uuidString)"
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(max(0, bytes))
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return String(format: "%.1f %@", value, units[unit])
    }

    private func formattedDuration(_ seconds: Int) -> String {
        let s = max(0, seconds)
        let hours = s / 3600
        let minutes = (s % 3600) / 60
        let secs = s % 60
        if hours > 0 { return "\(hours) h \(minutes) min" }
        if minutes > 0 { return "\(minutes) min \(secs) s" }
        return "\(secs) s"
    }

    private func updateProgressNotification(for id: UUID, force: Bool = false) {
        // Progress is represented only by the persistent ActivityKit card.
        // Never schedule repeated UNUserNotificationCenter banners for byte progress.
        if #available(iOS 16.2, *) {
            updateLiveActivity(for: id)
        }
    }

    private func postRetryNotification(for id: UUID, seconds: Int) {
        // Do not send a new banner for every retry. Keep the existing Live Activity
        // and update its status so the user sees one persistent download surface.
        if #available(iOS 16.2, *) {
            updateLiveActivity(for: id, status: L10n.t("Servidor ocupado · reintentando en \(formattedDuration(seconds))", "Server busy · retrying in \(formattedDuration(seconds))"))
        }
    }

    private func postCompletionNotification(for id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        if #available(iOS 16.2, *) {
            endLiveActivity(for: id, finalStatus: L10n.t("Descarga completada y verificada", "Download completed and verified"))
        }
        let content = UNMutableNotificationContent()
        content.title = L10n.t("Descarga completada", "Download completed")
        content.body = L10n.t("\(item.fileName) · \(formattedBytes(item.receivedBytes)) · Verificada", "\(item.fileName) · \(formattedBytes(item.receivedBytes)) · Verified")
        content.sound = .default
        content.threadIdentifier = "TikiDownload"
        content.userInfo = ["downloadID": id.uuidString]
        let request = UNNotificationRequest(
            identifier: notificationIdentifier(for: id),
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        )
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [notificationIdentifier(for: id)])
        center.removeDeliveredNotifications(withIdentifiers: [notificationIdentifier(for: id)])
        center.add(request) { _ in }
        lastNotificationUpdate[id] = nil
        lastNotifiedPercent[id] = nil
    }

    private func removeProgressNotification(for id: UUID) {
        let identifier = notificationIdentifier(for: id)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
        lastNotificationUpdate[id] = nil
        lastNotifiedPercent[id] = nil
    }

    func addDownload() {
        let raw = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            lastMessage = L10n.t("Escribe una URL HTTP o HTTPS válida.", "Enter a valid HTTP or HTTPS URL.")
            return
        }
        urlText = ""
        addDownload(url: url)
    }

    @available(iOS 16.2, *)
    private func restoreLiveActivities() {
        let active = Activity<TikiDownloadAttributes>.activities
        for item in items where item.state == .downloading || item.state == .queued || item.state == .verifying {
            if let activity = active.first(where: { $0.attributes.downloadID == item.id.uuidString }) {
                liveActivities[item.id] = activity
                updateLiveActivity(for: item.id)
            }
        }
    }

    @available(iOS 16.2, *)
    private func startLiveActivity(for item: DownloadItem) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { lastMessage = L10n.t("Live Activities desactivadas en iOS.", "Live Activities are turned off in iOS."); return }
        let stableID = item.id.uuidString
        if let existing = Activity<TikiDownloadAttributes>.activities.first(where: { $0.attributes.downloadID == stableID }) {
            liveActivities[item.id] = existing
            updateLiveActivity(for: item.id, status: L10n.t("Descargando", "Downloading"))
            return
        }
        let attributes = TikiDownloadAttributes(fileName: item.fileName, downloadID: stableID)
        let state = TikiDownloadAttributes.ContentState(
            progress: 0, receivedBytes: 0, expectedBytes: item.expectedBytes ?? 0,
            speedBytesPerSecond: 0, etaSeconds: 0, threads: 1, status: L10n.t("Preparando descarga", "Preparing download")
        )
        do {
            let activity = try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
            liveActivities[item.id] = activity
        } catch {
            lastMessage = "Live Activity: \(error.localizedDescription)"
            print("ActivityKit request failed: \(error)")
        }
    }

    @available(iOS 16.2, *)
    private func updateLiveActivity(for id: UUID, status: String? = nil) {
        guard let activity = liveActivities[id] as? Activity<TikiDownloadAttributes>,
              let item = items.first(where: { $0.id == id }) else { return }

        // ActivityKit coalesces frequent updates. Throttle to avoid flooding it,
        // while keeping the persistent card reasonably fresh during transfers.
        let now = Date()
        if status == nil, let last = lastLiveActivityUpdate[id],
           now.timeIntervalSince(last) < 2.5 { return }
        lastLiveActivityUpdate[id] = now

        let state = TikiDownloadAttributes.ContentState(
            progress: item.progress,
            receivedBytes: item.receivedBytes,
            expectedBytes: item.expectedBytes ?? 0,
            speedBytesPerSecond: item.speedBytesPerSecond ?? 0,
            etaSeconds: item.estimatedSecondsRemaining ?? 0,
            threads: max(1, activeThreadsByID[id] ?? 1),
            status: status ?? (item.state == .verifying ? L10n.t("Verificando archivo", "Verifying file") : L10n.t("Descargando", "Downloading"))
        )
        Task {
            await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(30)))
        }
    }

    @available(iOS 16.2, *)
    private func endLiveActivity(for id: UUID, finalStatus: String) {
        guard let storedActivity = liveActivities.removeValue(forKey: id),
              let activity = storedActivity as? Activity<TikiDownloadAttributes> else { return }
        lastLiveActivityUpdate[id] = nil
        let item = items.first(where: { $0.id == id })
        let state = TikiDownloadAttributes.ContentState(
            progress: item?.progress ?? 1,
            receivedBytes: item?.receivedBytes ?? 0,
            expectedBytes: item?.expectedBytes ?? 0,
            speedBytesPerSecond: 0, etaSeconds: 0,
            threads: max(1, activeThreadsByID[id] ?? 1), status: finalStatus
        )
        Task {
            await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .default)
        }
    }

    func addDownload(url: URL, cookies: [HTTPCookie] = [], referer: String? = nil, userAgent: String? = nil, allowDuplicate: Bool = false) {
        requestDownloadNotificationPermission()
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            lastMessage = L10n.t("El enlace de descarga no es HTTP/HTTPS válido.", "The download link is not valid HTTP/HTTPS.")
            return
        }
        // Chequeo previo de espacio (2.5.11): si ya no cabe ni la reserva,
        // no se encola. El tamaño exacto se bloquea en prepareDownload cuando
        // el servidor lo informa, antes de bajar el primer byte.
        if StorageGuard.insufficient(downloadsDirectory) {
            let free = StorageGuard.free(downloadsDirectory).map { StorageGuard.format($0) } ?? L10n.t("desconocido", "unknown")
            lastMessage = L10n.t("Espacio insuficiente: quedan \(free) libres y se reserva \(StorageGuard.format(StorageGuard.reserve)) para que iOS no se ahogue. Libera espacio y vuelve a intentar. No se encoló nada.", "Not enough storage: \(free) free and \(StorageGuard.format(StorageGuard.reserve)) is reserved so iOS does not choke. Free up space and try again. Nothing was queued.")
            return
        }
        // Detector de duplicados (2.5.11): misma URL, o mismo nombre que una
        // descarga ya conocida. Confirmar agrega de todos modos; cancelar no
        // toca la descarga existente.
        if !allowDuplicate, let reason = duplicateReason(for: url) {
            pendingDuplicateAction = { [weak self] in
                self?.addDownload(url: url, cookies: cookies, referer: referer, userAgent: userAgent, allowDuplicate: true)
            }
            duplicatePrompt = DuplicatePrompt(message: reason)
            return
        }
        var item = DownloadItem(url: url)
        if item.fileName.isEmpty || item.fileName == "/" { item.fileName = "archivo-\(item.id.uuidString.prefix(6))" }
        var headers: [String: String] = ["Accept-Encoding": "identity"]
        let host = (url.host ?? "").lowercased()
        let applicableCookies = cookies.filter { cookie in
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return host == domain || host.hasSuffix("." + domain)
        }
        if !applicableCookies.isEmpty {
            headers["Cookie"] = applicableCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        }
        if let referer, let refererURL = URL(string: referer), refererURL.scheme?.hasPrefix("http") == true {
            headers["Referer"] = referer
        }
        if let userAgent, !userAgent.isEmpty { headers["User-Agent"] = userAgent }
        requestHeadersByID[item.id] = headers
        if allowDuplicate { allowDuplicateIDs.insert(item.id) }
        items.insert(item, at: 0)
        if #available(iOS 16.2, *) { startLiveActivity(for: item) }
        saveItems()
        prepareDownload(item.id)
    }


    // MARK: - Duplicados y espacio previo (2.5.11, solo chequeos, sin motor)

    private func normalizedURLString(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        return components.string ?? url.absoluteString
    }

    /// Motivo de duplicado al agregar: misma URL o mismo nombre de archivo.
    private func duplicateReason(for url: URL) -> String? {
        let candidateName = (url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent).lowercased()
        for existing in items {
            if normalizedURLString(existing.sourceURL) == normalizedURLString(url) {
                return L10n.t("Ya tienes esta descarga: \(existing.fileName) (\(stateLabel(existing.state))). ¿Descargarla de todos modos?", "You already have this download: \(existing.fileName) (\(stateLabel(existing.state))). Download it anyway?")
            }
            if !candidateName.isEmpty, candidateName != "/",
               existing.fileName.lowercased() == candidateName {
                let size = existing.expectedBytes.map { L10n.t(" de \(StorageGuard.format($0))", " (\(StorageGuard.format($0)))") } ?? ""
                return L10n.t("Ya tienes un archivo con el mismo nombre: \(existing.fileName)\(size) (\(stateLabel(existing.state))). ¿Descargarlo de todos modos?", "You already have a file with the same name: \(existing.fileName)\(size) (\(stateLabel(existing.state))). Download it anyway?")
            }
        }
        return nil
    }

    private func stateLabel(_ state: DownloadItem.State) -> String {
        switch state {
        case .completed: return L10n.t("completada", "completed")
        case .downloading: return L10n.t("descargando", "downloading")
        case .paused: return L10n.t("pausada", "paused")
        case .queued: return L10n.t("en espera", "queued")
        case .verifying: return L10n.t("verificando", "verifying")
        case .failed: return L10n.t("con error", "failed")
        }
    }

    func confirmDuplicateDownload() {
        let action = pendingDuplicateAction
        pendingDuplicateAction = nil
        duplicatePrompt = nil
        action?()
    }

    func cancelDuplicateDownload() {
        pendingDuplicateAction = nil
        duplicatePrompt = nil
    }

    /// Chequeos previos al primer byte de una descarga NUEVA (sin avance y sin
    /// segmentos guardados): espacio con tamaño ya conocido y duplicado por
    /// nombre+tamaño exactos. Devuelve true si debe detenerse antes de bajar.
    /// Una descarga viva o con recuperación nunca entra aquí.
    private func preflightBlock(_ id: UUID, total: Int64, fileName: String) -> Bool {
        guard let item = items.first(where: { $0.id == id }),
              item.receivedBytes == 0, recoveryRecord(id) == nil else { return false }

        if total > 0 {
            // Lo que falta de otras descargas conocidas también ocupará espacio.
            let othersRemaining = items
                .filter { $0.id != id && $0.state != .completed }
                .reduce(Int64(0)) { $0 + max(0, ($1.expectedBytes ?? 0) - $1.receivedBytes) }
            let needed = total + othersRemaining
            if StorageGuard.insufficient(downloadsDirectory, extra: needed) {
                let free = StorageGuard.free(downloadsDirectory).map { StorageGuard.format($0) } ?? L10n.t("desconocido", "unknown")
                pausePreserving(id, message: L10n.t("Espacio insuficiente: este archivo pesa \(StorageGuard.format(total)) y quedan \(free) libres (se reserva \(StorageGuard.format(StorageGuard.reserve))). Libera espacio y reanuda; no se bajó nada y no se borró nada.", "Not enough storage: this file is \(StorageGuard.format(total)) and \(free) is free (\(StorageGuard.format(StorageGuard.reserve)) is reserved). Free up space and resume; nothing was downloaded and nothing was deleted."))
                return true
            }
        }

        if !allowDuplicateIDs.contains(id), total > 0,
           let existing = items.first(where: {
               $0.id != id && $0.fileName.lowercased() == fileName.lowercased()
                   && $0.expectedBytes == total
           }) {
            pendingDuplicateAction = { [weak self] in
                guard let self else { return }
                self.allowDuplicateIDs.insert(id)
                if let index = self.items.firstIndex(where: { $0.id == id }) {
                    self.items[index].state = .queued
                    self.items[index].errorMessage = nil
                    self.saveItems()
                }
                self.prepareDownload(id)
            }
            pausePreserving(id, message: L10n.t("Posible duplicado: mismo nombre y tamaño que una descarga existente. Esperando tu confirmación; no se bajó ni se borró nada.", "Possible duplicate: same name and size as an existing download. Waiting for your confirmation; nothing was downloaded or deleted."))
            lastMessage = nil // manda la alerta de duplicado, no la de aviso
            duplicatePrompt = DuplicatePrompt(
                message: L10n.t("Ya tienes \(existing.fileName) de \(StorageGuard.format(total)) (\(stateLabel(existing.state))). Esta descarga es el mismo nombre y tamaño. ¿Descargarla de todos modos? Si cancelas, queda pausada sin bajar nada.", "You already have \(existing.fileName) at \(StorageGuard.format(total)) (\(stateLabel(existing.state))). This download has the same name and size. Download it anyway? If you cancel, it stays paused without downloading anything."))
            return true
        }
        return false
    }

    private func safeFileName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let leaf = (trimmed as NSString).lastPathComponent
        let cleaned = leaf.replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\0", with: "")
        return cleaned.isEmpty ? "download" : cleaned
    }

    private func responseFileName(_ response: URLResponse?, fallback: String, sourceURL: URL) -> String {
        var candidate: String?
        if let http = response as? HTTPURLResponse,
           let disposition = http.value(forHTTPHeaderField: "Content-Disposition") {
            if let range = disposition.range(of: #"filename\*\s*=\s*UTF-8''([^;]+)"#, options: [.regularExpression, .caseInsensitive]) {
                let value = String(disposition[range]).replacingOccurrences(of: #"^filename\*\s*=\s*UTF-8''"#, with: "", options: [.regularExpression, .caseInsensitive])
                candidate = value.removingPercentEncoding ?? value
            }
            if candidate == nil,
               let range = disposition.range(of: #"filename\s*=\s*"?([^;"]+)"#, options: [.regularExpression, .caseInsensitive]) {
                let value = String(disposition[range]).replacingOccurrences(of: #"^filename\s*=\s*"?"#, with: "", options: [.regularExpression, .caseInsensitive])
                candidate = value.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            }
        }
        if candidate == nil, let suggested = response?.suggestedFilename, !suggested.isEmpty {
            candidate = suggested
        }
        if candidate == nil {
            let pathName = sourceURL.lastPathComponent.removingPercentEncoding ?? sourceURL.lastPathComponent
            if !pathName.isEmpty && pathName != "/" { candidate = pathName }
        }
        var name = safeFileName(candidate ?? fallback)
        let uuidLike = UUID(uuidString: (name as NSString).deletingPathExtension) != nil
        let ext = (name as NSString).pathExtension
        if ext.isEmpty {
            let mime = response?.mimeType?.lowercased() ?? ""
            let inferred: String?
            switch mime {
            case "application/zip", "application/x-zip-compressed": inferred = "zip"
            case "application/x-7z-compressed": inferred = "7z"
            case "application/vnd.rar", "application/x-rar-compressed": inferred = "rar"
            case "application/pdf": inferred = "pdf"
            case "application/octet-stream": inferred = nil
            default: inferred = nil
            }
            if let inferred {
                if uuidLike { name = "download-\(name.prefix(8)).\(inferred)" }
                else { name += ".\(inferred)" }
            }
        }
        return name
    }

    private func retryAfterSeconds(_ response: URLResponse?) -> TimeInterval? {
        guard let http = response as? HTTPURLResponse,
              let value = http.value(forHTTPHeaderField: "Retry-After") else { return nil }
        if let seconds = Double(value), seconds.isFinite { return max(seconds, 1) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        if let date = formatter.date(from: value) { return max(date.timeIntervalSinceNow, 1) }
        return nil
    }

    private func handleRateLimit(_ id: UUID, response: URLResponse?, networkError: Bool = false) {
        guard !retryScheduled.contains(id) else { return }
        let attempt: Int
        if networkError {
            attempt = min(20, (networkRetries[id] ?? 0) + 1)
            networkRetries[id] = attempt
        } else {
            attempt = min(20, (rateLimitRetries[id] ?? 0) + 1)
            rateLimitRetries[id] = attempt
        }
        retryScheduled.insert(id)
        let taskIDs = taskInfo.filter { $0.value.itemID == id }.map(\.key)
        session.getAllTasks { [weak self] tasks in
            tasks.filter { taskIDs.contains($0.taskIdentifier) }.forEach { $0.cancel() }
        }
        taskIDs.forEach { taskInfo[$0] = nil }
        // Keep previously completed segment files as recoverable data until the retry
        // succeeds. A single-stream retry cannot splice range segments, but they are
        // not deleted during the rate-limit wait and can aid diagnosis/recovery.
        segmentCountByID[id] = 1
        activeThreadsByID[id] = 0
        pendingSegments[id] = nil
        taskReceivedBytes[id] = [:]
        progressSamples[id] = nil
        speedWindows[id] = nil
        if let index = items.firstIndex(where: { $0.id == id }) {
            // Una transferencia monohilo nueva comienza desde cero; no se falsea el progreso.
            // Los segmentos paralelos completados se conservan en disco durante la espera.
            items[index].speedBytesPerSecond = 0
            items[index].estimatedSecondsRemaining = nil
            items[index].state = .queued
            let nextThreads = requestedThreadCount(for: max(items[index].expectedBytes ?? 0, 0), downloadID: id)
            let retryReason = networkError ? L10n.t("Conexión interrumpida", "Connection interrupted") : L10n.t("Servidor ocupado (HTTP 429)", "Server busy (HTTP 429)")
            items[index].errorMessage = L10n.t("\(retryReason). Reintentando con hasta \(nextThreads) conexiones…", "\(retryReason). Retrying with up to \(nextThreads) connections…")
            if #available(iOS 16.2, *) { updateLiveActivity(for: id, status: L10n.t("Servidor ocupado · reintentando", "Server busy · retrying")) }
        }
        if !networkError && attempt >= 5 {
            retryScheduled.remove(id)
            if let index = items.firstIndex(where: { $0.id == id }) {
                items[index].state = .failed
                items[index].errorMessage = L10n.t("HTTP 429 incluso con un hilo. El servidor limita las solicitudes. Reanuda cuando esté disponible.", "HTTP 429 even with a single thread. The server is rate-limiting requests. Resume when it is available.")
            }
            saveItems()
            return
        }
        saveItems()
        let exponential: TimeInterval = networkError ? 2 : 0
        let serverDelay = retryAfterSeconds(response) ?? 0
        let delay = max(serverDelay, exponential)
        let waitSeconds = max(0, Int(ceil(min(delay, Double(Int32.max)))))
        let retryLabel = networkError ? L10n.t("Conexión interrumpida", "Connection interrupted") : L10n.t("Servidor ocupado (HTTP 429)", "Server busy (HTTP 429)")
        // No repeated retry notifications.

        Task { @MainActor [weak self] in
            guard let self else { return }
            for remaining in stride(from: waitSeconds, through: 1, by: -1) {
                guard self.items.contains(where: { $0.id == id && $0.state == .queued }) else {
                    self.retryScheduled.remove(id)
                    return
                }
                if let index = self.items.firstIndex(where: { $0.id == id }) {
                    self.items[index].errorMessage = L10n.t("\(retryLabel). Reintentando en \(remaining) s…", "\(retryLabel). Retrying in \(remaining) s…")
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            self.retryScheduled.remove(id)
            guard self.items.contains(where: { $0.id == id && $0.state == .queued }) else { return }
            if let index = self.items.firstIndex(where: { $0.id == id }) {
                self.items[index].errorMessage = L10n.t("Reevaluando conexiones disponibles…", "Re-evaluating available connections…")
            }
            self.preparing.remove(id)
            self.prepareDownload(id)
        }
    }

    // Primero consulta al servidor. Si admite HTTP byte ranges, divide el archivo
    // en cuatro partes y las descarga simultáneamente. Si no, usa una sola tarea.
    private func prepareDownload(_ id: UUID) {
        guard !assembling.contains(id) else { return }
        guard let item = items.first(where: { $0.id == id }), !preparing.contains(id) else { return }
        preparing.insert(id)

        var request = URLRequest(url: item.sourceURL)
        request.httpMethod = "HEAD"
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (field, value) in requestHeadersByID[id] ?? [:] {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.timeoutInterval = 25

        URLSession.shared.dataTask(with: request) { [weak self] _, response, error in
            let http = response as? HTTPURLResponse
            let length = response?.expectedContentLength ?? -1
            let mime = response?.mimeType?.lowercased() ?? ""
            let isHTML = mime.contains("text/html") || mime.contains("xhtml")
            let validHead = error == nil && (200...299).contains(http?.statusCode ?? 0) && !isHTML
            let acceptsRanges = validHead &&
                http?.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased().contains("bytes") == true

            Task { @MainActor in
                guard let self else { return }
                self.preparing.remove(id)
                guard self.items.contains(where: { $0.id == id && $0.state != .paused }) else { return }

                if http?.statusCode == 429 {
                    self.handleRateLimit(id, response: response)
                    return
                }

                if let record = self.recoveryRecord(id),
                   !(validHead && length == record.total && self.acceptsRangesForRecovery(http, length: length)) {
                    self.pausePreserving(id, message: L10n.t("No se pudo verificar el archivo guardado con el servidor. Segmentos y progreso conservados; reanuda para reintentar.", "The saved file could not be verified with the server. Segments and progress are kept; resume to retry."))
                    return
                }
                if self.rangeFallbackIDs.contains(id) {
                    self.expectedByID[id] = length > 0 ? length : nil
                    self.startSingle(id)
                    return
                }

                self.validators[id] = nil
                self.validatorHeaders[id] = nil
                if validHead {
                    if let tag = http?.value(forHTTPHeaderField: "ETag"),
                       tag.hasPrefix("\""), tag.hasSuffix("\""), !tag.hasPrefix("W/") {
                        self.validators[id] = tag
                        self.validatorHeaders[id] = "ETag"
                    } else if let modified = http?.value(forHTTPHeaderField: "Last-Modified"),
                              !modified.isEmpty {
                        // If-Range accepts an HTTP-date when no strong ETag exists.
                        // This lets completed chunks survive app/OS restarts on hosts
                        // that expose Last-Modified but omit ETag.
                        self.validators[id] = modified
                        self.validatorHeaders[id] = "Last-Modified"
                    }
                }
                if validHead && length > 0 {
                    self.expectedByID[id] = length
                    if let itemIndex = self.items.firstIndex(where: { $0.id == id }) {
                        self.items[itemIndex].expectedBytes = length
                        let suggested = self.responseFileName(
                            response,
                            fallback: self.items[itemIndex].fileName,
                            sourceURL: self.items[itemIndex].sourceURL
                        )
                        self.items[itemIndex].fileName = suggested
                        self.saveItems()
                    }
                }

                // Chequeos previos 2.5.11 (espacio con tamaño conocido y
                // duplicado nombre+tamaño) solo para descargas nuevas.
                if validHead, length > 0,
                   let current = self.items.first(where: { $0.id == id }),
                   self.preflightBlock(id, total: length, fileName: current.fileName) {
                    return
                }

                // Automático escala según el tamaño; el servidor sigue teniendo la última palabra.
                // Parallel ranges are only recoverable across process restarts when
                // the origin supplies a stable validator. Without one, use a single
                // background URLSession task instead of creating unidentifiable parts.
                if acceptsRanges, length > 3, self.validators[id] != nil {
                    let desired = self.requestedThreadCount(for: length, downloadID: id)
                    var threads = Int(TDHTTPPartitionCount(length, Int32(desired), self.connectionMode == "auto"))
                    // Preserve the existing partition layout when verified parts can be reused.
                    if let record = self.recoveryRecord(id),
                       record.count > 1, record.count <= 128,
                       record.total == length, record.etag == self.validators[id],
                       record.validatorHeader == (self.validatorHeaders[id] ?? "ETag"),
                       let item = self.items.first(where: { $0.id == id }),
                       record.url == item.sourceURL.absoluteString {
                        threads = record.count
                    }
                    self.activeThreadsByID[id] = threads
                    if threads > 1 { self.startRanged(id, total: length, count: threads, concurrency: self.requestedThreadCount(for: length, downloadID: id)) } else { self.startSingle(id) }
                } else {
                    self.activeThreadsByID[id] = 1
                    self.startSingle(id)
                }
            }
        }.resume()
    }

    private func acceptsRangesForRecovery(_ http: HTTPURLResponse?, length: Int64) -> Bool {
        length > 0 && http?.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased().contains("bytes") == true
    }
    private func pausePreserving(_ id: UUID, message: String) {
        let ids = taskInfo.filter { $0.value.itemID == id }.map(\.key)
        session.getAllTasks { tasks in tasks.filter { ids.contains($0.taskIdentifier) }.forEach { $0.cancel() } }
        ids.forEach { taskInfo[$0] = nil }
        activeThreadsByID[id] = 0
        if let i = items.firstIndex(where: { $0.id == id }) {
            items[i].state = .paused
            items[i].errorMessage = message
            items[i].speedBytesPerSecond = 0
            items[i].estimatedSecondsRemaining = nil
            lastMessage = message
        }
        saveItems()
    }
    /// Switch to one stream when the origin/CDN does not honor byte ranges.
    /// Parallel chunks are discarded because their byte offsets cannot be trusted.
    private func fallbackToSingle(_ id: UUID, reason: String) {
        guard items.contains(where: { $0.id == id }) else { return }
        rangeFallbackInProgress.remove(id)
        rangeFallbackIDs.remove(id)
        pausePreserving(id, message: L10n.t("El servidor no respetó los rangos (\(reason)). Segmentos y progreso conservados sin borrar; reanuda para reintentar.", "The server did not honor the ranges (\(reason)). Segments and progress are kept without deleting; resume to retry."))
    }

    private func startSingle(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard !StorageGuard.insufficient(localStorageURL), !StorageGuard.insufficient(downloadsDirectory) else {
            items[index].state = .paused
            items[index].errorMessage = L10n.t("Espacio bajo: libera espacio y reanuda.", "Low storage: free up space and resume.")
            saveItems()
            return
        }
        if recoveryRecord(id) != nil {
            pausePreserving(id, message: L10n.t("Hay segmentos guardados. No se reinició a 1 hilo; reanuda para continuarlos.", "There are saved segments. It was not restarted as a single thread; resume to continue them."))
            return
        }
        let item = items[index]
        var request = URLRequest(url: item.sourceURL)
        for (field, value) in requestHeadersByID[id] ?? [:] { request.setValue(value, forHTTPHeaderField: field) }
        request.timeoutInterval = 60 * 60
        let task = session.downloadTask(with: request)
        task.taskDescription = "\(id.uuidString):0:1"
        taskInfo[task.taskIdentifier] = TaskInfo(itemID: id, segment: 0)
        segmentCountByID[id] = 1
        activeThreadsByID[id] = 1
        items[index].state = .downloading
        items[index].errorMessage = nil
        items[index].speedBytesPerSecond = 0
        items[index].estimatedSecondsRemaining = nil
        taskReceivedBytes[id] = [:]
        progressSamples[id] = nil
        speedWindows[id] = nil
        saveItems()
        task.resume()
    }

    private func startRanged(_ id: UUID, total: Int64, count: Int, concurrency: Int? = nil) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard !StorageGuard.insufficient(localStorageURL), !StorageGuard.insufficient(downloadsDirectory) else {
            items[index].state = .paused
            items[index].errorMessage = L10n.t("Espacio bajo: libera espacio y reanuda.", "Low storage: free up space and resume.")
            saveItems()
            return
        }
        let previous = recoveryRecord(id)
        let tag = validators[id]
        let validatorHeader = validatorHeaders[id] ?? "ETag"
        var count = count
        if let previous {
            guard previous.total == total, previous.url == items[index].sourceURL.absoluteString,
                  previous.count > 1, previous.count <= 128 else {
                pausePreserving(id, message: L10n.t("La descarga guardada no coincide con el servidor. Segmentos conservados sin borrar.", "The saved download does not match the server. Segments are kept without deleting."))
                return
            }
            count = previous.count
            guard tag != nil, previous.etag == tag, previous.validatorHeader == validatorHeader else {
                pausePreserving(id, message: L10n.t("El validador del servidor cambió. Segmentos y progreso conservados sin borrar; reanuda para reintentar.", "The server validator changed. Segments and progress are kept without deleting; resume to retry."))
                return
            }
        }
        let reusable = previous != nil
        if let tag, let data = try? JSONEncoder().encode(RecoveryRecord(
            etag: tag, validatorHeader: validatorHeader, total: total,
            count: count, url: items[index].sourceURL.absoluteString
        )) {
            try? data.write(to: recoveryURL(id), options: .atomic)
        }
        expectedByID[id] = total
        segmentCountByID[id] = count
        activeThreadsByID[id] = count
        finishedSegments[id] = [:]
        completedSegmentBytesByID[id] = 0
        pendingSegments[id] = count
        var ranges: [Int: (Int64, Int64)] = [:]
        let chunk = total / Int64(count)
        for segment in 0..<count {
            let start = Int64(segment) * chunk
            let end = segment == count - 1 ? total - 1 : start + chunk - 1
            ranges[segment] = (start, end)
        }
        segmentRangesByID[id] = ranges
        items[index].expectedBytes = total
        items[index].state = .downloading
        items[index].errorMessage = nil
        items[index].speedBytesPerSecond = 0
        items[index].estimatedSecondsRemaining = nil
        taskReceivedBytes[id] = [:]
        progressSamples[id] = nil
        speedWindows[id] = nil
        saveItems()

        for segment in 0..<count {
            let (start, end) = ranges[segment]!
            let part = segmentURL(id, segment)
            if reusable, let size = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size]) as? NSNumber, size.int64Value == end - start + 1 {
                finishedSegments[id, default: [:]][segment] = part
                completedSegmentBytesByID[id, default: 0] += Int64(size.int64Value)
                pendingSegments[id, default: count] -= 1
                continue
            }
        }
        rangeFailures[id] = nil
        let maximum = max(1, concurrency ?? count)
        if reusable, var policy = smartHTTP[id] {
            TDHTTPPolicyLimit(&policy, Int32(maximum), ProcessInfo.processInfo.systemUptime)
            TDHTTPPolicyResetSample(&policy)
            smartHTTP[id] = policy
            publishSmartHTTP(id, policy: policy)
        } else {
            initializeSmartHTTP(id, maximum: maximum)
        }
        scheduleRanges(id)
        updateAggregateProgress(for: id)
        finishIfReady(id)
    }

    private func scheduleRanges(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id && $0.state == .downloading }),
              let ranges = segmentRangesByID[id] else { return }
        let active = Set(taskInfo.values.filter { $0.itemID == id }.map(\.segment))
        var slots = max(0, (rangeConcurrency[id] ?? ranges.count) - active.count)
        let now = Date()
        for segment in ranges.keys.sorted() where slots > 0 {
            if let until = rangeRetryUntil[id]?[segment], until > now { continue }
            guard !active.contains(segment), finishedSegments[id]?[segment] == nil, let (start, end) = ranges[segment] else { continue }
            var request = URLRequest(url: items[index].sourceURL)
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            for (field, value) in requestHeadersByID[id] ?? [:] { request.setValue(value, forHTTPHeaderField: field) }
            request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            // If-Range is the HTTP conditional validator for byte-range requests.
            // Sending the value as an `ETag` request header is not equivalent and
            // also made background-task restoration reject otherwise valid tasks.
            if let tag = validators[id] {
                request.setValue(tag, forHTTPHeaderField: "If-Range")
            }
            request.timeoutInterval = 60 * 60
            let task = session.downloadTask(with: request)
            task.taskDescription = "\(id.uuidString):\(segment):\(ranges.count)"
            taskInfo[task.taskIdentifier] = TaskInfo(itemID: id, segment: segment)
            slots -= 1
            task.resume()
        }
        let count = taskInfo.values.filter { $0.itemID == id }.count
        if activeThreadsByID[id] != count { activeThreadsByID[id] = count }
    }

    // Retry only the failed range. Existing healthy tasks are allowed to finish.
    private func retryRange(_ info: TaskInfo, taskID: Int, response: URLResponse?) {
        let id = info.itemID
        taskInfo[taskID] = nil
        taskReceivedBytes[id]?[taskID] = nil
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let failures = (rangeFailures[id]?[info.segment] ?? 0) + 1
        rangeFailures[id, default: [:]][info.segment] = failures
        let fallbackDelay: TimeInterval = status == 429
            ? min(30, pow(2, Double(min(max(0, failures - 1), 5))))
            : min(20, pow(2, Double(min(max(0, failures - 1), 4))))
        let delay = retryAfterSeconds(response) ?? fallbackDelay
        if var policy = smartHTTP[id] {
            let now = Date()
            let canAdjustFor429 = (rateLimitAdjustmentUntil[id] ?? .distantPast) <= now
            if status == 429 && canAdjustFor429 {
                rateLimitAdjustmentUntil[id] = now.addingTimeInterval(2)
                TDHTTPPolicyRateLimit(&policy, ProcessInfo.processInfo.systemUptime, delay)
            } else {
                TDHTTPPolicyResetSample(&policy)
                if status == 429 {
                    policy.nextProbe = max(policy.nextProbe, ProcessInfo.processInfo.systemUptime + delay + 30)
                }
            }
            smartHTTP[id] = policy
            publishSmartHTTP(id, policy: policy)
        }
        transferLog.notice("Range \(info.segment) retry \(failures), HTTP \(status), ceiling \(self.rangeConcurrency[id] ?? 1)")
        // A 429 is a temporary server refusal, not proof that the file is invalid.
        // Keep retrying this range with bounded backoff while healthy ranges continue.
        // Other transient failures still stop after repeated attempts, but preserve
        // all complete .part files and the recovery manifest for a later resume.
        if failures >= 10 && status != 429 {
            if let index = items.firstIndex(where: { $0.id == id }) {
                items[index].state = .paused
                items[index].errorMessage = L10n.t("Segmento \(info.segment + 1): varios fallos de red (HTTP \(status)). Se conservaron los segmentos completos; puedes reanudar.", "Segment \(info.segment + 1): repeated network failures (HTTP \(status)). Complete segments were kept; you can resume.")
            }
            let remainingIDs = taskInfo.filter { $0.value.itemID == id }.map(\.key)
            session.getAllTasks { tasks in
                tasks.filter { remainingIDs.contains($0.taskIdentifier) }.forEach { $0.suspend() }
            }
            activeThreadsByID[id] = 0
            saveItems()
            return
        }
        let until = Date().addingTimeInterval(delay)
        let previous = rangeRetryUntil[id]?[info.segment] ?? .distantPast
        rangeRetryUntil[id, default: [:]][info.segment] = max(previous, until)
        activeThreadsByID[id] = taskInfo.values.filter { $0.itemID == id }.count
        updateAggregateProgress(for: id)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(min(max(delay, 0), Double(Int32.max)) * 1_000_000_000))
            guard let self else { return }
            if var retryMap = self.rangeRetryUntil[id] {
                retryMap[info.segment] = nil
                self.rangeRetryUntil[id] = retryMap.isEmpty ? nil : retryMap
            }
            // Other ranges continue while this one waits; refill only this failed slot after cooldown.
            self.scheduleRanges(id)
        }
    }

    // Rebuild the fixed range layout from the persisted validator and reuse every
    // complete segment independently. Missing ranges are downloaded again; complete
    // ranges are never thrown away merely because another range failed.
    private func recoverCompleteSegments(_ id: UUID) -> Bool {
        guard !assembling.contains(id), let item = items.first(where: { $0.id == id }),
              let record = recoveryRecord(id), record.count > 1, record.count <= 128,
              record.total > 0, record.total == item.expectedBytes,
              record.url == item.sourceURL.absoluteString, !record.etag.isEmpty,
              let parts = localParts(item), !parts.isEmpty else { return false }

        let chunk = record.total / Int64(record.count)
        guard chunk > 0 else { return false }
        var ranges: [Int: (Int64, Int64)] = [:]
        for n in 0..<record.count {
            let start = Int64(n) * chunk
            let end = n == record.count - 1 ? record.total - 1 : start + chunk - 1
            ranges[n] = (start, end)
        }

        validators[id] = record.etag
        validatorHeaders[id] = record.validatorHeader
        expectedByID[id] = record.total
        segmentCountByID[id] = record.count
        segmentRangesByID[id] = ranges
        finishedSegments[id] = parts
        completedSegmentBytesByID[id] = parts.values.reduce(Int64(0)) { total, url in
            total + (((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0)
        }
        pendingSegments[id] = max(0, record.count - parts.count)
        taskReceivedBytes[id] = [:]
        progressSamples[id] = nil
        speedWindows[id] = nil
        rangeFailures[id] = nil
        rangeRetryUntil[id] = nil

        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        items[index].state = .downloading
        items[index].expectedBytes = record.total
        items[index].errorMessage = parts.count == record.count
            ? L10n.t("Segmentos verificados; preparando ensamblado.", "Segments verified; preparing assembly.")
            : L10n.t("Recuperados \(parts.count) de \(record.count) segmentos; continuando los pendientes.", "Recovered \(parts.count) of \(record.count) segments; continuing the pending ones.")

        let maximum = requestedThreadCount(for: record.total, downloadID: id)
        initializeSmartHTTP(id, maximum: maximum)
        activeThreadsByID[id] = 0
        saveItems()
        if pendingSegments[id, default: 0] > 0 {
            scheduleRanges(id)
            updateAggregateProgress(for: id)
        }
        finishIfReady(id)
        return true
    }

    private var lastStorageCheck=Date.distantPast
    private var lastProgressPublish: [UUID: TimeInterval] = [:]
    private var lastMetadataSaveUptime: TimeInterval = 0
    private var localStorageURL:URL { FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0] }
    func checkStorage() {
        guard Date().timeIntervalSince(lastStorageCheck)>=2 else { return }
        lastStorageCheck=Date()
        guard StorageGuard.insufficient(localStorageURL) || StorageGuard.insufficient(downloadsDirectory) else { return }
        for id in items.filter({ $0.state == .downloading && !pauseTransition.contains($0.id) }).map(\.id) {
            pause(id)
            if let i=items.firstIndex(where:{$0.id==id}),items[i].state == .paused {
                items[i].errorMessage=L10n.t("Espacio bajo: descarga pausada. Libera espacio y reanuda.", "Low storage: download paused. Free up space and resume.")
            }
        }
        saveItems()
    }
    func assemblyExtra(_ item:DownloadItem)->Int64 {
        guard (segmentCountByID[item.id] ?? recoveryRecord(item.id)?.count ?? 1)>1 else { return 0 }
        let total = max(0,item.expectedBytes ?? 0)
        let count = Int64(max(1, segmentCountByID[item.id] ?? recoveryRecord(item.id)?.count ?? 1))
        return total / count + total % count
    }
    func begin(_ id: UUID) { prepareDownload(id) }
    func resume(_ id: UUID) {
        guard !restoringTasks else { lastMessage = L10n.t("Restaurando conexiones de iOS. Intenta en unos segundos.", "Restoring iOS connections. Try again in a few seconds."); return }
        guard !StorageGuard.insufficient(localStorageURL), !StorageGuard.insufficient(downloadsDirectory) else { lastMessage=L10n.t("Libera espacio antes de reanudar.", "Free up space before resuming."); return }
        guard !assembling.contains(id) else { return }
        guard let index = items.firstIndex(where: { $0.id == id }), !pauseTransition.contains(id) else { return }
        guard !retryScheduled.contains(id) else { lastMessage = L10n.t("Espera el tiempo de reintento del servidor.", "Wait for the server retry time."); return }
        let ids = Set(taskInfo.filter { $0.value.itemID == id }.map(\.key))
        if ids.isEmpty {
            if recoverCompleteSegments(id) { return }
            if FileManager.default.fileExists(atPath: progressiveURL(id).path) {
                lastMessage = L10n.t("Ensamblado recuperable incompleto: se conservan los archivos.", "Recoverable assembly incomplete: files are kept.")
                return
            }
            if items[index].receivedBytes > 0 && recoveryRecord(id) == nil {
                let prefix = ".\(id.uuidString).part"
                let orphans = ((try? FileManager.default.contentsOfDirectory(at: downloadsDirectory, includingPropertiesForKeys: nil)) ?? [])
                    .contains { $0.lastPathComponent.hasPrefix(prefix) }
                if orphans {
                    items[index].errorMessage = L10n.t("Hay segmentos sin manifiesto. Se conservan sin borrar; no se preparó encima.", "There are segments without a manifest. They are kept without deleting; nothing was prepared over them.")
                    lastMessage = items[index].errorMessage
                    saveItems()
                    return
                }
                items[index].errorMessage = L10n.t("El avance anterior no tenía segmentos en disco; se prepara de nuevo sin borrar archivos.", "The previous progress had no segments on disk; it will be prepared again without deleting files.")
                lastMessage = items[index].errorMessage
            }
            items[index].state = .queued
            rateLimitRetries[id] = nil
            prepareDownload(id)
            return
        }
        pauseTransition.insert(id)
        session.getAllTasks { [weak self] tasks in
            Task { @MainActor in
                guard let self else { return }
                defer { self.pauseTransition.remove(id) }
                guard let i = self.items.firstIndex(where: { $0.id == id }) else { return }
                let matching = tasks.filter { ids.contains($0.taskIdentifier) && ($0.state == .suspended || $0.state == .running) }
                guard matching.count == ids.count else {
                    matching.forEach { $0.cancel() }
                    ids.forEach { self.taskInfo[$0] = nil }
                    if self.recoverCompleteSegments(id) { return }
                    self.items[i].state = .queued
                    self.items[i].errorMessage = L10n.t("Conexiones anteriores no recuperables; se prepara conservando segmentos.", "Previous connections are not recoverable; preparing again while keeping segments.")
                    self.prepareDownload(id)
                    return
                }
                self.items[i].state = .downloading
                self.items[i].errorMessage = nil
                self.progressSamples[id] = nil
                self.speedWindows[id] = nil
                self.activeThreadsByID[id] = matching.count
                self.resetSmartHTTPSample(id)
                for task in matching where task.state == .suspended { task.resume() }
                self.scheduleRanges(id)
                self.saveItems()
                if #available(iOS 16.2, *) { self.updateLiveActivity(for: id, status: L10n.t("Descargando", "Downloading")) }
            }
        }
    }

    func pause(_ id: UUID) {
        guard !assembling.contains(id) else { return }
        guard let i = items.firstIndex(where: { $0.id == id }), !pauseTransition.contains(id), items[i].state != .paused else { return }
        let ids = Set(taskInfo.filter { $0.value.itemID == id }.map(\.key))
        items[i].state = .paused
        resetSmartHTTPSample(id)
        items[i].speedBytesPerSecond = 0
        items[i].estimatedSecondsRemaining = nil
        progressSamples[id] = nil
        speedWindows[id] = nil
        saveItems()
        if #available(iOS 16.2, *) { updateLiveActivity(for: id, status: L10n.t("En pausa", "Paused")) }
        guard !ids.isEmpty else { return }
        pauseTransition.insert(id)
        session.getAllTasks { [weak self] tasks in
            Task { @MainActor in
                guard let self else { return }
                defer { self.pauseTransition.remove(id) }
                guard self.items.contains(where: { $0.id == id && $0.state == .paused }) else { return }
                for task in tasks where ids.contains(task.taskIdentifier) && task.state == .running { task.suspend() }
                self.activeThreadsByID[id] = 0
                self.saveItems()
            }
        }
    }

    func remove(_ id: UUID) {
        guard !assembling.contains(id) else { return }
        removeProgressNotification(for: id)
        let ids = taskInfo.filter { $0.value.itemID == id }.map(\.key)
        session.getAllTasks { tasks in tasks.filter { ids.contains($0.taskIdentifier) }.forEach { $0.cancel() } }
        ids.forEach { taskInfo[$0] = nil }
        if let item = items.first(where: { $0.id == id }), let name = item.localFileName {
            try? FileManager.default.removeItem(at: downloadsDirectory.appendingPathComponent(name))
        }
        cleanSegments(id)
        clearProgressTracking(for: id)
        activeThreadsByID[id] = nil
        perDownloadModes[id.uuidString] = nil
        UserDefaults.standard.set(perDownloadModes, forKey: "td.perDownloadModes")
        items.removeAll { $0.id == id }
        saveItems()
    }

    var destinationFolderURL: URL { downloadsDirectory }

    func listDestinationFiles() -> [URL] {
        ensureDownloadsFolder()
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: downloadsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls.filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    }

    func fileURL(for item: DownloadItem) -> URL? {
        guard let name = item.localFileName else { return nil }
        return downloadsDirectory.appendingPathComponent(name)
    }

    private var downloadsDirectory: URL {
        let directory: URL
        if let selectedFolderURL { directory = selectedFolderURL }
        else {
            directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Downloads", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func segmentURL(_ id: UUID, _ segment: Int) -> URL {
        downloadsDirectory.appendingPathComponent(".\(id.uuidString).part\(segment)")
    }

    private func progressiveURL(_ id: UUID) -> URL {
        downloadsDirectory.appendingPathComponent(".\(id.uuidString).progressive")
    }

    private func cleanSegments(_ id: UUID) {
        rangeRetryUntil[id] = nil
        rateLimitAdjustmentUntil[id] = nil
        rangeFailures[id] = nil
        smartHTTP[id] = nil
        rangeConcurrency[id] = nil
        targetThreadsByID[id] = nil
        let count = max(segmentCountByID[id] ?? 4, recoveryRecord(id)?.count ?? 4)
        try? FileManager.default.removeItem(at: recoveryURL(id))
        try? FileManager.default.removeItem(at: progressiveURL(id))
        for n in 0..<max(count, 16) { try? FileManager.default.removeItem(at: segmentURL(id, n)) }
        finishedSegments[id] = nil
        completedSegmentBytesByID[id] = nil
        pendingSegments[id] = nil
        segmentRangesByID[id] = nil
        refreshCacheSize()
    }

    private func updateAggregateProgress(for id: UUID, taskID: Int? = nil, taskBytes: Int64? = nil,
                                         taskExpected: Int64? = nil) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }

        if let taskID, let taskBytes {
            taskReceivedBytes[id, default: [:]][taskID] = max(0, taskBytes)
            if let taskExpected, taskExpected > 0, expectedByID[id] == nil { expectedByID[id] = taskExpected }
            let now = ProcessInfo.processInfo.systemUptime
            if let last = lastProgressPublish[id], now - last < 1.0 { return }
            lastProgressPublish[id] = now
        }

        let completedSegmentBytes = completedSegmentBytesByID[id] ?? 0
        let activeTaskBytes = taskReceivedBytes[id]?.values.reduce(Int64(0), +) ?? 0
        let aggregate = max(0, completedSegmentBytes + activeTaskBytes)

        if let taskExpected, taskExpected > 0, expectedByID[id] == nil {
            expectedByID[id] = taskExpected
        }
        var updated = items[index]
        let expected = expectedByID[id] ?? updated.expectedBytes
        let monotonicBytes = max(aggregate, min(expectedByID[id] ?? updated.expectedBytes ?? aggregate, updated.receivedBytes))
        updated.receivedBytes = expected.map { min($0, monotonicBytes) } ?? monotonicBytes

        if let expected, expected > 0 {
            updated.expectedBytes = expected
            updated.progress = min(0.999, Double(updated.receivedBytes) / Double(expected))
        }

        let now = Date()
        var window = speedWindows[id] ?? []
        if let last = window.last, aggregate < last.bytes || now.timeIntervalSince(last.date) > 10 { window = [] }
        window.append(ProgressSample(date: now, bytes: aggregate))
        window = window.filter { now.timeIntervalSince($0.date) <= 10 }
        speedWindows[id] = window
        if let first = window.first, now.timeIntervalSince(first.date) >= 0.4 {
            updated.speedBytesPerSecond = Double(max(0, aggregate-first.bytes))/now.timeIntervalSince(first.date)
        }

        if let expected, expected > updated.receivedBytes,
           let speed = updated.speedBytesPerSecond, speed > 1 {
            updated.estimatedSecondsRemaining = Int(ceil(Double(expected - updated.receivedBytes) / speed))
        } else if expected == nil {
            updated.estimatedSecondsRemaining = nil
        }
        if updated.state == .paused {
            updated.speedBytesPerSecond = 0
            updated.estimatedSecondsRemaining = nil
            items[index] = updated
            saveItems()
        } else {
            items[index] = updated
            updateProgressNotification(for: id)
            persistProgressIfNeeded()
        }
    }

    private func clearProgressTracking(for id: UUID) {
        lastProgressPublish[id] = nil
        taskReceivedBytes[id] = nil
        progressSamples[id] = nil
        speedWindows[id] = nil
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].speedBytesPerSecond = nil
            items[index].estimatedSecondsRemaining = nil
        }
    }

    private func restoreRunningTasks() {
        session.getAllTasks { [weak self] tasks in
            Task { @MainActor in
                guard let self else { return }
                defer { self.restoringTasks = false }
                for task in tasks {
                    // Background URLSession may expose a redirected currentRequest;
                    // taskDescription is our stable identity and must be preferred.
                    let request = task.originalRequest ?? task.currentRequest
                    let requestURL = request?.url
                    let fields = (task.taskDescription ?? "").split(separator: ":")
                    let describedID = fields.count == 3 ? UUID(uuidString: String(fields[0])) : nil
                    let describedItem = describedID.flatMap { id in self.items.first(where: { $0.id == id }) }
                    let candidates = self.items.filter {
                        [.paused, .downloading, .queued].contains($0.state) &&
                        (requestURL == nil || $0.sourceURL == requestURL)
                    }
                    let item = describedItem ?? (candidates.count == 1 ? candidates.first : nil)
                    guard let item, [.paused, .downloading, .queued].contains(item.state) else { continue }
                    let id = item.id
                    var segment = 0
                    if let header = request?.value(forHTTPHeaderField: "Range") {
                        guard let record = self.recoveryRecord(id), record.count > 1, record.count <= 128, record.total > 0, record.url == item.sourceURL.absoluteString else { continue }
                        let chunk = record.total / Int64(record.count)
                        guard chunk > 0 else { continue }
                        var ranges: [Int: (Int64, Int64)] = [:]
                        for n in 0..<record.count { ranges[n] = (Int64(n)*chunk, n == record.count-1 ? record.total-1 : Int64(n+1)*chunk-1) }
                        // Accept legacy tasks created before the If-Range fix, where
                        // the validator was incorrectly sent under its response name.
                        let ifRange = request?.value(forHTTPHeaderField: "If-Range")
                            ?? request?.value(forHTTPHeaderField: record.validatorHeader)
                        guard let match = ranges.first(where: { header == "bytes=\($0.value.0)-\($0.value.1)" }),
                              ifRange == record.etag else { continue }
                        segment = match.key
                        self.segmentRangesByID[id] = ranges
                        self.segmentCountByID[id] = record.count
                        self.expectedByID[id] = record.total
                        self.validators[id] = record.etag
                        self.validatorHeaders[id] = record.validatorHeader
                        if self.smartHTTP[id] == nil {
                            self.initializeSmartHTTP(id, maximum: self.requestedThreadCount(for: record.total, downloadID: id))
                        }
                        var parts: [Int: URL] = [:]
                        for (n, range) in ranges {
                            let part = self.segmentURL(id, n)
                            if let size = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size]) as? NSNumber, size.int64Value == range.1-range.0+1 { parts[n] = part }
                        }
                        self.finishedSegments[id] = parts
                        self.completedSegmentBytesByID[id] = parts.values.reduce(Int64(0)) { total, url in
                            total + (((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0)
                        }
                        self.pendingSegments[id] = record.count-parts.count
                    } else {
                        self.segmentCountByID[id] = 1
                        self.expectedByID[id] = item.expectedBytes
                    }
                    self.requestHeadersByID[id] = request?.allHTTPHeaderFields?.filter {
                        !["range", "if-range", "etag", "last-modified"].contains($0.key.lowercased())
                    }
                    self.taskInfo[task.taskIdentifier] = TaskInfo(itemID: id, segment: segment)
                    self.taskReceivedBytes[id, default: [:]][task.taskIdentifier] = max(0, task.countOfBytesReceived)
                    if item.state == .paused && task.state == .running { task.suspend() }
                }
                for item in self.items where item.state == .paused && !self.taskInfo.values.contains(where: { $0.itemID == item.id }) {
                    _ = self.recoverCompleteSegments(item.id)
                }
            }
        }
    }

    private func loadItems() {
        guard let data = try? Data(contentsOf: metadataURL), let decoded = try? JSONDecoder().decode([DownloadItem].self, from: data) else { return }
        items = decoded.map {
            var value = $0
            if value.state == .downloading || value.state == .verifying { value.state = .paused }
            return value
        }
    }

    private func persistProgressIfNeeded() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastMetadataSaveUptime >= 5 else { return }
        saveItems()
    }

    private func saveItems() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: metadataURL, options: .atomic)
        lastMetadataSaveUptime = ProcessInfo.processInfo.systemUptime
    }

    private func fail(_ id: UUID, reason: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let ids = taskInfo.filter { $0.value.itemID == id }.map(\.key)
        ids.forEach { taskInfo[$0] = nil }
        session.getAllTasks { tasks in tasks.filter { ids.contains($0.taskIdentifier) }.forEach { $0.cancel() } }
        activeThreadsByID[id] = 0
        smartHTTP[id] = nil
        targetThreadsByID[id] = nil
        clearProgressTracking(for: id)
        items[index].state = .failed
        items[index].errorMessage = reason
        saveItems()
        if #available(iOS 16.2, *) {
            endLiveActivity(for: id, finalStatus: L10n.t("Descarga fallida · revisa el motivo en TikiDownload", "Download failed · check the reason in TikiDownload"))
        }
        lastNotificationUpdate[id] = nil
        lastNotifiedPercent[id] = nil
    }

    private func isHTMLResponse(_ response: URLResponse?) -> Bool {
        let mime = response?.mimeType?.lowercased() ?? ""
        return mime.contains("text/html") || mime.contains("xhtml")
    }

    private func isHTMLFile(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: 1024)) ?? Data()
        let text = String(data: prefix, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return text.hasPrefix("<!doctype html") ||
               text.hasPrefix("<html") ||
               text.hasPrefix("<head") ||
               text.hasPrefix("<body") ||
               text.contains("<html")
    }

    private func hasValidZipSignature(at url: URL, fileName: String) -> Bool {
        guard ["zip", "ipa"].contains((fileName as NSString).pathExtension.lowercased()) else { return true }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: 4)) ?? Data()
        // ZIP local file header, empty archive or spanning marker.
        return prefix.starts(with: Data([0x50, 0x4B, 0x03, 0x04])) ||
               prefix.starts(with: Data([0x50, 0x4B, 0x05, 0x06])) ||
               prefix.starts(with: Data([0x50, 0x4B, 0x07, 0x08]))
    }

    private func contentRangeMatches(_ response: URLResponse?, start: Int64, end: Int64, total: Int64) -> Bool {
        guard let http = response as? HTTPURLResponse,
              let value = http.value(forHTTPHeaderField: "Content-Range") else { return false }
        let expected = "bytes \(start)-\(end)/\(total)"
        return value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == expected.lowercased()
    }

    private func finishIfReady(_ id: UUID) {
        guard pendingSegments[id] == 0,
              let itemIndex = items.firstIndex(where: { $0.id == id }),
              let total = expectedByID[id],
              let segments = finishedSegments[id],
              segments.count == (segmentCountByID[id] ?? 1) else { return }

        guard assembling.insert(id).inserted else { return }
        let count = segmentCountByID[id] ?? 1
        let finalName = uniqueFileName(items[itemIndex].fileName)
        reservedNames.insert(finalName)
        let destination = downloadsDirectory.appendingPathComponent(finalName)
        let assemblyURL = progressiveURL(id)
        performance.sample(manager: self)
        items[itemIndex].state = .verifying
        items[itemIndex].localFileName = finalName
        items[itemIndex].progress = 0.999
        items[itemIndex].speedBytesPerSecond = nil
        items[itemIndex].estimatedSecondsRemaining = nil
        saveItems()
        performance.sample(manager: self)
        updateProgressNotification(for: id, force: true)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.assembling.remove(id); self.reservedNames.remove(finalName); self.scanRecovery() }
            do {
                let actual = try await Task.detached(priority: .utility) {
                    let fm = FileManager.default
                    if !fm.fileExists(atPath: assemblyURL.path) {
                        guard fm.createFile(atPath: assemblyURL.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
                    }
                    let output = try FileHandle(forWritingTo: assemblyURL)
                    defer { try? output.close() }
                    let chunk = total / Int64(count)
                    let scratchSize = Int64(try output.seekToEnd())
                    var written: Int64 = 0
                    var first = 0
                    // A missing prefix part is committed only after its bytes were synchronized.
                    for n in 0..<count {
                        guard let part = segments[n] else { throw CocoaError(.fileReadNoSuchFile) }
                        if fm.fileExists(atPath: part.path) { break }
                        let length = n == count - 1 ? total - Int64(n) * chunk : chunk
                        guard scratchSize >= written + length else { throw CocoaError(.fileReadCorruptFile) }
                        written += length
                        first += 1
                    }
                    // Discard uncommitted tail after interruption, retaining the original part.
                    try output.truncate(atOffset: UInt64(written))
                    try output.seek(toOffset: UInt64(written))
                    let start = Date()
                    let initial = written
                    var last = start
                    for n in first..<count {
                        guard let part = segments[n] else { throw CocoaError(.fileReadNoSuchFile) }
                        let length = n == count - 1 ? total - Int64(n) * chunk : chunk
                        let size = ((try fm.attributesOfItem(atPath: part.path)[.size]) as? NSNumber)?.int64Value
                        guard size == length else { throw CocoaError(.fileReadCorruptFile) }
                        guard !StorageGuard.insufficient(destination.deletingLastPathComponent(), extra: length) else { throw CocoaError(.fileWriteOutOfSpace) }
                        let base = written
                        let reporter = RustAssemblyReporter { copied in
                            let done = base + copied
                            let speed = Double(done - initial) / max(0.1, Date().timeIntervalSince(start))
                            Task { @MainActor in self.reportAssembly(id, done: done, total: total, speed: speed) }
                        }
                        let native = withExtendedLifetime(reporter) {
                            part.path.withCString { src in
                            assemblyURL.path.withCString { dst in
                                td_rust_append(src, dst, UInt64(base), UInt64(length), rustAssemblyCallback,
                                               Unmanaged.passUnretained(reporter).toOpaque())
                            }
                            }
                        }
                        if native == 0 {
                            written += length
                            try output.seek(toOffset: UInt64(written))
                        } else {
                            // Never retry from a partially appended offset. Original part is intact.
                            try output.truncate(atOffset: UInt64(base))
                            try output.seek(toOffset: UInt64(base))
                            guard !StorageGuard.insufficient(destination.deletingLastPathComponent(), extra: length) else { throw CocoaError(.fileWriteOutOfSpace) }
                            let input = try FileHandle(forReadingFrom: part)
                            defer { try? input.close() }
                            var copied: Int64 = 0
                            while true {
                                let data = try input.read(upToCount: 1024 * 1024) ?? Data()
                                if data.isEmpty { break }
                                try output.write(contentsOf: data)
                                copied += Int64(data.count)
                                written += Int64(data.count)
                                let now = Date()
                                if now.timeIntervalSince(last) >= 0.5 {
                                    last = now
                                    let done = written
                                    let speed = Double(done - initial) / max(0.1, now.timeIntervalSince(start))
                                    await self.reportAssembly(id, done: done, total: total, speed: speed)
                                }
                            }
                            guard copied == length else { throw CocoaError(.fileReadCorruptFile) }
                            try output.synchronize()
                        }
                        try output.synchronize()
                        try fm.removeItem(at: part)
                    }
                    try output.synchronize()
                    let actual = ((try fm.attributesOfItem(atPath: assemblyURL.path)[.size]) as? NSNumber)?.int64Value ?? -1
                    guard actual == total else { throw CocoaError(.fileReadCorruptFile) }
                    try fm.moveItem(at: assemblyURL, to: destination)
                    return actual
                }.value
                guard let i = self.items.firstIndex(where: { $0.id == id }) else { return }
                self.items[i].receivedBytes = actual
                self.items[i].expectedBytes = total
                self.items[i].progress = 1
                self.performance.sample(manager: self)
                self.items[i].state = .completed
                self.performance.sample(manager: self)
                self.items[i].errorMessage = nil
                self.items[i].speedBytesPerSecond = nil
                self.items[i].estimatedSecondsRemaining = 0
                self.rateLimitRetries[id] = nil
                self.networkRetries[id] = nil
                self.taskReceivedBytes[id] = nil
                self.progressSamples[id] = nil
                self.speedWindows[id] = nil
                // Never delete source parts unless the completed metadata is durable.
                if let data = try? JSONEncoder().encode(self.items), (try? data.write(to: self.metadataURL, options: .atomic)) != nil {
                    self.cleanSegments(id)
                }
                self.postCompletionNotification(for: id)
                if #available(iOS 16.2, *) { self.endLiveActivity(for: id, finalStatus: L10n.t("Descarga completada", "Download completed")) }
            } catch {
                // Preserve committed prefix and remaining source parts for resume.
                guard let i = self.items.firstIndex(where: { $0.id == id }) else { return }
                self.items[i].state = .paused
                self.items[i].progress = 0.999
                self.items[i].speedBytesPerSecond = nil
                self.items[i].estimatedSecondsRemaining = nil
                self.items[i].errorMessage = L10n.t("Ensamblado interrumpido; segmentos conservados: \(error.localizedDescription)", "Assembly interrupted; segments kept: \(error.localizedDescription)")
                self.saveItems()
            }
        }
    }

    private func reportAssembly(_ id: UUID, done: Int64, total: Int64, speed: Double) {
        guard let i = items.firstIndex(where: { $0.id == id }), assembling.contains(id), items[i].state == .verifying else { return }
        items[i].progress = max(items[i].progress, min(0.999, Double(done) / Double(total)))
        items[i].speedBytesPerSecond = speed
        items[i].estimatedSecondsRemaining = Int(Double(max(0, total - done)) / max(1, speed))
    }

    /// Reconcile a crash that happened after the final file was moved but before
    /// downloads.json was updated. A matching file is marked completed on next launch.
    private func recoverAlreadySavedFiles() {
        let fm = FileManager.default
        let folder = downloadsDirectory
        var changed = false

        for index in items.indices {
            guard items[index].state != .completed,
                  let expected = items[index].expectedBytes, expected > 0 else { continue }

            if let localName = items[index].localFileName {
                let candidate = folder.appendingPathComponent(localName)
                let size = ((try? fm.attributesOfItem(atPath: candidate.path)[.size]) as? NSNumber)?.int64Value
                if size == expected {
                    items[index].receivedBytes = expected
                    items[index].progress = 1
                    items[index].state = .completed
                    items[index].errorMessage = nil
                    items[index].speedBytesPerSecond = nil
                    items[index].estimatedSecondsRemaining = 0
                    changed = true
                    continue
                }
            }

            // The final file may exist even though localFileName was not persisted.
            let base = (items[index].fileName as NSString).deletingPathExtension
            let ext = (items[index].fileName as NSString).pathExtension
            let candidates = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []
            if let match = candidates.first(where: { url in
                let name = url.lastPathComponent
                let candidateBase = (name as NSString).deletingPathExtension
                let candidateExt = (name as NSString).pathExtension
                let numberedSuffix = candidateBase.hasPrefix(base + "-")
                    ? Int(candidateBase.dropFirst(base.count + 1)) != nil
                    : false
                let sameStem = candidateBase == base || numberedSuffix
                let sameExtension = candidateExt.caseInsensitiveCompare(ext) == .orderedSame
                let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? -1)
                return sameStem && sameExtension && size == expected
            }) {
                items[index].localFileName = match.lastPathComponent
                items[index].receivedBytes = expected
                items[index].progress = 1
                items[index].state = .completed
                items[index].errorMessage = nil
                items[index].speedBytesPerSecond = nil
                items[index].estimatedSecondsRemaining = 0
                changed = true
            }
        }

        // If the app was closed after the assembly was flushed but before the atomic
        // rename, promote only a scratch file whose size exactly matches its item.
        if let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey], options: []) {
            for scratch in files where scratch.lastPathComponent.hasPrefix(".") && scratch.lastPathComponent.hasSuffix(".assembling") {
                let token = String(scratch.lastPathComponent.dropFirst().dropLast(".assembling".count))
                guard let id = UUID(uuidString: token),
                      let index = items.firstIndex(where: { $0.id == id && $0.state != .completed }),
                      let expected = items[index].expectedBytes,
                      Int64((try? scratch.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? -1) == expected else {
                    try? fm.removeItem(at: scratch)
                    continue
                }
                let finalName = uniqueFileName(items[index].fileName)
                let destination = folder.appendingPathComponent(finalName)
                do {
                    try fm.moveItem(at: scratch, to: destination)
                    items[index].localFileName = finalName
                    items[index].receivedBytes = expected
                    items[index].progress = 1
                    items[index].state = .completed
                    items[index].errorMessage = nil
                    items[index].speedBytesPerSecond = nil
                    items[index].estimatedSecondsRemaining = 0
                    changed = true
                } catch {
                    // Keep the scratch file so the next launch can retry promotion.
                }
            }
        }
        if changed { saveItems() }
    }

    private func uniqueFileName(_ proposed: String) -> String {
        let cleaned = proposed.replacingOccurrences(of: "/", with: "_")
        let base = (cleaned as NSString).deletingPathExtension
        let ext = (cleaned as NSString).pathExtension
        var candidate = cleaned
        var number = 2
        while reservedNames.contains(candidate) || FileManager.default.fileExists(atPath: downloadsDirectory.appendingPathComponent(candidate).path) {
            candidate = ext.isEmpty ? "\(base)-\(number)" : "\(base)-\(number).\(ext)"
            number += 1
        }
        return candidate
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        Task { @MainActor in
            guard let info = self.taskInfo[downloadTask.taskIdentifier] else { return }
            self.updateAggregateProgress(
                for: info.itemID,
                taskID: downloadTask.taskIdentifier,
                taskBytes: totalBytesWritten,
                taskExpected: (self.segmentCountByID[info.itemID] ?? 1) == 1 ? totalBytesExpectedToWrite : nil
            )
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // URLSession elimina su URL temporal al salir de este callback.
        // Moverlo inmediatamente a Documents evita que el hilo principal reciba una ruta ya borrada.
        let fm = FileManager.default
        // Use private Application Support, not a user-visible or cache-cleanable folder.
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let stagingDirectory = support.appendingPathComponent("TikiDownloadIncoming", isDirectory: true)
        let stagingURL = stagingDirectory.appendingPathComponent(UUID().uuidString + ".download")
        do {
            try fm.createDirectory(at: stagingDirectory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            do {
                try fm.moveItem(at: location, to: stagingURL)
            } catch {
                // A rename can fail across volumes/providers. Copy synchronously while
                // URLSession still owns the source; never load the entire file into RAM.
                guard fm.fileExists(atPath: location.path) else { throw error }
                try fm.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
                try fm.copyItem(at: location, to: stagingURL)
            }
        } catch {
            try? fm.removeItem(at: stagingURL)
            let detail = L10n.t("\(error.localizedDescription) · origen presente: \(fm.fileExists(atPath: location.path)) · carpeta presente: \(fm.fileExists(atPath: stagingDirectory.path))", "\(error.localizedDescription) · source present: \(fm.fileExists(atPath: location.path)) · folder present: \(fm.fileExists(atPath: stagingDirectory.path))")
            Task { @MainActor in
                if let info = self.taskInfo[downloadTask.taskIdentifier] {
                    self.fail(info.itemID, reason: L10n.t("No se pudo conservar el temporal de iOS: \(detail)", "The iOS temporary file could not be kept: \(detail)"))
                }
            }
            return
        }

        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let expectedResponseLength = downloadTask.response?.expectedContentLength ?? -1
        Task { @MainActor in
            guard let info = self.taskInfo[downloadTask.taskIdentifier],
                  let index = self.items.firstIndex(where: { $0.id == info.itemID }) else {
                try? FileManager.default.removeItem(at: stagingURL)
                return
            }
            let id = info.itemID
            self.refreshCacheSize()
            let actual = ((try? FileManager.default.attributesOfItem(atPath: stagingURL.path)[.size]) as? NSNumber)?.int64Value ?? -1
            guard actual >= 0 else {
                try? FileManager.default.removeItem(at: stagingURL)
                self.fail(id, reason: L10n.t("No se pudo leer el archivo conservado por iOS.", "The file kept by iOS could not be read."))
                return
            }

            if [408, 429, 500, 502, 503, 504].contains(status) {
                try? FileManager.default.removeItem(at: stagingURL)
                if (self.segmentCountByID[id] ?? 1) > 1 {
                    self.retryRange(info, taskID: downloadTask.taskIdentifier, response: downloadTask.response)
                } else {
                    self.handleRateLimit(id, response: downloadTask.response, networkError: status != 429)
                }
                return
            }

            // Recupera el nombre real enviado por el servidor (Content-Disposition),
            // incluso cuando la URL visible es un UUID o un endpoint sin extensión.
            if status == 200 || status == 206 {
                let suggested = self.responseFileName(downloadTask.response, fallback: self.items[index].fileName, sourceURL: self.items[index].sourceURL)
                self.items[index].fileName = suggested
            }

            if (self.segmentCountByID[id] ?? 1) > 1 {
                guard status == 206 else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fallbackToSingle(id, reason: L10n.t("HTTP \(status): el servidor no entregó contenido parcial.", "HTTP \(status): the server did not deliver partial content."))
                    return
                }
                guard !self.isHTMLResponse(downloadTask.response) && !self.isHTMLFile(at: stagingURL) else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: L10n.t("El servidor devolvió HTML en lugar del segmento. Puede requerir iniciar sesión, cookies o un enlace directo.", "The server returned HTML instead of the segment. It may require signing in, cookies, or a direct link."))
                    return
                }
                guard let range = self.segmentRangesByID[id]?[info.segment],
                      self.contentRangeMatches(downloadTask.response, start: range.0, end: range.1, total: self.expectedByID[id] ?? -1) else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fallbackToSingle(id, reason: L10n.t("Content-Range no coincide con el segmento solicitado.", "Content-Range does not match the requested segment."))
                    return
                }
                if info.segment == 0 && !self.hasValidZipSignature(at: stagingURL, fileName: self.items[index].fileName) {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: L10n.t("El primer segmento no contiene la firma de un ZIP válido. El servidor probablemente entregó una página de error o un enlace incorrecto.", "The first segment does not contain a valid ZIP signature. The server probably delivered an error page or a wrong link."))
                    return
                }
                if let tag = self.validators[id],
                   (downloadTask.response as? HTTPURLResponse)?.value(forHTTPHeaderField: self.validatorHeaders[id] ?? "ETag") != tag {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: L10n.t("No se pudo confirmar la identidad del segmento (ETag).", "The segment identity (ETag) could not be confirmed."))
                    return
                }
                let requiredLength = range.1 - range.0 + 1
                guard actual == requiredLength && expectedResponseLength == requiredLength else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: L10n.t("Segmento incompleto: se esperaban \(requiredLength) bytes y llegaron \(actual).", "Incomplete segment: expected \(requiredLength) bytes and got \(actual)."))
                    return
                }
                let part = self.segmentURL(id, info.segment)
                do {
                    try? FileManager.default.removeItem(at: part)
                    try FileManager.default.moveItem(at: stagingURL, to: part)
                    self.finishedSegments[id, default: [:]][info.segment] = part
                    self.completedSegmentBytesByID[id, default: 0] += actual
                    self.taskReceivedBytes[id]?[downloadTask.taskIdentifier] = nil
                    self.pendingSegments[id, default: 1] -= 1
                    self.rangeFailures[id]?[info.segment] = nil
                    self.taskInfo[downloadTask.taskIdentifier] = nil
                    self.scheduleRanges(id)
                    self.updateAggregateProgress(for: id)
                    self.saveItems() // persist the completed range boundary before more work
                    self.finishIfReady(id)
                } catch {
                    self.fail(id, reason: L10n.t("Temporal conservado en Application Support: \(stagingURL.lastPathComponent). No se pudo guardar el segmento \(info.segment + 1): \(error.localizedDescription)", "Temporary file kept in Application Support: \(stagingURL.lastPathComponent). Segment \(info.segment + 1) could not be saved: \(error.localizedDescription)"))
                }
            } else {
                let expected = self.expectedByID[id] ?? (downloadTask.response?.expectedContentLength ?? -1)
                guard status == 200 else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: L10n.t("El servidor respondió HTTP \(status) y no entregó el archivo completo.", "The server responded HTTP \(status) and did not deliver the complete file."))
                    return
                }
                guard !self.isHTMLResponse(downloadTask.response) && !self.isHTMLFile(at: stagingURL) else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: L10n.t("El servidor devolvió HTML (\(actual) bytes), no el archivo. Puede ser una página de error, bloqueo o inicio de sesión.", "The server returned HTML (\(actual) bytes), not the file. It may be an error page, a block, or a sign-in page."))
                    return
                }
                guard self.hasValidZipSignature(at: stagingURL, fileName: self.items[index].fileName) else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: L10n.t("El servidor entregó una respuesta que no es un ZIP válido. Probablemente es una página de error o un enlace de descarga incorrecto.", "The server delivered a response that is not a valid ZIP. It is probably an error page or a wrong download link."))
                    return
                }
                guard expected > 0 && actual == expected else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: L10n.t("Tamaño no verificado: servidor anunció \(expected) bytes y entregó \(actual). No se marcará como completado.", "Unverified size: the server announced \(expected) bytes and delivered \(actual). It will not be marked as completed."))
                    return
                }
                let name = self.uniqueFileName(self.items[index].fileName)
                let destination = self.downloadsDirectory.appendingPathComponent(name)
                do {
                    try FileManager.default.moveItem(at: stagingURL, to: destination)
                    self.items[index].localFileName = name
                    self.rateLimitRetries[id] = nil
                self.networkRetries[id] = nil
                    self.items[index].receivedBytes = actual
                    self.items[index].expectedBytes = expected
                    self.items[index].progress = 1
                    self.items[index].state = .completed
                    self.items[index].errorMessage = nil
                    self.taskReceivedBytes[id] = nil
                    self.progressSamples[id] = nil
                self.speedWindows[id] = nil
                    self.items[index].speedBytesPerSecond = nil
                    self.items[index].estimatedSecondsRemaining = 0
                    self.taskInfo[downloadTask.taskIdentifier] = nil
                    self.saveItems()
                    self.postCompletionNotification(for: id)
                } catch {
                    self.fail(id, reason: L10n.t("Temporal conservado en Application Support: \(stagingURL.lastPathComponent). No se pudo guardar el archivo final: \(error.localizedDescription)", "Temporary file kept in Application Support: \(stagingURL.lastPathComponent). The final file could not be saved: \(error.localizedDescription)"))
                }
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        Task { @MainActor in
            guard let info = self.taskInfo[task.taskIdentifier] else { return }
            guard self.items.contains(where: { $0.id == info.itemID && $0.state == .downloading }) else { return }
            let transient = [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet, NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed]
            if nsError.domain == NSURLErrorDomain && transient.contains(nsError.code) {
                if (self.segmentCountByID[info.itemID] ?? 1) > 1 {
                    self.retryRange(info, taskID: task.taskIdentifier, response: nil)
                } else { self.handleRateLimit(info.itemID, response: nil, networkError: true) }
            } else {
                self.taskInfo[task.taskIdentifier] = nil
                self.fail(info.itemID, reason: error.localizedDescription)
            }
        }
    }
}


// Process physical footprint, not device-wide or WebKit subprocess memory.
@MainActor
final class PerformanceMonitor: ObservableObject {
    struct Record: Codable, Identifiable {
        let id: UUID
        var name: String
        var peak: UInt64 = 0
        var assemblyPeak: UInt64 = 0
        var samples: Int = 0
        var assemblySeconds: Double = 0
        var lastState: String = ""
        var updated: Date = Date()
    }
    @Published private(set) var current: UInt64 = 0
    @Published private(set) var peak: UInt64 = 0
    @Published private(set) var average: Double = 0
    @Published private(set) var graph: [UInt64] = []
    @Published private(set) var thermal = "—"
    @Published private(set) var records: [Record] = []
    @Published private(set) var available: UInt64? = nil
    private var count = 0
    private var timer: Timer?
    private var assemblyStarts: [UUID: TimeInterval] = [:]
    private var lastSave = Date.distantPast
    private var lastSample = Date.distantPast
    private let key = "td.performance.history.v1"
    func start(manager: DownloadManager) {
        guard timer == nil else { return }
        if let data = UserDefaults.standard.data(forKey: key), let old = try? JSONDecoder().decode([Record].self, from: data) { records = old }
        sample(manager: manager)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self, weak manager] _ in
            Task { @MainActor in
                guard let self, let manager else { return }
                manager.checkStorage()
                manager.tickSmartHTTP()
                if Date().timeIntervalSince(self.lastSample) >= 4 { self.sample(manager: manager) }
            }
        }
        timer?.tolerance = 0.2
    }
    private func footprint() -> UInt64? {
        var info = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let capacity = Int(n)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: capacity) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : nil
    }
    func sample(manager: DownloadManager) {
        lastSample = Date()
        guard let value = footprint() else { return }
        current = value; peak = max(peak, value); count += 1
        average += (Double(value) - average) / Double(count)
        graph.append(value); if graph.count > 60 { graph.removeFirst() }
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "Nominal"
        case .fair: thermal = L10n.t("Moderado", "Fair")
        case .serious: thermal = L10n.t("Grave", "Serious")
        case .critical: thermal = L10n.t("Crítico", "Critical")
        @unknown default: thermal = L10n.t("Desconocido", "Unknown")
        }
        available = UInt64(os_proc_available_memory())
        let now = ProcessInfo.processInfo.systemUptime
        var changed = false
        var nextRecords = records
        for item in manager.items {
            let active = item.state == .downloading || item.state == .verifying
            guard active || nextRecords.contains(where: { $0.id == item.id }) else { continue }
            if !nextRecords.contains(where: { $0.id == item.id }) { nextRecords.insert(Record(id: item.id, name: item.fileName), at: 0) }
            guard let i = nextRecords.firstIndex(where: { $0.id == item.id }) else { continue }
            if nextRecords[i].lastState != item.state.rawValue { changed = true; nextRecords[i].lastState = item.state.rawValue }
            if active {
                nextRecords[i].peak = max(nextRecords[i].peak, value); nextRecords[i].samples += 1; nextRecords[i].updated = Date()
            }
            if item.state == .verifying {
                nextRecords[i].assemblyPeak = max(nextRecords[i].assemblyPeak, value)
                if assemblyStarts[item.id] == nil { assemblyStarts[item.id] = now }
            } else if let start = assemblyStarts.removeValue(forKey: item.id) {
                nextRecords[i].assemblySeconds += max(0, now - start); changed = true
            }
        }
        if nextRecords.count > 100 { nextRecords = Array(nextRecords.prefix(100)) }
        if changed || manager.items.contains(where: { $0.state == .downloading || $0.state == .verifying }) { records = nextRecords }
        if changed || Date().timeIntervalSince(lastSave) >= 30 {
            if let data = try? JSONEncoder().encode(records) { UserDefaults.standard.set(data, forKey: key) }
            lastSave = Date()
        }
    }
    func resetSession() { peak = current; average = 0; count = 0; graph = [] }
    static func format(_ bytes: UInt64) -> String { String(format: "%.1f MiB", Double(bytes) / 1048576) }
    var report: String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
        let history = (try? encoder.encode(records)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return L10n.t("TikiDownload 2.5.15\nHuella del proceso: \(current) bytes\nPico muestreado de la sesión: \(peak) bytes\nTérmico: \(thermal)\nHistorial (huella compartida del proceso, bytes):\n", "TikiDownload 2.5.15\nProcess footprint: \(current) bytes\nSession sampled peak: \(peak) bytes\nThermal: \(thermal)\nHistory (shared process footprint, bytes):\n") + history
    }
}


// Native assembly progress is emitted synchronously on the worker, not the UI thread.
private final class RustAssemblyReporter {
    private let report: (Int64) -> Void
    private var last = Date.distantPast
    init(_ report: @escaping (Int64) -> Void) { self.report = report }
    func update(_ bytes: UInt64) -> Int32 {
        let now = Date()
        if now.timeIntervalSince(last) >= 0.5 { last = now; report(Int64(clamping: bytes)) }
        return 1
    }
}
private func rustAssemblyCallback(_ context: UnsafeMutableRawPointer?, _ bytes: UInt64, _ entries: Int32) -> Int32 {
    guard let context else { return 0 }
    return Unmanaged<RustAssemblyReporter>.fromOpaque(context).takeUnretainedValue().update(bytes)
}
