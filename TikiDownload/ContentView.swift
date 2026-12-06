import QuickLook
import SwiftUI
import UniformTypeIdentifiers


@MainActor
final class AppSettings: ObservableObject {
    @Published var language: String { didSet { UserDefaults.standard.set(language, forKey: "td.language") } }
    @Published var accentName: String { didSet { UserDefaults.standard.set(accentName, forKey: "td.accent") } }
    @Published var appearance: String { didSet { UserDefaults.standard.set(appearance, forKey: "td.appearance") } }

    init() {
        language = UserDefaults.standard.string(forKey: "td.language") ?? "es"
        accentName = UserDefaults.standard.string(forKey: "td.accent") ?? "blue"
        appearance = UserDefaults.standard.string(forKey: "td.appearance") ?? "dark"
    }

    var accent: Color {
        switch accentName {
        case "purple": return Color(red: 0.66, green: 0.43, blue: 1.0)
        case "green": return Color(red: 0.20, green: 0.82, blue: 0.55)
        case "orange": return Color(red: 1.0, green: 0.57, blue: 0.22)
        case "pink": return Color(red: 1.0, green: 0.35, blue: 0.66)
        default: return Color(red: 0.18, green: 0.72, blue: 1.0)
        }
    }
    var foreground: Color { appearance == "light" ? .black : .white }
    var mutedForeground: Color { foreground.opacity(0.58) }
    var colorScheme: ColorScheme? {
        switch appearance { case "light": return .light; case "system": return nil; default: return .dark }
    }
    func text(_ spanish: String, _ english: String) -> String { language == "en" ? english : spanish }
}

private struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClearCache = false
    @State private var recoverySelection: UUID?
    @State private var confirmRecovery = false
    @State private var showingFolderPicker = false
    @State private var folderPickerAlert = false
    @State private var folderPickerMessage = ""

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(settings.text("Ajustes", "Settings")).font(.largeTitle.bold())
                            Text("TikiDownload · v1.7.28 (1725)").foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark").font(.headline)
                                .frame(width: 38, height: 38)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                    }

                    settingsGroup(settings.text("IDIOMA", "LANGUAGE")) {
                        Picker(settings.text("Idioma", "Language"), selection: $settings.language) {
                            Text("Español").tag("es")
                            Text("English").tag("en")
                        }.pickerStyle(.segmented)
                    }

                    settingsGroup(settings.text("COLOR DE LA APP", "APP COLOR")) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 58))], spacing: 14) {
                            colorChoice("blue", title: settings.text("Azul", "Blue"), color: Color(red: 0.18, green: 0.72, blue: 1))
                            colorChoice("purple", title: settings.text("Morado", "Purple"), color: .purple)
                            colorChoice("green", title: settings.text("Verde", "Green"), color: .green)
                            colorChoice("orange", title: settings.text("Naranja", "Orange"), color: .orange)
                            colorChoice("pink", title: settings.text("Rosa", "Pink"), color: .pink)
                        }
                    }

                    settingsGroup(settings.text("APARIENCIA", "APPEARANCE")) {
                        Picker(settings.text("Modo", "Mode"), selection: $settings.appearance) {
                            Text(settings.text("Oscuro", "Dark")).tag("dark")
                            Text(settings.text("Claro", "Light")).tag("light")
                            Text(settings.text("Automático", "System")).tag("system")
                        }.pickerStyle(.segmented)
                    }

                    settingsGroup(settings.text("MOTOR DE DESCARGAS", "DOWNLOAD ENGINE")) {
                        Text(settings.text("Conexiones simultáneas por archivo", "Simultaneous connections per file"))
                            .font(.subheadline.weight(.semibold))
                        Picker(settings.text("Hilos", "Threads"), selection: Binding(
                            get: { manager.connectionMode },
                            set: { manager.setConnectionMode($0) }
                        )) {
                            Text(settings.text("Automático", "Automatic")).tag("auto")
                            Text("1").tag("1")
                            Text("2").tag("2")
                            Text("4").tag("4")
                            Text("8").tag("8")
                        }
                        .pickerStyle(.segmented)
                        Text(settings.text(
                            "Automático escala de 1 a 8 conexiones según el tamaño del archivo, si el servidor admite rangos. HTTP 429 reduce a una conexión y aplica espera. Los límites del servidor siempre tienen prioridad.",
                            "Automatic scales from 1 to 8 connections based on file size when the server supports byte ranges. HTTP 429 falls back to one connection and waits. Server limits always take priority."
                        ))
                        .font(.footnote).foregroundStyle(.secondary)
                        HStack {
                            Label(settings.text("Configuración", "Configuration"), systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            Text(manager.connectionModeLabel).foregroundStyle(.secondary)
                        }
                    }

                    settingsGroup(settings.text("CARPETA DE DESCARGAS", "DOWNLOAD FOLDER")) {
                        Label(settings.text("Destino actual: ", "Current location: ") + manager.destinationDisplayName,
                              systemImage: "folder.fill")
                            .font(.subheadline.weight(.semibold))
                        Text(settings.text("Por defecto se crea En mi iPhone > TikiDownload > Downloads al abrir la app. También puedes elegir otra carpeta de Archivos.", "By default, On My iPhone > TikiDownload > Downloads is created when the app opens. You can also choose another Files folder."))
                            .font(.footnote).foregroundStyle(.secondary)
                        Button { showingFolderPicker = true } label: {
                            Label(settings.text("Seleccionar carpeta…", "Choose folder…"), systemImage: "folder.badge.gearshape")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        Button {
                            UserDefaults.standard.removeObject(forKey: "td.downloadFolderBookmark")
                            manager.resetDownloadsFolder()
                        } label: {
                            Label(settings.text("Usar carpeta predeterminada", "Use default folder"), systemImage: "arrow.uturn.backward")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }

                    settingsGroup(settings.text("ALMACENAMIENTO Y CACHÉ", "STORAGE & CACHE")) {
                        HStack {
                            Label(settings.text("Caché temporal", "Temporary cache"), systemImage: "internaldrive")
                            Spacer()
                            Text(manager.formattedCacheSize)
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        Text(settings.text("Elimina archivos temporales y segmentos incompletos que ocupan espacio. Tus descargas terminadas y el historial no se borran.", "Remove temporary files and incomplete segments that use storage. Completed downloads and history are kept."))
                            .font(.footnote).foregroundStyle(.secondary)
                        Button {
                            manager.refreshCacheSize()
                            confirmClearCache = true
                        } label: {
                            Label(settings.text("Limpiar caché", "Clear cache"), systemImage: "trash")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .disabled(manager.activeCount > 0)
                        if manager.activeCount > 0 {
                            Text(settings.text("Pausa las descargas antes de limpiar.", "Pause downloads before clearing cache."))
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }

                    settingsGroup("CENTRO DE RECUPERACIÓN") {
                        Button("Analizar archivos temporales") { manager.scanRecovery() }
                            .buttonStyle(.bordered)
                        ForEach(manager.recoveryReadyIDs, id: \.self) { id in
                            Button("Recuperar: " + (manager.items.first(where: { $0.id == id })?.fileName ?? id.uuidString)) {
                                recoverySelection = id
                                confirmRecovery = true
                            }.buttonStyle(.borderedProminent)
                        }
                        ForEach(manager.items.filter { $0.state == .verifying }) { item in
                            VStack(alignment: .leading) {
                                Text(item.fileName).font(.caption)
                                ProgressView(value: item.progress)
                                Text("Ensamblando: \(Int(item.progress * 100))% · \(item.formattedSpeed) · \(item.formattedETA)").font(.caption)
                            }
                        }
                        if !manager.recoveryReport.isEmpty {
                            ShareLink(item: manager.recoveryReport) { Label("Exportar diagnóstico", systemImage: "square.and.arrow.up") }
                            Text(manager.recoveryReport).font(.caption2.monospaced()).textSelection(.enabled)
                        }
                    }

                    settingsGroup(settings.text("ACERCA DE", "ABOUT")) {
                        HStack {
                            Label("TikiDownload", systemImage: "arrow.down.circle")
                            Spacer()
                            Text("v1.7.28").foregroundStyle(.secondary)
                        }
                        Text(settings.text("Navegador y gestor de descargas", "Browser and download manager"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(20)
            }
        }
        .alert("Recuperar segmentos locales", isPresented: $confirmRecovery) {
            Button("Cancelar", role: .cancel) { }
            Button("Ensamblar") { if let id = recoverySelection { manager.recoverFromDisk(id) } }
        } message: {
            Text("Se comprobaron UUID, orden y tamaños. Sin ETag registrado no se puede confirmar la identidad remota. Comprueba el archivo resultante antes de usarlo.")
        }
        .tint(settings.accent)
        .preferredColorScheme(settings.colorScheme)
        .confirmationDialog(settings.text("¿Limpiar archivos temporales?", "Clear temporary files?"),
                            isPresented: $confirmClearCache, titleVisibility: .visible) {
            Button(settings.text("Limpiar caché", "Clear cache"), role: .destructive) {
                manager.clearCache()
            }
            Button(settings.text("Cancelar", "Cancel"), role: .cancel) { }
        } message: {
            Text(settings.text("No se eliminarán los archivos descargados correctamente.", "Successfully downloaded files will not be deleted."))
        }
        .onAppear { manager.ensureDownloadsFolder(); manager.refreshCacheSize() }
        .fileImporter(isPresented: $showingFolderPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else {
                    folderPickerMessage = settings.text("No se recibió ninguna carpeta.", "No folder was returned.")
                    folderPickerAlert = true
                    return
                }
                do {
                    try manager.selectDownloadsFolder(url)
                    folderPickerMessage = settings.text("Carpeta seleccionada: ", "Folder selected: ") + url.lastPathComponent
                } catch {
                    folderPickerMessage = settings.text("No se pudo usar la carpeta: ", "Could not use folder: ") + error.localizedDescription
                }
            case .failure(let error):
                folderPickerMessage = settings.text("No se pudo seleccionar la carpeta: ", "Could not select folder: ") + error.localizedDescription
            }
            folderPickerAlert = true
        }
        .alert(settings.text("Carpeta de descargas", "Download folder"), isPresented: $folderPickerAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(folderPickerMessage)
        }
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.caption.bold()).foregroundStyle(.secondary).tracking(1)
            VStack(alignment: .leading, spacing: 12, content: content)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(.primary.opacity(0.07), lineWidth: 1))
        }
    }

    private func colorChoice(_ id: String, title: String, color: Color) -> some View {
        Button { settings.accentName = id } label: {
            VStack(spacing: 7) {
                Circle().fill(color.gradient).frame(width: 34, height: 34)
                    .overlay(Circle().stroke(.white.opacity(settings.accentName == id ? 0.95 : 0.15), lineWidth: settings.accentName == id ? 3 : 1))
                    .overlay {
                        if settings.accentName == id { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white) }
                    }
                Text(title).font(.caption2).foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
        }.buttonStyle(.plain)
    }
}

struct ContentView: View {
    @EnvironmentObject private var manager: DownloadManager
    @EnvironmentObject private var settings: AppSettings
    @State private var showingSettings = false
    @State private var showingDownloadsFolder = false
    @StateObject private var browser = BrowserStore()
    @State private var section = 1

    private var accent: Color { settings.accent }

    var body: some View {
        ZStack {
            background
            VStack(spacing: 18) {
                header
                sectionPicker
                if section == 0 {
                    BrowserView(store: browser)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    downloadsPanel
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 8)
        }
        .preferredColorScheme(settings.colorScheme)
        .sheet(isPresented: $showingSettings) { SettingsView().environmentObject(settings).environmentObject(manager) }
        .sheet(isPresented: $showingDownloadsFolder) { DownloadsFolderView().environmentObject(manager).environmentObject(settings) }
        .alert("Aviso", isPresented: Binding(get: { manager.lastMessage != nil }, set: { if !$0 { manager.lastMessage = nil } })) {
            Button("OK") { manager.lastMessage = nil }
        } message: { Text(manager.lastMessage ?? "") }
        .onAppear {
            manager.ensureDownloadsFolder()
            browser.onDownload = { url, cookies, referer, userAgent in
                manager.addDownload(url: url, cookies: cookies, referer: referer, userAgent: userAgent)
                section = 1
            }
        }
        .tint(accent)
    }

    private var background: some View {
        ZStack {
            (settings.appearance == "light" ? Color(red: 0.92, green: 0.95, blue: 0.99) : Color(red: 0.025, green: 0.04, blue: 0.075))
            RadialGradient(colors: [accent.opacity(settings.appearance == "light" ? 0.12 : 0.22), .clear], center: .topTrailing, startRadius: 8, endRadius: 430)
            RadialGradient(colors: [Color.blue.opacity(settings.appearance == "light" ? 0.07 : 0.16), .clear], center: .bottomLeading, startRadius: 0, endRadius: 380)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("TikiDownload")
                    .font(.system(size: 31, weight: .bold, design: .rounded))
                    .tracking(-0.8)
                Text(settings.text("Navega · descarga · administra", "Browse · download · manage"))
                    .font(.subheadline)
                    .foregroundStyle(settings.mutedForeground)
            }
            Spacer()
            Button { showingSettings = true } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(settings.foreground)
                    .frame(width: 46, height: 46)
                    .modifier(GlassSurface(cornerRadius: 23, tint: accent.opacity(0.18)))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
    }

    private var sectionPicker: some View {
        HStack(spacing: 5) {
            sectionButton(settings.text("Navegador", "Browser"), icon: "safari", value: 0)
            sectionButton(settings.text("Descargas", "Downloads"), icon: "arrow.down.circle", value: 1)
        }
        .padding(5)
        .modifier(GlassSurface(cornerRadius: 25, tint: .white.opacity(0.035)))
        .padding(.horizontal, 16)
    }

    private func sectionButton(_ title: String, icon: String, value: Int) -> some View {
        Button { withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { section = value } } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(section == value ? settings.foreground : settings.mutedForeground)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background {
                    if section == value {
                        Capsule().fill(.white.opacity(0.13))
                            .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 0.8))
                            .shadow(color: accent.opacity(0.18), radius: 12, y: 3)
                    }
                }
        }
        .buttonStyle(.plain)
    }

    private var downloadsPanel: some View {
        VStack(spacing: 16) {
            HStack(spacing: 11) {
                Image(systemName: "link").foregroundStyle(settings.mutedForeground)
                TextField(settings.text("Pega un enlace directo", "Paste a direct link"), text: $manager.urlText)
                    .textInputAutocapitalization(.never).keyboardType(.URL)
                    .autocorrectionDisabled().submitLabel(.go).onSubmit(manager.addDownload)
                    .font(.subheadline)
                Button(action: manager.addDownload) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 27))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(accent, settings.foreground.opacity(0.9))
                }
                .disabled(manager.urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 16).padding(.vertical, 15)
            .modifier(GlassSurface(cornerRadius: 20, tint: .white.opacity(0.07)))

            HStack {
                Label("\(manager.items.count) " + settings.text("archivos", "files"), systemImage: "tray.full")
                Spacer()
                Text("\(manager.activeCount) " + settings.text("activos", "active"))
                    .foregroundStyle(manager.activeCount > 0 ? .green : settings.mutedForeground)
                Button { manager.ensureDownloadsFolder(); showingDownloadsFolder = true } label: {
                    Label(settings.text("Abrir carpeta", "Open folder"), systemImage: "folder")
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(settings.mutedForeground)
            .padding(.horizontal, 3)

            if manager.items.isEmpty {
                Spacer()
                Image(systemName: "arrow.down.document")
                    .font(.system(size: 48, weight: .ultraLight))
                    .foregroundStyle(accent.opacity(0.8))
                Text(settings.text("Tus descargas aparecerán aquí", "Your downloads will appear here")).font(.headline)
                Text(settings.text("Navega por una página o pega un enlace directo.", "Browse a website or paste a direct link."))
                    .font(.subheadline).foregroundStyle(settings.mutedForeground)
                    .multilineTextAlignment(.center)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 11) {
                        ForEach(manager.items) { item in
                            DownloadRow(item: item)
                                .padding(15)
                                .modifier(GlassSurface(cornerRadius: 21, tint: .white.opacity(0.055)))
                                .contextMenu {
                                    Button(role: .destructive) { manager.remove(item.id) } label: {
                                        Label("Eliminar descarga", systemImage: "trash")
                                    }
                                }
                        }
                    }
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.hidden)
            }
            Text(settings.text("Archivos  ›  Carpeta  ›  " + manager.destinationDisplayName, "Files  ›  Folder  ›  " + manager.destinationDisplayName))
                .font(.caption2).foregroundStyle(settings.mutedForeground)
        }
        .padding(.horizontal, 16)
    }
}

