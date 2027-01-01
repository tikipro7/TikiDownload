import Combine
import CryptoKit
import UIKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers


@MainActor
final class AppSettings: ObservableObject {
    @Published var language: String { didSet { UserDefaults.standard.set(language, forKey: "td.language") } }
    @Published var accentName: String { didSet { UserDefaults.standard.set(accentName, forKey: "td.accent") } }
    @Published var appearance: String { didSet { UserDefaults.standard.set(appearance, forKey: "td.appearance") } }

    init() {
        language = UserDefaults.standard.string(forKey: "td.language") ?? "auto"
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
    var accentDeep: Color {
        switch accentName {
        case "purple": return Color(red: 0.42, green: 0.18, blue: 0.92)
        case "green": return Color(red: 0.02, green: 0.52, blue: 0.40)
        case "orange": return Color(red: 0.92, green: 0.32, blue: 0.10)
        case "pink": return Color(red: 0.85, green: 0.12, blue: 0.48)
        default: return Color(red: 0.05, green: 0.35, blue: 0.95)
        }
    }
    var foreground: Color { .primary }
    var mutedForeground: Color { foreground.opacity(0.58) }
    var colorScheme: ColorScheme? {
        switch appearance { case "light": return .light; case "system": return nil; default: return .dark }
    }
    var effectiveLanguage: String {
        switch language {
        case "en": return "en"
        case "es": return "es"
        default: return L10n.effectiveLanguage
        }
    }
    func text(_ spanish: String, _ english: String) -> String { effectiveLanguage == "en" ? english : spanish }
}

private struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var actualScheme
    @State private var recoverySelection: UUID?
    @State private var confirmRecovery = false
    @State private var showingFolderPicker = false
    @State private var folderPickerAlert = false
    @State private var folderPickerMessage = ""

