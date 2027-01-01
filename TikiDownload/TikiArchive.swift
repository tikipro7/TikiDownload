import Foundation
import Darwin
import SwiftUI
import UniformTypeIdentifiers
import UIKit
import QuickLook

private enum ArchiveDiagnostics {
    private static let queue=DispatchQueue(label:"TikiArchive.diagnostics",qos:.utility)
    static var url:URL { FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("TikiArchive-diagnostics.txt") }
    static func record(_ message:String) {
        NSLog("TikiArchive: %@",message)
        queue.async {
            let file=url
            let previous=(try? String(contentsOf:file,encoding:.utf8)) ?? ""
            let line=ISO8601DateFormatter().string(from:Date())+" "+message+"\n"
            let bounded=String((previous+line).suffix(32768))
            try? bounded.write(to:file,atomically:true,encoding:.utf8)
        }
    }
}

final class ArchiveScopeLease: @unchecked Sendable {
    private var urls:[URL]=[]
    private let lock=NSLock()
    private var retained:[ArchiveScopeLease]=[]
    func retain(_ lease:ArchiveScopeLease) { lock.lock(); defer { lock.unlock() }; retained.append(lease) }
    func add(_ url:URL) {
        lock.lock(); defer { lock.unlock() }
        if !urls.contains(url), url.startAccessingSecurityScopedResource() { urls.append(url) }
    }
    deinit { urls.forEach { $0.stopAccessingSecurityScopedResource() } }
}
struct ArchiveSet: Identifiable, Sendable {
    let name: String
    let files: [URL]
    let kind: String
    let problem: String?
    var lease:ArchiveScopeLease? = nil
    var id: String { files.first?.path ?? name }
    var multipart: Bool { ["RAR parts", "Numbered archive", "Split ZIP", "RAR volumes", "Raw parts"].contains(kind) }
    var planKey: String { (files.first?.deletingLastPathComponent().path ?? "") + "|" + kind + "|" + name.lowercased() }
}

enum ArchiveCatalog {
    // Formatos que libarchive abre de verdad con los filtros de esta build
    // (zlib, lzma, zstd, lz4, bzip2 del SDK y los internos). DMG no está:
    // libarchive no tiene lector UDIF, así que no se promete. EXE solo si es
    // autoextraíble ZIP/CAB/RAR; un .exe normal da error claro al abrirlo.
    static let singleExtensions: Set<String> = [
        "zip","rar","7z","ipa","tar","tgz","tbz2","tbz","txz","tzst","tlz4","taz",
        "gz","bz2","xz","lzma","zst","lz4","lz","z",
        "iso","cab","epub","apk","jar","war","ear","xar","cpio","lzh","lha",
        "ar","deb","rpm","mtree","warc","exe"
    ]
    // Nunca extracción automática de paquetes de app/libro ni ejecutables,
    // aunque el automático esté encendido; a mano sí se pueden abrir.
    static let neverAutomatic: Set<String> = ["APK","EPUB","EXE","IPA","DMG","JAR","WAR","EAR","XAR"]
    static let formatChips = ["ZIP","RAR","7Z","TAR","TAR.GZ","TAR.BZ2","TAR.XZ","TAR.ZST","TAR.LZ4","TGZ","TXZ","GZ","BZ2","XZ","LZMA","ZST","LZ4","LZ","Z","ISO","CAB","CPIO","AR","DEB","RPM","XAR","LHA","MTREE","WARC","EPUB","APK","JAR","IPA"]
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
            } else if let m = match(n, #"^(.+)\.(zip|rar|7z|tar|iso)\.([0-9]{3,})$"#), let i = Int(m[3]) {
                base=m[1]+"."+m[2]; kind="Numbered archive"; index=i
            } else if let m = match(n, #"^(.+)\.z([0-9]{2,})$"#), let i=Int(m[2]) {
                base=m[1]; kind="Split ZIP"; index=i
            } else if let m = match(n, #"^(.+)\.r([0-9]{2,})$"#), let i=Int(m[2]), i < Int.max {
                base=m[1]; kind="RAR volumes"; index=i+1
            } else if let m = match(n, #"^(.+)\.zip$"#), zipSplit.contains(key(url,m[1])) {
                base=m[1]; kind="Split ZIP"; index=Int.max
            } else if let m = match(n, #"^(.+)\.rar$"#), rarSplit.contains(key(url,m[1])) {
                base=m[1]; kind="RAR volumes"; index=0
            } else if let m = match(n, #"^(.+)\.tar\.(gz|bz2|xz|lzma|zst|lz4|lz|z)$"#) {
                // Compuesto: el nombre sale sin la doble extensión.
                single.append(ArchiveSet(name: m[1], files:[url], kind:"TAR."+m[2].uppercased(), problem:nil))
                continue
            } else if singleExtensions.contains(url.pathExtension.lowercased()) {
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
                problem=L10n.t("Falta una parte o está duplicada","Missing or duplicate volume")
            }
            if kind=="Split ZIP" && sorted.last?.number != Int.max { problem=L10n.t("Falta el ZIP final","Missing final .zip") }
            if sorted.count < 2 { problem=L10n.t("Solo hay una parte","Only one volume") }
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

struct ArchiveEntryInfo: Identifiable, Sendable {
    let id: UInt64
    let path: String
    let size: Int64
    let directory: Bool
    let safe: Bool
}
private final class ArchiveListing: @unchecked Sendable {
    var entries:[ArchiveEntryInfo]=[]
    let progress:ArchiveProgress
    let offset:UInt64
    var more=false
    init(_ progress:ArchiveProgress,offset:UInt64) { self.progress=progress; self.offset=offset }
}
private func archiveListCallback(_ context:UnsafeMutableRawPointer?, _ id:UInt64, _ path:UnsafePointer<CChar>?, _ size:Int64, _ directory:Int32, _ safe:Int32)->Int32 {
    guard let context, let path else { return 0 }
    let validName=String(validatingUTF8:path)
    let name=validName ?? String(cString:path)
    let listing=Unmanaged<ArchiveListing>.fromOpaque(context).takeUnretainedValue()
    guard listing.progress.update(0,Int(clamping:id)) else { return 0 }
    if id < listing.offset { return 1 }
    if listing.entries.count >= 500 { listing.more=true; return 2 }
    listing.entries.append(ArchiveEntryInfo(id:id,path:name,size:size,directory:directory != 0,safe:safe != 0 && validName != nil))
    return 1
}

enum ArchiveWorker {
    static func error(_ message: String) -> NSError { NSError(domain:"TikiArchive",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }

    // Coordinate access to the original provider files (Files/iCloud/external providers).
    // The archive reader opens these URLs in-place; no full archive copy is created.
    private static func withCoordinatedReads<T>(_ urls: [URL], body: ([URL]) throws -> T) throws -> T {
        guard urls.count <= 256 else { throw error(L10n.t("Demasiadas partes del archivo (máximo 256)","Too many archive volumes (maximum 256)")) }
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
            guard let result else { throw error(L10n.t("No se pudo coordinar el acceso a los archivos de origen","Unable to coordinate source file access")) }
            return try result.get()
        }
        return try visit(0)
    }

    static func list(_ group:ArchiveSet,password:String,progress:ArchiveProgress,offset:UInt64=0) throws -> ([ArchiveEntryInfo],Bool) {
        if let problem=group.problem { throw error(problem) }
        let lease=group.lease
        defer { withExtendedLifetime(lease) {} }
        let grants=group.files.filter { $0.startAccessingSecurityScopedResource() }
        defer { grants.forEach { $0.stopAccessingSecurityScopedResource() } }
        return try withCoordinatedReads(group.files) { urls in
            let strings=urls.map { strdup($0.path) }
            defer { strings.forEach { free($0) } }
            guard strings.allSatisfy({$0 != nil}) else { throw error(L10n.t("Sin memoria","Out of memory")) }
            var paths:[UnsafePointer<CChar>?]=strings.map { $0.map { UnsafePointer($0) } }; paths.append(nil)
            let listing=ArchiveListing(progress,offset:offset)
            var message=[CChar](repeating:0,count:2048)
            let result=withExtendedLifetime(listing) {
                paths.withUnsafeMutableBufferPointer { list in
                    password.withCString { pass in
                        message.withUnsafeMutableBufferPointer { err in
                            td_list_archive(list.baseAddress,pass,archiveListCallback,Unmanaged.passUnretained(listing).toOpaque(),err.baseAddress,err.count)
                        }
                    }
                }
            }
            guard result==0 else { throw error(String(cString:message)) }
            return (listing.entries,listing.more)
        }
    }

