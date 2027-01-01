// CacheCleanerView.swift — TikiDownload 2.5.15
//
// Limpiador de la caché propia de TikiDownload, dentro de Ajustes.
// Solo toca el contenedor propio y la carpeta de descargas elegida.
// Protegidos intocables: segmentos (.UUID.partN, .progressive), .incoming,
// registros de recuperación, downloads.json, ajustes e historial de
// descargas. Las descargas completadas solo se borran si el usuario activa
// esa categoría (apagada por defecto) y confirma; su registro en el
// historial se conserva.

import SwiftUI
import Foundation

private struct TikiCacheItem {
    let url: URL
    let size: Int64
}

private struct TikiCacheCategory: Identifiable {
    let id: String
    let titleES: String
    let titleEN: String
    let subtitleES: String
    let subtitleEN: String
    let icon: String
    let risky: Bool
    let defaultSelected: Bool
    let items: [TikiCacheItem]
    var size: Int64 { items.reduce(0) { $0 + $1.size } }
}

private struct TikiCacheHistoryEntry: Codable, Identifiable {
    let id: UUID
    let date: Date
    let freedBytes: Int64
    let categoryIDs: [String]
}

struct TikiCacheCleanerView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var manager: DownloadManager

    @State private var categories: [TikiCacheCategory] = []
    @State private var selected: Set<String> = []
    @State private var loading = true
    @State private var cleaning = false
    @State private var cleanProgress: Double = 0
    @State private var cleanCurrent = ""
    @State private var showingConfirm = false
    @State private var resultMessage = ""
    @State private var showingResult = false
    @State private var history: [TikiCacheHistoryEntry] = TikiCacheCleanerView.loadHistory()

    private var downloadsBusy: Bool {
        manager.items.contains { $0.state == .downloading || $0.state == .queued || $0.state == .verifying }
    }
    private var selectedCategories: [TikiCacheCategory] {
        categories.filter { selected.contains($0.id) }
    }
    private var selectedBytes: Int64 {
        selectedCategories.reduce(0) { $0 + $1.size }
    }
    private var safeCategories: [TikiCacheCategory] { categories.filter { !$0.risky } }
    private var riskyCategories: [TikiCacheCategory] { categories.filter { $0.risky } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(settings.text(
                "Solo se limpia lo propio de TikiDownload. Los segmentos de descargas activas o pausadas, los ajustes y el historial nunca se tocan.",
                "Only TikiDownload's own cache is cleaned. Active or paused download segments, settings and history are never touched."))
                .font(.footnote).foregroundStyle(.secondary)

            if downloadsBusy {
                Label(settings.text(
                    "Hay descargas en marcha: pausa o termina antes de limpiar.",
                    "Downloads are running: pause or finish them before cleaning."),
                      systemImage: "shield.fill")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
            }

            if loading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(settings.text("Calculando tamaños…", "Calculating sizes…"))
                        .foregroundStyle(.secondary)
                }
            } else {
                categorySection(settings.text("Seguro para limpiar", "Safe to clean"), safeCategories)
                categorySection(settings.text("Revisar antes (apagado por defecto)", "Review first (off by default)"), riskyCategories)

                HStack(spacing: 10) {
                    Button { selectDefaults() } label: {
                        Text(settings.text("Solo lo seguro", "Safe only")).font(.caption.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    Button { selected = [] } label: {
                        Text(settings.text("Ninguno", "None")).font(.caption.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    Button { scan() } label: {
                        Label(settings.text("Recalcular", "Rescan"), systemImage: "arrow.clockwise")
                            .font(.caption.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                }
                .disabled(cleaning)

                if cleaning {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: cleanProgress)
                        Text(cleanCurrent).font(.caption).foregroundStyle(.secondary)
                    }
                }

                Button(role: .destructive) { showingConfirm = true } label: {
                    Label(settings.text("Limpiar seleccionados (", "Clean selected (") + Self.bytes(selectedBytes) + ")",
                          systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(selected.isEmpty || selectedBytes == 0 || downloadsBusy || cleaning)

                if !history.isEmpty {
                    Divider()
                    HStack {
                        Text(settings.text("Historial de limpiezas", "Cleaning history"))
                            .font(.subheadline.weight(.bold))
                        Spacer()
                        Button(role: .destructive) { clearHistory() } label: {
                            Text(settings.text("Borrar historial", "Clear history")).font(.caption.weight(.bold))
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(history.prefix(5)) { entry in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(Self.bytes(entry.freedBytes) + settings.text(" liberados", " freed"))
                                    .font(.caption.weight(.semibold))
                                Text(Self.dateText(entry.date) + " · " + entry.categoryIDs.map { categoryName($0) }.joined(separator: ", "))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .onAppear { scan() }
        .confirmationDialog(settings.text("¿Limpiar lo seleccionado?", "Clean the selected items?"),
                            isPresented: $showingConfirm, titleVisibility: .visible) {
            Button(settings.text("Limpiar permanentemente", "Clean permanently"), role: .destructive) {
                clean()
            }
            Button(settings.text("Cancelar", "Cancel"), role: .cancel) { }
        } message: {
            Text(confirmMessage)
        }
        .alert(settings.text("Caché de TikiDownload", "TikiDownload cache"), isPresented: $showingResult) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(resultMessage)
        }
    }

    private var confirmMessage: String {
        var lines = selectedCategories.map { category in
            "• " + settings.text(category.titleES, category.titleEN) + ": " + Self.bytes(category.size)
        }
        lines.append(settings.text("Total: ", "Total: ") + Self.bytes(selectedBytes))
        lines.append(settings.text(
            "El borrado es permanente. Segmentos, ajustes e historial no se tocan.",
            "Deletion is permanent. Segments, settings and history are not touched."))
        if selected.contains("completed") {
            lines.append(settings.text(
                "Ojo: elegiste descargas completadas; se borran los archivos, el historial queda.",
                "Note: you chose completed downloads; the files are deleted, history stays."))
        }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private func categorySection(_ title: String, _ list: [TikiCacheCategory]) -> some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.subheadline.weight(.bold))
                ForEach(list) { category in
                    categoryRow(category)
                }
            }
        }
    }

    private func categoryRow(_ category: TikiCacheCategory) -> some View {
        HStack(spacing: 11) {
            Button { toggle(category) } label: {
                Image(systemName: selected.contains(category.id) ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected.contains(category.id) ? settings.accent : .secondary)
            }
            .buttonStyle(.plain)
            .disabled(cleaning || category.items.isEmpty)
            Image(systemName: category.icon)
                .foregroundStyle(category.risky ? .orange : settings.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(settings.text(category.titleES, category.titleEN))
                    .font(.subheadline.weight(.semibold))
                Text(settings.text(category.subtitleES, category.subtitleEN))
                    .font(.caption2).foregroundStyle(.secondary)
                Text(String(category.items.count) + settings.text(" elemento(s)", " item(s)"))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Text(Self.bytes(category.size))
                .font(.subheadline.monospacedDigit().weight(.semibold))
        }
        .opacity(category.items.isEmpty ? 0.45 : 1)
    }

    private func toggle(_ category: TikiCacheCategory) {
        if selected.contains(category.id) {
            selected.remove(category.id)
        } else {
            selected.insert(category.id)
        }
    }

    private func selectDefaults() {
        selected = Set(categories.filter { $0.defaultSelected && !$0.items.isEmpty }.map { $0.id })
    }

    private func categoryName(_ id: String) -> String {
        if let category = categories.first(where: { $0.id == id }) {
            return settings.text(category.titleES, category.titleEN)
        }
        switch id {
        case "ownCache": return settings.text("Caché de la app", "App cache")
        case "tmp": return settings.text("Temporales", "Temporary files")
        case "previews": return settings.text("Vistas previas", "Previews")
        case "uploadParts": return settings.text("Partes de subida", "Upload parts")
        case "logs": return settings.text("Registros viejos", "Old logs")
        case "extraction": return settings.text("Restos de extracción", "Extraction leftovers")
        case "stream": return settings.text("Extracciones ZIP stream", "ZIP stream extractions")
        case "oldTrash": return settings.text("Papelera anterior", "Previous trash")
        case "completed": return settings.text("Descargas completadas", "Completed downloads")
        default: return id
        }
    }

    // MARK: Escaneo

    private func scan() {
        loading = true
        let destination = manager.destinationFolderURL
        let completedNames = Array(Set(manager.items
            .filter { $0.state == .completed }
            .compactMap { $0.localFileName }))
        DispatchQueue.global(qos: .utility).async {
            let built = Self.buildCategories(destination: destination, completedNames: completedNames)
            DispatchQueue.main.async {
                categories = built
                selectDefaults()
                loading = false
            }
        }
    }

    private static func buildCategories(destination: URL, completedNames: [String]) -> [TikiCacheCategory] {
        let fm = FileManager.default
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let library = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let tmp = fm.temporaryDirectory

        let uploadNames: Set<String> = ["DropDriveParts", "TikiDownloadDropDriveParts"]
        func isPreviewName(_ name: String) -> Bool {
            let lower = name.lowercased()
            return lower.contains("thumb") || lower.contains("preview") || lower.contains("snapshot")
        }

        let cacheChildren = children(of: caches)
        let ownCache = cacheChildren.filter { !uploadNames.contains($0.lastPathComponent) && !isPreviewName($0.lastPathComponent) }
        let previewCache = cacheChildren.filter { isPreviewName($0.lastPathComponent) }
        let tmpChildren = children(of: tmp)
        let previewTmp = tmpChildren.filter { $0.lastPathComponent.hasPrefix("TikiPreview-") }
        let plainTmp = tmpChildren.filter { !$0.lastPathComponent.hasPrefix("TikiPreview-") }
        let uploadParts = uploadNames.flatMap { children(of: caches.appendingPathComponent($0, isDirectory: true)) }

        let destinationChildren = children(of: destination)
        let extraction = destinationChildren.filter { url in
            let name = url.lastPathComponent
            return name.hasPrefix(".tikiarchive-") || name.hasPrefix(".partial-")
                || (name.hasPrefix(".tikizip-") && name.hasSuffix(".partial"))
        }
        let stream = destinationChildren.filter { url in
            url.lastPathComponent.hasSuffix("-stream") && isDirectory(url)
        }

        let cutoff = Date().addingTimeInterval(-7 * 24 * 3600)
        var logs = documentsChildrenOldLogs(documents: documents, cutoff: cutoff)
        logs.append(contentsOf: oldFiles(under: library.appendingPathComponent("Logs", isDirectory: true), cutoff: cutoff))

        let oldTrash = children(of: documents.appendingPathComponent(".wqtrash", isDirectory: true))
            .filter { $0.lastPathComponent != ".wqmeta.json" }

        let completed = completedNames
            .map { destination.appendingPathComponent($0) }
            .filter { fm.fileExists(atPath: $0.path) }

        return [
            category(id: "ownCache",
                     titleES: "Caché de la app", titleEN: "App cache",
                     subtitleES: "Library/Caches: navegador y datos temporales de la app",
                     subtitleEN: "Library/Caches: browser and app temporary data",
                     icon: "internaldrive.fill", risky: false, defaultSelected: true, urls: ownCache),
            category(id: "tmp",
                     titleES: "Archivos temporales", titleEN: "Temporary files",
                     subtitleES: "Carpeta tmp del contenedor propio",
                     subtitleEN: "The app container's tmp folder",
                     icon: "hourglass", risky: false, defaultSelected: true, urls: plainTmp),
            category(id: "previews",
                     titleES: "Miniaturas y vistas previas", titleEN: "Thumbnails and previews",
                     subtitleES: "Vistas previas de archivos comprimidos y miniaturas",
                     subtitleEN: "Archive previews and thumbnails",
                     icon: "photo.on.rectangle.angled", risky: false, defaultSelected: true,
                     urls: previewTmp + previewCache),
            category(id: "uploadParts",
                     titleES: "Partes de subida", titleEN: "Upload parts",
                     subtitleES: "Trozos temporales de subidas a la nube",
                     subtitleEN: "Temporary cloud upload chunks",
                     icon: "cloud.arrow.up.fill", risky: false, defaultSelected: true, urls: uploadParts),
            category(id: "logs",
                     titleES: "Registros viejos", titleEN: "Old logs",
                     subtitleES: "Diagnósticos y .log de más de 7 días",
                     subtitleEN: "Diagnostics and .log files older than 7 days",
                     icon: "doc.text.fill", risky: false, defaultSelected: true, urls: logs),
            category(id: "extraction",
                     titleES: "Restos de extracción", titleEN: "Extraction leftovers",
                     subtitleES: "Carpetas temporales de extracción/creación de ZIP sin terminar",
                     subtitleEN: "Unfinished extraction/ZIP creation staging folders",
                     icon: "archivebox.fill", risky: true, defaultSelected: false, urls: extraction),
            category(id: "stream",
                     titleES: "Extracciones ZIP stream", titleEN: "ZIP stream extractions",
                     subtitleES: "Carpetas «-stream» ya extraídas en Descargas",
                     subtitleEN: "Already extracted “-stream” folders in Downloads",
                     icon: "arrow.down.doc.fill", risky: true, defaultSelected: false, urls: stream),
            category(id: "oldTrash",
                     titleES: "Papelera anterior", titleEN: "Previous trash",
                     subtitleES: "Restos de la papelera de la versión anterior, borrado permanente",
                     subtitleEN: "Leftovers from the previous version's trash, permanently deleted",
                     icon: "trash.fill", risky: true, defaultSelected: false, urls: oldTrash),
            category(id: "completed",
                     titleES: "Descargas completadas", titleEN: "Completed downloads",
                     subtitleES: "Archivos ya descargados; el historial se conserva",
                     subtitleEN: "Already downloaded files; history is kept",
                     icon: "checkmark.circle.fill", risky: true, defaultSelected: false, urls: completed)
        ]
    }

    private static func category(id: String, titleES: String, titleEN: String,
                                 subtitleES: String, subtitleEN: String,
                                 icon: String, risky: Bool, defaultSelected: Bool,
                                 urls: [URL]) -> TikiCacheCategory {
        let items = urls
            .filter { !containsProtected($0) }
            .map { TikiCacheItem(url: $0, size: size(of: $0)) }
        return TikiCacheCategory(id: id, titleES: titleES, titleEN: titleEN,
                                 subtitleES: subtitleES, subtitleEN: subtitleEN,
                                 icon: icon, risky: risky, defaultSelected: defaultSelected,
                                 items: items)
    }

    // MARK: Protección y tamaños

    private static func isProtectedName(_ name: String) -> Bool {
        if name == ".incoming" || name == "downloads.json" { return true }
        if name.hasPrefix(".") && name.contains(".part") { return true }
        if name.hasPrefix(".") && name.hasSuffix(".progressive") { return true }
        if name.hasPrefix(".") && name.hasSuffix(".recovery.json") { return true }
        return false
    }

    /// Si un candidato contiene segmentos o registros protegidos, no se toca.
    private static func containsProtected(_ url: URL) -> Bool {
        if isProtectedName(url.lastPathComponent) { return true }
        guard isDirectory(url) else { return false }
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: []) else {
            return true
        }
        var seen = 0
        for case let file as URL in enumerator {
            seen += 1
            if seen > 20000 { return true }
            if isProtectedName(file.lastPathComponent) { return true }
            if file.path.contains("/.incoming/") { return true }
        }
        return false
    }

    private static func children(of url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: [])) ?? []
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }

    private static func size(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileAllocatedSizeKey, .fileSizeKey]
        if !isDirectory(url) {
            let values = try? url.resourceValues(forKeys: Set(keys))
            return Int64(values?.fileAllocatedSize ?? values?.fileSize ?? 0)
        }
        var total: Int64 = 0
        var seen = 0
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: []) else {
            return 0
        }
        for case let file as URL in enumerator {
            seen += 1
            if seen > 200000 { break }
            if let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true {
                total += Int64(values.fileAllocatedSize ?? values.fileSize ?? 0)
            }
        }
        return total
    }

    private static func documentsChildrenOldLogs(documents: URL, cutoff: Date) -> [URL] {
        children(of: documents).filter { url in
            let name = url.lastPathComponent
            let isLog = name == "TikiArchive-diagnostics.txt" || url.pathExtension.lowercased() == "log"
            guard isLog, !isDirectory(url) else { return false }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return (modified ?? .distantFuture) < cutoff
        }
    }

    private static func oldFiles(under root: URL, cutoff: Date) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: []) else {
            return []
        }
        var result: [URL] = []
        for case let file as URL in enumerator {
            if let values = try? file.resourceValues(forKeys: Set(keys)),
               values.isRegularFile == true,
               (values.contentModificationDate ?? .distantFuture) < cutoff {
                result.append(file)
            }
        }
        return result
    }

    // MARK: Limpieza

    private func clean() {
        let plan = selectedCategories
        let totalBytes = max(selectedBytes, 1)
        cleaning = true
        cleanProgress = 0
        cleanCurrent = settings.text("Limpiando…", "Cleaning…")
        DispatchQueue.global(qos: .utility).async {
            var freed: Int64 = 0
            var failures: [String] = []
            for category in plan {
                let title = L10n.t(category.titleES, category.titleEN)
                DispatchQueue.main.async { cleanCurrent = title }
                for item in category.items {
                    if Self.containsProtected(item.url) {
                        failures.append(item.url.lastPathComponent + ": " + L10n.t("protegido, no se tocó", "protected, not touched"))
                        continue
                    }
                    do {
                        try FileManager.default.removeItem(at: item.url)
                        freed += item.size
                    } catch {
                        failures.append(item.url.lastPathComponent + ": " + error.localizedDescription)
                    }
                    let done = freed
                    DispatchQueue.main.async {
                        cleanProgress = min(Double(done) / Double(totalBytes), 1)
                    }
                }
            }
            DispatchQueue.main.async {
                cleaning = false
                cleanProgress = 1
                if freed > 0 || failures.isEmpty {
                    let entry = TikiCacheHistoryEntry(id: UUID(), date: Date(), freedBytes: freed,
                                                      categoryIDs: plan.map { $0.id })
                    history = Array(([entry] + history).prefix(20))
                    Self.saveHistory(history)
                }
                manager.refreshCacheSize()
                if failures.isEmpty {
                    resultMessage = settings.text(
                        "Listo. Se liberaron \(Self.bytes(freed)). Segmentos, ajustes e historial intactos.",
                        "Done. \(Self.bytes(freed)) freed. Segments, settings and history untouched.")
                } else {
                    resultMessage = settings.text(
                        "Se liberaron \(Self.bytes(freed)). No se pudo con:\n",
                        "\(Self.bytes(freed)) freed. Could not clean:\n") + failures.joined(separator: "\n")
                }
                showingResult = true
                scan()
            }
        }
    }

    // MARK: Historial y formato

    private static let historyKey = "td.cacheCleanHistory"

    private static func loadHistory() -> [TikiCacheHistoryEntry] {
        guard let data = UserDefaults.standard.data(forKey: historyKey),
              let decoded = try? JSONDecoder().decode([TikiCacheHistoryEntry].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func saveHistory(_ entries: [TikiCacheHistoryEntry]) {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: historyKey)
        }
    }

    private func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: Self.historyKey)
    }

    private static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