    var body: some View {
        ZStack {
            meshBackground
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(alignment: .center, spacing: 13) {
                        Image("TikiBrand")
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                            .frame(width: 54, height: 54)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.28), lineWidth: 0.8))
                            .shadow(color: settings.accent.opacity(0.35), radius: 12, y: 5)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(settings.text("Ajustes", "Settings"))
                                .font(.system(size: 31, weight: .bold, design: .rounded))
                                .tracking(-0.6)
                            HStack(spacing: 7) {
                                Text("TikiDownload").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                                Text("v2.5.15 (2515)")
                                    .font(.caption2.weight(.bold)).foregroundStyle(.white)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(LinearGradient(colors: [settings.accent, settings.accentDeep], startPoint: .leading, endPoint: .trailing), in: Capsule())
                            }
                        }
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark").font(.headline.weight(.bold))
                                .frame(width: 40, height: 40)
                                .background(.ultraThinMaterial, in: Circle())
                                .overlay(Circle().stroke(.white.opacity(0.18), lineWidth: 0.8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(settings.text("Cerrar", "Close"))
                    }

                    settingsGroup(settings.text("Idioma", "Language"), icon: "globe", color: .blue) {
                        Picker(settings.text("Idioma", "Language"), selection: $settings.language) {
                            Text(settings.text("Automático", "Automatic")).tag("auto")
                            Text("English").tag("en")
                            Text("Español").tag("es")
                        }.pickerStyle(.segmented)
                    }

                    settingsGroup(settings.text("Color de la app", "App color"), icon: "paintpalette.fill", color: .pink) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 58))], spacing: 14) {
                            colorChoice("blue", title: settings.text("Azul", "Blue"), color: Color(red: 0.18, green: 0.72, blue: 1))
                            colorChoice("purple", title: settings.text("Morado", "Purple"), color: .purple)
                            colorChoice("green", title: settings.text("Verde", "Green"), color: .green)
                            colorChoice("orange", title: settings.text("Naranja", "Orange"), color: .orange)
                            colorChoice("pink", title: settings.text("Rosa", "Pink"), color: .pink)
                        }
                    }

                    settingsGroup(settings.text("Apariencia", "Appearance"), icon: "circle.lefthalf.filled", color: .indigo) {
                        Picker(settings.text("Modo", "Mode"), selection: $settings.appearance) {
                            Text(settings.text("Oscuro", "Dark")).tag("dark")
                            Text(settings.text("Claro", "Light")).tag("light")
                            Text(settings.text("Automático", "System")).tag("system")
                        }.pickerStyle(.segmented)
                    }

                    settingsGroup(settings.text("Motor de descargas", "Download engine"), icon: "bolt.fill", color: .orange) {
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
                            Text("16").tag("16")
                        }
                        .pickerStyle(.segmented)
                        Text(settings.text(
                            "Smart Turbo: arranca hasta con 16, compara velocidad sostenida y reduce conexiones sin cancelar las sanas. Respeta Retry-After.",
                            "Smart Turbo: starts with up to 16, compares sustained speed and reduces connections without cancelling healthy tasks. Respects Retry-After."
                        ))
                        .font(.footnote).foregroundStyle(.secondary)
                        HStack {
                            Label(settings.text("Configuración", "Configuration"), systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            Text(manager.connectionModeLabel).foregroundStyle(.secondary)
                        }
                    }

                    settingsGroup(settings.text("Carpeta de descargas", "Download folder"), icon: "folder.fill", color: Color(red: 0.95, green: 0.72, blue: 0.12)) {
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

                    settingsGroup(settings.text("Caché de TikiDownload", "TikiDownload cache"), icon: "internaldrive.fill", color: .teal) {
                        TikiCacheCleanerView()
                    }

                    settingsGroup(settings.text("Rendimiento", "Performance"), icon: "speedometer", color: .green) {
                        PerformancePanel(monitor: manager.performance)
                    }

                    settingsGroup(settings.text("Centro de recuperación", "Recovery center"), icon: "wrench.and.screwdriver.fill", color: .red) {
                        Button(settings.text("Analizar archivos temporales", "Scan temporary files")) { manager.scanRecovery() }
                            .buttonStyle(.bordered)
                        ForEach(manager.recoveryReadyIDs, id: \.self) { id in
                            Button(settings.text("Recuperar: ", "Recover: ") + (manager.items.first(where: { $0.id == id })?.fileName ?? id.uuidString)) {
                                recoverySelection = id
                                confirmRecovery = true
                            }.buttonStyle(.borderedProminent)
                        }
                        ForEach(manager.items.filter { $0.state == .verifying }) { item in
                            VStack(alignment: .leading) {
                                Text(item.fileName).font(.caption)
                                ProgressView(value: item.progress)
                                Text(settings.text("Ensamblando: ", "Assembling: ") + "\(Int(item.progress * 100))% · \(item.formattedSpeed) · \(item.formattedETA)").font(.caption)
                            }
                        }
                        if !manager.recoveryReport.isEmpty {
                            ShareLink(item: manager.recoveryReport) { Label(settings.text("Exportar diagnóstico", "Export diagnostics"), systemImage: "square.and.arrow.up") }
                            Text(manager.recoveryReport).font(.caption2.monospaced()).textSelection(.enabled)
                        }
                    }

                    settingsGroup(settings.text("Acerca de", "About"), icon: "info.circle.fill", color: .gray) {
                        HStack {
                            Label("TikiDownload", systemImage: "arrow.down.circle")
                            Spacer()
                            Text("v2.5.15").foregroundStyle(.secondary)
                        }
                        Text(settings.text("Navegador y gestor de descargas", "Browser and download manager"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }

                    settingsGroup(settings.text("Créditos y licencias", "Credits & licenses"), icon: "doc.text.fill", color: .indigo) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("UnFox", systemImage: "archivebox.fill")
                                .font(.subheadline.weight(.semibold))
                            Text("unfox.dev")
                                .font(.caption.monospaced()).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            Text(settings.text(
                                "Referencia de nivel de extracción de archivos. Sin copiar código.",
                                "Reference for archive extraction quality. No code copied."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            Label("libarchive", systemImage: "archivebox")
                                .font(.subheadline.weight(.semibold))
                            Text(settings.text(
                                "Licencia estilo BSD. El texto completo va incluido en la app como libarchive-LICENSE.txt.",
                                "BSD-style license. The full text is included in the app as libarchive-LICENSE.txt."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Divider()
                        VStack(alignment: .leading, spacing: 6) {
                            Label(settings.text("Bibliotecas de compresión", "Compression libraries"),
                                  systemImage: "shippingbox.fill")
                                .font(.subheadline.weight(.semibold))
                            Text("liblzma / XZ · zstd · lz4 · bzip2")
                                .font(.caption.monospaced()).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            Text(settings.text(
                                "Usadas por el motor de extracción de archivos comprimidos.",
                                "Used by the archive extraction engine."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(20)
            }
        }
        .alert(settings.text("Recuperar segmentos locales", "Recover local segments"), isPresented: $confirmRecovery) {
            Button(settings.text("Cancelar", "Cancel"), role: .cancel) { }
            Button(settings.text("Ensamblar", "Assemble")) { if let id = recoverySelection { manager.recoverFromDisk(id) } }
        } message: {
            Text(settings.text("Se comprobaron UUID, orden y tamaños. Sin ETag registrado no se puede confirmar la identidad remota. Comprueba el archivo resultante antes de usarlo.", "UUID, order and sizes were checked. Without a recorded ETag, remote identity cannot be confirmed. Verify the resulting file before using it."))
        }
        .tint(settings.accent)
        .preferredColorScheme(settings.colorScheme)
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

    private var meshBackground: some View {
        ZStack {
            LinearGradient(colors: actualScheme == .light
                           ? [Color(red: 0.94, green: 0.96, blue: 1.0), Color(red: 0.87, green: 0.91, blue: 0.99)]
                           : [Color(red: 0.012, green: 0.020, blue: 0.045), Color(red: 0.030, green: 0.050, blue: 0.100)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [settings.accent.opacity(actualScheme == .light ? 0.30 : 0.44), .clear],
                           center: .topTrailing, startRadius: 5, endRadius: 470)
            RadialGradient(colors: [settings.accentDeep.opacity(actualScheme == .light ? 0.18 : 0.36), .clear],
                           center: .bottomLeading, startRadius: 0, endRadius: 490)
            RadialGradient(colors: [Color(red: 0.85, green: 0.35, blue: 0.95).opacity(actualScheme == .light ? 0.10 : 0.16), .clear],
                           center: UnitPoint(x: 0.12, y: 0.38), startRadius: 0, endRadius: 390)
            RadialGradient(colors: [Color(red: 0.10, green: 0.85, blue: 0.90).opacity(actualScheme == .light ? 0.08 : 0.13), .clear],
                           center: UnitPoint(x: 0.88, y: 0.66), startRadius: 0, endRadius: 360)
        }
        .ignoresSafeArea()
    }

    private func settingsGroup<Content: View>(_ title: String, icon: String, color: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 29, height: 29)
                    .background(color.gradient, in: Circle())
                    .shadow(color: color.opacity(0.40), radius: 6, y: 3)
                Text(title).font(.subheadline.weight(.bold))
                Spacer()
            }
            VStack(alignment: .leading, spacing: 12, content: content)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(GlassSurface(cornerRadius: 24, tint: settings.accent.opacity(0.07)))
        }
    }

    private func colorChoice(_ id: String, title: String, color: Color) -> some View {
        Button { settings.accentName = id } label: {
            VStack(spacing: 7) {
                Circle().fill(color.gradient).frame(width: 40, height: 40)
                    .shadow(color: color.opacity(0.45), radius: 8, y: 4)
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
    @StateObject private var archives = ArchiveCenter()
    @StateObject private var torrents = TorrentCenter()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var actualScheme
    @State private var section = 1
    @State private var downloadFilter = "all"
    @StateObject private var uploads = BuzzUploads.shared

    private var accent: Color { settings.accent }
    private var sectionSubtitle: String {
        switch section {
        case 0: return settings.text("Navega y descarga desde la web", "Browse and download from the web")
        case 1: return settings.text("Tu centro de descargas", "Your download center")
        case 2: return settings.text("Archivos comprimidos y ensamblado", "Archives and file assembly")
        case 3: return settings.text("Transferencias BitTorrent", "BitTorrent transfers")
        default: return settings.text("Comparte archivos en la nube", "Share files in the cloud")
        }
    }

    private var sectionTitle: String {
        switch section {
        case 0: return settings.text("Navegador", "Browser")
        case 1: return settings.text("Descargas", "Downloads")
        case 2: return settings.text("Archivos", "Files")
        case 3: return "Torrent"
        default: return settings.text("Subidas", "Uploads")
        }
    }

    var body: some View {
        ZStack {
            background
            VStack(spacing: 12) {
                header
                Group {
                    if section == 0 {
                        BrowserView(store: browser)
                    } else if section == 2 {
                        ArchiveView(center: archives)
                    } else if section == 3 {
                        TorrentView(center: torrents)
                    } else if section == 4 {
                        BuzzUploadView(uploads: uploads)
                    } else {
                        downloadsPanel
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                sectionPicker
            }
            .padding(.top, 9)
            .padding(.bottom, 7)
        }
        .preferredColorScheme(settings.colorScheme)
        .sheet(isPresented: $showingSettings) {
            SettingsView().environmentObject(settings).environmentObject(manager)
        }
        .sheet(isPresented: $showingDownloadsFolder) {
            DownloadsFolderView().environmentObject(manager).environmentObject(settings)
        }
        .alert(settings.text("Aviso", "Notice"), isPresented: Binding(
            get: { manager.lastMessage != nil },
            set: { if !$0 { manager.lastMessage = nil } }
        )) {
            Button("OK") { manager.lastMessage = nil }
        } message: { Text(manager.lastMessage ?? "") }
        .alert(settings.text("Posible duplicado", "Possible duplicate"), isPresented: Binding(
            get: { manager.duplicatePrompt != nil },
            set: { if !$0 { manager.cancelDuplicateDownload() } }
        )) {
            Button(settings.text("Descargar de todos modos", "Download anyway")) { manager.confirmDuplicateDownload() }
            Button(settings.text("Cancelar", "Cancel"), role: .cancel) { manager.cancelDuplicateDownload() }
        } message: { Text(manager.duplicatePrompt?.message ?? "") }
        .onAppear {
            manager.ensureDownloadsFolder()
            torrents.launch()
            browser.onDownload = { url, cookies, referer, userAgent in
                manager.addDownload(url: url, cookies: cookies, referer: referer, userAgent: userAgent)
                section = 1
            }
        }
        .onOpenURL { url in
            if url.isFileURL && url.pathExtension.lowercased() == "torrent" {
                section = 3
                torrents.importFiles([url])
            } else if url.scheme?.lowercased() == "magnet" {
                section = 3
                torrents.addMagnet(url.absoluteString)
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active { torrents.checkpoint() }
        }
        .onReceive(manager.$items.removeDuplicates(by: { lhs, rhs in
            lhs.map { $0.id.uuidString + $0.state.rawValue } == rhs.map { $0.id.uuidString + $0.state.rawValue }
        })) { items in
            archives.observe(items, folder: manager.destinationFolderURL,
                             idle: !items.contains { $0.state == .downloading || $0.state == .verifying || $0.state == .queued })
        }
        .tint(accent)
    }

    private var background: some View {
        ZStack {
            LinearGradient(colors: actualScheme == .light
                           ? [Color(red: 0.94, green: 0.96, blue: 1.0), Color(red: 0.86, green: 0.91, blue: 0.99)]
                           : [Color(red: 0.012, green: 0.020, blue: 0.045), Color(red: 0.032, green: 0.052, blue: 0.105)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [accent.opacity(actualScheme == .light ? 0.32 : 0.46), .clear],
                           center: .topTrailing, startRadius: 5, endRadius: 480)
            RadialGradient(colors: [settings.accentDeep.opacity(actualScheme == .light ? 0.20 : 0.38), .clear],
                           center: .bottomLeading, startRadius: 0, endRadius: 500)
            RadialGradient(colors: [Color(red: 0.85, green: 0.35, blue: 0.95).opacity(actualScheme == .light ? 0.11 : 0.17), .clear],
                           center: UnitPoint(x: 0.10, y: 0.36), startRadius: 0, endRadius: 400)
            RadialGradient(colors: [Color(red: 0.10, green: 0.85, blue: 0.90).opacity(actualScheme == .light ? 0.09 : 0.14), .clear],
                           center: UnitPoint(x: 0.90, y: 0.64), startRadius: 0, endRadius: 370)
            RadialGradient(colors: [Color.white.opacity(actualScheme == .light ? 0.55 : 0.07), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 320)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                Image("TikiBrand")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.28), lineWidth: 0.7))
                    .shadow(color: accent.opacity(0.32), radius: 10, y: 4)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("TikiDownload")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .tracking(-0.3)
                    Text(settings.text("Descargador y navegador", "Downloader and browser"))
                        .font(.caption2)
                        .foregroundStyle(settings.mutedForeground)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if section == 1 {
                    HStack(spacing: 5) {
                        Circle().fill(manager.activeCount > 0 ? Color.green : settings.mutedForeground.opacity(0.6)).frame(width: 6, height: 6)
                        Text(manager.activeCount > 0 ? settings.text("En marcha", "Running") : settings.text("Listo", "Ready"))
                            .font(.caption2.weight(.semibold))
                    }
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 0.7))
                }
                Button { showingSettings = true } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(settings.foreground)
                        .frame(width: 40, height: 40)
                        .modifier(GlassSurface(cornerRadius: 20, tint: accent.opacity(0.16)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(settings.text("Ajustes", "Settings"))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(sectionTitle)
                    .font(.system(size: 33, weight: .bold, design: .rounded))
                    .tracking(-0.8)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(sectionSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(settings.mutedForeground)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 18)
    }

    private var sectionPicker: some View {
        HStack(spacing: 2) {
            sectionButton(settings.text("Web", "Web"), icon: "safari", value: 0)
            sectionButton(settings.text("Descargas", "Downloads"), icon: "arrow.down.circle.fill", value: 1)
            sectionButton(settings.text("Archivos", "Files"), icon: "archivebox.fill", value: 2)
            sectionButton("Torrent", icon: "network", value: 3)
            sectionButton(settings.text("Subidas", "Uploads"), icon: "cloud.arrow.up.fill", value: 4)
        }
        .padding(5)
        .modifier(GlassSurface(cornerRadius: 30, tint: accent.opacity(0.10)))
        .padding(.horizontal, 10)
    }

    private func sectionButton(_ title: String, icon: String, value: Int) -> some View {
        Button {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { section = value }
        } label: {
            VStack(spacing: 3) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: icon).font(.system(size: 17, weight: .semibold))
                    if value == 1 && manager.activeCount > 0 {
                        Text("\(manager.activeCount)")
                            .font(.system(size: 9, weight: .bold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Color.green, in: Capsule())
                            .overlay(Capsule().stroke(.white.opacity(0.45), lineWidth: 0.8))
                            .offset(x: 11, y: -7)
                    }
                }
                Text(title).font(.system(size: 9.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.62)
            }
            .foregroundStyle(section == value ? Color.white : settings.mutedForeground)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background {
                if section == value {
                    Capsule()
                        .fill(LinearGradient(colors: [accent, settings.accentDeep], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .overlay(Capsule().stroke(.white.opacity(0.35), lineWidth: 0.8))
                        .shadow(color: accent.opacity(0.45), radius: 10, y: 4)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var visibleDownloads: [DownloadItem] {
        switch downloadFilter {
        case "active": return manager.items.filter { $0.state == .downloading || $0.state == .queued || $0.state == .verifying }
        case "finished": return manager.items.filter { $0.state == .completed }
        case "attention": return manager.items.filter { $0.state == .paused || $0.state == .failed }
        default: return manager.items
        }
    }

    private var downloadsPanel: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 15) {
                SpeedHeroCard(manager: manager)

                VStack(spacing: 12) {
                    HStack(spacing: 11) {
                        Image(systemName: "link")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(LinearGradient(colors: [accent, settings.accentDeep], startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                        TextField(settings.text("Pega un enlace directo", "Paste a direct link"), text: $manager.urlText)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .onSubmit(manager.addDownload)
                            .font(.body)
                        if !manager.urlText.isEmpty {
                            Button { manager.urlText = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }.buttonStyle(.plain)
                            .accessibilityLabel(settings.text("Borrar enlace", "Clear link"))
                        }
                    }
                    Button { manager.addDownload() } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.down.circle.fill").font(.system(size: 18, weight: .semibold))
                            Text(settings.text("Descargar", "Download")).font(.headline)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(LinearGradient(colors: manager.urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                                   ? [Color.gray.opacity(0.45), Color.gray.opacity(0.32)]
                                                   : [accent, settings.accentDeep],
                                                   startPoint: .leading, endPoint: .trailing),
                                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: accent.opacity(manager.urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 0.40), radius: 10, y: 4)
                    }
                    .buttonStyle(.plain)
                    .disabled(manager.urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel(settings.text("Iniciar descarga", "Start download"))
                }
                .padding(14)
                .modifier(GlassSurface(cornerRadius: 24, tint: .white.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(accent.opacity(manager.urlText.isEmpty ? 0 : 0.45), lineWidth: 1.2))

                StoragePanel(
                    folder: manager.destinationFolderURL,
                    remaining: manager.items.filter { $0.state != .completed }.reduce(Int64(0)) { $0 + max(0, ($1.expectedBytes ?? 0) - $1.receivedBytes) },
                    extra: manager.items.filter { $0.state != .completed }.reduce(Int64(0)) { $0 + manager.assemblyExtra($1) },
                    detail: settings.text("Protección preventiva para descargas y ensamblado.", "Preventive protection for downloads and assembly.")
                )

                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(settings.text("Transferencias", "Transfers"))
                            .font(.title3.weight(.bold))
                        Text(settings.text("Tu actividad reciente", "Your recent activity"))
                            .font(.caption).foregroundStyle(settings.mutedForeground)
                    }
                    Spacer()
                    Button { manager.ensureDownloadsFolder(); showingDownloadsFolder = true } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 40, height: 40)
                            .modifier(GlassSurface(cornerRadius: 20, tint: accent.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(settings.text("Abrir carpeta", "Open folder"))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filterChip("all", settings.text("Todas", "All"), count: manager.items.count)
                        filterChip("active", settings.text("Activas", "Active"), count: manager.items.filter { $0.state == .downloading || $0.state == .queued || $0.state == .verifying }.count)
                        filterChip("finished", settings.text("Completadas", "Completed"), count: manager.items.filter { $0.state == .completed }.count)
                        filterChip("attention", settings.text("En pausa", "Paused"), count: manager.items.filter { $0.state == .paused || $0.state == .failed }.count)
                    }
                    .padding(.vertical, 2)
                }
                if visibleDownloads.isEmpty {
                    VStack(spacing: 13) {
                        ZStack {
                            Circle().stroke(accent.opacity(0.18), lineWidth: 1.5).frame(width: 104, height: 104)
                            Circle().stroke(accent.opacity(0.30), lineWidth: 1.5).frame(width: 82, height: 82)
                            Circle()
                                .fill(LinearGradient(colors: [accent, settings.accentDeep], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 62, height: 62)
                                .shadow(color: accent.opacity(0.45), radius: 14, y: 6)
                            Image(systemName: manager.items.isEmpty ? "tray.and.arrow.down.fill" : "line.3.horizontal.decrease.circle")
                                .font(.system(size: 26, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        Text(manager.items.isEmpty
                             ? settings.text("Tu próxima descarga empieza aquí", "Your next download starts here")
                             : settings.text("No hay transferencias en esta categoría", "No transfers in this category"))
                            .font(.headline)
                            .multilineTextAlignment(.center)
                        Text(manager.items.isEmpty
                             ? settings.text("Pega un enlace arriba o navega por la web para descargar.", "Paste a link above or browse the web to download.")
                             : settings.text("Prueba con otro filtro para ver tus archivos.", "Try another filter to see your files."))
                            .font(.subheadline).foregroundStyle(settings.mutedForeground)
                            .multilineTextAlignment(.center)
                        if manager.items.isEmpty {
                            HStack(spacing: 8) {
                                Label(settings.text("Enlace directo", "Direct link"), systemImage: "link")
                                Label(settings.text("Desde la web", "From the web"), systemImage: "safari")
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36).padding(.horizontal, 20)
                    .modifier(GlassSurface(cornerRadius: 26, tint: accent.opacity(0.06)))
                } else {
                    LazyVStack(spacing: 11) {
                        ForEach(visibleDownloads) { item in
                            DownloadRow(item: item)
                                .padding(14)
                                .modifier(GlassSurface(cornerRadius: 23, tint: .white.opacity(0.055)))
                                .contextMenu {
                                    Button(role: .destructive) { manager.remove(item.id) } label: {
                                        Label(settings.text("Eliminar descarga", "Remove download"), systemImage: "trash")
                                    }
                                }
                        }
                    }
                }
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill").foregroundStyle(accent)
                    Text(settings.text("Guardado en Archivos · ", "Saved in Files · ") + manager.destinationDisplayName)
                }
                .font(.caption2).foregroundStyle(settings.mutedForeground)
                .padding(.top, 2)
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            .padding(.bottom, 18)
        }
        .scrollIndicators(.hidden)
    }

    private func filterChip(_ value: String, _ title: String, count: Int) -> some View {
        Button { withAnimation(.easeInOut(duration: 0.18)) { downloadFilter = value } } label: {
            HStack(spacing: 7) {
                Text(title)
                Text("\(count)").font(.system(size: 10, weight: .bold, design: .rounded)).monospacedDigit()
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(downloadFilter == value ? Color.white.opacity(0.28) : sectionChipText(value).opacity(0.15), in: Capsule())
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(downloadFilter == value ? Color.white : settings.mutedForeground)
            .padding(.horizontal, 13).padding(.vertical, 9)
            .background {
                if downloadFilter == value {
                    Capsule()
                        .fill(LinearGradient(colors: [accent, settings.accentDeep], startPoint: .leading, endPoint: .trailing))
                        .overlay(Capsule().stroke(.white.opacity(0.35), lineWidth: 0.8))
                        .shadow(color: accent.opacity(0.40), radius: 8, y: 3)
                } else {
                    Capsule().fill(Color.white.opacity(0.05))
                        .overlay(Capsule().stroke(.white.opacity(0.10), lineWidth: 0.8))
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func sectionChipText(_ value: String) -> Color {
        value == "active" ? .green : (value == "attention" ? .orange : accent)
    }
}

private struct SpeedHeroCard: View {
    @ObservedObject var manager: DownloadManager
    @EnvironmentObject private var settings: AppSettings
    @State private var samples = Array(repeating: 0.0, count: 34)
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var speed: Double {
        manager.items.filter { $0.state == .downloading }
            .reduce(0.0) { $0 + max(0, $1.speedBytesPerSecond ?? 0) }
    }
    private var speedText: String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, speed)), countStyle: .file) + "/s"
    }
    private var active: Int { manager.activeCount }
    private var completed: Int { manager.items.filter { $0.state == .completed }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label(settings.text("VELOCIDAD TOTAL", "TOTAL SPEED"), systemImage: "waveform.path")
                    .font(.caption.weight(.bold)).tracking(1.1)
                    .foregroundStyle(.white.opacity(0.78))
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(active > 0 ? Color.green : Color.white.opacity(0.55)).frame(width: 6, height: 6)
                    Text(manager.connectionMode == "auto" ? "SMART TURBO" : manager.connectionModeLabel.uppercased())
                        .font(.system(size: 9, weight: .bold, design: .rounded)).tracking(0.7)
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(.white.opacity(0.20), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.28), lineWidth: 0.7))
            }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(speedText)
                    .font(.system(size: 41, weight: .bold, design: .rounded))
                    .tracking(-1.3).monospacedDigit().contentTransition(.numericText())
                    .foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.68)
                Spacer(minLength: 0)
                Image(systemName: active > 0 ? "arrow.down.forward.circle.fill" : "speedometer")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.white.opacity(0.92))
            }
            SpeedSparkline(samples: samples, accent: .white)
                .frame(height: 42)
                .accessibilityLabel(settings.text("Gráfica de velocidad reciente", "Recent speed graph"))
            HStack(spacing: 9) {
                speedMetric(settings.text("Activas", "Active"), value: "\(active)", icon: "arrow.down.circle.fill")
                speedMetric(settings.text("Completadas", "Completed"), value: "\(completed)", icon: "checkmark.circle.fill")
                TimelineView(.periodic(from: .now, by: 10)) { _ in
                    speedMetric(settings.text("Libre", "Free"),
                                value: StorageGuard.free(manager.destinationFolderURL).map { StorageGuard.format($0) } ?? "—",
                                icon: "internaldrive.fill")
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(17)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 27, style: .continuous)
                    .fill(LinearGradient(colors: [settings.accentDeep, settings.accent], startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle().stroke(.white.opacity(0.16), lineWidth: 1.4)
                    .frame(width: 190, height: 190)
                    .offset(x: 150, y: -105)
                Circle().stroke(.white.opacity(0.10), lineWidth: 1.4)
                    .frame(width: 260, height: 260)
                    .offset(x: 175, y: -120)
                RadialGradient(colors: [.white.opacity(0.28), .clear], center: .topTrailing, startRadius: 0, endRadius: 240)
            }
            .clipShape(RoundedRectangle(cornerRadius: 27, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: 27, style: .continuous).stroke(.white.opacity(0.32), lineWidth: 0.8))
        .shadow(color: settings.accent.opacity(0.42), radius: 18, y: 9)
        .onReceive(ticker) { _ in
            samples.append(speed)
            if samples.count > 34 { samples.removeFirst(samples.count - 34) }
        }
    }

    private func speedMetric(_ title: String, value: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.caption).foregroundStyle(.white.opacity(0.92))
            VStack(alignment: .leading, spacing: 1) {
                Text(value).font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.75)
                Text(title).font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.17), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.white.opacity(0.20), lineWidth: 0.7))
    }
}

private struct SpeedSparkline: View {
    let samples: [Double]
    let accent: Color
    var body: some View {
        GeometryReader { geometry in
            let maxValue = max(samples.max() ?? 0, 1)
            let points = samples.enumerated().map { index, value in
                CGPoint(x: geometry.size.width * CGFloat(index) / CGFloat(max(1, samples.count - 1)),
                        y: geometry.size.height * (1 - CGFloat(value / maxValue) * 0.86) - 1)
            }
            ZStack {
                Path { path in
                    guard let first = points.first, let last = points.last else { return }
                    path.move(to: CGPoint(x: first.x, y: geometry.size.height))
                    for point in points { path.addLine(to: point) }
                    path.addLine(to: CGPoint(x: last.x, y: geometry.size.height))
                    path.closeSubpath()
                }
                .fill(LinearGradient(colors: [accent.opacity(0.34), accent.opacity(0.03)], startPoint: .top, endPoint: .bottom))
                Path { path in
                    for (index, point) in points.enumerated() {
                        if index == 0 { path.move(to: point) }
                        else { path.addLine(to: point) }
                    }
                }
                .stroke(LinearGradient(colors: [accent.opacity(0.55), accent], startPoint: .leading, endPoint: .trailing),
                        style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
            }
        }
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
                                    Image(systemName: url.hasDirectoryPath ? "folder.fill" : "doc.fill")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 36, height: 36)
                                        .background((url.hasDirectoryPath ? Color(red: 0.95, green: 0.72, blue: 0.12) : settings.accent).gradient,
                                                    in: RoundedRectangle(cornerRadius: 11, style: .continuous))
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
            .listStyle(.insetGrouped)
            .navigationTitle(settings.text("Carpeta de descargas", "Downloads folder"))
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(settings.text("Cerrar", "Close")) { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { reload() } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel(settings.text("Actualizar", "Refresh"))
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
    @EnvironmentObject private var settings: AppSettings
    @State private var previewURL: URL?
    @State private var showingChecksum = false
    let item: DownloadItem

    private var accent: Color { settings.accent }
    private var activeThreads: Int { manager.activeThreadsByID[item.id] ?? 0 }
    private var targetThreads: Int { manager.targetThreadsByID[item.id] ?? max(1, activeThreads) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Capsule()
                .fill(LinearGradient(colors: [statusColor, statusColor.opacity(0.45)], startPoint: .top, endPoint: .bottom))
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 11) {
                DownloadProgressRing(progress: item.progress, state: item.state, accent: accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.fileName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 5) {
                        Circle().fill(statusColor).frame(width: 6, height: 6)
                        Text(statusText).font(.caption2.weight(.bold)).foregroundStyle(statusColor)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(statusColor.opacity(0.14), in: Capsule())
                    .overlay(Capsule().stroke(statusColor.opacity(0.28), lineWidth: 0.7))
                }
                Spacer(minLength: 4)
                controls
            }

            if item.state == .downloading || item.state == .verifying || item.state == .completed {
                VStack(spacing: 6) {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.10))
                            Capsule().fill(LinearGradient(colors: [settings.accentDeep, accent], startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(9, geometry.size.width * min(1, max(0, item.progress))))
                                .shadow(color: accent.opacity(0.45), radius: 5, y: 2)
                        }
                    }
                    .frame(height: 9)
                    HStack {
                        Text(item.formattedProgress).font(.caption2.monospacedDigit().weight(.medium))
                        Spacer()
                        Text("\(Int(item.progress * 100))%")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(LinearGradient(colors: [accent, settings.accentDeep], startPoint: .leading, endPoint: .trailing), in: Capsule())
                    }
                    .foregroundStyle(settings.mutedForeground)
                }
            }

            if item.state == .downloading {
                HStack(spacing: 7) {
                    infoPill(icon: "speedometer", text: item.formattedSpeed, tint: accent)
                    infoPill(icon: "square.stack.3d.up", text: "\(activeThreads)/\(max(1, targetThreads))", tint: activeThreads > 0 ? .green : .orange)
                    Spacer(minLength: 0)
                    Label(compactETA, systemImage: "clock")
                        .font(.caption2.weight(.medium)).foregroundStyle(settings.mutedForeground)
                        .lineLimit(1)
                }
            } else if item.state == .verifying {
                Label(settings.text("Verificando archivo y ensamblando segmentos", "Verifying file and assembling segments"), systemImage: "checkmark.shield")
                    .font(.caption2.weight(.medium)).foregroundStyle(settings.mutedForeground)
            } else if item.state == .completed, let url = manager.fileURL(for: item) {
                HStack(spacing: 14) {
                    Label(settings.text("Verificado", "Verified"), systemImage: "checkmark.seal.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(.green)
                    Spacer()
                    Button { previewURL = url } label: {
                        Label(settings.text("Abrir", "Open"), systemImage: "arrow.up.right.square")
                    }
                    .buttonStyle(.plain).foregroundStyle(accent)
                    Button { showingChecksum = true } label: {
                        Label("Checksum", systemImage: "checkmark.shield")
                    }
                    .buttonStyle(.plain).foregroundStyle(accent)
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel(settings.text("Compartir archivo", "Share file"))
                }
                .font(.caption.weight(.semibold))
            }

            if let error = item.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2).foregroundStyle(.orange).lineLimit(3)
            }
            }
        }
        .quickLookPreview($previewURL)
        .sheet(isPresented: $showingChecksum) {
            if let url = manager.fileURL(for: item) {
                ChecksumView(fileURL: url, fileName: item.fileName)
                    .environmentObject(settings)
            }
        }
    }

    private var compactETA: String {
        guard let seconds = item.estimatedSecondsRemaining else { return settings.text("Calculando ETA", "Calculating ETA") }
        if seconds >= 3600 { return "\(seconds / 3600) h \((seconds % 3600) / 60) min" }
        if seconds >= 60 { return "\(seconds / 60) min \(seconds % 60) s" }
        return "\(seconds) s"
    }

    private var statusColor: Color {
        switch item.state {
        case .downloading: return .green
        case .completed: return .green
        case .failed: return .red
        case .paused: return .orange
        case .verifying: return accent
        case .queued: return .secondary
        }
    }

    private var statusText: String {
        switch item.state {
        case .queued: return settings.text("En espera", "Queued")
        case .downloading: return settings.text("Descargando", "Downloading")
        case .paused: return settings.text("Pausada", "Paused")
        case .verifying: return settings.text("Verificando integridad…", "Verifying integrity…")
        case .completed: return settings.text("Completada y verificada", "Completed and verified")
        case .failed: return settings.text("Necesita atención", "Needs attention")
        }
    }

    private func infoPill(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).foregroundStyle(settings.foreground).lineLimit(1)
        }
        .font(.system(size: 10, weight: .semibold, design: .rounded))
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(tint.opacity(0.13), in: Capsule())
        .overlay(Capsule().stroke(tint.opacity(0.30), lineWidth: 0.7))
    }

    @ViewBuilder private var controls: some View {
        switch item.state {
        case .downloading:
            Button { manager.pause(item.id) } label: {
                Image(systemName: "pause.fill").font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white).frame(width: 38, height: 38)
                    .background(LinearGradient(colors: [accent, settings.accentDeep], startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                    .shadow(color: accent.opacity(0.45), radius: 8, y: 3)
            }.buttonStyle(.plain).accessibilityLabel(settings.text("Pausar", "Pause"))
        case .paused, .queued, .failed:
            Button { manager.resume(item.id) } label: {
                Image(systemName: "play.fill").font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white).frame(width: 38, height: 38)
                    .background(LinearGradient(colors: [accent, settings.accentDeep], startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                    .shadow(color: accent.opacity(0.45), radius: 8, y: 3)
            }.buttonStyle(.plain).accessibilityLabel(settings.text("Reanudar", "Resume"))
        case .verifying:
            ProgressView().controlSize(.small).frame(width: 38, height: 38)
        case .completed:
            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                .frame(width: 38, height: 38)
        }
    }
}

private struct DownloadProgressRing: View {
    let progress: Double
    let state: DownloadItem.State
    let accent: Color
    var body: some View {
        ZStack {
            Circle().fill(accent.opacity(0.09))
            Circle().stroke(.white.opacity(0.10), lineWidth: 5)
            Circle().trim(from: 0, to: min(1, max(0, progress)))
                .stroke(state == .completed ? Color.green : accent,
                        style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: (state == .completed ? Color.green : accent).opacity(0.45), radius: 4)
            if state == .completed {
                Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.green)
            } else if state == .failed {
                Image(systemName: "exclamationmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.red)
            } else {
                Text("\(Int(progress * 100))")
                    .font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.primary)
            }
        }
        .frame(width: 48, height: 48)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Int(progress * 100))" + L10n.t(" por ciento", " percent"))
    }
}

struct GlassSurface: ViewModifier {
    var cornerRadius: CGFloat
    var tint: Color
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous) }
    func body(content: Content) -> some View {
        glass(content)
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.36), .white.opacity(0.05), .white.opacity(0.18)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.12), radius: 9, x: 0, y: 5)
    }
    @ViewBuilder private func glass(_ content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.clear.tint(tint.opacity(0.45)), in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
                .background(tint, in: shape)
        }
    }
}


