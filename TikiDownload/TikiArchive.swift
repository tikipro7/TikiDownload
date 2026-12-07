import Foundation
import Darwin
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct ArchiveSet: Identifiable, Sendable {
    let name: String
    let files: [URL]
    let kind: String
    let problem: String?
    var id: String { files.first?.path ?? name }
    var multipart: Bool { !["ZIP", "RAR", "7Z"].contains(kind) }
    var planKey: String { (files.first?.deletingLastPathComponent().path ?? "") + "|" + kind + "|" + name.lowercased() }
}

enum ArchiveCatalog {
    private static func match(_ name: String, _ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: name).map { String(name[$0]) } ?? ""
        }
    }

    static func groups(_ urls: [URL]) -> [ArchiveSet] {
        struct Part { let url: URL; let number: Int }
        var groups: [String: [Part]] = [:]
        var labels: [String: (String, String)] = [:]
        let urls = Array(Set(urls)).filter { url in
            (try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map {
                $0.isRegularFile == true && $0.isSymbolicLink != true
            } ?? false
        }
        var zipSplit = Set<String>(), rarSplit = Set<String>()
        func key(_ u: URL, _ base: String) -> String { u.deletingLastPathComponent().path + "/" + base.lowercased() }
        for url in urls {
            let n = url.lastPathComponent
            if let m = match(n, #"^(.+)\.z([0-9]{2,})$"#) { zipSplit.insert(key(url,m[1])) }
            if let m = match(n, #"^(.+)\.r([0-9]{2,})$"#) { rarSplit.insert(key(url,m[1])) }
        }
        var single: [ArchiveSet] = []
        for url in urls {
            let n = url.lastPathComponent
            var base = "", kind = "", index = 0
            if let m = match(n, #"^(.+)\.part([0-9]+)\.rar$"#), let i = Int(m[2]) {
                base=m[1]; kind="RAR parts"; index=i
            } else if let m = match(n, #"^(.+)\.(zip|rar|7z)\.([0-9]{3,})$"#), let i = Int(m[3]) {
                base=m[1]+"."+m[2]; kind="Numbered archive"; index=i
            } else if let m = match(n, #"^(.+)\.z([0-9]{2,})$"#), let i=Int(m[2]) {
                base=m[1]; kind="Split ZIP"; index=i
            } else if let m = match(n, #"^(.+)\.r([0-9]{2,})$"#), let i=Int(m[2]), i < Int.max {
                base=m[1]; kind="RAR volumes"; index=i+1
            } else if let m = match(n, #"^(.+)\.zip$"#), zipSplit.contains(key(url,m[1])) {
                base=m[1]; kind="Split ZIP"; index=Int.max
            } else if let m = match(n, #"^(.+)\.rar$"#), rarSplit.contains(key(url,m[1])) {
                base=m[1]; kind="RAR volumes"; index=0
            } else if ["zip","rar","7z"].contains(url.pathExtension.lowercased()) {
                single.append(ArchiveSet(name: url.deletingPathExtension().lastPathComponent, files:[url], kind:url.pathExtension.uppercased(), problem:nil))
                continue
            } else if let m = match(n, #"^(.+)\.([0-9]{3,})$"#), let i=Int(m[2]) {
                base=m[1]; kind="Raw parts"; index=i
            } else { continue }
            let k = key(url,base) + "|" + kind
            groups[k,default:[]].append(Part(url:url,number:index))
            labels[k]=(base,kind)
        }
        for (k, parts) in groups {
            guard let (base,kind)=labels[k] else { continue }
            let sorted=parts.sorted { $0.number < $1.number }
            let numeric=sorted.filter { $0.number != Int.max }
            let start=kind=="RAR volumes" ? 0 : 1
            var problem: String?
            if numeric.isEmpty || numeric.enumerated().contains(where: { $0.element.number != start + $0.offset }) {
                problem="Missing or duplicate volume / Falta una parte o está duplicada"
            }
            if kind=="Split ZIP" && sorted.last?.number != Int.max { problem="Missing final .zip / Falta el ZIP final" }
            if sorted.count < 2 { problem="Only one volume / Solo hay una parte" }
            single.append(ArchiveSet(name:base,files:sorted.map(\.url),kind:kind,problem:problem))
        }
        return single.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

// Progress/cancel state is shared with the C callback; never touches UI on the worker.
final class ArchiveProgress: @unchecked Sendable {
    private let lock=NSLock()
    private var value: UInt64=0
    private var entries=0
    private var stopped=false
    private var storageFolder:URL?
    private var lastStorageCheck=Date.distantPast
    private var storageLow=false
    func protect(_ folder:URL) { lock.lock(); defer { lock.unlock() }; storageFolder=folder }
    var outOfSpace:Bool { lock.lock(); defer { lock.unlock() }; return storageLow }
    func update(_ bytes: UInt64,_ count:Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        value=bytes; entries=count
        if let folder=storageFolder, Date().timeIntervalSince(lastStorageCheck)>=1 {
            lastStorageCheck=Date()
            if StorageGuard.insufficient(folder) { storageLow=true; stopped=true }
        }
        return !stopped
    }
    func cancel() { lock.lock(); stopped=true; lock.unlock() }
    var snapshot:(UInt64,Int,Bool) { lock.lock(); defer { lock.unlock() }; return (value,entries,stopped) }
}
private func archiveCallback(_ context: UnsafeMutableRawPointer?, _ bytes: UInt64, _ count: Int32) -> Int32 {
    guard let context else { return 0 }
    return Unmanaged<ArchiveProgress>.fromOpaque(context).takeUnretainedValue().update(bytes,Int(count)) ? 1 : 0
}

enum ArchiveWorker {
    static func error(_ message: String) -> NSError { NSError(domain:"TikiArchive",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }

    // Coordinate access to the original provider files (Files/iCloud/external providers).
    // The archive reader opens these URLs in-place; no full archive copy is created.
    private static func withCoordinatedReads<T>(_ urls: [URL], body: ([URL]) throws -> T) throws -> T {
        var coordinated = urls
        func visit(_ index: Int) throws -> T {
            if index == urls.count { return try body(coordinated) }
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordinationError: NSError?
            var result: Result<T, Error>?
            coordinator.coordinate(readingItemAt: urls[index], options: .withoutChanges, error: &coordinationError) { newURL in
                coordinated[index] = newURL
                do { result = .success(try visit(index + 1)) }
                catch { result = .failure(error) }
            }
            if let coordinationError { throw coordinationError }
            guard let result else { throw error("Unable to coordinate source file access") }
            return try result.get()
        }
        return try visit(0)
    }

    static func run(_ group: ArchiveSet, destination: URL, password: String, progress: ArchiveProgress) throws -> URL {
        let fm=FileManager.default
        let accessed=group.files.filter { $0.startAccessingSecurityScopedResource() }
        let destinationAccess=destination.startAccessingSecurityScopedResource()
        defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() }; if destinationAccess { destination.stopAccessingSecurityScopedResource() } }
        if let problem=group.problem { throw error(problem) }
        progress.protect(destination)
        // All archive volumes are streamed from their original URLs. Never concatenate
        // numbered parts into a second full-size temporary archive.
        guard !StorageGuard.insufficient(destination) else { throw error("Espacio insuficiente / Insufficient storage") }
        let staging=destination.appendingPathComponent(".tikiarchive-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:staging,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:staging) }
        let safe=group.name.trimmingCharacters(in:.whitespacesAndNewlines)
        let name=(safe.isEmpty || safe=="." || safe=="..") ? "Archive" : safe
        let source=staging.appendingPathComponent("Extracted",isDirectory:true)
        try fm.createDirectory(at:source,withIntermediateDirectories:false)
        try withCoordinatedReads(group.files) { coordinatedFiles in
            let strings=coordinatedFiles.map { strdup($0.path) }
            defer { strings.forEach { free($0) } }
            guard strings.allSatisfy({ $0 != nil }) else { throw error("Out of memory") }
            var paths:[UnsafePointer<CChar>?]=strings.map { $0.map { UnsafePointer($0) } }
            paths.append(nil)
            var message=[CChar](repeating:0,count:2048)
            let context=Unmanaged.passUnretained(progress).toOpaque()
            let result=paths.withUnsafeMutableBufferPointer { list in
                source.path.withCString { root in
                    password.withCString { pass in
                        message.withUnsafeMutableBufferPointer { err in
                            td_extract(list.baseAddress,root,pass,archiveCallback,context,err.baseAddress,err.count)
                        }
                    }
                }
            }
            if progress.outOfSpace { throw error("Espacio insuficiente / Insufficient storage") }
            guard result==0 else { throw error(String(cString:message)) }
        }
        if progress.snapshot.2 { throw CancellationError() }
        var target=destination.appendingPathComponent(name+" · Extracted")
        var n=2
        while fm.fileExists(atPath:target.path) {
            target=destination.appendingPathComponent(name+" · Extracted (\(n))")
            n+=1
        }
        try fm.moveItem(at:source,to:target)
        return target
    }
}

@MainActor
final class ArchiveCenter: ObservableObject {
    @Published var automatic=UserDefaults.standard.bool(forKey:"td.archive.auto") {
        didSet { UserDefaults.standard.set(automatic,forKey:"td.archive.auto") }
    }
    @Published private(set) var busy=false
    @Published private(set) var operation=""
    @Published private(set) var message=""
    @Published private(set) var bytes:UInt64=0
    @Published private(set) var entries=0
    @Published private(set) var lastOutput: URL?
    private var progress:ArchiveProgress?
    private var pending:[(ArchiveSet,URL,String)]=[]
    private var attempted=Set<String>()
    @Published private(set) var plans = UserDefaults.standard.dictionary(forKey:"td.archive.plans") as? [String:Int] ?? [:]
    private var seen=Set<UUID>()
    private var initialized=false
    private var worker: Task<Void,Never>?

    func observe(_ items:[DownloadItem], folder:URL, idle:Bool) {
        let completed=items.filter { $0.state == .completed }
        let ids=Set(completed.map(\.id))
        if !initialized { seen=ids; initialized=true; if plans.isEmpty { return } }
        guard automatic || !plans.isEmpty else { seen=ids; return }
        // Wait until the HTTP queue is idle, so disk/CPU do not compete with large downloads.
        guard idle else { return }
        let fresh=ids.subtracting(seen)
        guard !fresh.isEmpty || !plans.isEmpty else { return }
        seen=ids
        let candidates=completed.compactMap { item -> URL? in
            guard let local=item.localFileName, let expected=item.expectedBytes, expected>0 else { return nil }
            let url=folder.appendingPathComponent(local)
            guard let actual=(try? url.resourceValues(forKeys:[.fileSizeKey]))?.fileSize, Int64(actual)==expected else { return nil }
            return url
        }
        let newPaths=Set(completed.filter { fresh.contains($0.id) }.compactMap(\.localFileName))
        for group in ArchiveCatalog.groups(candidates) where group.problem==nil {
            let planned=plans[group.planKey] == group.files.count
            let newlyCompleted=group.files.contains { newPaths.contains($0.lastPathComponent) }
            // ZIP and RAR standalone, plus split ZIP with its terminal directory, can be detected.
            // Other multipart formats require an explicit expected number of volumes.
            guard planned || (automatic && newlyCompleted && (!group.multipart || group.kind=="Split ZIP")) else { continue }
            let signature=group.files.map(\.path).joined(separator:"|") + "|" + completed.filter { item in group.files.contains { $0.lastPathComponent == item.localFileName } }.map { $0.id.uuidString }.sorted().joined(separator:"|")
            guard attempted.insert(signature).inserted else { continue }
            if planned { plans.removeValue(forKey:group.planKey); UserDefaults.standard.set(plans,forKey:"td.archive.plans") }
            pending.append((group,folder,""))
        }
        startNext()
    }

    func plan(_ group:ArchiveSet, count:Int, folder:URL, items:[DownloadItem], idle:Bool) {
        plans[group.planKey]=count
        UserDefaults.standard.set(plans,forKey:"td.archive.plans")
        message="Waiting for \(count) volumes / Esperando \(count) partes"
        observe(items,folder:folder,idle:idle)
    }
    func cancelPlan(_ group:ArchiveSet) {
        plans.removeValue(forKey:group.planKey)
        UserDefaults.standard.set(plans,forKey:"td.archive.plans")
    }
    func enqueue(_ groups:[ArchiveSet], folder:URL, password:String) {
        guard !busy else { return }
        for group in groups where group.problem==nil { pending.append((group,folder,password)) }
        startNext()
    }
    func cancel() { pending.removeAll(); progress?.cancel() }

    private func startNext() {
        guard !busy,!pending.isEmpty else { return }
        let (group,folder,password)=pending.removeFirst()
        busy=true; operation=group.name; bytes=0; entries=0; message=""; lastOutput=nil
        let tracker=ArchiveProgress()
        progress=tracker
        worker=Task { [weak self] in
            guard let self else { return }
            let poll=Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    let snapshot=tracker.snapshot
                    self?.bytes=snapshot.0; self?.entries=snapshot.1
                    try? await Task.sleep(nanoseconds:1_000_000_000)
                }
            }
            // Acquire an independent folder scope before the user can change the selected destination.
            let grant=folder.startAccessingSecurityScopedResource()
            let fileGrants=group.files.filter { $0.startAccessingSecurityScopedResource() }
            defer { if grant { folder.stopAccessingSecurityScopedResource() }; fileGrants.forEach { $0.stopAccessingSecurityScopedResource() } }
            do {
                let output=try await Task.detached(priority:.utility) { try ArchiveWorker.run(group,destination:folder,password:password,progress:tracker) }.value
                self.lastOutput=output
                self.message="Saved / Guardado: "+output.lastPathComponent
            } catch { self.message="Error: "+error.localizedDescription }
            poll.cancel()
            let snapshot=tracker.snapshot
            self.bytes=snapshot.0; self.entries=snapshot.1
            self.busy=false; self.progress=nil; self.worker=nil
            self.startNext()
        }
    }
}

// Native delegate is retained for the entire picker presentation, just as in Uploads.
@MainActor
final class ArchiveDocumentPicker: NSObject, ObservableObject, UIDocumentPickerDelegate {
    private var activePicker: UIDocumentPickerViewController?
    private var completion: (([URL]) -> Void)?
    @Published private(set) var status = ""

    func open(_ completion: @escaping ([URL]) -> Void) {
        if let activePicker, activePicker.presentingViewController != nil { return }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            status = "No active window / No hay ventana activa"; return
        }
        var presenter = root
        while let next = presenter.presentedViewController { presenter = next }
        self.completion = completion
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        activePicker = picker
        status = "Opening Files / Abriendo Archivos"
        presenter.present(picker, animated: true)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        activePicker = nil
        let callback = completion
        completion = nil
        status = "Selected / Seleccionados: \(urls.count)"
        callback?(urls)
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        activePicker = nil; completion = nil
        status = "Selection cancelled / Selección cancelada"
    }
}

struct ArchiveView: View {
    @EnvironmentObject private var manager:DownloadManager
    @EnvironmentObject private var settings:AppSettings
    @ObservedObject var center:ArchiveCenter
    @State private var groups:[ArchiveSet]=[]
    @State private var imported:[URL]=[]
    @State private var scoped:[URL]=[]
    @StateObject private var documentPicker=ArchiveDocumentPicker()
    @State private var password=""
    @State private var selected:ArchiveSet?
    @State private var confirm=false
    @State private var countText=""
    @State private var pickerError=""
    @State private var showError=false

    private var downloadsIdle: Bool {
        !manager.items.contains { $0.state == .downloading || $0.state == .verifying || $0.state == .queued }
    }
    private func t(_ es:String,_ en:String)->String { settings.text(es,en) }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                StoragePanel(folder:manager.destinationFolderURL,remaining:nil,extra:nil,
                             detail:t("ZIP/RAR/7Z: lee los archivos originales directamente, sin duplicarlos. Solo ocupa espacio para el contenido extraído y temporales pequeños.","ZIP/RAR/7Z: reads original files directly without duplicating them. Storage is needed only for extracted contents and small temporary files."))
                VStack(alignment:.leading,spacing:12) {
                    HStack {
                        Image(systemName:"archivebox.fill")
                            .font(.system(size:29,weight:.medium)).foregroundStyle(settings.accent)
                        VStack(alignment:.leading,spacing:4) {
                            Text("TikiArchive").font(.title2.bold())
                            Text(t("Extractor avanzado · archivos grandes","Advanced extractor · large archives")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    Toggle(t("Extracción automática","Automatic extraction"),isOn:$center.automatic)
                    Text(t("Procesa archivos individuales o divididos. Lee cada volumen desde su ubicación original y transmite la extracción en bloques; no crea una copia completa del comprimido. Para conjuntos divididos, selecciona todas las partes y confirma el total. Conserva los originales.","Process single or split archives. Reads each volume in place and streams extraction in blocks; it does not create a full copy of the compressed archive. For split sets, select every part and confirm the total. Original files are preserved."))
                        .font(.caption).foregroundStyle(.secondary)
                    Label(t("Modo archivos grandes: admite salidas de 100 GB o más si hay espacio suficiente. Reserva 512 MiB libres.","Large archive mode: supports 100 GB+ output when sufficient storage is available. Keeps a 512 MiB free-space reserve."),systemImage:"externaldrive.badge.checkmark")
                        .font(.caption2).foregroundStyle(.secondary)
                    Text(t("Mantén TikiDownload abierta durante la extracción. iOS puede suspender una app en segundo plano; una extracción interrumpida debe iniciarse de nuevo.","Keep TikiDownload open during extraction. iOS may suspend a background app; an interrupted extraction must be started again."))
                        .font(.caption2).foregroundStyle(.orange)
                }.padding(17).modifier(GlassSurface(cornerRadius:26,tint:settings.accent.opacity(0.15)))
                VStack(alignment:.leading,spacing:11) {
                    HStack {
                        Button { documentPicker.open { urls in receiveFiles(urls) } } label: {
                            Label(t("Añadir archivos","Add files"),systemImage:"folder.badge.plus").frame(maxWidth:.infinity)
                        }.buttonStyle(.borderedProminent).disabled(center.busy)
                        Button { reload() } label: {
                            Label(t("Analizar","Scan"),systemImage:"arrow.clockwise").frame(maxWidth:.infinity)
                        }.buttonStyle(.bordered)
                    }
                    if !documentPicker.status.isEmpty {
                        Text(documentPicker.status).font(.caption).foregroundStyle(.secondary)
                    }
                    if !imported.isEmpty {
                        Text(t("Archivos seleccionados: ","Selected files: ")+String(imported.count)).font(.caption)
                    }
                    SecureField(t("Contraseña opcional","Optional password"),text:$password)
                        .textContentType(.password).padding(12)
                        .background(.thinMaterial,in:RoundedRectangle(cornerRadius:14))
                    if !imported.isEmpty {
                        Button(t("Quitar selección importada","Clear imported selection")) {
                            scoped.forEach { $0.stopAccessingSecurityScopedResource() }; scoped=[]; imported=[]; reload()
                        }.font(.caption).disabled(center.busy)
                    }
                    Button {
                        center.enqueue(groups.filter { !$0.multipart && $0.problem==nil },folder:manager.destinationFolderURL,password:password)
                    } label: {
                        Label(t("Extraer archivos compatibles","Extract supported archives"),systemImage:"square.stack.3d.up").frame(maxWidth:.infinity)
                    }.buttonStyle(.bordered).disabled(center.busy || !downloadsIdle || !groups.contains { !$0.multipart && $0.problem==nil })
                }.padding(15).modifier(GlassSurface(cornerRadius:24,tint:.white.opacity(0.09)))
                if center.busy || !center.message.isEmpty {
                    VStack(alignment:.leading,spacing:9) {
                        HStack {
                            Text(center.busy ? center.operation : t("Resultado","Result")).font(.headline)
                            Spacer()
                            if center.busy { ProgressView() }
                        }
                        if center.busy {
                            Text(ByteCountFormatter.string(fromByteCount:Int64(clamping:center.bytes),countStyle:.file)+" · \(center.entries) "+t("entradas","entries")).font(.caption.monospacedDigit())
                            Button(t("Cancelar","Cancel"),role:.destructive) { center.cancel() }.buttonStyle(.bordered)
                        } else {
                            Text(center.message).font(.caption).textSelection(.enabled)
                            if let url=center.lastOutput { ShareLink(item:url) { Label(t("Compartir resultado","Share result"),systemImage:"square.and.arrow.up") } }
                        }
                    }.padding(15).modifier(GlassSurface(cornerRadius:22,tint:settings.accent.opacity(0.09)))
                }
                Text(t("ARCHIVOS DETECTADOS","DETECTED ARCHIVES")).font(.caption.bold()).tracking(1.4).foregroundStyle(.secondary)
                if groups.isEmpty {
                    VStack(spacing:8) {
                        Image(systemName:"doc.zipper").font(.largeTitle).foregroundStyle(settings.accent)
                        Text(t("No hay archivos comprimidos","No archives found")).font(.headline)
                        Text(t("Añade referencias a las partes originales desde Archivos (sin copiarlas) o analiza tu carpeta de descargas.","Add references to the original volumes from Files (without copying them), or scan your download folder.")).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }.frame(maxWidth:.infinity).padding(25).modifier(GlassSurface(cornerRadius:22,tint:.white.opacity(0.06)))
                }
                ForEach(groups) { group in
                    VStack(alignment:.leading,spacing:9) {
                        HStack {
                            Image(systemName:group.multipart ? "square.stack.3d.up.fill" : "doc.zipper").font(.title2).foregroundStyle(settings.accent)
                            VStack(alignment:.leading,spacing:3) {
                                Text(group.name).font(.subheadline.bold()).lineLimit(2)
                                Text("\(group.kind) · \(group.files.count) "+t("archivos","files")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                if group.multipart { selected=group; countText=""; confirm=true }
                                else { center.enqueue([group],folder:manager.destinationFolderURL,password:password) }
                            } label: {
                                Image(systemName:"arrow.down.circle.fill").font(.title2)
                            }.disabled((!group.multipart && group.problem != nil) || center.busy || (!group.multipart && !downloadsIdle))
                            .accessibilityLabel(t("Extraer o unir","Extract or join"))
                        }
                        if group.kind=="Raw parts" {
                            let needed=group.files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys:[.fileSizeKey]))?.fileSize ?? 0) }
                            Text(t("Espacio extra para unir: ","Extra joining space: ")+StorageGuard.format(needed)).font(.caption2).foregroundStyle(.secondary)
                        }
                        if let problem=group.problem { Text(problem).font(.caption).foregroundStyle(.orange) }
                        if let total=center.plans[group.planKey] {
                            HStack {
                                Text(t("Esperando partes: ", "Waiting for volumes: ")+"\(group.files.count)/\(total)").font(.caption).foregroundStyle(settings.accent)
                                Spacer()
                                Button(t("Cancelar plan","Cancel plan")) { center.cancelPlan(group) }.font(.caption)
                            }
                        }
                        if group.multipart {
                            DisclosureGroup(t("Ver partes","Show volumes")) {
                                ForEach(group.files,id:\.self) { url in Text(url.lastPathComponent).font(.caption).frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,3) }
                            }.font(.caption)
                        }
                    }.padding(15).modifier(GlassSurface(cornerRadius:21,tint:.white.opacity(0.07)))
                }
                Text(t("Destino: ","Destination: ")+manager.destinationDisplayName)
                    .font(.caption2).foregroundStyle(.secondary)
                if !downloadsIdle { Text(t("Espera a que terminen las descargas activas para extraer.","Wait until active downloads finish before extracting.")).font(.caption).foregroundStyle(.orange) }
            }.padding(.horizontal,16).padding(.bottom,24)
        }
        .onAppear { reload() }
        .onChange(of:center.busy) { busy in if !busy { reload() } }
        .onChange(of:manager.items.filter { $0.state == .completed }.map(\.id)) { _ in reload() }
        .alert(t("Confirmar partes","Confirm volumes"),isPresented:$confirm) {
            TextField(t("Cantidad total de partes","Total volume count"),text:$countText).keyboardType(.numberPad)
            Button(t("Procesar","Process")) {
                if let group=selected, group.problem==nil, downloadsIdle, Int(countText)==group.files.count {
                    center.enqueue([group],folder:manager.destinationFolderURL,password:password)
                } else { pickerError=t("La cantidad no coincide con los archivos detectados.","The count does not match the detected files."); showError=true }
            }
            Button(t("Automático al completar","Automatic when complete")) {
                if let group=selected, let total=Int(countText), total>=max(2,group.files.count), total<=10000, imported.isEmpty {
                    center.plan(group,count:total,folder:manager.destinationFolderURL,items:manager.items,idle:downloadsIdle)
                } else { pickerError=t("Indica el total de partes de la descarga (no de archivos importados).","Enter total download volumes (not imported files)."); showError=true }
            }
            Button(t("Cancelar","Cancel"),role:.cancel) { }
        } message: {
            Text(t("Comprueba el número total de partes del archivo original. No se borrarán las fuentes.","Check the original archive's total volume count. Sources will not be deleted."))
        }
        .alert(t("Aviso","Notice"),isPresented:$showError) { Button("OK",role:.cancel){} } message:{ Text(pickerError) }
        .onDisappear { scoped.forEach { $0.stopAccessingSecurityScopedResource() }; scoped=[]; imported=[] }
    }
    private func receiveFiles(_ urls: [URL]) {
        for url in urls where !imported.contains(url) {
            if url.startAccessingSecurityScopedResource() { scoped.append(url) }
            imported.append(url)
        }
        reload()
        if !urls.isEmpty && !groups.contains(where: { group in group.files.contains(where: { urls.contains($0) }) }) {
            pickerError=t("No se detectaron archivos compatibles o accesibles. Selecciona los ZIP, RAR, 7Z o todas sus partes.", "No supported or accessible archives found. Select ZIP, RAR, 7Z or all their volumes.")
            showError=true
        }
    }
    private func reload() { groups=ArchiveCatalog.groups(manager.listDestinationFiles()+imported) }
}