    static func run(_ group: ArchiveSet, destination: URL, password: String, progress: ArchiveProgress, selection:[ArchiveEntryInfo]?=nil, previewLimit:UInt64?=nil) throws -> URL {
        let fm=FileManager.default
        let lease=group.lease
        defer { withExtendedLifetime(lease) {} }
        let accessed=group.files.filter { $0.startAccessingSecurityScopedResource() }
        let destinationAccess=destination.startAccessingSecurityScopedResource()
        defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() }; if destinationAccess { destination.stopAccessingSecurityScopedResource() } }
        if let problem=group.problem { throw error(problem) }
        progress.protect(destination)
        // All archive volumes are streamed from their original URLs. Never concatenate
        // numbered parts into a second full-size temporary archive.
        guard !StorageGuard.insufficient(destination) else { throw error(L10n.t("Espacio insuficiente","Insufficient storage")) }
        let staging=destination.appendingPathComponent(".tikiarchive-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:staging,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:staging) }
        let safe=group.name.trimmingCharacters(in:.whitespacesAndNewlines)
        let name=(safe.isEmpty || safe=="." || safe=="..") ? L10n.t("Archivo","Archive") : safe
        let source=staging.appendingPathComponent("Extracted",isDirectory:true)
        try fm.createDirectory(at:source,withIntermediateDirectories:false)
        try withCoordinatedReads(group.files) { coordinatedFiles in
            let strings=coordinatedFiles.map { strdup($0.path) }
            defer { strings.forEach { free($0) } }
            guard strings.allSatisfy({ $0 != nil }) else { throw error(L10n.t("Sin memoria","Out of memory")) }
            var paths:[UnsafePointer<CChar>?]=strings.map { $0.map { UnsafePointer($0) } }
            paths.append(nil)
            var message=[CChar](repeating:0,count:2048)
            let context=Unmanaged.passUnretained(progress).toOpaque()
            func extract(usingRust: Bool) -> Int32 {
                withExtendedLifetime(progress) {
                    paths.withUnsafeMutableBufferPointer { list in
                        source.path.withCString { root in
                            password.withCString { pass in
                                message.withUnsafeMutableBufferPointer { err in
                                    usingRust ? td_rust_extract(list.baseAddress,root,pass,archiveCallback,context,err.baseAddress,err.count) : td_extract(list.baseAddress,root,pass,archiveCallback,context,err.baseAddress,err.count)
                                }
                            }
                        }
                    }
                }
            }
            var result:Int32
            if let selection {
                let sorted=selection.sorted { $0.id < $1.id }
                guard !sorted.isEmpty, sorted.allSatisfy({ $0.safe }) else { throw error(L10n.t("Selección no válida","Invalid selection")) }
                let names=sorted.map { strdup($0.path) }
                defer { names.forEach { free($0) } }
                guard names.allSatisfy({$0 != nil}) else { throw error(L10n.t("Sin memoria","Out of memory")) }
                var pointers:[UnsafePointer<CChar>?]=names.map { $0.map { UnsafePointer($0) } }
                let indices=sorted.map(\.id)
                result=withExtendedLifetime(progress) {
                    paths.withUnsafeMutableBufferPointer { list in
                        indices.withUnsafeBufferPointer { ids in
                            pointers.withUnsafeMutableBufferPointer { pathsToExtract in
                                source.path.withCString { root in
                                    password.withCString { pass in
                                        message.withUnsafeMutableBufferPointer { err in
                                            if let limit=previewLimit {
                                                guard ids.count==1 else { return -1 }
                                                return td_extract_preview(list.baseAddress,root,pass,ids[0],pathsToExtract[0],limit,archiveCallback,context,err.baseAddress,err.count)
                                            }
                                            return td_extract_selected(list.baseAddress,root,pass,ids.baseAddress,pathsToExtract.baseAddress,ids.count,archiveCallback,context,err.baseAddress,err.count)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            } else { result=extract(usingRust:true) }
            if selection == nil && result == -2 && !progress.snapshot.2 {
                // Rust panic: discard only the private, uncommitted output.
                try fm.removeItem(at:source)
                try fm.createDirectory(at:source,withIntermediateDirectories:false)
                _ = progress.update(0,0)
                result=extract(usingRust:false)
            }
            if progress.outOfSpace { throw error(L10n.t("Espacio insuficiente","Insufficient storage")) }
            guard result==0 else { throw error(String(cString:message)) }
        }
        if progress.snapshot.2 { throw CancellationError() }
        var target=destination.appendingPathComponent(name+L10n.t(" · Extraído"," · Extracted"))
        var n=2
        while fm.fileExists(atPath:target.path) {
            target=destination.appendingPathComponent(name+L10n.t(" · Extraído (\(n))"," · Extracted (\(n))"))
            n+=1
        }
        try fm.moveItem(at:source,to:target)
        return target
    }

    // Crear ZIP sin contraseña (deflate). Los originales solo se leen: nunca
    // se borran ni se modifican. Se escribe a un temporal en el destino y se
    // mueve al final; si algo falla o se cancela, solo se borra ese temporal.
    static func createZip(sources:[URL], destination:URL, baseName:String, progress:ArchiveProgress) throws -> URL {
        let fm=FileManager.default
        let accessed=sources.filter { $0.startAccessingSecurityScopedResource() }
        let destinationAccess=destination.startAccessingSecurityScopedResource()
        defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() }; if destinationAccess { destination.stopAccessingSecurityScopedResource() } }
        progress.protect(destination)
        func clean(_ component:String) -> String {
            let cleaned=component.replacingOccurrences(of:"\\",with:"_").replacingOccurrences(of:":",with:"_").replacingOccurrences(of:"/",with:"_")
            return (cleaned.isEmpty || cleaned=="." || cleaned=="..") ? L10n.t("archivo","file") : cleaned
        }
        var entries:[(url:URL,name:String)]=[]
        var seenNames=Set<String>()
        var total:Int64=0
        @discardableResult func add(_ url:URL, _ name:String) throws -> String {
            guard entries.count < 10000 else { throw error(L10n.t("Demasiados archivos para un ZIP (máximo 10000)","Too many files for one ZIP (maximum 10000)")) }
            var unique=name
            var suffix=2
            while seenNames.contains(unique) {
                let ns=unique as NSString
                let ext=ns.pathExtension
                unique=ext.isEmpty ? unique+" (\(suffix))" : ns.deletingPathExtension+" (\(suffix))."+ext
                suffix+=1
            }
            seenNames.insert(unique)
            entries.append((url,unique))
            return unique
        }
        for source in sources {
            let values=try? source.resourceValues(forKeys:[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            if values?.isSymbolicLink == true { continue }
            if values?.isDirectory == true {
                let top=try add(source,clean(source.lastPathComponent))
                let basePath=source.standardizedFileURL.path
                if let walker=fm.enumerator(at:source,includingPropertiesForKeys:[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey],options:[]) {
                    for case let child as URL in walker {
                        let childValues=try? child.resourceValues(forKeys:[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                        if childValues?.isSymbolicLink == true { continue }
                        guard childValues?.isDirectory == true || childValues?.isRegularFile == true else { continue }
                        let childPath=child.standardizedFileURL.path
                        let relative=childPath.hasPrefix(basePath+"/") ? String(childPath.dropFirst(basePath.count+1)) : child.lastPathComponent
                        let parts=relative.split(separator:"/").map { clean(String($0)) }
                        guard !parts.isEmpty else { continue }
                        if childValues?.isRegularFile == true {
                            let size=Int64(childValues?.fileSize ?? 0)
                            total=total>Int64.max-size ? Int64.max : total+size
                        }
                        try add(child,([top]+parts).joined(separator:"/"))
                    }
                }
            } else if values?.isRegularFile == true {
                let size=Int64(values?.fileSize ?? 0)
                total=total>Int64.max-size ? Int64.max : total+size
                try add(source,clean(source.lastPathComponent))
            }
        }
        guard !entries.isEmpty else { throw error(L10n.t("No hay archivos para comprimir","There are no files to compress")) }
        // Estimación previa: el ZIP no debería pasar del tamaño de entrada.
        guard !StorageGuard.insufficient(destination,extra:total) else {
            throw error(L10n.t("Espacio insuficiente para crear el ZIP (se estiman ","Insufficient storage to create the ZIP (estimated ")+StorageGuard.format(total)+")")
        }
        var stem=baseName.trimmingCharacters(in:.whitespacesAndNewlines)
        if stem.lowercased().hasSuffix(".zip") { stem=String(stem.dropLast(4)) }
        stem=clean(stem)
        if stem==L10n.t("archivo","file") && baseName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            stem=sources.count==1 ? clean(sources[0].deletingPathExtension().lastPathComponent) : L10n.t("Archivo","Archive")
        }
        let temporary=destination.appendingPathComponent(".tikizip-"+UUID().uuidString+".partial")
        defer { try? fm.removeItem(at:temporary) }
        let pathStrings=entries.map { strdup($0.url.path) }
        let nameStrings=entries.map { strdup($0.name) }
        defer { pathStrings.forEach { free($0) }; nameStrings.forEach { free($0) } }
        guard pathStrings.allSatisfy({ $0 != nil }), nameStrings.allSatisfy({ $0 != nil }) else { throw error(L10n.t("Sin memoria","Out of memory")) }
        var paths:[UnsafePointer<CChar>?]=pathStrings.map { $0.map { UnsafePointer($0) } }
        var names:[UnsafePointer<CChar>?]=nameStrings.map { $0.map { UnsafePointer($0) } }
        var message=[CChar](repeating:0,count:2048)
        let context=Unmanaged.passUnretained(progress).toOpaque()
        let result=withExtendedLifetime(progress) {
            paths.withUnsafeMutableBufferPointer { pathList in
                names.withUnsafeMutableBufferPointer { nameList in
                    temporary.path.withCString { output in
                        message.withUnsafeMutableBufferPointer { err in
                            td_create_zip(pathList.baseAddress,nameList.baseAddress,entries.count,output,archiveCallback,context,err.baseAddress,err.count)
                        }
                    }
                }
            }
        }
        if progress.outOfSpace { throw error(L10n.t("Espacio insuficiente","Insufficient storage")) }
        guard result==0 else { throw error(String(cString:message)) }
        if progress.snapshot.2 { throw CancellationError() }
        var target=destination.appendingPathComponent(stem+".zip")
        var n=2
        while fm.fileExists(atPath:target.path) {
            target=destination.appendingPathComponent(stem+" (\(n)).zip")
            n+=1
        }
        try fm.moveItem(at:temporary,to:target)
        return target
    }
}

struct ArchiveHistoryEntry: Codable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let kind: String
    let date: Date
    let success: Bool
    let outputPath: String?
    let detail: String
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
    @Published private(set) var history: [ArchiveHistoryEntry] = {
        guard let data=UserDefaults.standard.data(forKey:"td.archive.history"),
              let decoded=try? JSONDecoder().decode([ArchiveHistoryEntry].self,from:data) else { return [] }
        return decoded
    }()
    private var progress:ArchiveProgress?
    private var pending:[(ArchiveSet,URL,String,[ArchiveEntryInfo]?)]=[]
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
            guard planned || (automatic && !ArchiveCatalog.neverAutomatic.contains(group.kind) && newlyCompleted && (!group.multipart || group.kind=="Split ZIP")) else { continue }
            let signature=group.files.map(\.path).joined(separator:"|") + "|" + completed.filter { item in group.files.contains { $0.lastPathComponent == item.localFileName } }.map { $0.id.uuidString }.sorted().joined(separator:"|")
            guard attempted.insert(signature).inserted else { continue }
            if planned { plans.removeValue(forKey:group.planKey); UserDefaults.standard.set(plans,forKey:"td.archive.plans") }
            pending.append((group,folder,"",nil))
        }
        startNext()
    }

    func plan(_ group:ArchiveSet, count:Int, folder:URL, items:[DownloadItem], idle:Bool) {
        plans[group.planKey]=count
        UserDefaults.standard.set(plans,forKey:"td.archive.plans")
        message=L10n.t("Esperando \(count) partes","Waiting for \(count) volumes")
        observe(items,folder:folder,idle:idle)
    }
    func cancelPlan(_ group:ArchiveSet) {
        plans.removeValue(forKey:group.planKey)
        UserDefaults.standard.set(plans,forKey:"td.archive.plans")
    }
    func enqueue(_ groups:[ArchiveSet], folder:URL, password:String, selection:[ArchiveEntryInfo]?=nil) {
        guard !busy else { return }
        for group in groups where group.problem==nil { pending.append((group,folder,password,selection)) }
        startNext()
    }
    func cancel() { pending.removeAll(); progress?.cancel() }

    private func recordHistory(name:String, kind:String, success:Bool, output:URL?, detail:String) {
        let entry=ArchiveHistoryEntry(id:UUID(),name:name,kind:kind,date:Date(),success:success,outputPath:output?.path,detail:detail)
        history=Array(([entry]+history).prefix(50))
        if let data=try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data,forKey:"td.archive.history")
        }
    }
    func clearHistory() {
        history=[]
        UserDefaults.standard.removeObject(forKey:"td.archive.history")
    }

    func createZip(sources:[URL], lease:ArchiveScopeLease?, folder:URL, name:String) {
        guard !busy, !sources.isEmpty else { return }
        busy=true
        operation=name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? L10n.t("Crear ZIP","Create ZIP") : name
        bytes=0; entries=0; message=""; lastOutput=nil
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
            let grant=folder.startAccessingSecurityScopedResource()
            let fileGrants=sources.filter { $0.startAccessingSecurityScopedResource() }
            defer { if grant { folder.stopAccessingSecurityScopedResource() }; fileGrants.forEach { $0.stopAccessingSecurityScopedResource() }; withExtendedLifetime(lease) {} }
            do {
                let output=try await Task.detached(priority:.utility) { try ArchiveWorker.createZip(sources:sources,destination:folder,baseName:name,progress:tracker) }.value
                self.lastOutput=output
                self.message=L10n.t("ZIP creado: ","ZIP created: ")+output.lastPathComponent
                self.recordHistory(name:output.lastPathComponent,kind:"ZIP",success:true,output:output,detail:L10n.t("ZIP creado sin contraseña","ZIP created without password"))
            } catch {
                self.message="Error: "+error.localizedDescription
                self.recordHistory(name:self.operation,kind:"ZIP",success:false,output:nil,detail:error.localizedDescription)
            }
            poll.cancel()
            let snapshot=tracker.snapshot
            self.bytes=snapshot.0; self.entries=snapshot.1
            self.busy=false; self.progress=nil; self.worker=nil
            self.startNext()
        }
    }

    private func startNext() {
        guard !busy,!pending.isEmpty else { return }
        let (group,folder,password,selection)=pending.removeFirst()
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
                let output=try await Task.detached(priority:.utility) { try ArchiveWorker.run(group,destination:folder,password:password,progress:tracker,selection:selection) }.value
                self.lastOutput=output
                self.message=L10n.t("Guardado: ","Saved: ")+output.lastPathComponent
                self.recordHistory(name:group.name,kind:group.kind,success:true,output:output,detail:output.lastPathComponent)
            } catch {
                var detail=error.localizedDescription
                if group.kind=="EXE" {
                    detail+=L10n.t(" Solo se abren .exe autoextraíbles ZIP/CAB/RAR; un programa normal no es un archivo comprimido."," Only self-extracting ZIP/CAB/RAR .exe files can be opened; a normal program is not an archive.")
                }
                self.message="Error: "+detail
                self.recordHistory(name:group.name,kind:group.kind,success:false,output:nil,detail:detail)
            }
            poll.cancel()
            let snapshot=tracker.snapshot
            self.bytes=snapshot.0; self.entries=snapshot.1
            self.busy=false; self.progress=nil; self.worker=nil
            self.startNext()
        }
    }
}