private struct PerformancePanel: View {
    @ObservedObject var monitor: PerformanceMonitor
    @EnvironmentObject private var settings: AppSettings
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(settings.text("RAM del proceso", "Process memory")).font(.caption)
            Text(PerformanceMonitor.format(monitor.current)).font(.largeTitle.monospacedDigit().bold())
            GeometryReader { geo in
                Path { path in
                    let values = monitor.graph
                    let ceiling = Double(max(values.max() ?? 1, 1))
                    for (i, value) in values.enumerated() {
                        let point = CGPoint(x: geo.size.width * CGFloat(i) / CGFloat(max(1, values.count - 1)), y: geo.size.height * (1 - CGFloat(Double(value) / ceiling)))
                        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                }.stroke(settings.accent, lineWidth: 2)
            }.frame(height: 60).accessibilityHidden(true)
            metric(settings.text("Pico de sesión", "Session peak"), PerformanceMonitor.format(monitor.peak))
            metric(settings.text("Promedio muestreado", "Sample average"), PerformanceMonitor.format(UInt64(max(0, monitor.average))))
            metric(settings.text("RAM física", "Physical RAM"), PerformanceMonitor.format(ProcessInfo.processInfo.physicalMemory))
            metric(settings.text("Margen estimado del proceso", "Estimated process headroom"), monitor.available.map { PerformanceMonitor.format($0) } ?? "—")
            metric(settings.text("Estado térmico", "Thermal state"), monitor.thermal)
            Text(settings.text("Muestreo cada segundo mientras iOS ejecuta la app. No incluye procesos WebKit separados. Los picos entre muestras pueden no registrarse.", "Samples every second while iOS runs the app. Separate WebKit processes are excluded. Peaks between samples may be missed.")).font(.caption).foregroundStyle(.secondary)
            Button(settings.text("Reiniciar estadísticas de sesión", "Reset session statistics")) { monitor.resetSession() }.buttonStyle(.bordered)
            ForEach(Array(monitor.records.prefix(10))) { record in
                Divider()
                Text(record.name).font(.caption.bold()).lineLimit(2)
                metric(settings.text("Pico durante descarga/ensamblado", "Transfer/assembly peak"), PerformanceMonitor.format(record.peak))
                metric(settings.text("Pico de ensamblado", "Assembly peak"), record.assemblyPeak > 0 ? PerformanceMonitor.format(record.assemblyPeak) : "—")
                metric(settings.text("Tiempo de ensamblado registrado", "Recorded assembly time"), String(format: "%.1f s", record.assemblySeconds))
            }
            ShareLink(item: monitor.report) { Label(settings.text("Exportar informe", "Export report"), systemImage: "square.and.arrow.up") }
            Text(settings.text("El historial mide el proceso compartido, no RAM exclusiva de cada archivo.", "History measures the shared process, not memory exclusive to each file.")).font(.caption2).foregroundStyle(.secondary)
        }
    }
    private func metric(_ label: String, _ value: String) -> some View {
        HStack { Text(label).font(.caption); Spacer(); Text(value).font(.caption.monospacedDigit().weight(.semibold)) }
    }
}


