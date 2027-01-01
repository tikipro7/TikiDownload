import Foundation

/// A bounded-memory multipart body for GoFile. The file is read from its original
/// security-scoped URL; only the MIME prefix and suffix are held in memory.
struct TikiGoFileMultipartBody {
    let fileURL: URL
    let prefix: Data
    let suffix: Data
    let contentLength: Int64

    init?(fileURL: URL, fileName: String, fileSize: Int64, boundary: String) {
        guard fileSize > 0, fileSize < Int64.max - 65536, fileName.utf8.count < 32768, boundary.utf8.count < 1024 else { return nil }
        let safeName = fileName
            .replacingOccurrences(of: "\r", with: "_")
            .replacingOccurrences(of: "\n", with: "_")
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
        let head = "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\nContent-Type: application/octet-stream\r\n\r\n"
        let tail = "\r\n--\(boundary)--\r\n"
        self.fileURL = fileURL
        self.prefix = Data(head.utf8)
        self.suffix = Data(tail.utf8)
        self.contentLength = Int64(self.prefix.count) + fileSize + Int64(self.suffix.count)
    }

    func makePump(onFailure: @escaping (Error) -> Void = { _ in }) -> TikiMultipartPump? {
        var input: InputStream?
        var output: OutputStream?
        Stream.getBoundStreams(withBufferSize: 256 * 1024, inputStream: &input, outputStream: &output)
        guard let input, let output else { return nil }
        let pump = TikiMultipartPump(input: input, output: output)
        pump.start(body: self, onFailure: onFailure)
        return pump
    }
}

/// Only a concrete Foundation stream is handed to CFNetwork. The producer
/// writes bounded blocks into its paired output, never stages a full file.
final class TikiMultipartPump: @unchecked Sendable {
    let input: InputStream
    private let output: OutputStream
    private let lock = NSLock()
    private var stopped = false
    init(input: InputStream, output: OutputStream) {
        self.input = input; self.output = output
    }
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    private var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    func start(body: TikiGoFileMultipartBody, onFailure: @escaping (Error) -> Void) {
        DispatchQueue.global(qos: .utility).async { [self] in
            output.open()
            defer { output.close() }
            do {
                try write(body.prefix)
                let file = try FileHandle(forReadingFrom: body.fileURL)
                defer { try? file.close() }
                var remaining = body.contentLength - Int64(body.prefix.count) - Int64(body.suffix.count)
                while remaining > 0 {
                    if cancelled { throw CancellationError() }
                    let count = Int(min(remaining, 64 * 1024))
                    guard let chunk = try file.read(upToCount: count), !chunk.isEmpty else {
                        throw URLError(.requestBodyStreamExhausted)
                    }
                    try write(chunk)
                    remaining -= Int64(chunk.count)
                }
                guard (try file.read(upToCount: 1) ?? Data()).isEmpty else {
                    throw URLError(.requestBodyStreamExhausted)
                }
                try write(body.suffix)
            } catch {
                if !cancelled { onFailure(error) }
            }
        }
    }
    private func write(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var offset = 0
            var lastProgress = Date()
            while offset < raw.count {
                if cancelled { throw CancellationError() }
                if output.streamStatus == .error || output.streamStatus == .closed || output.streamStatus == .atEnd {
                    throw output.streamError ?? URLError(.networkConnectionLost)
                }
                if output.hasSpaceAvailable {
                    let n = output.write(base.advanced(by: offset), maxLength: min(16 * 1024, raw.count - offset))
                    if n < 0 { throw output.streamError ?? URLError(.networkConnectionLost) }
                    if n > 0 { offset += n; lastProgress = Date(); continue }
                }
                if Date().timeIntervalSince(lastProgress) > 120 { throw URLError(.timedOut) }
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }
}
