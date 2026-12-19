// A private, versioned checkpoint for the current native studio project.
// Originals are referenced, never written. Derived pixels needed by edits or
// undo are immutable, content-addressed PNGs stored before the manifest.
#if os(macOS)
import Foundation
import CoreGraphics
import CryptoKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

struct LocalProjectStore: Sendable {
    struct SourceReference: Codable, Equatable, Sendable {
        let url: URL
        let sha256: String
        let byteCount: Int64
        /// Absent for normal images or legacy opens that did not use the RAW workflow.
        var rawDevelopment: RAWPhotoDevelopment.Recipe? = nil

        func moved(to candidate: SourceReference) -> SourceReference {
            var result = candidate
            result.rawDevelopment = rawDevelopment
            return result
        }
    }

    enum StoreError: LocalizedError {
        case missingSource(String)
        case changedSource(String)
        case invalidSource(String)
        case sourceTooLarge(String)
        case invalidStorage
        case unreadableCheckpoint
        case unsupportedVersion(Int)
        case failedImageEncoding
        case invalidImage
        case io(String)

        var errorDescription: String? {
            switch self {
            case .missingSource(let name):
                return "원본을 읽을 수 없습니다: \(name)"
            case .changedSource(let name):
                return "저장 당시 원본과 바이트가 달라 열지 않았습니다: \(name)"
            case .invalidSource(let name):
                return "일반 이미지 파일이 아닌 원본은 연결할 수 없습니다: \(name)"
            case .sourceTooLarge(let name): return "\(name): 512 MiB를 넘는 RAW 원본은 열 수 없습니다."
            case .invalidStorage:
                return "현재 macOS 계정의 안전한 프로젝트 저장 폴더를 열 수 없습니다."
            case .unreadableCheckpoint:
                return "프로젝트 저장 기록을 읽을 수 없습니다. 기존 기록은 그대로 유지합니다."
            case .unsupportedVersion(let version):
                return "이 프로젝트 저장 형식(버전 \(version))은 현재 앱에서 열 수 없습니다."
            case .failedImageEncoding:
                return "합성·배경 보관용 이미지를 저장하지 못했습니다."
            case .invalidImage:
                return "저장된 합성·배경 이미지가 없거나 손상되었습니다."
            case .io(let message):
                return "로컬 프로젝트를 저장하지 못했습니다. \(message)"
            }
        }
    }

    private struct VersionHeader: Decodable {
        let schemaVersion: Int
    }

    private struct ReadingEnvelope<Payload: Decodable>: Decodable {
        let payload: Payload
    }

    private struct WritingEnvelope<Payload: Encodable>: Encodable {
        let schemaVersion: Int
        let savedAt: Date
        let payload: Payload
    }

    private static let schemaVersion = 1
    private let root: URL
    private var manifest: URL { root.appendingPathComponent("LatestProject.json") }
    private var blobs: URL { root.appendingPathComponent("Images", isDirectory: true) }