struct StoragePanel: View {
    @EnvironmentObject private var settings: AppSettings
    let folder: URL
    let remaining: Int64?
    let extra: Int64?
    let detail: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            let free = StorageGuard.free(folder)
            let critical = free.map { $0 < StorageGuard.reserve } ?? false
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 11) {
                    Image(systemName: critical ? "externaldrive.badge.exclamationmark" : "externaldrive.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background((critical ? Color.orange : settings.accent).gradient,
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: (critical ? Color.orange : settings.accent).opacity(0.40), radius: 8, y: 4)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(settings.text("Almacenamiento", "Storage"))
                            .font(.subheadline.weight(.bold))
                        Text(critical ? settings.text("Protección activa", "Protection active") : settings.text("Espacio disponible", "Available space"))
                            .font(.caption2).foregroundStyle(settings.mutedForeground)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(free.map { StorageGuard.format($0) } ?? "—")
                            .font(.system(size: 21, weight: .bold, design: .rounded)).monospacedDigit()
                        Text(settings.text("libres", "free"))
                            .font(.caption2.weight(.semibold)).foregroundStyle(settings.mutedForeground)
                    }
                }
                if remaining != nil || extra != nil {
                    HStack(spacing: 8) {
                        if let remaining {
                            storageMetric(settings.text("Pendiente", "Remaining"), value: StorageGuard.format(remaining), icon: "arrow.down.to.line")
                        }
                        if let extra {
                            storageMetric(settings.text("Ensamblado", "Assembly"), value: StorageGuard.format(extra), icon: "square.stack.3d.up")
                        }
                    }
                }
                if let free, free < StorageGuard.reserve {
                    Label(settings.text("Menos de 512 MiB libres: las descargas se protegerán.", "Less than 512 MiB free: downloads will be protected."), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                } else if let free, let remaining, let extra,
                          Double(remaining) + Double(extra) + Double(StorageGuard.reserve) > Double(free) {
                    Label(settings.text("El espacio podría no ser suficiente al finalizar.", "There may not be enough space to finish."), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                }
                Text(detail).font(.system(size: 10)).foregroundStyle(settings.mutedForeground).lineLimit(2)
            }
            .padding(14)
            .modifier(GlassSurface(cornerRadius: 22, tint: settings.accent.opacity(0.08)))
        }
    }

    private func storageMetric(_ title: String, value: String, icon: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).foregroundStyle(settings.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 9, weight: .medium)).foregroundStyle(settings.mutedForeground)
                Text(value).font(.caption2.weight(.bold)).monospacedDigit()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(settings.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(settings.accent.opacity(0.20), lineWidth: 0.7))
    }
}

// All three cloud providers read the selected original file directly; GoFile uses a bounded-memory multipart stream.
struct BuzzUpload: Codable, Identifiable {
    var id = UUID()
    var name: String
    var size: Int64
    var sent: Int64 = 0
    var state = "queued"
    var link: URL?
    var error: String?
    var speed: Double = 0
    var provider: String?
}