private struct DownloadsFolderView: View {
    @EnvironmentObject private var manager: DownloadManager
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var files: [URL] = []
    @State private var previewURL: URL?

    var body: some View {
        NavigationView {
            List {
                Section {
                    HStack {
                        Image(systemName: "folder.fill").foregroundStyle(.yellow)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(manager.destinationDisplayName).font(.headline)
                            Text(settings.text("Carpeta de destino de TikiDownload", "TikiDownload download destination"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section(settings.text("Archivos guardados", "Saved files")) {
                    if files.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "folder").font(.largeTitle).foregroundStyle(.secondary)
                            Text(settings.text("La carpeta está vacía. Las descargas completadas aparecerán aquí.", "This folder is empty. Completed downloads will appear here."))
                                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity).padding(.vertical, 14)
                        }
                    } else {
                        ForEach(files, id: \.absoluteString) { url in
                            Button { previewURL = url } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: url.hasDirectoryPath ? "folder.fill" : "doc")
                                        .foregroundStyle(url.hasDirectoryPath ? .yellow : settings.accent)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(url.lastPathComponent).foregroundStyle(.primary).lineLimit(1)
                                        Text(fileSize(url)).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "eye").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(settings.text("Carpeta de descargas", "Downloads folder"))
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(settings.text("Cerrar", "Close")) { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { reload() } label: { Image(systemName: "arrow.clockwise") }
                }
            }
            .onAppear { reload() }
        }
        .quickLookPreview($previewURL)
    }

    private func reload() { files = manager.listDestinationFiles() }
    private func fileSize(_ url: URL) -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return url.hasDirectoryPath ? settings.text("Carpeta", "Folder") : ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }
}