// Retain delegate for the entire native presentation. Never scan provider files in the callback.
@MainActor final class ArchivePickerSession: NSObject, ObservableObject, UIDocumentPickerDelegate {
    private var picker:UIDocumentPickerViewController?
    private var completion:(([URL],ArchiveScopeLease)->Void)?
    private var cancelled:(()->Void)?
    func open(folder:Bool,multiple:Bool,onPick:@escaping ([URL],ArchiveScopeLease)->Void,onCancel:@escaping ()->Void) {
        guard picker?.presentingViewController == nil else { return }
        guard let root=UIApplication.shared.connectedScenes.compactMap({$0 as? UIWindowScene}).first(where:{$0.activationState == .foregroundActive})?.windows.first(where:{$0.isKeyWindow})?.rootViewController else { onCancel(); return }
        var presenter=root
        while let next=presenter.presentedViewController { presenter=next }
        let controller=UIDocumentPickerViewController(forOpeningContentTypes:folder ? [.folder] : [.item],asCopy:false)
        controller.allowsMultipleSelection = !folder && multiple
        controller.delegate=self
        picker=controller; completion=onPick; cancelled=onCancel
        presenter.present(controller,animated:true)
    }
    func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]) {
        guard picker === controller else { return }
        let lease=ArchiveScopeLease()
        urls.forEach { lease.add($0) }
        let done=completion
        picker=nil; completion=nil; cancelled=nil
        DispatchQueue.main.async { done?(urls,lease) }
    }
    func documentPickerWasCancelled(_ controller:UIDocumentPickerViewController) {
        guard picker === controller else { return }
        let done=cancelled
        picker=nil; completion=nil; cancelled=nil
        done?()
    }
}

struct ArchiveView: View {
    @EnvironmentObject private var manager:DownloadManager
    @EnvironmentObject private var settings:AppSettings
    @ObservedObject var center:ArchiveCenter
    @State private var groups:[ArchiveSet]=[]
    @State private var imported:[URL]=[]
    @State private var lease=ArchiveScopeLease()
    @StateObject private var nativePicker=ArchivePickerSession()
    @State private var scanTask:Task<Void,Never>?
    @State private var scanning=false
    @State private var pickerStatus=""
    @State private var explore:ArchiveSet?
    @State private var password=""
    @State private var selected:ArchiveSet?
    @State private var confirm=false
    @State private var countText=""
    @State private var pickerError=""
    @State private var showError=false
    @StateObject private var remoteZip=RemoteZipCenter()
    @State private var remoteZipURL=""
    @State private var zipSources:[URL]=[]
    @State private var zipLease=ArchiveScopeLease()
    @State private var zipName=""