    init() throws {
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true)
        try self.init(directory: applicationSupport.appendingPathComponent("XynxPixPro-LocalProject", isDirectory: true))
    }

    // Explicit root for isolated native fixtures. Production uses init().
    init(directory: URL) throws {
        guard directory.isFileURL else { throw StoreError.invalidStorage }
        root = directory
        try Self.privateDirectory(root)
        try Self.privateDirectory(blobs)
    }

    /// Expect the coordinator to serialize saves and materialize all the assets
    /// referenced by the payload before saving. The previous whole manifest
    /// remains intact until the new bytes have been completely written.
    func save<T: Encodable>(_ payload: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(WritingEnvelope(
            schemaVersion: Self.schemaVersion, savedAt: Date(), payload: payload))
        try Self.writeAtomically(data, to: manifest)
    }

    /// Missing is distinct from unreadable. In the latter case the caller must
    /// not silently replace the only checkpoint with an empty project.
    func load<T: Decodable>(_ type: T.Type) throws -> T? {
        let bytes: Data
        do {
            bytes = try Data(contentsOf: manifest)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch {
            throw StoreError.unreadableCheckpoint
        }
        let decoder = JSONDecoder()
        guard let version = try? decoder.decode(VersionHeader.self, from: bytes) else {
            throw StoreError.unreadableCheckpoint
        }
        guard version.schemaVersion == Self.schemaVersion else {
            throw StoreError.unsupportedVersion(version.schemaVersion)
        }
        do {
            return try decoder.decode(ReadingEnvelope<T>.self, from: bytes).payload
        } catch {
            throw StoreError.unreadableCheckpoint
        }
    }

    /// ImageIO encodes from the CGImage (not original metadata) into a lossless
    /// PNG with its color space. Identity is over the complete encoded file.
    func putImage(_ image: CGImage) throws -> String {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            throw StoreError.failedImageEncoding
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw StoreError.failedImageEncoding }
        let bytes = data as Data
        let id = Self.hex(SHA256.hash(data: bytes))
        let path = blobs.appendingPathComponent(id + ".png")
        if let existing = try? Data(contentsOf: path), Self.hex(SHA256.hash(data: existing)) == id {
            return id
        }
        try Self.writeAtomically(bytes, to: path)
        return id
    }

    /// Delete stored images that the saved checkpoint no longer references
    /// (earlier AI Lab bakes, replaced backgrounds). Call only after a save
    /// succeeded, with every asset id that checkpoint uses.
    func pruneImages(keeping ids: Set<String>) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: blobs.path) else { return }
        for name in names where name.hasSuffix(".png") {
            let id = String(name.dropLast(4))
            let ascii = Array(id.utf8)
            guard ascii.count == 64,
                  ascii.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  !ids.contains(id) else { continue }
            try? FileManager.default.removeItem(at: blobs.appendingPathComponent(name))
        }
    }

    func image(for id: String) throws -> CGImage {
        let ascii = Array(id.utf8)
        guard ascii.count == 64,
              ascii.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let bytes = try? Data(contentsOf: blobs.appendingPathComponent(id + ".png")),
              Self.hex(SHA256.hash(data: bytes)) == id,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw StoreError.invalidImage }
        return image
    }

    static func captureSource(_ url: URL) throws -> SourceReference {
        try readSource(url, keepBytes: false).reference
    }

    /// Bind the bytes actually decoded on import. Keeping decoded CGImages is
    /// the application's concern; the original file itself remains external.
    static func captureSourceWithData(_ url: URL) throws -> (reference: SourceReference, data: Data) {
        let limit = RAWPhotoDevelopment.hasRAWExtension(url) ? RAWPhotoDevelopment.maximumBytes : nil
        return try readSource(url, keepBytes: true, maximumBytes: limit)
    }

    /// The decoder should consume the returned bytes, not open the URL again.
    /// This deliberately avoids mapped Data whose bytes could change afterward.
    static func readVerifiedSource(_ source: SourceReference) throws -> Data {
        let limit = source.rawDevelopment != nil ? RAWPhotoDevelopment.maximumBytes : nil
        let captured = try readSource(source.url, keepBytes: true, maximumBytes: limit)
        guard captured.reference.sha256 == source.sha256,
              captured.reference.byteCount == source.byteCount else {
            throw StoreError.changedSource(source.url.lastPathComponent)
        }
        return captured.data
    }

    static func verifySource(_ source: SourceReference) throws {
        let current = try captureSource(source.url)
        guard current.sha256 == source.sha256, current.byteCount == source.byteCount else {
            throw StoreError.changedSource(source.url.lastPathComponent)
        }
    }

    private static func readSource(_ url: URL, keepBytes: Bool, maximumBytes: Int64? = nil)
        throws -> (reference: SourceReference, data: Data) {
        let name = url.lastPathComponent
        guard url.isFileURL else { throw StoreError.invalidSource(name) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        // Non-blocking avoids waiting on a pipe swapped in for a file. Check
        // the open descriptor, never trust path-level size/type information.
        let fd = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        }
        guard fd >= 0 else { throw StoreError.missingSource(name) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat()
        guard fstat(fd, &before) == 0, (before.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw StoreError.invalidSource(name)
        }

        if let maximumBytes, before.st_size > maximumBytes { throw StoreError.sourceTooLarge(name) }
        var digest = SHA256()
        var count: Int64 = 0
        var bytes = Data()
        do {
            while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
                count += Int64(chunk.count)
                if let maximumBytes, count > maximumBytes { throw StoreError.sourceTooLarge(name) }
                digest.update(data: chunk)
                if keepBytes { bytes.append(chunk) }
            }
        } catch let issue as StoreError {
            throw issue
        } catch {
            throw StoreError.missingSource(name)
        }

        var after = stat()
        guard fstat(fd, &after) == 0, before.st_size == count, after.st_size == count,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else {
            throw StoreError.changedSource(name)
        }
        let reference = SourceReference(url: url.standardizedFileURL, sha256: hex(digest.finalize()), byteCount: count)
        return (reference, bytes)
    }

    private static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", Int($0)) }.joined()
    }

    private static func privateDirectory(_ url: URL) throws {
        let ok = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            if Darwin.mkdir(path, 0o700) != 0 && errno != EEXIST { return false }
            let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { return false }
            defer { Darwin.close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == geteuid() else { return false }
            return fchmod(fd, 0o700) == 0
        }
        guard ok else { throw StoreError.invalidStorage }
    }

    func privateDeliveryReceiptDirectory() throws -> URL {
        let url = root.appendingPathComponent("DeliveryReceipts", isDirectory: true)
        try Self.privateDirectory(url)
        return url
    }

    func writeDeliveryReceipt(_ data: Data, id: UUID, directory: URL) throws {
        try Self.writeAtomically(data, to: directory.appendingPathComponent(id.uuidString + ".json"))
    }

    private static func writeAtomically(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        var template = Array(directory.appendingPathComponent(".xynx-stage.XXXXXX").path.utf8CString)
        let fd = template.withUnsafeMutableBufferPointer { buffer in
            guard let address = buffer.baseAddress else { return Int32(-1) }
            return mkstemp(address)
        }
        guard fd >= 0 else { throw StoreError.io("임시 파일을 만들 수 없습니다.") }
        let temporaryPath = template.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer {
            try? handle.close()
            _ = temporaryPath.withCString { Darwin.unlink($0) }
        }

        // mkstemp creates a private mode-0600 file. Flush it before the rename.
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            throw StoreError.io("저장 데이터를 디스크에 쓸 수 없습니다.")
        }
        let renameStatus = url.withUnsafeFileSystemRepresentation { target in
            guard let target else { return Int32(-1) }
            return temporaryPath.withCString { Darwin.rename($0, target) }
        }
        guard renameStatus == 0 else { throw StoreError.io("새 저장 기록으로 교체할 수 없습니다.") }

        // Best effort on volumes that permit synchronizing directory entries.
        directory.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            let directoryFD = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard directoryFD >= 0 else { return }
            _ = fsync(directoryFD)
            Darwin.close(directoryFD)
        }
    }
}
#endif
