import Foundation
import SwiftUI
import UserNotifications
import ActivityKit

@MainActor
final class DownloadManager: NSObject, ObservableObject {
    @Published private(set) var items: [DownloadItem] = []
    @Published var urlText = ""
    @Published var lastMessage: String?

    private let sessionIdentifier = "com.tiki.TikiDownload.background"
    private var session: URLSession!
    private struct TaskInfo { let itemID: UUID; let segment: Int }
    private var taskInfo: [Int: TaskInfo] = [:]
    // Último totalBytesWritten de CADA tarea: evita que el progreso de 4 hilos retroceda.
    private var taskReceivedBytes: [UUID: [Int: Int64]] = [:]
    private struct ProgressSample { var date: Date; var bytes: Int64 }
    private var progressSamples: [UUID: ProgressSample] = [:]
    private var expectedByID: [UUID: Int64] = [:]
    private var segmentCountByID: [UUID: Int] = [:]
    private var segmentRangesByID: [UUID: [Int: (Int64, Int64)]] = [:]
    private var finishedSegments: [UUID: [Int: URL]] = [:]
    private var pendingSegments: [UUID: Int] = [:]
    private struct RecoveryRecord: Codable { let etag: String; let total: Int64; let count: Int; let url: String }
    private var validators: [UUID: String] = [:]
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
        let config = URLSessionConfiguration.background(withIdentifier: sessionIdentifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.waitsForConnectivity = true
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForResource = 60 * 60 * 24 * 7
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        loadItems()
        if #available(iOS 16.2, *) { restoreLiveActivities() }
        prepareDefaultDownloadsDirectory()
        restoreSelectedFolder()
        recoverAlreadySavedFiles()
        refreshCacheSize()
        restoreRunningTasks()
    }

    /// Crea automáticamente Documents/Downloads al primer inicio.
    /// Con UIFileSharingEnabled y LSSupportsOpeningDocumentsInPlace,
    /// aparece en Archivos > En mi iPhone > TikiDownload > Downloads.