final class BuzzUploads: NSObject, ObservableObject, URLSessionDataDelegate, URLSessionTaskDelegate, UIDocumentPickerDelegate {
    static let shared = BuzzUploads()
    static let identifier = "com.tiki.TikiDownload.buzzuploads"
    @Published private(set) var items: [BuzzUpload] = []
    @Published var message: String?
    @Published var preparing = false
    @Published var provider = "Buzzheavier"
    @Published private(set) var selectedFiles: [URL] = []
    private var selectionLease = ArchiveScopeLease()
    private var activePicker: UIDocumentPickerViewController?
    func openImporter(account: String, parent: String, location: String, multiple: Bool = true, asCopy: Bool = false) {
        pickerStatus = L10n.t("Abriendo Archivos…", "Opening Files…")
        if let old = activePicker, old.presentingViewController != nil { pickerStatus = L10n.t("El selector ya está abierto.", "The picker is already open."); return }
        activePicker = nil
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            pickerStatus = L10n.t("No se encontró una ventana activa.", "No active window was found."); return
        }
        var presenter = root
        while let next = presenter.presentedViewController { presenter = next }
        // Direct mode opens in place; copy mode is an explicit user-selected fallback.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: asCopy)
        picker.allowsMultipleSelection = multiple
        picker.delegate = self
        activePicker = picker
        presenter.present(picker, animated: true)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard activePicker === controller else { return }
        let grant=ArchiveScopeLease()
        urls.forEach { grant.add($0) }
        activePicker=nil
        // UIKit owns picker dismissal. Do not depend on a dismissal completion
        // which may never run if the provider already dismissed its controller.
        acceptSelection(urls, grant:grant)
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard activePicker === controller else { return }
        activePicker = nil
        pickerStatus = L10n.t("Selección cancelada.", "Selection cancelled.")
    }
    func receiveImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            let grant=ArchiveScopeLease()
            urls.forEach { grant.add($0) }
            acceptSelection(urls, grant:grant)
        case .failure(let error):
            pickerStatus = L10n.t("Selector: ", "Picker: ") + error.localizedDescription
            message = pickerStatus
        }
    }
    func queueLocalFiles(_ urls:[URL], lease:ArchiveScopeLease) {
        acceptSelection(urls, grant:lease)
    }
    private func acceptSelection(_ urls:[URL],grant:ArchiveScopeLease) {
        guard !urls.isEmpty else { pickerStatus = L10n.t("No se recibieron archivos.", "No files were received."); return }
        selectionLease.retain(grant)
        for url in urls where !selectedFiles.contains(url) { selectedFiles.append(url) }
        pickerStatus = L10n.t("Recibidos: \(selectedFiles.count). Pulsa Iniciar subida.", "Received: \(selectedFiles.count). Tap Start upload.")
        NSLog("TikiUpload: picker delivered %d URLs",urls.count)
    }
    func removeSelected(_ url:URL) {
        selectedFiles.removeAll { $0 == url }
        if selectedFiles.isEmpty { selectionLease=ArchiveScopeLease() }
    }
    func startSelected(account:String,parent:String,location:String) {
        guard !preparing, !selectedFiles.isEmpty else { return }
        let files=selectedFiles, grant=selectionLease
        selectedFiles=[]; selectionLease=ArchiveScopeLease()
        add(files,account:account,parent:parent,location:location,sourceLease:grant)
    }
    @Published var pickerStatus = L10n.t("Selecciona un archivo para comenzar.", "Select a file to get started.")
    private var dropDriveJobs: [UUID: Task<Void, Never>] = [:]
    private var dropDriveSamples: [UUID: (Date, Int64)] = [:]
    // Direct uploads retain the original security-scoped URL instead of staging a full copy.
    private var directSourceURLs: [UUID: URL] = [:]
    private var directFolderLeases:[UUID:ArchiveScopeLease]=[:]
    private var directScopedAccess: Set<UUID> = []
    private var directStreams: [Int: TikiMultipartPump] = [:]
    private var directPumpGenerations: [Int: UUID] = [:]
    private var directBodyErrors: [Int: Error] = [:]
    private var directStreamBodies: [Int: TikiGoFileMultipartBody] = [:]
    private var directPayloadOffsets: [Int: Int64] = [:]
    private var directCoordinationSemaphores: [Int: DispatchSemaphore] = [:]
    private var responses: [String: Data] = [:]
    private var samples: [String: (Date, Int64)] = [:]
    var backgroundCompletion: (() -> Void)?
    private let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("BuzzUploads", isDirectory: true)
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        c.sessionSendsLaunchEvents = true
        c.isDiscretionary = false
        c.timeoutIntervalForResource = 7 * 24 * 3600
        return URLSession(configuration: c, delegate: self, delegateQueue: .main)
    }()
    private lazy var directSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 90
        c.timeoutIntervalForResource = 7 * 24 * 3600
        return URLSession(configuration: c, delegate: self, delegateQueue: .main)
    }()
    override private init() {
        super.init()
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Remove only abandoned DropDrive segment caches from a prior process.
        try? FileManager.default.removeItem(at: dropDriveCacheRoot)
        var folder = root
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        if let data = try? Data(contentsOf: root.appendingPathComponent("history.json")), let saved = try? JSONDecoder().decode([BuzzUpload].self, from: data) { items = saved }
    }
    func connect() {
        session.getAllTasks { backgroundTasks in
            self.directSession.getAllTasks { directTasks in
                DispatchQueue.main.async {
                    let ids = Set((backgroundTasks + directTasks).compactMap { $0.taskDescription })
                    for i in self.items.indices where ["queued", "uploading"].contains(self.items[i].state) &&
                        !ids.contains(self.items[i].id.uuidString) && self.dropDriveJobs[self.items[i].id] == nil {
                        if self.items[i].provider == "DropDrive" {
                            try? FileManager.default.removeItem(at: self.dropDrivePartDirectory(self.items[i].id))
                        }
                        self.items[i].state = "failed"
                        self.items[i].error = L10n.t("La subida directa se interrumpió al cerrar la app. Vuelve a seleccionar el archivo para reintentar.", "The direct upload was interrupted when the app closed. Select the file again to retry.")
                    }
                    self.save()
                }
            }
        }
    }
    @discardableResult
    private func save() -> Bool {
        do {
            try JSONEncoder().encode(items).write(to: root.appendingPathComponent("history.json"), options: .atomic)
            return true
        } catch { message = error.localizedDescription; return false }
    }
    private func staged(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }
    private var dropDriveCacheRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TikiDownloadDropDriveParts", isDirectory: true)
    }
    private func dropDrivePartDirectory(_ id: UUID) -> URL {
        dropDriveCacheRoot.appendingPathComponent(id.uuidString, isDirectory: true)
    }
    func add(_ urls: [URL], account: String, parent: String, location: String, sourceLease:ArchiveScopeLease?=nil) {
        if provider == "DropDrive" && !Self.validDropDriveToken(account) {
            message = L10n.t("Ingresa tu token de cuenta DropDrive de 16 caracteres.", "Enter your 16-character DropDrive account token."); return
        }
        guard !preparing else { pickerStatus = L10n.t("Ya se está preparando otro archivo.", "Another file is already being prepared."); return }
        preparing = true; message = nil
        pickerStatus = L10n.t("Comprobando archivos para subida directa…", "Checking files for direct upload…")
        let provider = self.provider
        let sources = urls.map { ($0, $0.startAccessingSecurityScopedResource()) }
        DispatchQueue.global(qos: .utility).async {
            for (url, access) in sources {
                var keepSecurityScope = false
                defer { if access && !keepSecurityScope { url.stopAccessingSecurityScopedResource() } }
                do {
                    var coordinationError: NSError?
                    var fileError: Error?
                    var size: Int64 = 0
                    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readableURL in
                        do {
                            let values = try readableURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                            guard values.isRegularFile == true, let bytes = values.fileSize, bytes > 0 else {
                                throw NSError(domain: "BuzzUpload", code: 2, userInfo: [NSLocalizedDescriptionKey: L10n.t("Selecciona un archivo normal y no vacío.", "Select a regular, non-empty file.")])
                            }
                            size = Int64(bytes)
                        } catch { fileError = error }
                    }
                    if let error = coordinationError { throw error }
                    if let error = fileError { throw error }
                    let id = UUID()
                    let fileSize = size
                    DispatchQueue.main.async {
                        self.items.insert(BuzzUpload(id: id, name: url.lastPathComponent, size: fileSize, provider: provider), at: 0)
                        self.directSourceURLs[id] = url
                        self.directFolderLeases[id] = sourceLease
                        if access { self.directScopedAccess.insert(id) }
                        self.start(id, account: account, parent: parent, location: location)
                    }
                    keepSecurityScope = true
                } catch {
                    DispatchQueue.main.async { self.message = url.lastPathComponent + ": " + error.localizedDescription }
                }
            }
            DispatchQueue.main.async {
                self.preparing = false
                self.pickerStatus = self.message ?? L10n.t("Subida iniciada desde el archivo seleccionado. Mantén la app abierta.", "Upload started from the selected file. Keep the app open.")
            }
        }
    }
    func start(_ id: UUID, account: String, parent: String, location: String) {
        guard let i = items.firstIndex(where: { $0.id == id }), ["queued", "failed", "cancelled"].contains(items[i].state) else { return }
        if items[i].provider == "DropDrive" {
            guard directSourceURLs[id] != nil || FileManager.default.fileExists(atPath: staged(id).path) else {
                message = L10n.t("No se conserva el acceso al archivo original. Vuelve a seleccionarlo para iniciar una nueva subida.", "Access to the original file is no longer available. Select it again to start a new upload."); return
            }
            startDropDrive(id, account: account)
            return
        }
        if let source = directSourceURLs[id] {
            if !directScopedAccess.contains(id), source.startAccessingSecurityScopedResource() {
                directScopedAccess.insert(id)
            }
            switch items[i].provider ?? "Buzzheavier" {
            case "GoFile": startGoFileDirect(id, source: source)
            default: startBuzzDirect(id, account: account, parent: parent, location: location, source: source)
            }
            return
        }
        guard FileManager.default.fileExists(atPath: staged(id).path) else { message = L10n.t("Archivo temporal no disponible. Vuelve a seleccionar el archivo original.", "Temporary file unavailable. Select the original file again."); return }
        if items[i].provider == "GoFile" {
            let name = items[i].name
            let source = staged(id)
            let body = root.appendingPathComponent(id.uuidString + ".multipart")
            let boundary = "Tiki-" + UUID().uuidString
            items[i].state = "queued"; save()
            DispatchQueue.global(qos: .utility).async {
                do {
                    let free = try self.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
                    let size = (try source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    guard free > Int64(size) + 512 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
                    try? FileManager.default.removeItem(at: body)
                    guard FileManager.default.createFile(atPath: body.path, contents: nil) else { throw URLError(.cannotCreateFile) }
                    let output = try FileHandle(forWritingTo: body); defer { try? output.close() }
                    let input = try FileHandle(forReadingFrom: source); defer { try? input.close() }
                    let safe = name.replacingOccurrences(of: "\r", with: "_").replacingOccurrences(of: "\n", with: "_").replacingOccurrences(of: "\"", with: "_").replacingOccurrences(of: "\\", with: "_")
                    try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safe)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
                    while let data = try input.read(upToCount: 1024*1024), !data.isEmpty { try output.write(contentsOf: data) }
                    try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8)); try output.synchronize()
                    DispatchQueue.main.async {
                        guard let j = self.items.firstIndex(where: { $0.id == id }) else { return }
                        var request = URLRequest(url: URL(string: "https://upload.gofile.io/uploadfile")!)
                        request.httpMethod = "POST"; request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
                        let task = self.session.uploadTask(with: request, fromFile: body); task.taskDescription = id.uuidString
                        self.items[j].state = "uploading"; self.items[j].sent = 0; self.items[j].error = nil; self.save(); task.resume()
                    }
                } catch { try? FileManager.default.removeItem(at: body); DispatchQueue.main.async { if let j = self.items.firstIndex(where: { $0.id == id }) { self.items[j].state = "failed"; self.items[j].error = error.localizedDescription; self.save() } } }
            }
            return
        }
        var c = URLComponents(); c.scheme = "https"; c.host = "w.buzzheavier.com"
        var allowed = CharacterSet.urlPathAllowed; allowed.remove(charactersIn: "/%?#")
        guard let name = items[i].name.addingPercentEncoding(withAllowedCharacters: allowed), items[i].name.count <= 500 else { message = L10n.t("Nombre inválido.", "Invalid name."); return }
        let token = account.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = parent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.isEmpty || (!folder.isEmpty && folder.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil) else { message = L10n.t("Indica el ID de carpeta de tu cuenta.", "Enter your account folder ID."); return }
        c.percentEncodedPath = (token.isEmpty ? "/" : "/\(folder)/") + name
        if !location.isEmpty { c.queryItems = [URLQueryItem(name: "locationId", value: location)] }
        guard let url = c.url else { return }
        var r = URLRequest(url: url); r.httpMethod = "PUT"; r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty { r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let task = session.uploadTask(with: r, fromFile: staged(id)); task.taskDescription = id.uuidString
        items[i].state = "uploading"; items[i].sent = 0; items[i].speed = 0; items[i].error = nil; save(); task.resume()
    }
    private func startBuzzDirect(_ id: UUID, account: String, parent: String, location: String, source: URL) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var c = URLComponents(); c.scheme = "https"; c.host = "w.buzzheavier.com"
        var allowed = CharacterSet.urlPathAllowed; allowed.remove(charactersIn: "/%?#")
        guard let name = items[i].name.addingPercentEncoding(withAllowedCharacters: allowed), items[i].name.count <= 500 else {
            items[i].state = "failed"; items[i].error = L10n.t("Nombre de archivo inválido.", "Invalid file name."); releaseDirectSourceAccess(id, discardURL: false); save(); return
        }
        let token = account.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = parent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.isEmpty || (!folder.isEmpty && folder.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil) else {
            items[i].state = "failed"; items[i].error = L10n.t("Indica el ID de carpeta de tu cuenta.", "Enter your account folder ID."); releaseDirectSourceAccess(id, discardURL: false); save(); return
        }
        c.percentEncodedPath = (token.isEmpty ? "/" : "/\(folder)/") + name
        if !location.isEmpty { c.queryItems = [URLQueryItem(name: "locationId", value: location)] }
        guard let url = c.url else { items[i].state = "failed"; items[i].error = L10n.t("No se pudo construir la dirección de Buzzheavier.", "Could not build the Buzzheavier address."); releaseDirectSourceAccess(id, discardURL: false); save(); return }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        items[i].state = "uploading"; items[i].sent = 0; items[i].speed = 0; items[i].error = nil; items[i].link = nil
        save()

        // Keep the File Provider coordination active for the entire network read.
        DispatchQueue.global(qos: .utility).async {
            var coordinationError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { readableURL in
                let finished = DispatchSemaphore(value: 0)
                DispatchQueue.main.sync {
                    guard self.items.contains(where: { $0.id == id && $0.state == "uploading" }) else { finished.signal(); return }
                    let task = self.directSession.uploadTask(with: request, fromFile: readableURL)
                    task.taskDescription = id.uuidString
                    self.directCoordinationSemaphores[task.taskIdentifier] = finished
                    self.directPayloadOffsets[task.taskIdentifier] = 0
                    task.resume()
                }
                finished.wait()
            }
            if let coordinationError {
                DispatchQueue.main.async {
                    if let j = self.items.firstIndex(where: { $0.id == id && $0.state == "uploading" }) {
                        self.items[j].state = "failed"; self.items[j].error = coordinationError.localizedDescription
                        self.releaseDirectSourceAccess(id, discardURL: false); self.save()
                    }
                }
            }
        }
    }

    private func startGoFileDirect(_ id: UUID, source: URL) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let name = items[i].name
        let size = items[i].size
        let boundary = "Tiki-" + UUID().uuidString
        items[i].state = "uploading"; items[i].sent = 0; items[i].speed = 0; items[i].error = nil; items[i].link = nil
        save()

        // Coordinate the original provider file until URLSession finishes reading the streamed body.
        DispatchQueue.global(qos: .utility).async {
            var coordinationError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { readableURL in
                let finished = DispatchSemaphore(value: 0)
                DispatchQueue.main.sync {
                    guard self.items.contains(where: { $0.id == id && $0.state == "uploading" }) else { finished.signal(); return }
                    guard let body = TikiGoFileMultipartBody(fileURL: readableURL, fileName: name, fileSize: size, boundary: boundary) else {
                        if let j = self.items.firstIndex(where: { $0.id == id }) {
                            self.items[j].state = "failed"; self.items[j].error = L10n.t("No se pudo abrir el archivo original para transmitirlo.", "Could not open the original file for streaming.")
                            self.releaseDirectSourceAccess(id, discardURL: false); self.save()
                        }
                        finished.signal(); return
                    }
                    var request = URLRequest(url: URL(string: "https://upload.gofile.io/uploadfile")!)
                    request.httpMethod = "POST"
                    request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
                    request.setValue("application/json", forHTTPHeaderField: "Accept")
                    request.setValue(String(body.contentLength), forHTTPHeaderField: "Content-Length")
                    let task = self.directSession.uploadTask(withStreamedRequest: request)
                    task.taskDescription = id.uuidString
                    self.directStreamBodies[task.taskIdentifier] = body
                    self.directPayloadOffsets[task.taskIdentifier] = Int64(body.prefix.count)
                    self.directCoordinationSemaphores[task.taskIdentifier] = finished
                    task.resume()
                }
                finished.wait()
            }
            if let coordinationError {
                DispatchQueue.main.async {
                    if let j = self.items.firstIndex(where: { $0.id == id && $0.state == "uploading" }) {
                        self.items[j].state = "failed"; self.items[j].error = coordinationError.localizedDescription
                        self.releaseDirectSourceAccess(id, discardURL: false); self.save()
                    }
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, needNewBodyStream completionHandler: @escaping (InputStream?) -> Void) {
        guard session === directSession, let body = directStreamBodies[task.taskIdentifier] else {
            completionHandler(nil); return
        }
        let key = task.taskIdentifier
        directStreams[key]?.cancel()
        let generation = UUID()
        directPumpGenerations[key] = generation
        guard let pump = body.makePump(onFailure: { [weak self, weak task] error in
            DispatchQueue.main.async {
                guard let self, self.directPumpGenerations[key] == generation else { return }
                self.directBodyErrors[key] = error
                task?.cancel()
            }
        }) else { completionHandler(nil); return }
        directStreams[key] = pump
        completionHandler(pump.input)
    }

    static func validDropDriveToken(_ value: String) -> Bool {
        let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.count == 16 && token.utf8.count == 16 && !token.contains(where: { $0.isWhitespace || $0.isNewline })
    }

    func canRetryDirectUpload(_ id: UUID) -> Bool {
        directSourceURLs[id] != nil || FileManager.default.fileExists(atPath: staged(id).path)
    }

    private func releaseDirectSourceAccess(_ id: UUID, discardURL: Bool) {
        if directScopedAccess.remove(id) != nil, let url = directSourceURLs[id] {
            url.stopAccessingSecurityScopedResource()
        }
        if discardURL { directSourceURLs[id] = nil; directFolderLeases[id] = nil }
    }

    private func startDropDrive(_ id: UUID, account: String) {
        guard let i = items.firstIndex(where: { $0.id == id }), dropDriveJobs[id] == nil else { return }
        let token = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validDropDriveToken(token) else {
            items[i].state = "failed"; items[i].error = L10n.t("Ingresa tu token de cuenta DropDrive de 16 caracteres.", "Enter your 16-character DropDrive account token.")
            releaseDirectSourceAccess(id, discardURL: false)
            save(); return
        }
        let source = directSourceURLs[id] ?? staged(id)
        if directSourceURLs[id] != nil && !directScopedAccess.contains(id) {
            if source.startAccessingSecurityScopedResource() { directScopedAccess.insert(id) }
        }
        let name = items[i].name
        let size = items[i].size
        items[i].state = "uploading"; items[i].sent = 0; items[i].speed = 0
        items[i].error = nil; items[i].link = nil; save()
        dropDriveSamples[id] = (Date(), 0)
        dropDriveJobs[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            let partsDirectory = self.dropDrivePartDirectory(id)
            try? FileManager.default.removeItem(at: partsDirectory)
            try? FileManager.default.createDirectory(at: partsDirectory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: partsDirectory) }
            let client = DropDriveUploadClient(temporaryDirectory: partsDirectory)
            do {
                let link = try await client.upload(source: source, name: name, size: size, token: token) { [weak self] bytes in
                    DispatchQueue.main.async {
                        guard let self, self.dropDriveJobs[id] != nil,
                              let j = self.items.firstIndex(where: { $0.id == id && $0.state == "uploading" }) else { return }
                        let now = Date()
                        let old = self.dropDriveSamples[id] ?? (now, bytes)
                        self.items[j].sent = min(size, max(0, bytes))
                        if bytes < old.1 {
                            self.items[j].speed = 0; self.dropDriveSamples[id] = (now, bytes)
                        } else if now.timeIntervalSince(old.0) >= 1 {
                            self.items[j].speed = Double(bytes - old.1) / now.timeIntervalSince(old.0)
                            self.dropDriveSamples[id] = (now, bytes)
                        }
                    }
                }
                if let j = self.items.firstIndex(where: { $0.id == id }) {
                    self.items[j].state = "completed"; self.items[j].link = link
                    self.items[j].sent = size; self.items[j].speed = 0
                    if self.save() {
                        if self.directSourceURLs[id] == nil { try? FileManager.default.removeItem(at: source) }
                    }
                }
                self.releaseDirectSourceAccess(id, discardURL: true)
            } catch {
                if let j = self.items.firstIndex(where: { $0.id == id }) {
                    let cancelled = Task.isCancelled || (error as NSError).code == NSURLErrorCancelled
                    self.items[j].state = cancelled ? "cancelled" : "failed"
                    self.items[j].speed = 0
                    self.items[j].error = cancelled ? L10n.t("Subida cancelada. El archivo original no se modificó; puedes reintentar mientras siga accesible.", "Upload cancelled. The original file was not modified; you can retry while it remains accessible.") :
                        (error as? DropDriveError)?.errorDescription ?? L10n.t("DropDrive: transferencia interrumpida. Reintenta desde cero.", "DropDrive: transfer interrupted. Retry from scratch.")
                    self.save()
                }
                self.releaseDirectSourceAccess(id, discardURL: false)
            }
            self.dropDriveJobs[id] = nil
            self.dropDriveSamples[id] = nil
        }
    }

    func cancel(_ id: UUID) {
        if let job = dropDriveJobs[id] { job.cancel(); return }
        session.getAllTasks { tasks in tasks.filter { $0.taskDescription == id.uuidString }.forEach { $0.cancel() } }
        directSession.getAllTasks { tasks in tasks.filter { $0.taskDescription == id.uuidString }.forEach { $0.cancel() } }
    }
    func remove(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }), !["queued", "uploading"].contains(items[i].state) else { return }
        releaseDirectSourceAccess(id, discardURL: true)
        try? FileManager.default.removeItem(at: staged(id))
        try? FileManager.default.removeItem(at: dropDrivePartDirectory(id))
        items.remove(at: i); save()
    }
    private func taskKey(_ session: URLSession, _ task: URLSessionTask) -> String {
        (session === directSession ? "direct" : "background") + "-\(task.taskIdentifier)"
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let i = items.firstIndex(where: { $0.id.uuidString == task.taskDescription }) else { return }
        let key = taskKey(session, task)
        let offset = session === directSession ? (directPayloadOffsets[task.taskIdentifier] ?? 0) : 0
        let payloadSent = max(0, totalBytesSent - offset)
        let displayedSent = min(items[i].size, max(items[i].sent, payloadSent))
        let now = Date(); let old = samples[key] ?? (now, displayedSent)
        items[i].sent = displayedSent
        if now.timeIntervalSince(old.0) >= 1 {
            items[i].speed = Double(max(0, displayedSent - old.1)) / now.timeIntervalSince(old.0)
            samples[key] = (now, displayedSent)
        } else if samples[key] == nil { samples[key] = old }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let key = taskKey(session, dataTask)
        if (responses[key]?.count ?? 0) + data.count <= 1024 * 1024 { responses[key, default: Data()].append(data) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let key = taskKey(session, task)
        let data = responses.removeValue(forKey: key) ?? Data()
        samples.removeValue(forKey: key)
        let producerError = session === directSession ? directBodyErrors.removeValue(forKey: task.taskIdentifier) : nil
        let error = producerError ?? error
        if session === directSession {
            directPumpGenerations[task.taskIdentifier] = nil
            directStreams.removeValue(forKey: task.taskIdentifier)?.cancel()
            directStreamBodies[task.taskIdentifier] = nil
            directPayloadOffsets[task.taskIdentifier] = nil
            directCoordinationSemaphores.removeValue(forKey: task.taskIdentifier)?.signal()
        }
        guard let i = items.firstIndex(where: { $0.id.uuidString == task.taskDescription }) else { return }
        let id = items[i].id
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let wasDirect = directSourceURLs[id] != nil
        items[i].speed = 0
        if items[i].provider == "GoFile" {
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let payload = json?["data"] as? [String: Any]
            let link = (payload?["downloadPage"] as? String).flatMap { URL(string: $0) }
            if error == nil, (200..<300).contains(status), json?["status"] as? String == "ok",
               let link, link.scheme == "https", link.host == "gofile.io" {
                items[i].link = link; items[i].state = "completed"; items[i].sent = items[i].size
                save()
                if wasDirect { releaseDirectSourceAccess(id, discardURL: true) }
                else { try? FileManager.default.removeItem(at: staged(id)) }
            } else {
                items[i].state = (error as NSError?)?.code == NSURLErrorCancelled ? "cancelled" : "failed"
                items[i].error = error?.localizedDescription ?? (json?["status"] as? String ?? "HTTP \(status)")
                save()
                if wasDirect { releaseDirectSourceAccess(id, discardURL: false) }
            }
            try? FileManager.default.removeItem(at: root.appendingPathComponent(id.uuidString + ".multipart"))
            return
        }
        if error == nil && (200..<300).contains(status) {
            let raw = String(data: data, encoding: .utf8) ?? ""
            let json = try? JSONSerialization.jsonObject(with: data)
            items[i].link = Self.link(json) ?? Self.link(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            items[i].state = "completed"; items[i].sent = items[i].size
            if items[i].link == nil { items[i].error = L10n.t("Servidor aceptó el archivo, pero no devolvió un enlace reconocido. ", "Server accepted the file but did not return a recognized link. ") + String(raw.prefix(500)) }
            save()
            if wasDirect { releaseDirectSourceAccess(id, discardURL: true) }
            else { try? FileManager.default.removeItem(at: staged(id)) }
        } else {
            items[i].state = (error as NSError?)?.code == NSURLErrorCancelled ? "cancelled" : "failed"
            items[i].error = error?.localizedDescription ?? "HTTP \(status)"
            save()
            if wasDirect { releaseDirectSourceAccess(id, discardURL: false) }
        }
    }
    static func link(_ value: Any?) -> URL? {
        if let s = value as? String, let u = URL(string: s), u.scheme == "https", u.host == "buzzheavier.com" { return u }
        if let d = value as? [String: Any] {
            for k in ["url", "link", "downloadUrl", "data"] { if let u = link(d[k]) { return u } }
            if let id = d["id"] as? String, id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil { return URL(string: "https://buzzheavier.com/" + id) }
        }
        return nil
    }
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) { let done = backgroundCompletion; backgroundCompletion = nil; done?() }
}

