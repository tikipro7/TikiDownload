import Foundation

@main struct DirectUploadStreamTest {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("large-file.bin")
        let payload = Data((0..<1048576).map { UInt8($0 % 251) })
        try payload.write(to: source)
        let boundary = "Tiki-Test-Boundary"
        guard let body = TikiGoFileMultipartBody(fileURL: source, fileName: "demo.bin", fileSize: Int64(payload.count), boundary: boundary),
              let pump = body.makePump() else { fatalError("Could not create multipart stream") }

        let stream = pump.input
        defer { pump.cancel(); stream.close() }
        stream.open()
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 257)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count == 0 { break }
            if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeContentData) }
            result.append(contentsOf: buffer.prefix(count))
        }
        stream.close()

        let expectedPrefix = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"demo.bin\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        let expectedSuffix = Data("\r\n--\(boundary)--\r\n".utf8)
        precondition(result.count == Int(body.contentLength), "Content-Length must match streamed bytes")
        precondition(result.starts(with: expectedPrefix), "Multipart prefix mismatch")
        precondition(result.suffix(expectedSuffix.count) == expectedSuffix, "Multipart suffix mismatch")
        precondition(result.dropFirst(expectedPrefix.count).prefix(payload.count) == payload, "File bytes changed")
        precondition(FileManager.default.fileExists(atPath: source.path), "Original file must remain untouched")
        guard let retry = body.makePump() else { fatalError("Could not recreate stream") }
        retry.input.open()
        defer { retry.cancel(); retry.input.close() }
        var replay = Data()
        while true {
            let n = retry.input.read(&buffer, maxLength: buffer.count)
            if n == 0 { break }
            if n < 0 { throw retry.input.streamError ?? URLError(.cannotDecodeContentData) }
            replay.append(contentsOf: buffer.prefix(n))
        }
        precondition(replay == result, "Retry must reproduce original multipart body")
        print("Direct multipart stream test: OK (\(result.count) bytes, no full-file staging)")
    }
}