    func selectDownloadsFolder(_ url: URL) throws {
        guard assembling.isEmpty else { throw NSError(domain: "TikiDownload", code: 40, userInfo: [NSLocalizedDescriptionKey: "Espera a que termine el ensamblado."]) }
        // Keep the security-scoped grant alive for as long as this destination is selected.
        let didStartAccess = url.startAccessingSecurityScopedResource()

        do {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                throw NSError(domain: "TikiDownload", code: 21,
                              userInfo: [NSLocalizedDescriptionKey: "La ubicación seleccionada no es una carpeta."])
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
            lastMessage = "Carpeta de descargas establecida: \(url.lastPathComponent)"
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
            lastMessage = "No se pudo crear la carpeta Downloads: \(error.localizedDescription)"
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
        guard let total = item.expectedBytes, total > 0 else { return nil }
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: downloadsDirectory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])) ?? []
        let prefix = ".\(item.id.uuidString).part"
        var parts: [Int: URL] = [:]
        for file in files where file.lastPathComponent.hasPrefix(prefix) {
            guard let n = Int(file.lastPathComponent.dropFirst(prefix.count)), n >= 0, n < 16 else { return nil }
            parts[n] = file
        }
        let count = parts.count
        guard count > 1, count <= 16 else { return nil }
        if let record = recoveryRecord(item.id) {
            guard record.total == total, record.count == count, record.url == item.sourceURL.absoluteString else { return nil }
        }
        let chunk = total / Int64(count)
        for n in 0..<count {
            guard let file = parts[n], let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true,
                  Int64(values.fileSize ?? -1) == (n == count - 1 ? total - Int64(n) * chunk : chunk) else { return nil }
        }
        guard let first = parts[0], !isHTMLFile(at: first), hasValidZipSignature(at: first, fileName: item.fileName) else { return nil }
        return parts
    }

    func scanRecovery() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TikiDownloadIncoming")
        var lines: [String] = []
        recoveryReadyIDs = []
        for root in [downloadsDirectory, support] {
            lines.append("Carpeta: \(root.path)")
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
            let ready = localParts(item) != nil
            if ready { recoveryReadyIDs.append(item.id) }
            lines.append("\(item.fileName) | \(item.id) | segmentos compatibles: \(ready ? "sí" : "no") | identidad ETag registrada: \(recoveryRecord(item.id) != nil ? "sí" : "no")")
        }
        recoveryReport = lines.joined(separator: "\n")
        refreshCacheSize()
    }

    func recoverFromDisk(_ id: UUID) {
        guard taskInfo.isEmpty, preparing.isEmpty, activeCount == 0,
              !items.contains(where: { $0.state == .verifying }),
              let item = items.first(where: { $0.id == id }), let total = item.expectedBytes,
              let parts = localParts(item) else { lastMessage = "No hay segmentos compatibles o existen tareas activas."; return }
        expectedByID[id] = total
        segmentCountByID[id] = parts.count
        finishedSegments[id] = parts
        pendingSegments[id] = 0
        activeThreadsByID[id] = 0
        finishIfReady(id)
        scanRecovery()
    }

    var formattedCacheSize: String {
        ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file)
    }

    /// Borra solo temporales/segmentos; nunca toca descargas terminadas.
    /// Se bloquea mientras haya transferencias activas para no borrar archivos en uso.
    func clearCache() {
        guard activeCount == 0, preparing.isEmpty, taskInfo.isEmpty, !items.contains(where: { $0.state == .verifying || (($0.state == .paused || $0.state == .failed) && $0.receivedBytes > 0) }) else {
            lastMessage = "Pausa o termina las descargas antes de limpiar la caché."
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
            if let files = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: []) {
                for url in files where url.lastPathComponent.hasPrefix(".") && url.lastPathComponent.contains(".part") {
                    try? fm.removeItem(at: url)
                }
            }
            // Borra segmentos temporales asociados a elementos fallidos/pausados,
            // pero conserva todos los archivos finales y el historial.
            for item in items where item.state != .downloading && item.state != .verifying {
                cleanSegments(item.id)
            }
            refreshCacheSize()
            lastMessage = "Caché limpiada. Tus archivos descargados y el historial se conservaron."
        } catch {
            refreshCacheSize()
            lastMessage = "No se pudo limpiar toda la caché: \(error.localizedDescription)"
        }
    }

    var connectionModeLabel: String {
        switch connectionMode {
        case "1": return "1 hilo"
        case "2": return "2 hilos"
        case "4": return "4 hilos"
        case "8": return "8 hilos"
        default: return "Automático"
        }
    }

    func setConnectionMode(_ mode: String) {
        let allowed = ["auto", "1", "2", "4", "8"]
        connectionMode = allowed.contains(mode) ? mode : "auto"
        UserDefaults.standard.set(connectionMode, forKey: "td.connectionMode")
    }

    private func requestedThreadCount(for totalBytes: Int64, downloadID: UUID? = nil) -> Int {
        let configured: Int
        switch connectionMode {
        case "1": configured = 1
        case "2": configured = 2
        case "4": configured = 4
        case "8": configured = 8
        default:
            // Auto mode favors stable throughput over opening too many CDN connections.
            if totalBytes >= 16_777_216 { configured = 4 } else { configured = 1 }
        }

        // A 429 means this origin is rate-limiting parallel requests.
        // Back off progressively, then allow the normal policy again after a clean completion.
        let retries = downloadID.flatMap { rateLimitRetries[$0] } ?? 0
        if retries >= 2 { return 1 }
        if retries == 1 { return min(configured, 2) }
        return min(configured, 4)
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
            updateLiveActivity(for: id, status: "Servidor ocupado · reintentando en \\(formattedDuration(seconds))")
        }
    }

    private func postCompletionNotification(for id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        if #available(iOS 16.2, *) {
            endLiveActivity(for: id, finalStatus: "Descarga completada y verificada")
        }
        let content = UNMutableNotificationContent()
        content.title = "Descarga completada"
        content.body = "\(item.fileName) · \(formattedBytes(item.receivedBytes)) · Verificada"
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
            lastMessage = "Escribe una URL HTTP o HTTPS válida."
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
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { lastMessage = "Live Activities desactivadas en iOS."; return }
        let stableID = item.id.uuidString
        if let existing = Activity<TikiDownloadAttributes>.activities.first(where: { $0.attributes.downloadID == stableID }) {
            liveActivities[item.id] = existing
            updateLiveActivity(for: item.id, status: "Descargando")
            return
        }
        let attributes = TikiDownloadAttributes(fileName: item.fileName, downloadID: stableID)
        let state = TikiDownloadAttributes.ContentState(
            progress: 0, receivedBytes: 0, expectedBytes: item.expectedBytes ?? 0,
            speedBytesPerSecond: 0, etaSeconds: 0, threads: 1, status: "Preparando descarga"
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
            status: status ?? (item.state == .verifying ? "Verificando archivo" : "Descargando")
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

    func addDownload(url: URL, cookies: [HTTPCookie] = [], referer: String? = nil, userAgent: String? = nil) {
        requestDownloadNotificationPermission()
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            lastMessage = "El enlace de descarga no es HTTP/HTTPS válido."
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
        items.insert(item, at: 0)
        if #available(iOS 16.2, *) { startLiveActivity(for: item) }
        saveItems()
        prepareDownload(item.id)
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
        if let seconds = Double(value) { return min(max(seconds, 1), 300) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        if let date = formatter.date(from: value) { return min(max(date.timeIntervalSinceNow, 1), 300) }
        return nil
    }

    private func handleRateLimit(_ id: UUID, response: URLResponse?) {
        guard !retryScheduled.contains(id) else { return }
        let attempt = (rateLimitRetries[id] ?? 0) + 1
        rateLimitRetries[id] = attempt
        guard attempt <= 4 else {
            fail(id, reason: "El servidor sigue respondiendo HTTP 429 (demasiadas solicitudes) después de 4 reintentos. Espera un poco o usa una sola descarga desde el sitio.")
            return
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
        if let index = items.firstIndex(where: { $0.id == id }) {
            // Una transferencia monohilo nueva comienza desde cero; no se falsea el progreso.
            // Los segmentos paralelos completados se conservan en disco durante la espera.
            items[index].receivedBytes = 0
            items[index].progress = 0
            items[index].speedBytesPerSecond = 0
            items[index].estimatedSecondsRemaining = nil
            items[index].state = .queued
            let nextThreads = attempt >= 2 ? 1 : 2
            items[index].errorMessage = "Servidor ocupado (HTTP 429). Reintentando con hasta \\(nextThreads) conexiones…"
            if #available(iOS 16.2, *) { updateLiveActivity(for: id, status: "Servidor ocupado · reintentando") }
        }
        saveItems()
        let exponential = min(pow(2.0, Double(attempt)), 60.0)
        let serverDelay = retryAfterSeconds(response) ?? 0
        let delay = max(serverDelay, exponential)
        let waitSeconds = max(1, Int(ceil(delay)))
        postRetryNotification(for: id, seconds: waitSeconds)

        Task { @MainActor [weak self] in
            guard let self else { return }
            for remaining in stride(from: waitSeconds, through: 1, by: -1) {
                guard self.items.contains(where: { $0.id == id }) else {
                    self.retryScheduled.remove(id)
                    return
                }
                if let index = self.items.firstIndex(where: { $0.id == id }) {
                    self.items[index].errorMessage = "Servidor ocupado (HTTP 429). Reintentando en \\(remaining) s…"
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            self.retryScheduled.remove(id)
            guard self.items.contains(where: { $0.id == id }) else { return }
            if let index = self.items.firstIndex(where: { $0.id == id }) {
                self.items[index].errorMessage = "Reevaluando conexiones disponibles…"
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

                if self.rangeFallbackIDs.contains(id) {
                    self.expectedByID[id] = length > 0 ? length : nil
                    self.startSingle(id)
                    return
                }

                self.validators[id] = nil
                if validHead, let tag = http?.value(forHTTPHeaderField: "ETag"), tag.hasPrefix("\""), tag.hasSuffix("\"") { self.validators[id] = tag }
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

                // Automático escala según el tamaño; el servidor sigue teniendo la última palabra.
                if acceptsRanges, length > 3 {
                    let threads = self.requestedThreadCount(for: length, downloadID: id)
                    self.activeThreadsByID[id] = threads
                    if threads > 1 { self.startRanged(id, total: length, count: threads) } else { self.startSingle(id) }
                } else {
                    self.activeThreadsByID[id] = 1
                    self.startSingle(id)
                }
            }
        }.resume()
    }

    /// Switch to one stream when the origin/CDN does not honor byte ranges.
    /// Parallel chunks are discarded because their byte offsets cannot be trusted.
    private func fallbackToSingle(_ id: UUID, reason: String) {
        guard !rangeFallbackInProgress.contains(id),
              items.contains(where: { $0.id == id }) else { return }
        rangeFallbackInProgress.insert(id)
        rangeFallbackIDs.insert(id)

        let taskIDs = taskInfo.filter { $0.value.itemID == id }.map(\.key)
        session.getAllTasks { [weak self] tasks in
            tasks.filter { taskIDs.contains($0.taskIdentifier) }.forEach { $0.cancel() }
        }
        taskIDs.forEach { taskInfo[$0] = nil }
        cleanSegments(id)
        finishedSegments[id] = nil
        pendingSegments[id] = nil
        segmentRangesByID[id] = nil
        expectedByID[id] = nil
        segmentCountByID[id] = 1
        activeThreadsByID[id] = 1
        taskReceivedBytes[id] = [:]
        progressSamples[id] = nil

        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].receivedBytes = 0
            items[index].progress = 0
            items[index].speedBytesPerSecond = 0
            items[index].estimatedSecondsRemaining = nil
            items[index].state = .queued
            items[index].errorMessage = "El servidor no respetó los rangos (\(reason)). Cambiando a 1 hilo para evitar un archivo corrupto…"
        }
        saveItems()

        Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard self.items.contains(where: { $0.id == id }) else {
                self.rangeFallbackInProgress.remove(id)
                return
            }
            self.rangeFallbackInProgress.remove(id)
            self.startSingle(id)
        }
    }

    private func startSingle(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items[index]
        var request = URLRequest(url: item.sourceURL)
        for (field, value) in requestHeadersByID[id] ?? [:] { request.setValue(value, forHTTPHeaderField: field) }
        request.timeoutInterval = 60 * 60
        let task = session.downloadTask(with: request)
        taskInfo[task.taskIdentifier] = TaskInfo(itemID: id, segment: 0)
        segmentCountByID[id] = 1
        activeThreadsByID[id] = 1
        items[index].state = .downloading
        items[index].errorMessage = nil
        items[index].speedBytesPerSecond = 0
        items[index].estimatedSecondsRemaining = nil
        taskReceivedBytes[id] = [:]
        progressSamples[id] = nil
        saveItems()
        task.resume()
    }

    private func startRanged(_ id: UUID, total: Int64, count: Int) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let previous = recoveryRecord(id)
        let tag = validators[id]
        let reusable = tag != nil && previous?.etag == tag && previous?.total == total && previous?.count == count && previous?.url == items[index].sourceURL.absoluteString
        if !reusable { cleanSegments(id) }
        if let tag, let data = try? JSONEncoder().encode(RecoveryRecord(etag: tag, total: total, count: count, url: items[index].sourceURL.absoluteString)) {
            try? data.write(to: recoveryURL(id), options: .atomic)
        }
        expectedByID[id] = total
        segmentCountByID[id] = count
        activeThreadsByID[id] = count
        finishedSegments[id] = [:]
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
        saveItems()

        for segment in 0..<count {
            let (start, end) = ranges[segment]!
            let part = segmentURL(id, segment)
            if reusable, let size = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size]) as? NSNumber, size.int64Value == end - start + 1 {
                finishedSegments[id, default: [:]][segment] = part
                pendingSegments[id, default: count] -= 1
                continue
            }
            var request = URLRequest(url: items[index].sourceURL)
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            for (field, value) in requestHeadersByID[id] ?? [:] { request.setValue(value, forHTTPHeaderField: field) }
            request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            if let tag { request.setValue(tag, forHTTPHeaderField: "If-Range") }
            request.timeoutInterval = 60 * 60
            let task = session.downloadTask(with: request)
            taskInfo[task.taskIdentifier] = TaskInfo(itemID: id, segment: segment)
            task.resume()
        }
        activeThreadsByID[id] = pendingSegments[id] ?? count
        updateAggregateProgress(for: id)
        finishIfReady(id)
    }

    // Only reuse locally validated complete parts with a persisted identity record.
    private func recoverCompleteSegments(_ id: UUID) -> Bool {
        guard !assembling.contains(id), let item = items.first(where: { $0.id == id }),
              let record = recoveryRecord(id), record.count > 1, record.count <= 16,
              record.total > 0, record.total == item.expectedBytes,
              record.url == item.sourceURL.absoluteString else { return false }
        var parts: [Int: URL] = [:]
        let chunk = record.total / Int64(record.count)
        for n in 0..<record.count {
            let part = segmentURL(id, n)
            let length = n == record.count - 1 ? record.total - Int64(n) * chunk : chunk
            guard let size = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size]) as? NSNumber,
                  size.int64Value == length else { return false }
            parts[n] = part
        }
        expectedByID[id] = record.total
        segmentCountByID[id] = record.count
        finishedSegments[id] = parts
        pendingSegments[id] = 0
        activeThreadsByID[id] = 0
        finishIfReady(id)
        return true
    }

    func begin(_ id: UUID) { prepareDownload(id) }
    func resume(_ id: UUID) {
        guard !assembling.contains(id) else { return }
        guard let index = items.firstIndex(where: { $0.id == id }), !pauseTransition.contains(id) else { return }
        let ids = Set(taskInfo.filter { $0.value.itemID == id }.map(\.key))
        if ids.isEmpty {
            if recoverCompleteSegments(id) { return }
            if items[index].receivedBytes > 0 {
                items[index].errorMessage = "No hay tareas recuperables. Se conserva el progreso registrado; elimina la descarga solo si deseas reiniciar."
                lastMessage = items[index].errorMessage
                saveItems()
                return
            }
            items[index].state = .queued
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
                    self.items[i].errorMessage = "No se pudieron recuperar todas las conexiones. No se reiniciará automáticamente."
                    self.lastMessage = self.items[i].errorMessage
                    self.saveItems()
                    return
                }
                self.items[i].state = .downloading
                self.items[i].errorMessage = nil
                self.progressSamples[id] = nil
                self.activeThreadsByID[id] = matching.count
                for task in matching where task.state == .suspended { task.resume() }
                self.saveItems()
                if #available(iOS 16.2, *) { self.updateLiveActivity(for: id, status: "Descargando") }
            }
        }
    }

    func pause(_ id: UUID) {
        guard !assembling.contains(id) else { return }
        guard let i = items.firstIndex(where: { $0.id == id }), !pauseTransition.contains(id), items[i].state != .paused else { return }
        let ids = Set(taskInfo.filter { $0.value.itemID == id }.map(\.key))
        items[i].state = .paused
        items[i].speedBytesPerSecond = 0
        items[i].estimatedSecondsRemaining = nil
        progressSamples[id] = nil
        saveItems()
        if #available(iOS 16.2, *) { updateLiveActivity(for: id, status: "En pausa") }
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

    private func cleanSegments(_ id: UUID) {
        let count = max(segmentCountByID[id] ?? 4, recoveryRecord(id)?.count ?? 4)
        try? FileManager.default.removeItem(at: recoveryURL(id))
        for n in 0..<max(count, 8) { try? FileManager.default.removeItem(at: segmentURL(id, n)) }
        finishedSegments[id] = nil
        pendingSegments[id] = nil
        segmentRangesByID[id] = nil
        refreshCacheSize()
    }

    private func updateAggregateProgress(for id: UUID, taskID: Int? = nil, taskBytes: Int64? = nil,
                                         taskExpected: Int64? = nil) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }

        if let taskID, let taskBytes {
            taskReceivedBytes[id, default: [:]][taskID] = max(0, taskBytes)
        }

        let completedSegmentBytes = finishedSegments[id]?.values.reduce(Int64(0)) { sum, url in
            let size = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
            return sum + size
        } ?? 0
        let activeTaskBytes = taskReceivedBytes[id]?.values.reduce(Int64(0), +) ?? 0
        let aggregate = max(0, completedSegmentBytes + activeTaskBytes)

        if let taskExpected, taskExpected > 0, expectedByID[id] == nil {
            expectedByID[id] = taskExpected
        }
        let expected = expectedByID[id] ?? items[index].expectedBytes
        let monotonicBytes = max(items[index].receivedBytes, aggregate)
        items[index].receivedBytes = expected.map { min($0, monotonicBytes) } ?? monotonicBytes

        if let expected, expected > 0 {
            items[index].expectedBytes = expected
            items[index].progress = min(0.999, Double(items[index].receivedBytes) / Double(expected))
        }

        let now = Date()
        if let previous = progressSamples[id] {
            let elapsed = now.timeIntervalSince(previous.date)
            let delta = max(0, aggregate - previous.bytes)
            if elapsed >= 0.4 {
                let instantaneous = Double(delta) / elapsed
                let old = items[index].speedBytesPerSecond ?? instantaneous
                // Suavizado para evitar que la velocidad salte en cada callback.
                items[index].speedBytesPerSecond = old * 0.65 + instantaneous * 0.35
                progressSamples[id] = ProgressSample(date: now, bytes: aggregate)
            }
        } else {
            progressSamples[id] = ProgressSample(date: now, bytes: aggregate)
        }

        if let expected, expected > items[index].receivedBytes,
           let speed = items[index].speedBytesPerSecond, speed > 1 {
            items[index].estimatedSecondsRemaining = Int(ceil(Double(expected - items[index].receivedBytes) / speed))
        } else if expected == nil {
            items[index].estimatedSecondsRemaining = nil
        }
        if items[index].state == .paused {
            items[index].speedBytesPerSecond = 0
            items[index].estimatedSecondsRemaining = nil
            saveItems()
        } else { updateProgressNotification(for: id) }
    }

    private func clearProgressTracking(for id: UUID) {
        taskReceivedBytes[id] = nil
        progressSamples[id] = nil
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].speedBytesPerSecond = nil
            items[index].estimatedSecondsRemaining = nil
        }
    }

    private func restoreRunningTasks() {
        session.getAllTasks { [weak self] tasks in
            Task { @MainActor in
                guard let self else { return }
                for task in tasks {
                    guard let url = task.originalRequest?.url,
                          let item = self.items.first(where: { $0.sourceURL == url && $0.state == .downloading }) else { continue }
                    self.taskInfo[task.taskIdentifier] = TaskInfo(itemID: item.id, segment: 0)
                }
                // Only auto-recover when the system has no outstanding transfers.
                if tasks.isEmpty {
                    let paused = self.items.filter { $0.state == .paused }
                    for item in paused {
                        if self.recoveryRecord(item.id) != nil { _ = self.recoverCompleteSegments(item.id) }
                    }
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

    private func saveItems() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: metadataURL, options: .atomic)
    }

    private func fail(_ id: UUID, reason: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let ids = taskInfo.filter { $0.value.itemID == id }.map(\.key)
        ids.forEach { taskInfo[$0] = nil }
        session.getAllTasks { tasks in tasks.filter { ids.contains($0.taskIdentifier) }.forEach { $0.cancel() } }
        activeThreadsByID[id] = 0
        clearProgressTracking(for: id)
        items[index].state = .failed
        items[index].errorMessage = reason
        saveItems()
        if #available(iOS 16.2, *) {
            endLiveActivity(for: id, finalStatus: "Descarga fallida · revisa el motivo en TikiDownload")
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
        let assemblyURL = downloadsDirectory.appendingPathComponent(".\(id.uuidString).assembling")
        items[itemIndex].state = .verifying
        items[itemIndex].localFileName = finalName
        items[itemIndex].progress = 0
        items[itemIndex].speedBytesPerSecond = nil
        items[itemIndex].estimatedSecondsRemaining = nil
        saveItems()
        updateProgressNotification(for: id, force: true)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.assembling.remove(id); self.reservedNames.remove(finalName); self.scanRecovery() }
            do {
                let actual = try await Task.detached(priority: .utility) {
                    let fm = FileManager.default
                    try? fm.removeItem(at: assemblyURL)
                    guard fm.createFile(atPath: assemblyURL.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
                    let output = try FileHandle(forWritingTo: assemblyURL)
                    defer { try? output.close() }
                    var written: Int64 = 0
                    let start = Date()
                    var last = start
                    for n in 0..<count {
                        guard let part = segments[n] else { throw CocoaError(.fileReadNoSuchFile) }
                        let input = try FileHandle(forReadingFrom: part)
                        defer { try? input.close() }
                        while true {
                            let bytes = try autoreleasepool { () throws -> Int in
                                let data = try input.read(upToCount: 1024 * 1024) ?? Data()
                                if !data.isEmpty { try output.write(contentsOf: data) }
                                return data.count
                            }
                            if bytes == 0 { break }
                            written += Int64(bytes)
                            let now = Date()
                            if now.timeIntervalSince(last) >= 0.5 {
                                last = now
                                let done = written
                                let speed = Double(done) / max(0.1, now.timeIntervalSince(start))
                                await self.reportAssembly(id, done: done, total: total, speed: speed)
                            }
                        }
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
                self.items[i].state = .completed
                self.items[i].errorMessage = nil
                self.items[i].speedBytesPerSecond = nil
                self.items[i].estimatedSecondsRemaining = 0
                self.rateLimitRetries[id] = nil
                self.taskReceivedBytes[id] = nil
                self.progressSamples[id] = nil
                // Never delete source parts unless the completed metadata is durable.
                if let data = try? JSONEncoder().encode(self.items), (try? data.write(to: self.metadataURL, options: .atomic)) != nil {
                    self.cleanSegments(id)
                }
                self.postCompletionNotification(for: id)
                if #available(iOS 16.2, *) { self.endLiveActivity(for: id, finalStatus: "Descarga completada") }
            } catch {
                try? FileManager.default.removeItem(at: assemblyURL)
                guard let i = self.items.firstIndex(where: { $0.id == id }) else { return }
                self.items[i].state = .paused
                self.items[i].progress = 0.999
                self.items[i].speedBytesPerSecond = nil
                self.items[i].estimatedSecondsRemaining = nil
                self.items[i].errorMessage = "Ensamblado interrumpido; segmentos conservados: \(error.localizedDescription)"
                self.saveItems()
            }
        }
    }

    private func reportAssembly(_ id: UUID, done: Int64, total: Int64, speed: Double) {
        guard let i = items.firstIndex(where: { $0.id == id }), assembling.contains(id) else { return }
        items[i].progress = min(0.999, Double(done) / Double(total))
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
            let detail = "\(error.localizedDescription) · origen presente: \(fm.fileExists(atPath: location.path)) · carpeta presente: \(fm.fileExists(atPath: stagingDirectory.path))"
            Task { @MainActor in
                if let info = self.taskInfo[downloadTask.taskIdentifier] {
                    self.fail(info.itemID, reason: "No se pudo conservar el temporal de iOS: \(detail)")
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
                self.fail(id, reason: "No se pudo leer el archivo conservado por iOS.")
                return
            }

            if status == 429 {
                try? FileManager.default.removeItem(at: stagingURL)
                self.handleRateLimit(id, response: downloadTask.response)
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
                    self.fallbackToSingle(id, reason: "HTTP \(status): el servidor no entregó contenido parcial.")
                    return
                }
                guard !self.isHTMLResponse(downloadTask.response) && !self.isHTMLFile(at: stagingURL) else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: "El servidor devolvió HTML en lugar del segmento. Puede requerir iniciar sesión, cookies o un enlace directo.")
                    return
                }
                guard let range = self.segmentRangesByID[id]?[info.segment],
                      self.contentRangeMatches(downloadTask.response, start: range.0, end: range.1, total: self.expectedByID[id] ?? -1) else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fallbackToSingle(id, reason: "Content-Range no coincide con el segmento solicitado.")
                    return
                }
                if info.segment == 0 && !self.hasValidZipSignature(at: stagingURL, fileName: self.items[index].fileName) {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: "El primer segmento no contiene la firma de un ZIP válido. El servidor probablemente entregó una página de error o un enlace incorrecto.")
                    return
                }
                if let tag = self.validators[id], (downloadTask.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag") != tag {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: "No se pudo confirmar la identidad del segmento (ETag).")
                    return
                }
                let requiredLength = range.1 - range.0 + 1
                guard actual == requiredLength && expectedResponseLength == requiredLength else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: "Segmento incompleto: se esperaban \(requiredLength) bytes y llegaron \(actual).")
                    return
                }
                let part = self.segmentURL(id, info.segment)
                do {
                    try? FileManager.default.removeItem(at: part)
                    try FileManager.default.moveItem(at: stagingURL, to: part)
                    self.finishedSegments[id, default: [:]][info.segment] = part
                    self.taskReceivedBytes[id]?[downloadTask.taskIdentifier] = nil
                    self.pendingSegments[id, default: 1] -= 1
                    self.activeThreadsByID[id] = self.pendingSegments[id] ?? 0
                    self.taskInfo[downloadTask.taskIdentifier] = nil
                    self.updateAggregateProgress(for: id)
                    self.finishIfReady(id)
                } catch {
                    self.fail(id, reason: "Temporal conservado en Application Support: \(stagingURL.lastPathComponent). No se pudo guardar el segmento \(info.segment + 1): \(error.localizedDescription)")
                }
            } else {
                let expected = self.expectedByID[id] ?? (downloadTask.response?.expectedContentLength ?? -1)
                guard status == 200 else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: "El servidor respondió HTTP \(status) y no entregó el archivo completo.")
                    return
                }
                guard !self.isHTMLResponse(downloadTask.response) && !self.isHTMLFile(at: stagingURL) else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: "El servidor devolvió HTML (\(actual) bytes), no el archivo. Puede ser una página de error, bloqueo o inicio de sesión.")
                    return
                }
                guard self.hasValidZipSignature(at: stagingURL, fileName: self.items[index].fileName) else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: "El servidor entregó una respuesta que no es un ZIP válido. Probablemente es una página de error o un enlace de descarga incorrecto.")
                    return
                }
                guard expected > 0 && actual == expected else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    self.fail(id, reason: "Tamaño no verificado: servidor anunció \(expected) bytes y entregó \(actual). No se marcará como completado.")
                    return
                }
                let name = self.uniqueFileName(self.items[index].fileName)
                let destination = self.downloadsDirectory.appendingPathComponent(name)
                do {
                    try FileManager.default.moveItem(at: stagingURL, to: destination)
                    self.items[index].localFileName = name
                    self.rateLimitRetries[id] = nil
                    self.items[index].receivedBytes = actual
                    self.items[index].expectedBytes = expected
                    self.items[index].progress = 1
                    self.items[index].state = .completed
                    self.items[index].errorMessage = nil
                    self.taskReceivedBytes[id] = nil
                    self.progressSamples[id] = nil
                    self.items[index].speedBytesPerSecond = nil
                    self.items[index].estimatedSecondsRemaining = 0
                    self.taskInfo[downloadTask.taskIdentifier] = nil
                    self.saveItems()
                    self.postCompletionNotification(for: id)
                } catch {
                    self.fail(id, reason: "Temporal conservado en Application Support: \(stagingURL.lastPathComponent). No se pudo guardar el archivo final: \(error.localizedDescription)")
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
            self.taskInfo[task.taskIdentifier] = nil
            self.fail(info.itemID, reason: error.localizedDescription)
        }
    }
}