struct BuzzUploadView: View {
    @ObservedObject var uploads: BuzzUploads
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var manager: DownloadManager
    @State private var localPicker = false
    @State private var copyWarning=false
    @State private var uploadFolder:URL?
    @State private var account = ""
    @State private var dropDriveToken = ""
    @State private var parent = ""
    @State private var location = ""
    @State private var copied: UUID?

    private func sourceTile(_ title:String, subtitle:String, icon:String) -> some View {
        HStack(spacing: 13) {
            Image(systemName:icon)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(settings.accent)
                .frame(width: 46,height: 46)
                .background(settings.accent.opacity(0.12),in:RoundedRectangle(cornerRadius: 14))
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.headline).foregroundStyle(settings.foreground)
                Text(subtitle).font(.caption).foregroundStyle(settings.mutedForeground)
            }
            Spacer(minLength: 3)
            Image(systemName:"chevron.right").font(.caption.weight(.semibold)).foregroundStyle(settings.mutedForeground)
        }.padding(11)
            .background(.white.opacity(0.045),in:RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(.white.opacity(0.09),lineWidth:0.7))
    }

    private var localDownloadsFolder:URL {
        FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("Downloads",isDirectory:true)
    }
    private var selectedAccount: String { uploads.provider == "DropDrive" ? dropDriveToken : account }
    private var missingCredentials: Bool {
        if uploads.provider == "DropDrive" { return !BuzzUploads.validDropDriveToken(dropDriveToken) }
        return uploads.provider == "Buzzheavier" && !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && parent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var providerSubtitle: String {
        switch uploads.provider {
        case "DropDrive", "Buzzheavier": return settings.text("Subida directa desde el archivo original", "Direct upload from the original file")
        case "GoFile": return settings.text("Multipart transmitido sin copia completa", "Streamed multipart without a full copy")
        default: return settings.text("Subida directa", "Direct upload")
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .fill(LinearGradient(colors: [settings.accent, settings.accent.opacity(0.48)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            Image(systemName: "cloud.arrow.up.fill").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
                        }
                        .frame(width: 46, height: 46)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(settings.text("Subidas a la nube", "Cloud uploads")).font(.title3.bold())
                            Text(settings.text("Elige dónde compartir tus archivos", "Choose where to share your files"))
                                .font(.caption).foregroundStyle(settings.mutedForeground)
                        }
                        Spacer(minLength: 0)
                    }
                    Text(settings.text("SERVICIO DE DESTINO", "DESTINATION SERVICE"))
                        .font(.system(size: 10, weight: .bold)).tracking(1.2).foregroundStyle(settings.mutedForeground)
                    HStack(spacing: 8) {
                        providerButton("Buzzheavier", icon: "bolt.horizontal.circle.fill", subtitle: settings.text("Nube", "Cloud"))
                        providerButton("GoFile", icon: "cloud.fill", subtitle: settings.text("Anónimo", "Anonymous"))
                        providerButton("DropDrive", icon: "arrow.up.doc.fill", subtitle: settings.text("Directo", "Direct"))
                    }
                    HStack(spacing: 6) {
                        Circle().fill(settings.accent).frame(width: 6, height: 6)
                        Text(providerSubtitle).font(.caption.weight(.medium)).foregroundStyle(settings.foreground)
                        Spacer()
                        Text(uploads.provider == "DropDrive" ? (BuzzUploads.validDropDriveToken(dropDriveToken) ? settings.text("Cuenta lista", "Account ready") : settings.text("Token requerido", "Token required")) : (uploads.provider == "GoFile" || account.isEmpty ? settings.text("Anónimo", "Anonymous") : settings.text("Cuenta", "Account")))
                            .font(.caption2.weight(.semibold)).foregroundStyle(settings.mutedForeground)
                    }
                }
                .padding(16)
                .modifier(GlassSurface(cornerRadius: 24, tint: settings.accent.opacity(0.13)))

                if uploads.provider == "DropDrive" {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("DropDrive", systemImage: "person.crop.circle.fill").font(.subheadline.weight(.bold))
                        SecureField(settings.text("Token de 16 caracteres", "16-character token"), text: $dropDriveToken)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .padding(12).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        Label(settings.text("Lectura directa: no duplica el archivo completo.", "Direct read: does not duplicate the full file."), systemImage: "checkmark.circle.fill")
                            .font(.caption2).foregroundStyle(.green)
                        Text(settings.text("El token se utiliza para esta sesión y no se guarda. Mantén la app abierta durante la transferencia.", "The token is used for this session and is not saved. Keep the app open during transfer."))
                            .font(.caption2).foregroundStyle(settings.mutedForeground)
                        Link(settings.text("Obtener token en DropDrive", "Get a DropDrive token"), destination: URL(string: "https://dropdrive.rip/")!)
                            .font(.caption.weight(.semibold))
                    }
                    .padding(14).modifier(GlassSurface(cornerRadius: 20, tint: settings.accent.opacity(0.07)))
                } else if uploads.provider == "Buzzheavier" {
                    VStack(alignment: .leading, spacing: 9) {
                        Label(settings.text("Lectura directa: el archivo original se envía por PUT, sin crear una copia.", "Direct read: the original file is sent with PUT; no copy is created."), systemImage: "checkmark.circle.fill")
                            .font(.caption2).foregroundStyle(.green)
                        Text(settings.text("Mantén TikiDownload abierta durante la subida directa.", "Keep TikiDownload open during direct upload."))
                            .font(.caption2).foregroundStyle(settings.mutedForeground)
                        DisclosureGroup(settings.text("Opciones de cuenta (opcional)", "Account options (optional)")) {
                            SecureField(settings.text("ID de cuenta", "Account ID"), text: $account)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .padding(10).background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 11))
                            TextField(settings.text("ID de carpeta", "Folder ID"), text: $parent)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .padding(10).background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 11))
                            TextField(settings.text("Location ID (automático si vacío)", "Location ID (automatic if empty)"), text: $location)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .padding(10).background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 11))
                            Text(settings.text("Puedes subir anónimamente sin completar estos campos.", "You can upload anonymously without filling these fields."))
                                .font(.caption2).foregroundStyle(settings.mutedForeground)
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                    .padding(14).modifier(GlassSurface(cornerRadius: 20, tint: .white.opacity(0.045)))
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(settings.text("GoFile transmite el multipart directamente desde el archivo original, sin duplicarlo completo.", "GoFile streams multipart directly from the original file without a full duplicate."), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(settings.text("La transferencia usa memoria limitada y requiere mantener la app abierta; si iOS la cierra, vuelve a seleccionar el archivo.", "The transfer uses bounded memory and requires the app to remain open; if iOS closes it, select the file again."))
                            .foregroundStyle(settings.mutedForeground)
                    }
                    .font(.caption)
                        .font(.caption).foregroundStyle(settings.mutedForeground)
                        .padding(13).frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(GlassSurface(cornerRadius: 16, tint: .white.opacity(0.045)))
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text(settings.text("ORIGEN DEL ARCHIVO", "FILE SOURCE"))
                        .font(.system(size: 10, weight: .bold)).tracking(1.4)
                        .foregroundStyle(settings.mutedForeground)
                    Button {
                        uploadFolder=localDownloadsFolder
                        localPicker=true
                    } label: {
                        sourceTile(settings.text("Mis descargas", "My downloads"),
                                   subtitle: settings.text("Lectura directa · sin duplicar", "Direct read · no duplicate"),
                                   icon: "internaldrive")
                    }.buttonStyle(.plain).disabled(uploads.preparing || missingCredentials)
                    if manager.destinationFolderURL.standardizedFileURL != localDownloadsFolder.standardizedFileURL {
                        Button { uploadFolder=manager.destinationFolderURL; localPicker=true } label: {
                            sourceTile(settings.text("Carpeta de descarga configurada", "Configured download folder"),
                                       subtitle: manager.destinationDisplayName, icon:"folder")
                        }.buttonStyle(.plain).disabled(uploads.preparing || missingCredentials)
                    }
                    Button { copyWarning=true } label: {
                        sourceTile(settings.text("Importar desde Archivos", "Import from Files"),
                                   subtitle: settings.text("Crea una copia · requiere espacio", "Creates a copy · requires space"),
                                   icon: "folder.badge.plus")
                    }.buttonStyle(.plain).disabled(uploads.preparing || missingCredentials)
                    DisclosureGroup(settings.text("¿Cómo subir archivos grandes?", "How to upload large files?")) {
                        VStack(alignment:.leading,spacing:8) {
                            Text(settings.text("1. Abre Archivos de iOS y mantén pulsado el archivo.\n2. Selecciona Mover.\n3. Elige En mi iPhone → TikiDownload → Downloads.\n4. Regresa aquí, abre Mis descargas y selecciona tus archivos.", "1. Open iOS Files and long-press the file.\n2. Select Move.\n3. Choose On My iPhone → TikiDownload → Downloads.\n4. Return here, open My downloads and select your files."))
                            Text(settings.text("Mover dentro del mismo volumen puede evitar una copia completa; iCloud y otros proveedores pueden necesitar espacio adicional.", "Moving within the same volume may avoid a full copy; iCloud and other providers may need additional space."))
                                .foregroundStyle(settings.mutedForeground)
                        }.font(.caption).frame(maxWidth:.infinity,alignment:.leading)
                    }.font(.subheadline.weight(.medium))
                    Text(uploads.pickerStatus)
                        .font(.caption2).foregroundStyle(settings.mutedForeground)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14).modifier(GlassSurface(cornerRadius: 20, tint: settings.accent.opacity(0.055)))

                if !uploads.selectedFiles.isEmpty {
                    VStack(alignment: .leading, spacing: 11) {
                        HStack {
                            Text(settings.text("Archivos seleccionados", "Selected files")).font(.subheadline.bold())
                            Spacer()
                            Text("\(uploads.selectedFiles.count)").font(.caption.monospacedDigit().weight(.bold)).foregroundStyle(settings.accent)
                        }
                        ForEach(Array(uploads.selectedFiles.enumerated()), id: \.offset) { index, url in
                            HStack(spacing: 9) {
                                Image(systemName: "doc.fill").foregroundStyle(settings.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(url.lastPathComponent).font(.caption.weight(.semibold)).lineLimit(1)
                                    Text(settings.text("Listo para comprobar","Ready to validate"))
                                        .font(.caption2).foregroundStyle(settings.mutedForeground)
                                }
                                Spacer()
                                Button { uploads.removeSelected(url) } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(settings.mutedForeground)
                                }.buttonStyle(.plain)
                                .accessibilityLabel(settings.text("Quitar archivo", "Remove file"))
                            }
                            if index < uploads.selectedFiles.count - 1 { Divider().overlay(.white.opacity(0.06)) }
                        }
                        Button {
                            uploads.startSelected(account:selectedAccount,parent:parent,location:location)
                        } label: {
                            Label(settings.text("Iniciar subida", "Start upload"), systemImage: "arrow.up.circle.fill")
                                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 7)
                        }
                        .buttonStyle(.borderedProminent).disabled(uploads.preparing || missingCredentials)
                    }
                    .padding(15).modifier(GlassSurface(cornerRadius: 22, tint: settings.accent.opacity(0.11)))
                }

                if uploads.preparing {
                    HStack(spacing: 10) { ProgressView(); Text(settings.text("Preparando archivos…", "Preparing files…")).font(.subheadline); Spacer() }
                        .padding(14).modifier(GlassSurface(cornerRadius: 16, tint: .white.opacity(0.05)))
                }

                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(settings.text("Transferencias", "Transfers")).font(.title3.bold())
                        Text(settings.text("Estado de tus subidas", "Your upload status")).font(.caption).foregroundStyle(settings.mutedForeground)
                    }
                    Spacer()
                    Text("\(uploads.items.count)").font(.caption.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(settings.accent.opacity(0.12), in: Capsule())
                }

                if uploads.items.isEmpty && !uploads.preparing {
                    VStack(spacing: 9) {
                        Image(systemName: "cloud.arrow.up").font(.system(size: 34, weight: .light)).foregroundStyle(settings.accent)
                        Text(settings.text("Todavía no hay subidas", "No uploads yet")).font(.headline)
                        Text(settings.text("Selecciona uno o varios archivos para compartirlos.", "Choose one or more files to share them."))
                            .font(.caption).foregroundStyle(settings.mutedForeground).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(25)
                    .modifier(GlassSurface(cornerRadius: 22, tint: .white.opacity(0.045)))
                }

                ForEach(uploads.items) { item in
                    uploadCard(item)
                }
            }
            .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
        .confirmationDialog(settings.text("Importar una copia local", "Import a local copy"),isPresented:$copyWarning,titleVisibility:.visible) {
            Button(settings.text("Continuar con copia","Continue with copy")) {
                DispatchQueue.main.asyncAfter(deadline:.now()+0.4) {
                    uploads.openImporter(account:selectedAccount,parent:parent,location:location,multiple:false,asCopy:true)
                }
            }
            Button(settings.text("Cancelar","Cancel"),role:.cancel) {}
        } message: {
            Text(settings.text("iOS creará una copia del archivo. Usa esta opción para archivos pequeños; para archivos grandes mueve el archivo a Downloads y usa Mis descargas.","iOS will create a copy. Use this for small files; for large files move the file to Downloads and use My downloads."))
        }
        .sheet(isPresented:$localPicker,onDismiss:{ uploadFolder=nil }) {
            BuzzLocalFiles(folder:uploadFolder ?? localDownloadsFolder) { urls, lease in
                uploads.queueLocalFiles(urls, lease:lease)
                localPicker=false
            }
        }
        .alert(settings.text("Subidas", "Uploads"), isPresented: Binding(
            get: { uploads.message != nil }, set: { if !$0 { uploads.message = nil } }
        )) {
            Button("OK") { uploads.message = nil }
        } message: { Text(uploads.message ?? "") }
    }

    private func providerButton(_ name: String, icon: String, subtitle: String) -> some View {
        let selected = uploads.provider == name
        return Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { uploads.provider = name }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 19, weight: .semibold))
                Text(name).font(.system(size: 10, weight: .bold)).lineLimit(1).minimumScaleFactor(0.75)
                Text(subtitle).font(.system(size: 8, weight: .medium)).foregroundStyle(settings.mutedForeground).lineLimit(1)
            }
            .foregroundStyle(selected ? settings.foreground : settings.mutedForeground)
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(selected ? settings.accent.opacity(0.19) : Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(selected ? settings.accent.opacity(0.55) : .white.opacity(0.07), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(uploads.preparing)
    }

    @ViewBuilder private func uploadCard(_ item: BuzzUpload) -> some View {
        let progress = min(1, max(0, Double(item.sent) / Double(max(1, item.size))))
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: item.state == "completed" ? "checkmark.circle.fill" : item.state == "failed" ? "exclamationmark.triangle.fill" : "doc.fill")
                    .font(.system(size: 22)).foregroundStyle(item.state == "completed" ? Color.green : item.state == "failed" ? Color.red : settings.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(item.provider ?? "Buzzheavier").font(.caption2.weight(.medium)).foregroundStyle(settings.mutedForeground)
                }
                Spacer(minLength: 5)
                Text("\(Int(progress * 100))%").font(.headline.monospacedDigit()).foregroundStyle(item.state == "completed" ? .green : settings.accent)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.09))
                    Capsule().fill(settings.accent.gradient).frame(width: max(4, geometry.size.width * progress))
                }
            }.frame(height: 6)
            HStack {
                Text("\(ByteCountFormatter.string(fromByteCount: item.sent, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))")
                Spacer()
                if item.state == "uploading" && !(item.provider == "DropDrive" && item.sent >= item.size) {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(max(0, item.speed)), countStyle: .file) + "/s")
                        .fontWeight(.semibold).foregroundStyle(settings.foreground)
                } else {
                    Text(uploadState(item.state)).fontWeight(.semibold)
                }
            }
            .font(.caption2.monospacedDigit()).foregroundStyle(settings.mutedForeground)
            if item.state == "uploading" {
                if item.provider == "DropDrive" && item.sent >= item.size {
                    Label(settings.text("Verificando y publicando enlace…", "Verifying and publishing link…"), systemImage: "hourglass")
                        .font(.caption2).foregroundStyle(settings.mutedForeground)
                } else if item.speed > 0 {
                    let seconds = Int(Double(max(0, item.size - item.sent)) / max(1, item.speed))
                    Label(settings.text("Restante: ", "Remaining: ") + compactTime(seconds), systemImage: "clock")
                        .font(.caption2).foregroundStyle(settings.mutedForeground)
                }
                Button(settings.text("Cancelar subida", "Cancel upload"), role: .destructive) { uploads.cancel(item.id) }
                    .font(.caption.weight(.semibold))
            }
            if let link = item.link {
                HStack(spacing: 10) {
                    ShareLink(item: link) { Label(settings.text("Compartir", "Share"), systemImage: "square.and.arrow.up") }
                    Spacer()
                    Button(copied == item.id ? settings.text("Copiado", "Copied") : settings.text("Copiar enlace", "Copy link")) {
                        UIPasteboard.general.url = link
                        copied = item.id
                    }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.plain).foregroundStyle(settings.accent)
                Text(link.absoluteString).font(.caption2).foregroundStyle(settings.mutedForeground).textSelection(.enabled).lineLimit(2)
            }
            if let error = item.error {
                Text(error).font(.caption2).foregroundStyle(.orange).textSelection(.enabled)
            }
            if ["failed", "cancelled"].contains(item.state) {
                HStack {
                    if !uploads.canRetryDirectUpload(item.id) {
                        Button(settings.text("Volver a elegir archivo", "Choose file again")) {
                            let provider = item.provider ?? "Buzzheavier"
                            uploads.provider = provider
                            let token = provider == "DropDrive" ? dropDriveToken : account
                            copyWarning = true
                        }
                    } else {
                        Button(settings.text("Reintentar", "Retry")) {
                            uploads.start(item.id, account: item.provider == "DropDrive" ? dropDriveToken : account, parent: parent, location: location)
                        }
                    }
                    Spacer()
                    Button(role: .destructive) { uploads.remove(item.id) } label: {
                        Image(systemName: "trash").font(.caption)
                    }
                    .accessibilityLabel(settings.text("Eliminar subida", "Remove upload"))
                }
                .font(.caption.weight(.semibold)).buttonStyle(.plain)
            } else if item.state == "completed" {
                HStack {
                    Label(settings.text("Subida completada", "Upload complete"), systemImage: "checkmark.seal.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(.green)
                    Spacer()
                    Button(role: .destructive) { uploads.remove(item.id) } label: { Image(systemName: "trash") }
                        .font(.caption).buttonStyle(.plain)
                        .accessibilityLabel(settings.text("Eliminar subida", "Remove upload"))
                }
            }
        }
        .padding(14).modifier(GlassSurface(cornerRadius: 21, tint: settings.accent.opacity(0.065)))
    }

    private func uploadState(_ state: String) -> String {
        switch state {
        case "completed": return settings.text("Completado", "Completed")
        case "failed": return settings.text("Error", "Failed")
        case "cancelled": return settings.text("Cancelado", "Cancelled")
        case "uploading": return settings.text("Subiendo", "Uploading")
        default: return settings.text("En espera", "Queued")
        }
    }

    private func compactTime(_ seconds: Int) -> String {
        if seconds >= 3600 { return "\(seconds / 3600) h \((seconds % 3600) / 60) min" }
        if seconds >= 60 { return "\(seconds / 60) min \(seconds % 60) s" }
        return "\(seconds) s"
    }
}