    private var downloadsIdle: Bool {
        !manager.items.contains { $0.state == .downloading || $0.state == .verifying || $0.state == .queued }
    }
    private func t(_ es:String,_ en:String)->String { settings.text(es,en) }
    // kind is an internal identifier (comparisons/planKey); translate only for display.
    private func displayKind(_ kind:String)->String {
        switch kind {
        case "RAR parts": return t("RAR en partes","RAR parts")
        case "Numbered archive": return t("Archivo numerado","Numbered archive")
        case "Split ZIP": return t("ZIP dividido","Split ZIP")
        case "RAR volumes": return t("Volúmenes RAR","RAR volumes")
        case "Raw parts": return t("Partes crudas","Raw parts")
        case "EXE": return t("EXE autoextraíble","Self-extracting EXE")
        default: return kind
        }
    }
    var body:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:14) {
                StoragePanel(folder:manager.destinationFolderURL,remaining:nil,extra:nil,
                             detail:t("Lee los archivos originales directamente, sin duplicarlos. Solo ocupa espacio para el contenido extraído y temporales pequeños.","Reads original files directly without duplicating them. Storage is needed only for extracted contents and small temporary files."))
                VStack(alignment:.leading,spacing:12) {
                    HStack(spacing:13) {
                        Image(systemName:"archivebox.fill")
                            .font(.system(size:27,weight:.semibold)).foregroundStyle(.white)
                            .frame(width:56,height:56)
                            .background(LinearGradient(colors:[settings.accent,settings.accentDeep],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:17))
                        VStack(alignment:.leading,spacing:4) {
                            Text("TikiArchive").font(.title2.bold())
                            Text(t("Extractor y compresor · archivos grandes","Extractor and compressor · large archives")).font(.caption).foregroundStyle(.secondary)
                            Text(t("Contraseña, partidos, vista previa y crear ZIP","Password, split archives, preview, and ZIP creation")).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:62),spacing:6)],alignment:.leading,spacing:6) {
                        ForEach(ArchiveCatalog.formatChips,id:\.self) { chip in
                            Text(chip).font(.caption2.bold()).lineLimit(1)
                                .padding(.horizontal,8).padding(.vertical,4)
                                .background(settings.accent.opacity(0.14),in:Capsule())
                                .foregroundStyle(settings.accent)
                        }
                    }
                    Text(t("También: partidos ZIP/RAR y numerados, TAR.LZMA/LZ/Z, WAR/EAR, LZH y EXE autoextraíble. DMG no: libarchive no lo abre. Contraseña ZIP tradicional sí; ZIP con AES no en esta versión.","Also: split ZIP/RAR and numbered parts, TAR.LZMA/LZ/Z, WAR/EAR, LZH, and self-extracting EXE. No DMG: libarchive cannot open it. Traditional ZIP passwords work; AES ZIP does not in this version."))
                        .font(.caption2).foregroundStyle(.secondary)
                    Toggle(t("Extracción automática","Automatic extraction"),isOn:$center.automatic)
                    Text(t("El automático nunca abre APK, EPUB, EXE, IPA ni paquetes JAR/WAR/EAR/XAR: esos solo a mano.","Automatic mode never opens APK, EPUB, EXE, IPA, or JAR/WAR/EAR/XAR packages: those are manual only."))
                        .font(.caption2).foregroundStyle(.secondary)
                    Text(t("Procesa archivos individuales o divididos. Lee cada volumen desde su ubicación original y transmite la extracción en bloques; no crea una copia completa del comprimido. Para conjuntos divididos, selecciona todas las partes y confirma el total. Conserva los originales.","Process single or split archives. Reads each volume in place and streams extraction in blocks; it does not create a full copy of the compressed archive. For split sets, select every part and confirm the total. Original files are preserved."))
                        .font(.caption).foregroundStyle(.secondary)
                    Label(t("Modo archivos grandes: admite salidas de 100 GB o más si hay espacio suficiente. Reserva 512 MiB libres.","Large archive mode: supports 100 GB+ output when sufficient storage is available. Keeps a 512 MiB free-space reserve."),systemImage:"externaldrive.badge.checkmark")
                        .font(.caption2).foregroundStyle(.secondary)
                    Text(t("Mantén TikiDownload abierta durante la extracción. iOS puede suspender una app en segundo plano; una extracción interrumpida debe iniciarse de nuevo.","Keep TikiDownload open during extraction. iOS may suspend a background app; an interrupted extraction must be started again."))
                        .font(.caption2).foregroundStyle(.orange)
                }.padding(17).modifier(GlassSurface(cornerRadius:26,tint:settings.accent.opacity(0.15)))
                VStack(alignment:.leading,spacing:11) {
                    HStack(spacing:10) {
                        Image(systemName:"doc.zipper").font(.title2).foregroundStyle(settings.accent)
                        VStack(alignment:.leading,spacing:3) {
                            Text(t("Crear ZIP","Create ZIP")).font(.headline)
                            Text(t("Comprime archivos o una carpeta. Sin contraseña; los originales no se borran ni se modifican.","Compress files or a folder. No password; originals are never deleted or modified.")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    HStack(spacing:10) {
                        Button { openZipPicker(folder:false) } label: {
                            Label(t("Elegir archivos","Choose files"),systemImage:"doc.badge.plus").frame(maxWidth:.infinity)
                        }.buttonStyle(.bordered).disabled(center.busy)
                        Button { openZipPicker(folder:true) } label: {
                            Label(t("Elegir carpeta","Choose folder"),systemImage:"folder.badge.plus").frame(maxWidth:.infinity)
                        }.buttonStyle(.bordered).disabled(center.busy)
                    }
                    if !zipSources.isEmpty {
                        ForEach(zipSources,id:\.self) { url in
                            HStack(spacing:8) {
                                Image(systemName:"doc").foregroundStyle(settings.accent)
                                Text(url.lastPathComponent).font(.caption).lineLimit(1)
                                Spacer()
                                Button { zipSources.removeAll { $0 == url } } label: {
                                    Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)
                                }.buttonStyle(.plain).disabled(center.busy)
                                    .accessibilityLabel(t("Quitar de la lista","Remove from list"))
                            }
                        }
                        TextField(t("Nombre del ZIP (opcional)","ZIP name (optional)"),text:$zipName)
                            .autocorrectionDisabled()
                            .padding(12).background(.thinMaterial,in:RoundedRectangle(cornerRadius:14))
                        HStack(spacing:10) {
                            Button { zipSources=[]; zipLease=ArchiveScopeLease(); zipName="" } label: {
                                Text(t("Limpiar","Clear")).frame(maxWidth:.infinity)
                            }.buttonStyle(.bordered).disabled(center.busy)
                            Button {
                                center.createZip(sources:zipSources,lease:zipLease,folder:manager.destinationFolderURL,name:zipName)
                            } label: {
                                Label(t("Comprimir","Compress"),systemImage:"archivebox").frame(maxWidth:.infinity)
                            }.buttonStyle(.borderedProminent).disabled(center.busy)
                        }
                        Text(t("Se guarda en tu carpeta de descargas. Si ya existe un ZIP con ese nombre, se crea otro con sufijo; nunca se sobrescribe.","Saved to your downloads folder. If a ZIP with that name exists, a suffixed copy is created; nothing is overwritten."))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }.padding(15).modifier(GlassSurface(cornerRadius:24,tint:settings.accent.opacity(0.09)))
                VStack(alignment:.leading,spacing:11) {
                    Toggle(t("ZIP stream-extract remoto (experimental)","Remote ZIP stream-extract (experimental)"),isOn:$remoteZip.enabled)
                    Text(t("Modo aparte y apagado por defecto: pega un link directo a un .zip y extrae archivo por archivo con Range, sin guardar el ZIP completo y sin tocar tus descargas normales. Solo links directos sin login; no ZIP cifrado. Si el servidor no acepta Range, se detiene sin bajar nada.","Separate mode, off by default: paste a direct .zip link and extract file by file with Range, without storing the whole ZIP and without touching your normal downloads. Direct links only, no login; no encrypted ZIP. If the server rejects Range, it stops without downloading anything."))
                        .font(.caption).foregroundStyle(.secondary)
                    if remoteZip.enabled {
                        TextField(t("Link directo al .zip","Direct .zip link"),text:$remoteZipURL)
                            .textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled()
                            .padding(12).background(.thinMaterial,in:RoundedRectangle(cornerRadius:14))
                        HStack(spacing:10) {
                            Button { remoteZip.inspect(urlText:remoteZipURL) } label: {
                                Label(t("Ver contenido","Inspect"),systemImage:"list.bullet.rectangle").frame(maxWidth:.infinity)
                            }.buttonStyle(.bordered).disabled(remoteZip.busy)
                            Button { remoteZip.extractSelected(destination:manager.destinationFolderURL) } label: {
                                Label(t("Extraer elegidos","Extract selected"),systemImage:"arrow.down.doc").frame(maxWidth:.infinity)
                            }.buttonStyle(.borderedProminent)
                                .disabled(remoteZip.busy || remoteZip.selected.isEmpty || !downloadsIdle)
                        }
                        if remoteZip.busy {
                            ProgressView(value:remoteZip.progress)
                            Button(t("Cancelar","Cancel"),role:.destructive) { remoteZip.cancel() }.buttonStyle(.bordered)
                        }
                        if !remoteZip.status.isEmpty {
                            Text(remoteZip.status).font(.caption).textSelection(.enabled)
                        }
                        if !remoteZip.entries.isEmpty {
                            Text(t("Elegido: ","Selected: ") + StorageGuard.format(remoteZip.selectedUncompressed) + " · " + t("Libre: ","Free: ") + (StorageGuard.free(manager.destinationFolderURL).map { StorageGuard.format($0) } ?? "—"))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            ForEach(remoteZip.entries.prefix(200)) { entry in
                                HStack(spacing:9) {
                                    Button {
                                        if remoteZip.selected.contains(entry.id) { remoteZip.selected.remove(entry.id) }
                                        else if entry.supported && !entry.isDirectory { remoteZip.selected.insert(entry.id) }
                                    } label: {
                                        Image(systemName:remoteZip.selected.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(entry.supported ? settings.accent : .secondary)
                                    }.buttonStyle(.plain).disabled(!entry.supported || entry.isDirectory || remoteZip.busy)
                                    VStack(alignment:.leading,spacing:2) {
                                        Text(entry.path).font(.caption).lineLimit(2)
                                        Text(entry.isDirectory ? t("carpeta","folder") : StorageGuard.format(entry.uncompressedSize) + (entry.supported ? "" : " · " + t("no soportado","unsupported")))
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                            }
                            if remoteZip.entries.count > 200 {
                                Text(t("Se muestran 200 de ","Showing 200 of ") + String(remoteZip.entries.count) + t(" entradas; la extracción incluye todas las elegidas."," entries; extraction includes all selected."))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        if let output=remoteZip.outputFolder {
                            ShareLink(item:output) { Label(t("Compartir carpeta extraída","Share extracted folder"),systemImage:"square.and.arrow.up") }
                                .font(.caption)
                        }
                    }
                }.padding(15).modifier(GlassSurface(cornerRadius:24,tint:settings.accent.opacity(0.09)))
                VStack(alignment:.leading,spacing:11) {
                    HStack {
                        Button { openPicker(folder:false,multiple:true) } label: {
                            Label(t("Añadir archivos","Add files"),systemImage:"folder.badge.plus").frame(maxWidth:.infinity)
                        }.buttonStyle(.borderedProminent).disabled(center.busy)
                        Button { reload() } label: {
                            Label(t("Mis descargas","My downloads"),systemImage:"folder").frame(maxWidth:.infinity)
                        }.buttonStyle(.bordered)
                    }
                    Button { openPicker(folder:false,multiple:false) } label: {
                        Label(t("Abrir un archivo","Open one file"),systemImage:"doc").frame(maxWidth:.infinity)
                    }.buttonStyle(.bordered).disabled(center.busy)
                    Button { openPicker(folder:true,multiple:false) } label: {
                        Label(t("Abrir carpeta de Archivos","Open Files folder"),systemImage:"folder").frame(maxWidth:.infinity)
                    }.buttonStyle(.bordered).disabled(center.busy)
                    if scanning { ProgressView(t("Analizando archivos…","Scanning files…")) }
                    if !pickerStatus.isEmpty {
                        Text(pickerStatus).font(.caption).foregroundStyle(.secondary)
                    }
                    if !imported.isEmpty {
                        Text(t("Archivos seleccionados: ","Selected files: ")+String(imported.count)).font(.caption)
                    }
                    SecureField(t("Contraseña opcional","Optional password"),text:$password)
                        .textContentType(.password).padding(12)
                        .background(.thinMaterial,in:RoundedRectangle(cornerRadius:14))
                    if !imported.isEmpty {
                        Button(t("Quitar selección importada","Clear imported selection")) {
                            lease=ArchiveScopeLease(); imported=[]; reload()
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
                Text(t("MIS DESCARGAS Y ARCHIVOS DETECTADOS","MY DOWNLOADS AND DETECTED ARCHIVES")).font(.caption.bold()).tracking(1.4).foregroundStyle(.secondary)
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
                            Image(systemName:groupIcon(group)).font(.title2).foregroundStyle(settings.accent)
                            VStack(alignment:.leading,spacing:3) {
                                Text(group.name).font(.subheadline.bold()).lineLimit(2)
                                Text(displayKind(group.kind)+" · \(group.files.count) "+t("archivos","files")).font(.caption).foregroundStyle(.secondary)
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
                        Button {
                            explore=group
                        } label: {
                            Label(t("Ver contenido","Browse contents"),systemImage:"folder").frame(maxWidth:.infinity)
                        }.buttonStyle(.bordered).disabled(group.problem != nil || center.busy || !downloadsIdle)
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
                if !center.history.isEmpty {
                    VStack(alignment:.leading,spacing:10) {
                        HStack {
                            Label(t("Historial","History"),systemImage:"clock.arrow.circlepath").font(.headline)
                            Spacer()
                            Button(t("Borrar historial","Clear history"),role:.destructive) { center.clearHistory() }.font(.caption)
                        }
                        ForEach(center.history) { entry in
                            HStack(spacing:10) {
                                Image(systemName:entry.success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(entry.success ? Color.green : Color.orange)
                                VStack(alignment:.leading,spacing:2) {
                                    Text(entry.name).font(.caption.bold()).lineLimit(1)
                                    Text(displayKind(entry.kind)+" · "+entry.date.formatted(date:.abbreviated,time:.shortened)).font(.caption2).foregroundStyle(.secondary)
                                    if !entry.detail.isEmpty { Text(entry.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
                                }
                                Spacer()
                                if let path=entry.outputPath, FileManager.default.fileExists(atPath:path) {
                                    ShareLink(item:URL(fileURLWithPath:path)) { Image(systemName:"square.and.arrow.up") }
                                        .accessibilityLabel(t("Compartir salida","Share output"))
                                }
                            }
                        }
                    }.padding(15).modifier(GlassSurface(cornerRadius:22,tint:.white.opacity(0.07)))
                }
                if FileManager.default.fileExists(atPath:ArchiveDiagnostics.url.path) { ShareLink(item:ArchiveDiagnostics.url) { Label(t("Compartir diagnóstico","Share diagnostics"),systemImage:"doc.text") }.font(.caption) }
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
        .sheet(item:$explore) { group in
            ArchiveExplorerView(group:group,password:password,center:center,destination:manager.destinationFolderURL,downloadsIdle:downloadsIdle)
        }
    }
    private func groupIcon(_ group:ArchiveSet) -> String {
        if group.multipart { return "square.stack.3d.up.fill" }
        switch group.kind {
        case "ISO": return "opticaldisc.fill"
        case "APK","IPA": return "app.badge.fill"
        case "EPUB": return "book.fill"
        case "EXE": return "gearshape.2.fill"
        default: return "doc.zipper"
        }
    }
    private func openZipPicker(folder:Bool) {
        pickerStatus=t("Abriendo Archivos…","Opening Files…")
        nativePicker.open(folder:folder,multiple:!folder,onPick:{ urls,grant in
            zipLease.retain(grant)
            for url in urls where !zipSources.contains(url) { zipSources.append(url) }
            pickerStatus=t("Para comprimir: ","To compress: ")+String(zipSources.count)
        },onCancel:{ pickerStatus=t("Selección cancelada o ventana no disponible","Selection cancelled or window unavailable") })
    }
    private func openPicker(folder:Bool,multiple:Bool) {
        ArchiveDiagnostics.record(L10n.t("Abriendo selector nativo","Opening native picker"))
        pickerStatus=t("Abriendo Archivos…","Opening Files…")
        nativePicker.open(folder:folder,multiple:multiple,onPick:{ urls,grant in
            lease.retain(grant)
            pickerStatus=t("Archivos recibidos; leyendo…","Files received; reading…")
            ArchiveDiagnostics.record(L10n.t("Selector entregó \(urls.count) URL","Picker delivered \(urls.count) URLs"))
            Task {
                let received=await Task.detached(priority:.utility) {
                    if !folder { return urls }
                    return urls.flatMap { (try? FileManager.default.contentsOfDirectory(at:$0,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles])) ?? [] }
                }.value
                for url in received where !imported.contains(url) { imported.append(url) }
                pickerStatus=t("Archivos recibidos: ","Files received: ")+String(received.count)
                reload()
            }
        },onCancel:{ pickerStatus=t("Selección cancelada o ventana no disponible","Selection cancelled or window unavailable") })
    }
    private func reload() {
        scanTask?.cancel()
        let folder=manager.destinationFolderURL, external=imported, grant=lease
        scanning=true
        scanTask=Task {
            let result=await Task.detached(priority:.utility) {
                defer { withExtendedLifetime(grant) {} }
                let local=(try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles])) ?? []
                return ArchiveCatalog.groups(local+external)
            }.value
            guard !Task.isCancelled else { return }
            groups=result.map { item in
                var item=item
                if item.files.contains(where:{ external.contains($0) }) { item.lease=grant }
                return item
            }
            scanning=false
        }
    }
}

private struct ArchivePreview:Identifiable,Sendable {
    let root:URL
    let file:URL
    var id:URL { root }
}
private struct ArchiveQuickLook:UIViewControllerRepresentable {
    let file:URL
    func makeCoordinator()->Coordinator { Coordinator(file) }
    func makeUIViewController(context:Context)->QLPreviewController {
        let controller=QLPreviewController()
        controller.dataSource=context.coordinator
        return controller
    }
    func updateUIViewController(_ uiViewController:QLPreviewController,context:Context) {}
    final class Coordinator:NSObject,QLPreviewControllerDataSource {
        let file:URL
        init(_ file:URL) { self.file=file }
        func numberOfPreviewItems(in controller:QLPreviewController)->Int { 1 }
        func previewController(_ controller:QLPreviewController,previewItemAt index:Int)->QLPreviewItem { file as NSURL }
    }
}
struct ArchiveExplorerView: View {
    let group:ArchiveSet
    let password:String
    @ObservedObject var center:ArchiveCenter
    let destination:URL
    let downloadsIdle:Bool
    @EnvironmentObject private var settings:AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var entries:[ArchiveEntryInfo]=[]
    @State private var selected:[UInt64:ArchiveEntryInfo]=[:]
    @State private var offset:UInt64=0
    @State private var more=false
    @State private var prefix=""
    @State private var search=""
    @State private var loading=true
    @State private var failure=""
    @State private var tracker=ArchiveProgress()
    @State private var previewTracker:ArchiveProgress?
    @State private var preview:ArchivePreview?
    @State private var previewRoot:URL?
    @State private var previewError=""
    @State private var previewing=false
    private func t(_ es:String,_ en:String)->String { settings.text(es,en) }
    private var selectedIDs:Set<UInt64> { Set(selected.keys) }
    private var picked:[ArchiveEntryInfo] { Array(selected.values) }
    private var size:Int64 { picked.reduce(0) { sum,e in let n=max(0,e.size); return sum>Int64.max-n ? Int64.max : sum+n } }
    private struct Row:Identifiable {
        var id:String
        var name:String
        var folder:Bool
        var entries:[ArchiveEntryInfo]
    }
    private var rows:[Row] {
        var result:[String:Row]=[:]
        let query=search.trimmingCharacters(in:.whitespacesAndNewlines)
        for e in entries {
            let path=e.path.trimmingCharacters(in:CharacterSet(charactersIn:"/"))
            if !query.isEmpty {
                guard path.localizedCaseInsensitiveContains(query) else { continue }
                result["entry-\(e.id)"]=Row(id:"entry-\(e.id)",name:path,folder:false,entries:[e])
                continue
            }
            guard path.hasPrefix(prefix), path.count>prefix.count else { continue }
            let relative=String(path.dropFirst(prefix.count))
            guard let component=relative.split(separator:"/").first else { continue }
            let name=String(component)
            let folder=relative.contains("/") || e.directory
            let key=folder ? "folder-"+name : "entry-\(e.id)"
            if result[key] == nil { result[key]=Row(id:key,name:name,folder:folder,entries:[]) }
            result[key]?.entries.append(e)
        }
        return result.values.sorted { a,b in a.folder != b.folder ? a.folder : a.name.localizedStandardCompare(b.name) == .orderedAscending }
    }
    private func toggle(_ row:Row) {
        let ids=Set(row.entries.filter(\.safe).map(\.id))
        if ids.isSubset(of:selectedIDs) { for id in ids { selected.removeValue(forKey:id) } } else { for entry in row.entries where entry.safe && selected.count<5000 { selected[entry.id]=entry } }
    }
    private func canPreview(_ e:ArchiveEntryInfo)->Bool {
        e.safe && !e.directory && e.size>=0 && e.size<=16*1024*1024 &&
        ["png","jpg","jpeg","gif","heic","webp","pdf","txt","md","csv","json","xml","plist","rtf"].contains((e.path as NSString).pathExtension.lowercased())
    }
    private func openPreview(_ entry:ArchiveEntryInfo) {
        guard !previewing else { return }
        previewing=true; previewError=""
        let worker=ArchiveProgress(); previewTracker=worker
        let g=group,p=password
        Task {
            do {
                let result=try await Task.detached(priority:.utility) { () throws -> ArchivePreview in
                    let root=FileManager.default.temporaryDirectory.appendingPathComponent("TikiPreview-"+UUID().uuidString,isDirectory:true)
                    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
                    do {
                        let output=try ArchiveWorker.run(g,destination:root,password:p,progress:worker,selection:[entry],previewLimit:16*1024*1024)
                        let file=output.appendingPathComponent(entry.path)
                        guard !worker.snapshot.2, FileManager.default.fileExists(atPath:file.path) else { throw CancellationError() }
                        return ArchivePreview(root:root,file:file)
                    } catch { try? FileManager.default.removeItem(at:root); throw error }
                }.value
                if worker.snapshot.2 { try? FileManager.default.removeItem(at:result.root) }
                else { previewRoot=result.root; preview=result }
            } catch { if !worker.snapshot.2 { previewError=error.localizedDescription } }
            previewing=false; previewTracker=nil
        }
    }
    var body:some View {
        NavigationStack {
            VStack(spacing:8) {
                if loading { ProgressView(t("Leyendo contenido…","Reading archive…")).padding() }
                else if !failure.isEmpty { Text(failure).foregroundStyle(.orange).padding() }
                else {
                    HStack {
                        Button { let parts=prefix.split(separator:"/").dropLast(); prefix=parts.isEmpty ? "" : parts.joined(separator:"/")+"/" } label: { Image(systemName:"chevron.left") }.disabled(prefix.isEmpty || !search.isEmpty)
                        Text(prefix.isEmpty ? group.name : prefix).lineLimit(1).font(.caption)
                        Spacer()
                        Button(t("Página","Page")) { for entry in entries where entry.safe && selected.count<5000 { selected[entry.id]=entry } }
                        Button(t("Nada","None")) { selected.removeAll() }
                    }.padding(.horizontal)
                    HStack {
                        Button(t("Anterior","Previous")) { offset=offset>=500 ? offset-500 : 0 }.disabled(offset==0 || previewing)
                        Spacer()
                        Text(t("Página ","Page ")+String(offset/500+1)).font(.caption)
                        Spacer()
                        Button(t("Siguiente","Next")) { offset+=500 }.disabled(!more || previewing)
                    }.padding(.horizontal)
                    Text(t("Búsqueda y selección de carpetas por página; máximo 5000 entradas seleccionadas. Use extracción completa para todo el archivo.","Search and folder selection apply to the current page; maximum 5000 selected entries. Use full extraction for the entire archive.")).font(.caption2).foregroundStyle(.secondary)
                    let currentSelection=selectedIDs
                    List(rows) { row in
                        HStack {
                            let ids=Set(row.entries.filter(\.safe).map(\.id))
                            Button { toggle(row) } label: {
                                Image(systemName:ids.isEmpty ? "lock" : ids.isSubset(of:currentSelection) ? "checkmark.circle.fill" : ids.isDisjoint(with:currentSelection) ? "circle" : "minus.circle.fill")
                            }.buttonStyle(.borderless).disabled(ids.isEmpty)
                            Button {
                                if row.folder { prefix += row.name+"/" } else { toggle(row) }
                            } label: {
                                HStack {
                                    Image(systemName:row.folder ? "folder.fill" : "doc").foregroundStyle(settings.accent)
                                    Text(row.name).lineLimit(2)
                                    Spacer()
                                    if row.folder { Image(systemName:"chevron.right").font(.caption) }
                                    else if let entry=row.entries.first, entry.size>=0 { Text(StorageGuard.format(entry.size)).font(.caption).foregroundStyle(.secondary) }
                                }
                            }.buttonStyle(.borderless)
                            if !row.folder, let entry=row.entries.first, canPreview(entry) {
                                Button { openPreview(entry) } label: { Image(systemName:"eye") }
                                    .buttonStyle(.borderless).disabled(previewing || center.busy)
                            }
                        }
                    }.listStyle(.plain)
                    if previewing { ProgressView(t("Preparando vista previa…","Preparing preview…")) }
                    if !previewError.isEmpty { Text(previewError).font(.caption).foregroundStyle(.orange) }
                    Text("\(picked.count) "+t("seleccionados","selected")+" · "+StorageGuard.format(size)).font(.caption)
                    if picked.contains(where:{ $0.size<0 && !$0.directory }) { Text(t("Tamaño parcial: hay entradas de tamaño desconocido.","Partial size: some entries have unknown size.")).font(.caption2) }
                    Button {
                        center.enqueue([group],folder:destination,password:password,selection:picked)
                        dismiss()
                    } label: { Label(t("Extraer selección","Extract selection"),systemImage:"arrow.down.circle.fill").frame(maxWidth:.infinity) }
                    .buttonStyle(.borderedProminent).disabled(picked.isEmpty || center.busy || !downloadsIdle || previewing).padding()
                }
            }
            .navigationTitle(t("Contenido","Contents"))
            .searchable(text:$search,prompt:t("Buscar archivos","Search files"))
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button(t("Cerrar","Close")) { tracker.cancel(); previewTracker?.cancel(); dismiss() } } }
            .task(id:offset) {
                tracker.cancel()
                let progress=ArchiveProgress(); tracker=progress
                let g=group,p=password,start=offset
                loading=true; failure=""; entries=[]; prefix=""
                ArchiveDiagnostics.record(L10n.t("Listando página \(start/500+1)","Listing page \(start/500+1)"))
                do {
                    let result=try await withTaskCancellationHandler(operation:{
                        try await Task.detached(priority:.utility) { try ArchiveWorker.list(g,password:p,progress:progress,offset:start) }.value
                    },onCancel:{ progress.cancel() })
                    guard !Task.isCancelled else { return }
                    entries=result.0; more=result.1
                    ArchiveDiagnostics.record(L10n.t("Página cargada: \(entries.count) entradas","Page loaded: \(entries.count) entries"))
                } catch {
                    guard !Task.isCancelled else { return }
                    failure=error.localizedDescription
                    ArchiveDiagnostics.record(L10n.t("Falló el listado: \(failure)","Listing failed: \(failure)"))
                }
                loading=false
            }
            .sheet(item:$preview,onDismiss:{
                if let root=previewRoot { try? FileManager.default.removeItem(at:root) }
                previewRoot=nil
            }) { item in
                NavigationStack {
                    ArchiveQuickLook(file:item.file)
                        .toolbar { ToolbarItem(placement:.cancellationAction) { Button(t("Cerrar","Close")) { preview=nil } } }
                }
            }
            .onDisappear { tracker.cancel(); previewTracker?.cancel() }
        }
    }
}

// MARK: - ZIP stream-extract remoto (2.5.11, opt-in, modo aparte)
// Baja un ZIP remoto archivo por archivo con HTTP Range: el ZIP completo
// nunca se guarda, solo el contenido extraído. NO usa ni toca el motor de
// descarga normal, sus segmentos ni su recuperación. Límites honestos:
// link directo sin cookies de sesión, métodos stored (0) y deflate (8),
// sin ZIP cifrado, sin multi-disco. Si el servidor no acepta Range, se
// detiene con error claro y no baja nada. Reanudar = volver a correrlo:
// los archivos ya extraídos y verificados por CRC se saltan.
import Compression

struct RemoteZipEntry: Identifiable {
    let id: Int
    let path: String
    let method: UInt16
    let crc32: UInt32
    let compressedSize: Int64
    let uncompressedSize: Int64
    let localHeaderOffset: Int64
    let encrypted: Bool
    let isDirectory: Bool
    let isSymlink: Bool
    var supported: Bool { !encrypted && !isSymlink && (method == 0 || method == 8) }
}

private enum RemoteZipError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

private func rzU16(_ data: Data, _ offset: Int) -> UInt16 {
    UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
}
private func rzU32(_ data: Data, _ offset: Int) -> UInt32 {
    UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
        | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
}
private func rzU64(_ data: Data, _ offset: Int) -> UInt64 {
    UInt64(rzU32(data, offset)) | (UInt64(rzU32(data, offset + 4)) << 32)
}

/// CRC-32 IEEE (el del ZIP), tabla generada una vez.
private enum RemoteZipCRC {
    static let table: [UInt32] = (0..<256).map { value -> UInt32 in
        var crc = UInt32(value)
        for _ in 0..<8 { crc = (crc & 1) != 0 ? (0xEDB88320 ^ (crc >> 1)) : (crc >> 1) }
        return crc
    }
    static func update(_ crc: UInt32, _ data: Data) -> UInt32 {
        var result = crc
        for byte in data {
            result = table[Int((result ^ UInt32(byte)) & 0xFF)] ^ (result >> 8)
        }
        return result
    }
    static func ofFile(_ url: URL) -> UInt32? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var crc: UInt32 = 0xFFFFFFFF
        while let chunk = try? handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            crc = update(crc, chunk)
        }
        return crc ^ 0xFFFFFFFF
    }
}

/// Inflate raw-DEFLATE en streaming con el framework Compression de Apple.
private final class RemoteZipInflator {
    private var stream = compression_stream(dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!, dst_size: 0, src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil)
    private var started = false
    private var finished = false

    init() throws {
        let status = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard status == COMPRESSION_STATUS_OK else {
            throw RemoteZipError.message(L10n.t("No se pudo iniciar el descompresor.","Could not start the decompressor."))
        }
        started = true
    }
    deinit { if started { compression_stream_destroy(&stream) } }

    /// Alimenta un bloque comprimido y emite bloques descomprimidos.
    func feed(_ chunk: Data, final: Bool, emit: (Data) throws -> Void) throws {
        if finished { return }
        var input = [UInt8](chunk)
        var output = [UInt8](repeating: 0, count: 262_144)
        try input.withUnsafeMutableBufferPointer { inBuffer in
            stream.src_ptr = UnsafePointer(inBuffer.baseAddress!)
            stream.src_size = inBuffer.count
            while true {
                let produced: Int = try output.withUnsafeMutableBufferPointer { outBuffer in
                    stream.dst_ptr = outBuffer.baseAddress!
                    stream.dst_size = outBuffer.count
                    let flags: Int32 = final ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                    let status = compression_stream_process(&stream, flags)
                    let made = outBuffer.count - stream.dst_size
                    if status == COMPRESSION_STATUS_END { finished = true }
                    else if status != COMPRESSION_STATUS_OK {
                        throw RemoteZipError.message(L10n.t("Datos deflate dañados o incompletos.","Damaged or incomplete deflate data."))
                    }
                    return made
                }
                if produced > 0 { try emit(Data(output[0..<produced])) }
                if finished { break }
                if stream.src_size == 0 && produced < output.count { break }
                if stream.src_size == 0 && !final { break }
            }
        }
        if final && !finished {
            throw RemoteZipError.message(L10n.t("El archivo comprimido terminó antes de tiempo.","The compressed file ended early."))
        }
    }
}

@MainActor
final class RemoteZipCenter: ObservableObject {
    @Published var enabled = UserDefaults.standard.bool(forKey: "td.zipStream.enabled") {
        didSet { UserDefaults.standard.set(enabled, forKey: "td.zipStream.enabled") }
    }
    @Published private(set) var busy = false
    @Published private(set) var entries: [RemoteZipEntry] = []
    @Published var selected: Set<Int> = []
    @Published private(set) var status = ""
    @Published private(set) var progress: Double = 0
    @Published private(set) var totalSize: Int64 = 0
    @Published private(set) var outputFolder: URL?
    private var sourceURL: URL?
    private var task: Task<Void, Never>?

    var selectedUncompressed: Int64 {
        entries.filter { selected.contains($0.id) && !$0.isDirectory }
            .reduce(Int64(0)) { $0 + max(0, $1.uncompressedSize) }
    }

    func cancel() { task?.cancel() }

    private func rangeData(_ url: URL, start: Int64, length: Int64) async throws -> Data {
        guard length > 0 else { return Data() }
        var request = URLRequest(url: url)
        request.setValue("bytes=\(start)-\(start + length - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 120
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RemoteZipError.message(L10n.t("Respuesta no válida del servidor.","Invalid server response."))
        }
        if http.statusCode == 200 {
            throw RemoteZipError.message(L10n.t("Este servidor no acepta Range, así que no se puede extraer en streaming. Descarga el ZIP normal y extráelo local.","This server does not accept Range, so streaming extraction is not possible. Download the ZIP normally and extract it locally."))
        }
        guard http.statusCode == 206 else {
            throw RemoteZipError.message(L10n.t("El servidor respondió HTTP \(http.statusCode) al pedir un rango.","The server replied HTTP \(http.statusCode) to a range request."))
        }
        if let range = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = range.firstIndex(of: "/") {
            let bounds = range[range.index(range.startIndex, offsetBy: 6)..<slash]
            if let dash = bounds.firstIndex(of: "-"),
               let servedStart = Int64(bounds[bounds.startIndex..<dash]), servedStart != start {
                throw RemoteZipError.message(L10n.t("El servidor entregó un rango distinto al pedido.","The server delivered a different range than requested."))
            }
        }
        guard Int64(data.count) == length else {
            throw RemoteZipError.message(L10n.t("El servidor entregó \(data.count) bytes y se pidieron \(length).","The server delivered \(data.count) bytes but \(length) were requested."))
        }
        return data
    }

    private func remoteSize(_ url: URL) async throws -> Int64 {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 60
        let (_, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
           response.expectedContentLength > 0 {
            return response.expectedContentLength
        }
        // Respaldo: Range de 1 byte y leer el total de Content-Range.
        var probe = URLRequest(url: url)
        probe.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        probe.cachePolicy = .reloadIgnoringLocalCacheData
        let (_, probeResponse) = try await URLSession.shared.data(for: probe)
        if let http = probeResponse as? HTTPURLResponse, http.statusCode == 206,
           let range = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = range.lastIndex(of: "/"),
           let total = Int64(range[range.index(after: slash)...]), total > 0 {
            return total
        }
        throw RemoteZipError.message(L10n.t("No se pudo saber el tamaño del ZIP remoto (el servidor no lo informa).","Could not determine the remote ZIP size (the server does not report it)."))
    }

    /// Lee solo el final del ZIP y su directorio central. No baja el contenido.
    func inspect(urlText: String) {
        guard !busy else { return }
        let raw = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else {
            status = L10n.t("Escribe un link directo HTTP/HTTPS a un .zip.","Enter a direct HTTP/HTTPS link to a .zip.")
            return
        }
        busy = true; entries = []; selected = []; progress = 0; outputFolder = nil
        status = L10n.t("Leyendo el directorio del ZIP remoto…","Reading the remote ZIP directory…")
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let total = try await self.remoteSize(url)
                let found = try await self.readCentralDirectory(url: url, total: total)
                self.sourceURL = url
                self.totalSize = total
                self.entries = found
                self.selected = Set(found.filter { $0.supported && !$0.isDirectory }.map(\.id))
                let unsupported = found.filter { !$0.supported && !$0.isDirectory }.count
                self.status = L10n.t("\(found.count) entradas · ZIP de \(StorageGuard.format(total)) · contenido \(StorageGuard.format(found.reduce(Int64(0)) { $0 + max(0, $1.uncompressedSize) }))","\(found.count) entries · ZIP of \(StorageGuard.format(total)) · contents \(StorageGuard.format(found.reduce(Int64(0)) { $0 + max(0, $1.uncompressedSize) }))") + (unsupported > 0 ? L10n.t(" · \(unsupported) no soportadas (cifradas, enlaces o método raro)"," · \(unsupported) unsupported (encrypted, links, or unusual method)") : "")
            } catch is CancellationError {
                self.status = L10n.t("Cancelado. No se bajó contenido.","Cancelled. No content was downloaded.")
            } catch {
                self.status = "Error: \(error.localizedDescription)"
            }
            self.busy = false
        }
    }

    private func readCentralDirectory(url: URL, total: Int64) async throws -> [RemoteZipEntry] {
        guard total > 22 else { throw RemoteZipError.message(L10n.t("El archivo es demasiado chico para ser un ZIP.","The file is too small to be a ZIP.")) }
        let tailLength = min(total, 65_557 + 22)
        let tail = try await rangeData(url, start: total - tailLength, length: tailLength)
        // Buscar End Of Central Directory desde el final.
        var eocdOffset: Int?
        if tail.count >= 22 {
            for index in stride(from: tail.count - 22, through: 0, by: -1) {
                if rzU32(tail, index) == 0x06054b50,
                   index + 22 + Int(rzU16(tail, index + 20)) == tail.count {
                    eocdOffset = index
                    break
                }
            }
        }
        guard let eocd = eocdOffset else {
            throw RemoteZipError.message(L10n.t("No se encontró el directorio del ZIP. ¿Seguro que el link es un .zip directo?","ZIP directory not found. Is the link really a direct .zip?"))
        }
        var entryCount = Int64(rzU16(tail, eocd + 10))
        var directorySize = Int64(rzU32(tail, eocd + 12))
        var directoryOffset = Int64(rzU32(tail, eocd + 16))
        let disk = rzU16(tail, eocd + 4)
        guard disk == 0 else { throw RemoteZipError.message(L10n.t("ZIP multi-disco no soportado en streaming.","Multi-disk ZIP is not supported in streaming.")) }
        if entryCount == 0xFFFF || directorySize == 0xFFFFFFFF || directoryOffset == 0xFFFFFFFF {
            // ZIP64: localizador justo antes del EOCD.
            guard eocd >= 20, rzU32(tail, eocd - 20) == 0x07064b50 else {
                throw RemoteZipError.message(L10n.t("ZIP64 sin localizador válido.","ZIP64 without a valid locator."))
            }
            let recordOffset = Int64(rzU64(tail, eocd - 20 + 8))
            let record = try await rangeData(url, start: recordOffset, length: 56)
            guard rzU32(record, 0) == 0x06064b50 else {
                throw RemoteZipError.message(L10n.t("Registro ZIP64 no válido.","Invalid ZIP64 record."))
            }
            entryCount = Int64(rzU64(record, 32))
            directorySize = Int64(rzU64(record, 40))
            directoryOffset = Int64(rzU64(record, 48))
        }
        guard directorySize > 0, directorySize <= 128 * 1024 * 1024,
              directoryOffset >= 0, directoryOffset + directorySize <= total else {
            throw RemoteZipError.message(L10n.t("Directorio central fuera de rango o demasiado grande.","Central directory out of range or too large."))
        }
        let directory = try await rangeData(url, start: directoryOffset, length: directorySize)
        var result: [RemoteZipEntry] = []
        var cursor = 0
        var index = 0
        while cursor + 46 <= directory.count, rzU32(directory, cursor) == 0x02014b50 {
            let flags = rzU16(directory, cursor + 8)
            let method = rzU16(directory, cursor + 10)
            let crc = rzU32(directory, cursor + 16)
            var compressed = Int64(rzU32(directory, cursor + 20))
            var uncompressed = Int64(rzU32(directory, cursor + 24))
            let nameLength = Int(rzU16(directory, cursor + 28))
            let extraLength = Int(rzU16(directory, cursor + 30))
            let commentLength = Int(rzU16(directory, cursor + 32))
            let externalAttributes = rzU32(directory, cursor + 38)
            var localOffset = Int64(rzU32(directory, cursor + 42))
            let nameStart = cursor + 46
            let extraStart = nameStart + nameLength
            let next = extraStart + extraLength + commentLength
            guard next <= directory.count else { break }
            let nameData = directory[nameStart..<(nameStart + nameLength)]
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1) ?? L10n.t("archivo-\(index)","file-\(index)")
            // Extra ZIP64 (0x0001): valores solo para campos en 0xFFFFFFFF.
            var extraCursor = extraStart
            while extraCursor + 4 <= extraStart + extraLength {
                let fieldID = rzU16(directory, extraCursor)
                let fieldSize = Int(rzU16(directory, extraCursor + 2))
                let valueStart = extraCursor + 4
                guard valueStart + fieldSize <= extraStart + extraLength else { break }
                if fieldID == 0x0001 {
                    var valueCursor = valueStart
                    if uncompressed == 0xFFFFFFFF, valueCursor + 8 <= valueStart + fieldSize {
                        uncompressed = Int64(rzU64(directory, valueCursor)); valueCursor += 8
                    }
                    if compressed == 0xFFFFFFFF, valueCursor + 8 <= valueStart + fieldSize {
                        compressed = Int64(rzU64(directory, valueCursor)); valueCursor += 8
                    }
                    if localOffset == 0xFFFFFFFF, valueCursor + 8 <= valueStart + fieldSize {
                        localOffset = Int64(rzU64(directory, valueCursor))
                    }
                }
                extraCursor = valueStart + fieldSize
            }
            let unixMode = externalAttributes >> 16
            result.append(RemoteZipEntry(
                id: index, path: name, method: method, crc32: crc,
                compressedSize: compressed, uncompressedSize: uncompressed,
                localHeaderOffset: localOffset,
                encrypted: flags & 0x1 != 0,
                isDirectory: name.hasSuffix("/"),
                isSymlink: (unixMode & 0xF000) == 0xA000))
            cursor = next
            index += 1
        }
        guard !result.isEmpty else { throw RemoteZipError.message(L10n.t("El ZIP no trae entradas legibles.","The ZIP has no readable entries.")) }
        if entryCount > 0, Int64(result.count) != entryCount {
            status = L10n.t("Aviso: el directorio anuncia \(entryCount) entradas y se leyeron \(result.count).","Notice: the directory lists \(entryCount) entries and \(result.count) were read.")
        }
        return result
    }

    /// Ruta segura dentro de la carpeta destino (sin ../ ni rutas absolutas).
    private func safeDestination(base: URL, entryPath: String) -> URL? {
        let parts = entryPath.split(separator: "/").map(String.init)
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        guard !parts.isEmpty else { return nil }
        var url = base
        for part in parts {
            url = url.appendingPathComponent(part.replacingOccurrences(of: "\\", with: "_"))
        }
        let basePath = base.standardizedFileURL.path
        guard url.standardizedFileURL.path.hasPrefix(basePath + "/") else { return nil }
        return url
    }

    func extractSelected(destination: URL) {
        guard !busy, let url = sourceURL else { return }
        let chosen = entries.filter { selected.contains($0.id) && $0.supported && !$0.isDirectory }
        guard !chosen.isEmpty else { status = L10n.t("Selecciona al menos un archivo soportado.","Select at least one supported file."); return }
        let needed = chosen.reduce(Int64(0)) { $0 + max(0, $1.uncompressedSize) }
        if StorageGuard.insufficient(destination, extra: needed) {
            let free = StorageGuard.free(destination).map { StorageGuard.format($0) } ?? L10n.t("desconocido","unknown")
            status = L10n.t("Espacio insuficiente: el contenido elegido pesa \(StorageGuard.format(needed)) y quedan \(free) libres. No se bajó nada.","Insufficient storage: the selected contents weigh \(StorageGuard.format(needed)) and \(free) are free. Nothing was downloaded.")
            return
        }
        busy = true; progress = 0
        let zipName = url.deletingPathExtension().lastPathComponent
        let safeName = zipName.isEmpty ? L10n.t("zip-remoto","remote-zip") : zipName
        let output = destination.appendingPathComponent(safeName + "-stream", isDirectory: true)
        outputFolder = output
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                var doneBytes: Int64 = 0
                var extracted = 0
                var skipped = 0
                for entry in chosen {
                    try Task.checkCancellation()
                    guard let target = self.safeDestination(base: output, entryPath: entry.path) else {
                        continue
                    }
                    // Reanudar: si ya existe y su CRC coincide, se salta.
                    if FileManager.default.fileExists(atPath: target.path),
                       RemoteZipCRC.ofFile(target) == entry.crc32 {
                        skipped += 1
                        doneBytes += max(0, entry.uncompressedSize)
                        self.progress = needed > 0 ? Double(doneBytes) / Double(needed) : 1
                        continue
                    }
                    self.status = L10n.t("Extrayendo \(entry.path)…","Extracting \(entry.path)…")
                    try await self.extractEntry(entry, from: url, to: target) { written in
                        Task { @MainActor in
                            self.progress = needed > 0
                                ? min(1, Double(doneBytes + written) / Double(needed)) : 0
                        }
                    }
                    extracted += 1
                    doneBytes += max(0, entry.uncompressedSize)
                    self.progress = needed > 0 ? Double(doneBytes) / Double(needed) : 1
                }
                self.progress = 1
                self.status = L10n.t("Listo: \(extracted) extraídos","Done: \(extracted) extracted") + (skipped > 0 ? L10n.t(", \(skipped) ya estaban y se saltaron",", \(skipped) already there and skipped") : "") + L10n.t(" en \(output.lastPathComponent). El ZIP completo nunca se guardó."," in \(output.lastPathComponent). The full ZIP was never stored.")
            } catch is CancellationError {
                self.status = L10n.t("Cancelado. Los archivos ya extraídos se quedan; vuelve a correrlo y se saltan.","Cancelled. Already-extracted files stay; run it again and they will be skipped.")
            } catch {
                self.status = L10n.t("Error: \(error.localizedDescription) Los ya extraídos se quedan; vuelve a correrlo y se saltan.","Error: \(error.localizedDescription) Already-extracted files stay; run it again and they will be skipped.")
            }
            self.busy = false
        }
    }

    private func extractEntry(_ entry: RemoteZipEntry, from url: URL, to target: URL,
                              onWritten: @escaping (Int64) -> Void) async throws {
        // Cabecera local: el nombre/extra locales pueden diferir del directorio.
        let header = try await rangeData(url, start: entry.localHeaderOffset, length: 30)
        guard rzU32(header, 0) == 0x04034b50 else {
            throw RemoteZipError.message(L10n.t("Cabecera local no válida en \(entry.path).","Invalid local header in \(entry.path)."))
        }
        let nameLength = Int64(rzU16(header, 26))
        let extraLength = Int64(rzU16(header, 28))
        let dataStart = entry.localHeaderOffset + 30 + nameLength + extraLength
        guard dataStart + entry.compressedSize <= totalSize else {
            throw RemoteZipError.message(L10n.t("Datos fuera del ZIP en \(entry.path).","Data outside the ZIP in \(entry.path)."))
        }
        let folder = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let partial = folder.appendingPathComponent(".partial-" + target.lastPathComponent)
        FileManager.default.createFile(atPath: partial.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: partial) else {
            throw RemoteZipError.message(L10n.t("No se pudo crear el archivo temporal de \(entry.path).","Could not create the temporary file for \(entry.path)."))
        }
        var crc: UInt32 = 0xFFFFFFFF
        var written: Int64 = 0
        do {
            let inflator = entry.method == 8 ? try RemoteZipInflator() : nil
            var offset: Int64 = 0
            let chunkSize: Int64 = 4 * 1024 * 1024
            while offset < entry.compressedSize {
                try Task.checkCancellation()
                let length = min(chunkSize, entry.compressedSize - offset)
                let chunk = try await rangeData(url, start: dataStart + offset, length: length)
                offset += length
                let isFinal = offset >= entry.compressedSize
                if let inflator {
                    try inflator.feed(chunk, final: isFinal) { plain in
                        try handle.write(contentsOf: plain)
                        crc = RemoteZipCRC.update(crc, plain)
                        written += Int64(plain.count)
                        onWritten(written)
                    }
                } else {
                    try handle.write(contentsOf: chunk)
                    crc = RemoteZipCRC.update(crc, chunk)
                    written += Int64(chunk.count)
                    onWritten(written)
                }
            }
            if entry.compressedSize == 0, let inflator {
                try inflator.feed(Data(), final: true) { plain in
                    try handle.write(contentsOf: plain)
                    crc = RemoteZipCRC.update(crc, plain)
                    written += Int64(plain.count)
                }
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: partial) // solo nuestro temporal
            throw error
        }
        guard written == entry.uncompressedSize, (crc ^ 0xFFFFFFFF) == entry.crc32 else {
            try? FileManager.default.removeItem(at: partial)
            throw RemoteZipError.message(L10n.t("CRC no coincide en \(entry.path): no se guardó ese archivo.","CRC mismatch in \(entry.path): that file was not saved."))
        }
        if FileManager.default.fileExists(atPath: target.path) {
            // Existía algo distinto con ese nombre: no se pisa, va con sufijo.
            var candidate = target
            var suffix = 1
            while FileManager.default.fileExists(atPath: candidate.path) {
                let base = target.deletingPathExtension().lastPathComponent
                let ext = target.pathExtension
                candidate = folder.appendingPathComponent(
                    ext.isEmpty ? "\(base)-\(suffix)" : "\(base)-\(suffix).\(ext)")
                suffix += 1
            }
            try FileManager.default.moveItem(at: partial, to: candidate)
        } else {
            try FileManager.default.moveItem(at: partial, to: target)
        }
    }
}