private struct DownloadRow: View {
    @EnvironmentObject private var manager: DownloadManager
    @State private var previewURL: URL?
    let item: DownloadItem
    @EnvironmentObject private var settings: AppSettings
    private var managerAccent: Color { settings.accent }
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: iconName)
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(iconColor)
                    .frame(width: 31, height: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.fileName).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(item.state == .failed ? .red : settings.mutedForeground)
                }
                Spacer(minLength: 6)
                controls
            }
            if item.state == .downloading || item.state == .verifying || item.state == .completed {
                ProgressView(value: item.progress)
                    .tint(managerAccent)
                    .scaleEffect(x: 1, y: 1.25, anchor: .center)
                HStack {
                    Text(item.formattedProgress)
                    Spacer()
                    if item.state == .completed, let url = manager.fileURL(for: item) {
                        HStack(spacing: 14) {
                            Button {
                                previewURL = url
                            } label: {
                                Label(settings.text("Abrir", "Open"), systemImage: "arrow.up.right.square")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(managerAccent)

                            ShareLink(item: url) {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .accessibilityLabel(settings.text("Compartir archivo", "Share file"))
                        }
                    }
                }
                .font(.caption2).foregroundStyle(settings.mutedForeground)

                if item.state == .verifying {
                    Text("Ensamblando: \(Int(item.progress * 100))% · \(item.formattedSpeed) · \(item.formattedETA)").font(.caption2)
                }
                if item.state == .downloading {
                    HStack(spacing: 6) {
                        Image(systemName: "speedometer").foregroundStyle(managerAccent)
                        Text(item.formattedSpeed).fontWeight(.semibold)
                        Text("·")
                        Text({
                            let count = max(1, manager.activeThreadsByID[item.id] ?? 1)
                            return count == 1 ? "1 hilo" : "\(count) hilos"
                        }())
                        Spacer()
                        Image(systemName: "clock")
                        Text(item.formattedETA)
                    }
                    .font(.caption2)
                    .foregroundStyle(settings.mutedForeground)
                }
            }
            if let error = item.errorMessage {
                Text(error).font(.caption2).foregroundStyle(.red.opacity(0.9))
            }
        }
        .quickLookPreview($previewURL)
    }
    @ViewBuilder private var controls: some View {
        switch item.state {
        case .downloading:
            Button { manager.pause(item.id) } label: { Image(systemName: "pause.circle.fill").font(.title2) }.buttonStyle(.plain)
        case .paused, .queued, .failed:
            Button { manager.resume(item.id) } label: { Image(systemName: "play.circle.fill").font(.title2) }.buttonStyle(.plain)
        case .verifying: ProgressView()
        case .completed: Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
        }
    }
    private var iconName: String {
        switch item.state {
        case .completed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .paused: return "pause.circle"
        default: return "arrow.down.circle"
        }
    }
    private var iconColor: Color { item.state == .failed ? .red : (item.state == .completed ? .green : .cyan) }
    private var statusText: String {
        switch item.state {
        case .queued: return settings.text("En espera", "Queued")
        case .downloading: return settings.text("Descargando", "Downloading")
        case .paused: return settings.text("Pausada", "Paused")
        case .verifying: return settings.text("Verificando integridad…", "Verifying integrity…")
        case .completed: return settings.text("Completada y verificada", "Completed and verified")
        case .failed: return settings.text("Fallida", "Failed")
        }
    }
}

private struct GlassSurface: ViewModifier {
    var cornerRadius: CGFloat
    var tint: Color
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular.tint(tint), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).stroke(.white.opacity(0.12), lineWidth: 0.8))
        }
    }
}