private struct BuzzLocalFiles: View {
    let folder: URL
    let onPick: ([URL], ArchiveScopeLease) -> Void
    @EnvironmentObject private var settings:AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var current:URL?
    @State private var lease=ArchiveScopeLease()
    @State private var entries:[Entry]=[]
    @State private var selected:Set<URL>=[]
    @State private var query=""
    @State private var error:String?
    @State private var loading=true
    @State private var revision=0

    private struct Entry:Identifiable,Sendable {
        let url:URL
        let directory:Bool
        let size:Int64
        var id:URL { url }
    }
    private var directory:URL { current ?? folder }
    private var visible:[Entry] { entries.filter { query.isEmpty || $0.url.lastPathComponent.localizedCaseInsensitiveContains(query) } }
    var body:some View {
        NavigationStack {
            List {
                if directory.standardizedFileURL != folder.standardizedFileURL {
                    Button {
                        current=directory.deletingLastPathComponent()
                        query=""
                    } label: { Label(settings.text("Carpeta anterior","Parent folder"),systemImage:"arrow.up.left") }
                }
                if loading { ProgressView() }
                if let error { Text(error).foregroundStyle(.orange) }
                if visible.isEmpty && !loading && error == nil {
                    Text(settings.text("No hay archivos disponibles.","No files available.")).foregroundStyle(.secondary)
                }
                ForEach(visible) { entry in
                    Button {
                        if entry.directory {
                            current=entry.url
                            query=""
                        } else if selected.contains(entry.url) {
                            selected.remove(entry.url)
                        } else {
                            selected.insert(entry.url)
                        }
                    } label: {
                        HStack(spacing:12) {
                            Image(systemName:entry.directory ? "folder.fill" : "doc")
                                .foregroundStyle(settings.accent)
                            VStack(alignment:.leading,spacing:4) {
                                Text(entry.url.lastPathComponent).foregroundStyle(.primary).lineLimit(2)
                                if !entry.directory { Text(ByteCountFormatter.string(fromByteCount:entry.size,countStyle:.file)).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Image(systemName:entry.directory ? "chevron.right" : (selected.contains(entry.url) ? "checkmark.circle.fill" : "circle"))
                                .foregroundStyle(settings.accent)
                        }
                    }.buttonStyle(.plain)
                }
            }
            .searchable(text:$query,prompt:settings.text("Buscar archivos","Search files"))
            .navigationTitle(directory.lastPathComponent)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button(settings.text("Cerrar","Close")) { dismiss() } }
                ToolbarItem(placement:.primaryAction) { Button { revision += 1 } label: { Image(systemName:"arrow.clockwise") }.accessibilityLabel(settings.text("Actualizar","Refresh")) }
            }
            .safeAreaInset(edge:.bottom) {
                VStack(spacing:10) {
                    HStack {
                        Text(settings.text("Seleccionados: ","Selected: ")+String(selected.count)).font(.subheadline.weight(.semibold))
                        Spacer()
                        Button(settings.text("Seleccionar visibles","Select visible")) { selected.formUnion(visible.filter { !$0.directory }.map(\.url)) }
                            .font(.caption)
                        Button(settings.text("Limpiar","Clear")) { selected.removeAll() }.font(.caption)
                    }
                    Button {
                        onPick(selected.sorted { $0.path < $1.path },lease)
                    } label: {
                        Label(settings.text("Agregar a subidas","Add to uploads"),systemImage:"checkmark.circle.fill")
                            .frame(maxWidth:.infinity)
                    }.buttonStyle(.borderedProminent).disabled(selected.isEmpty)
                }.padding().background(.regularMaterial)
            }
        }
        .task(id:directory.path+"#"+String(revision)) {
            let source=directory
            lease.add(folder)
            loading=true; error=nil; entries=[]
            do {
                let result=try await Task.detached(priority:.utility) {
                    let keys:Set<URLResourceKey>=[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]
                    return try FileManager.default.contentsOfDirectory(at:source,includingPropertiesForKeys:Array(keys),options:[.skipsHiddenFiles]).compactMap { url -> Entry? in
                        guard let value=try? url.resourceValues(forKeys:keys), value.isSymbolicLink != true else { return nil }
                        guard value.isDirectory == true || value.isRegularFile == true else { return nil }
                        return Entry(url:url,directory:value.isDirectory == true,size:Int64(value.fileSize ?? 0))
                    }.sorted {
                        if $0.directory != $1.directory { return $0.directory }
                        return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
                    }
                }.value
                guard !Task.isCancelled else { return }
                entries=result
            } catch {
                guard !Task.isCancelled else { return }
                self.error=error.localizedDescription
            }
            loading=false
        }
    }
}


// MARK: - Verificar checksum (2.5.11)
// Lee el archivo completado en bloques de 1 MiB fuera del hilo principal.
// No modifica el archivo ni toca descargas en curso.
private struct ChecksumView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    let fileURL: URL
    let fileName: String

    @State private var progress: Double = 0
    @State private var sha256: String?
    @State private var md5: String?
    @State private var expected = ""
    @State private var errorText: String?
    @State private var copied: String?
    @State private var task: Task<Void, Never>?

    private var expectedNormalized: String {
        expected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: " ", with: "")
    }
    private var matches: Bool? {
        guard !expectedNormalized.isEmpty, let sha256, let md5 else { return nil }
        return expectedNormalized == sha256 || expectedNormalized == md5
    }

    var body: some View {
        NavigationView {
            Form {
                Section(settings.text("Archivo", "File")) {
                    Text(fileName).font(.subheadline.weight(.semibold))
                    if sha256 == nil && errorText == nil {
                        ProgressView(value: progress) {
                            Text(settings.text("Calculando SHA-256 y MD5…", "Computing SHA-256 and MD5…"))
                                .font(.caption)
                        }
                        Text("\(Int(progress * 100))%").font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                if let sha256 {
                    Section("SHA-256") {
                        Text(sha256).font(.caption2.monospaced()).textSelection(.enabled)
                        Button {
                            UIPasteboard.general.string = sha256
                            copied = "SHA-256"
                        } label: {
                            Label(settings.text("Copiar SHA-256", "Copy SHA-256"), systemImage: "doc.on.doc")
                        }
                    }
                }
                if let md5 {
                    Section("MD5") {
                        Text(md5).font(.caption2.monospaced()).textSelection(.enabled)
                        Button {
                            UIPasteboard.general.string = md5
                            copied = "MD5"
                        } label: {
                            Label(settings.text("Copiar MD5", "Copy MD5"), systemImage: "doc.on.doc")
                        }
                    }
                }
                if sha256 != nil {
                    Section(settings.text("Comparar con el esperado", "Compare with expected")) {
                        TextField(settings.text("Pega el SHA-256 o MD5 esperado", "Paste expected SHA-256 or MD5"),
                                  text: $expected)
                            .font(.caption.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if let matches {
                            Label(matches
                                  ? settings.text("Coincide: el archivo está completo y sin daño.", "Match: the file is complete and undamaged.")
                                  : settings.text("No coincide: el archivo no es el esperado o está dañado.", "No match: the file is not the expected one or is damaged."),
                                  systemImage: matches ? "checkmark.seal.fill" : "xmark.seal.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(matches ? .green : .red)
                        }
                    }
                }
                if let copied {
                    Section {
                        Label(settings.text("\(copied) copiado", "\(copied) copied"), systemImage: "checkmark.circle.fill")
                            .font(.caption).foregroundStyle(.green)
                    }
                }
            }
            .navigationTitle("Checksum")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(settings.text("Cerrar", "Close")) { dismiss() }
                }
            }
            .onAppear { start() }
            .onDisappear { task?.cancel() }
        }
    }

    private func start() {
        guard task == nil else { return }
        let url = fileURL
        let isEnglish = settings.effectiveLanguage == "en"
        task = Task.detached(priority: .utility) {
            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let total = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
                var sha = SHA256()
                var md5Hasher = Insecure.MD5()
                var read: Int64 = 0
                var lastReported = -1
                while !Task.isCancelled {
                    let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
                    if chunk.isEmpty { break }
                    sha.update(data: chunk)
                    md5Hasher.update(data: chunk)
                    read += Int64(chunk.count)
                    if total > 0 {
                        let percent = Int(Double(read) / Double(total) * 100)
                        if percent != lastReported {
                            lastReported = percent
                            let value = Double(read) / Double(total)
                            await MainActor.run { progress = value }
                        }
                    }
                }
                if Task.isCancelled { return }
                let shaHex = sha.finalize().map { String(format: "%02x", $0) }.joined()
                let md5Hex = md5Hasher.finalize().map { String(format: "%02x", $0) }.joined()
                await MainActor.run {
                    progress = 1
                    sha256 = shaHex
                    md5 = md5Hex
                }
            } catch {
                if Task.isCancelled { return }
                let message = error.localizedDescription
                await MainActor.run {
                    errorText = (isEnglish ? "Could not read the file: " : "No se pudo leer el archivo: ") + message
                }
            }
        }
    }
}
