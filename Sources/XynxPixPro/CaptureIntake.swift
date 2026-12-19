import CryptoKit
import Darwin
import Foundation
import ImageIO

enum CaptureIngress: String, Codable, Sendable {
    case usb, folder
    var title: String { self == .usb ? "USB 테더" : "폴더 감시" }
}

struct CaptureArrival: Codable, Identifiable, Sendable {
    let id: UUID
    let sequence: Int
    let originalName: String
    let storedName: String
    let receivedAt: Date
    let capturedAt: Date?
    let bytes: Int64
    let sha256: String
    let ingress: CaptureIngress

    var folderName: String { String(format: "%08d", sequence) + "-" + id.uuidString }
}

enum CaptureIntakeError: LocalizedError {
    case unsupported, unstable, invalidImage, oversized, notDirectory, invalidInbox, missing, busy, io
    var errorDescription: String? {
        switch self {
        case .unsupported: return "지원하는 사진 형식이 아닙니다."
        case .unstable: return "파일 작성이 끝나지 않았거나 도중에 변경됐습니다."
        case .invalidImage: return "완전한 사진으로 읽을 수 없습니다."
        case .oversized: return "사진 한 장의 수신 한도(512 MB)를 초과했습니다."
        case .notDirectory: return "지정한 폴더를 읽을 수 없습니다. 연결과 권한을 확인하세요."
        case .invalidInbox: return "수신함의 기록이 일치하지 않습니다. 기존 보관함은 그대로입니다."
        case .missing: return "수신 원본이 없거나 바뀌었습니다."
        case .busy: return "다른 창이 수신함을 업데이트 중입니다. 다시 시도하세요."
        case .io: return "사진을 보관함에 기록하지 못했습니다. 저장 공간과 권한을 확인하세요."
        }
    }
}

/// Stamps include inode/ctime as well as size/mtime. A same-name replacement or
/// rewrite with a preserved mtime is a new observation, not a continuation.
struct CaptureFileStamp: Codable, Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let bytes: Int64
    let modifiedS: Int
    let modifiedNS: Int
    let changedS: Int
    let changedNS: Int

    init(_ s: stat) {
        (device, inode, bytes) = (s.st_dev, s.st_ino, s.st_size)
        (modifiedS, modifiedNS) = (s.st_mtimespec.tv_sec, s.st_mtimespec.tv_nsec)
        (changedS, changedNS) = (s.st_ctimespec.tv_sec, s.st_ctimespec.tv_nsec)
    }

    static func read(_ url: URL) -> Self? {
        var info = stat()
        let valid = url.withUnsafeFileSystemRepresentation {
            guard let path = $0 else { return false }
            return lstat(path, &info) == 0 && (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
        }
        return valid ? Self(info) : nil
    }
}

struct CaptureWatchEntry: Sendable {
    let url: URL
    let stamp: CaptureFileStamp
}

/// A monotonic quiet period is required regardless of the file's wall-clock date.
struct CaptureWatchGate {
    private var observations: [URL: (CaptureFileStamp, TimeInterval)] = [:]
    private var handled: [URL: CaptureFileStamp] = [:]
    var quietSeconds: TimeInterval = 1.6

    mutating func settled(_ entries: [CaptureWatchEntry], now: TimeInterval) -> [CaptureWatchEntry] {
        let present = Set(entries.map(\.url))
        observations = observations.filter { present.contains($0.key) }
        handled = handled.filter { present.contains($0.key) }
        var result: [CaptureWatchEntry] = []
        for entry in entries where handled[entry.url] != entry.stamp {
            if let (last, since) = observations[entry.url], last == entry.stamp {
                if now - since >= quietSeconds && entry.stamp.bytes > 0 { result.append(entry) }
            } else {
                observations[entry.url] = (entry.stamp, now)
            }
        }
        return result
    }

    mutating func finish(_ entry: CaptureWatchEntry) {
        handled[entry.url] = entry.stamp
    }
}

/// Local incoming originals. The receipt and verified bytes publish together
/// with an exclusive directory rename; a partial download is never a receipt.
actor CaptureInbox {
    struct WatchResume: Codable, Sendable {
        let path: String
        let initialExclusions: [String: CaptureFileStamp]
    }

    enum Receipt: Sendable {
        case added(CaptureArrival), duplicate(CaptureArrival)
    }

    static let allowedExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff",
        "dng", "arw", "cr2", "cr3", "nef", "nrw", "raf", "orf", "rw2", "raw",
        "pef", "srw", "rwl", "3fr", "iiq", "erf", "mos", "x3f",
    ]
    private static let maximumBytes: Int64 = 512 * 1024 * 1024
    private let rootOverride: URL?

    // In-memory index of published receipts. Receipt folders are immutable
    // once published, so the folder-name list is enough to tell whether the
    // cache is current: a new arrival costs one directory listing instead of
    // re-reading every receipt.json in the inbox.
    private var indexNames: [String]?
    private var indexRecords: [CaptureArrival] = []
    private var indexMaxSequence = 0
    private var indexDamaged = 0

    init(root: URL? = nil) { rootOverride = root }

    static func supports(_ name: String) -> Bool {
        !name.hasPrefix(".") && allowedExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    private func root() throws -> URL {
        let directory: URL
        if let rootOverride { directory = rootOverride }
        else {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            directory = support.appendingPathComponent("XynxPixPro-CaptureInbox", isDirectory: true)
        }
        return try privateDirectory(directory)
    }

    private func privateDirectory(_ url: URL) throws -> URL {
        try url.withFileSystemPath {
            guard mkdir($0, 0o700) == 0 || errno == EEXIST else { throw CaptureIntakeError.io }
            let fd = open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw CaptureIntakeError.io }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == getuid(),
                  fchmod(fd, 0o700) == 0 else { throw CaptureIntakeError.io }
        }
        return url
    }

    private func withLock<R>(_ root: URL, _ body: () throws -> R) throws -> R {
        let lock = root.appendingPathComponent(".lock")
        return try lock.withFileSystemPath {
            let fd = open($0, O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_RDWR, mode_t(0o600))
            guard fd >= 0 else { throw CaptureIntakeError.io }
            defer { close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CaptureIntakeError.busy }
            return try body()
        }
    }

    func list() throws -> [CaptureArrival] {
        // Published receipt directories are immutable and appear atomically;
        // a reader need not contend with a stream holding the writer lock.
        try records(in: root())
    }

    /// Receipt folders that could not be read on the last scan. Their photos
    /// stay on disk untouched; they are left out of the list instead of making
    /// the whole inbox unreadable.
    func damagedRecordCount() -> Int { indexDamaged }

    private static func isRecordFolderName(_ name: String) -> Bool {
        name.count == 45 && name.dropFirst(9).allSatisfy({ $0 == "-" || $0.isHexDigit })
            && name.prefix(8).allSatisfy(\.isNumber)
    }

    private static func readRecord(_ folder: URL) -> CaptureArrival? {
        let name = folder.lastPathComponent
        guard let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true,
              let data = try? Data(contentsOf: folder.appendingPathComponent("receipt.json")),
              let record = try? JSONDecoder().decode(CaptureArrival.self, from: data),
              record.sequence > 0, record.folderName == name,
              record.bytes > 0, record.sha256.count == 64,
              record.sha256.allSatisfy(\.isHexDigit),
              Self.supports(record.storedName),
              record.storedName == (record.storedName as NSString).lastPathComponent else { return nil }
        return record
    }

    private func records(in root: URL) throws -> [CaptureArrival] {
        let dirs = try FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
        let folders = dirs.filter { Self.isRecordFolderName($0.lastPathComponent) }
        let names = folders.map(\.lastPathComponent).sorted()
        if let indexNames, indexNames == names { return indexRecords }

        var receipts: [CaptureArrival] = []
        var damaged = 0
        var maxSequence = 0
        for folder in folders {
            maxSequence = max(maxSequence, Int(folder.lastPathComponent.prefix(8)) ?? 0)
            if let record = Self.readRecord(folder) { receipts.append(record) } else { damaged += 1 }
        }
        guard Set(receipts.map(\.sequence)).count == receipts.count,
              Set(receipts.map(\.sha256)).count == receipts.count else {
            throw CaptureIntakeError.invalidInbox
        }
        receipts.sort { $0.sequence > $1.sequence }
        indexNames = names
        indexRecords = receipts
        indexMaxSequence = maxSequence
        indexDamaged = damaged
        return receipts
    }

    func original(for record: CaptureArrival) throws -> URL {
        let result = try root().appendingPathComponent(record.folderName, isDirectory: true)
            .appendingPathComponent(record.storedName)
        // The same path may have been edited outside the app. Verify the exact
        // bytes before handing off to the editor, not just on arrival.
        let (hash, length) = try stream(result, expected: nil, copyingTo: nil)
        guard hash == record.sha256, length == record.bytes else { throw CaptureIntakeError.missing }
        return result
    }

    func cameraStagingDirectory() throws -> URL {
        try privateDirectory(root().appendingPathComponent(".camera-"
            + UUID().uuidString, isDirectory: true))
    }

    func receive(_ source: URL, originalName: String, ingress: CaptureIngress,
                 expected: CaptureFileStamp? = nil, expectedBytes: Int64? = nil,
                 capturedAt: Date? = nil) throws -> Receipt {
        try Task.checkCancellation()
        let originalName = (originalName as NSString).lastPathComponent
        guard Self.supports(originalName) else { throw CaptureIntakeError.unsupported }
        let root = try root()
        return try withLock(root) {
            let existing = try records(in: root)
            // A damaged folder still owns its sequence number.
            let next = max(existing.first?.sequence ?? 0, indexMaxSequence) + 1
            guard next <= 99_999_999 else { throw CaptureIntakeError.invalidInbox }
            let id = UUID()
            let suffix = (originalName as NSString).pathExtension.lowercased()
            let stem = (originalName as NSString).deletingPathExtension
                .components(separatedBy: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: ":/\\")).union(.newlines))
                .joined(separator: "_")
            let safeStem = String(stem.prefix(38))
            let stored = String(format: "%08d", next) + "-" + safeStem + "." + suffix
            let stage = try privateDirectory(root.appendingPathComponent(".stage-" + id.uuidString, isDirectory: true))
            defer { try? FileManager.default.removeItem(at: stage) }
            let photo = stage.appendingPathComponent(stored)
            let (sha, size) = try stream(source, expected: expected, copyingTo: photo)
            if let expectedBytes, expectedBytes > 0, expectedBytes != size { throw CaptureIntakeError.unstable }
            if let match = existing.first(where: { $0.sha256 == sha }) {
                _ = try original(for: match)
                return .duplicate(match)
            }
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let image = CGImageSourceCreateWithURL(photo as CFURL, options),
                  CGImageSourceGetCount(image) > 0,
                  CGImageSourceGetStatus(image) == .statusComplete,
                  CGImageSourceGetStatusAtIndex(image, 0) == .statusComplete,
                  CGImageSourceCopyPropertiesAtIndex(image, 0, options) != nil,
                  CGImageSourceCreateThumbnailAtIndex(image, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceThumbnailMaxPixelSize: 48,
                      kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary) != nil else { throw CaptureIntakeError.invalidImage }
            let record = CaptureArrival(id: id, sequence: next, originalName: originalName,
                                        storedName: stored, receivedAt: Date(), capturedAt: capturedAt,
                                        bytes: size, sha256: sha, ingress: ingress)
            try write(JSONEncoder().encode(record), to: stage.appendingPathComponent("receipt.json"))
            syncDirectory(stage)
            try Task.checkCancellation()
            let destination = root.appendingPathComponent(record.folderName, isDirectory: true)
            try stage.withFileSystemPath { a in
                try destination.withFileSystemPath { b in
                    guard renamex_np(a, b, UInt32(RENAME_EXCL)) == 0 else { throw CaptureIntakeError.io }
                }
            }
            syncDirectory(root)
            if var names = indexNames {
                names.append(record.folderName)
                names.sort()
                indexNames = names
                indexRecords.insert(record, at: 0)
                indexMaxSequence = max(indexMaxSequence, next)
            }
            return .added(record)
        }
    }

    private func stream(_ source: URL, expected: CaptureFileStamp?, copyingTo destination: URL?) throws -> (String, Int64) {
        let fd = try source.withFileSystemPath { path in
            let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw CaptureIntakeError.missing }
            return fd
        }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw CaptureIntakeError.missing
        }
        let before = CaptureFileStamp(info)
        guard before.bytes > 0, expected == nil || expected == before else { throw CaptureIntakeError.unstable }
        guard before.bytes <= Self.maximumBytes else { throw CaptureIntakeError.oversized }
        let output = try destination.map(exclusiveWriter)
        defer { try? output?.close() }
        var count: Int64 = 0
        var digest = SHA256()
        while let block = try input.read(upToCount: 1024 * 1024), !block.isEmpty {
            try Task.checkCancellation()
            count += Int64(block.count)
            guard count <= Self.maximumBytes else { throw CaptureIntakeError.oversized }
            digest.update(data: block)
            try output?.write(contentsOf: block)
        }
        guard count == before.bytes, fstat(fd, &info) == 0,
              before == CaptureFileStamp(info),
              CaptureFileStamp.read(source) == before else { throw CaptureIntakeError.unstable }
        if let output, fsync(output.fileDescriptor) != 0 { throw CaptureIntakeError.io }
        return (digest.finalize().map { String(format: "%02x", $0) }.joined(), count)
    }

    private func exclusiveWriter(_ file: URL) throws -> FileHandle {
        try file.withFileSystemPath {
            let fd = open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
            guard fd >= 0 else { throw CaptureIntakeError.io }
            return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
    }

    private func write(_ data: Data, to newFile: URL) throws {
        let output = try exclusiveWriter(newFile)
        defer { try? output.close() }
        try output.write(contentsOf: data)
        guard fsync(output.fileDescriptor) == 0 else { throw CaptureIntakeError.io }
    }

    private func syncDirectory(_ directory: URL) {
        try? directory.withFileSystemPath {
            let fd = open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if fd >= 0 { _ = fsync(fd); close(fd) }
        }
    }

    func scan(_ folder: URL) throws -> [CaptureWatchEntry] {
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw CaptureIntakeError.notDirectory
        }
        let items = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                options: [.skipsHiddenFiles])
        return items.filter { Self.supports($0.lastPathComponent) }.compactMap { url in
            CaptureFileStamp.read(url).map { CaptureWatchEntry(url: url, stamp: $0) }
        }.sorted {
            if $0.stamp.modifiedS != $1.stamp.modifiedS { return $0.stamp.modifiedS < $1.stamp.modifiedS }
            if $0.stamp.modifiedNS != $1.stamp.modifiedNS { return $0.stamp.modifiedNS < $1.stamp.modifiedNS }
            return $0.url.lastPathComponent < $1.url.lastPathComponent
        }
    }

    func savedWatch() throws -> WatchResume? {
        let file = try root().appendingPathComponent(".watch.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(WatchResume.self, from: Data(contentsOf: file))
    }

    func saveWatch(_ state: WatchResume) throws {
        let root = try root()
        try withLock(root) {
            let stage = root.appendingPathComponent(".watch-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: stage) }
            try write(JSONEncoder().encode(state), to: stage)
            try stage.withFileSystemPath { a in
                try root.appendingPathComponent(".watch.json").withFileSystemPath { b in
                    guard rename(a, b) == 0 else { throw CaptureIntakeError.io }
                }
            }
            syncDirectory(root)
        }
    }
}

private extension URL {
    func withFileSystemPath<T>(_ action: (UnsafePointer<CChar>) throws -> T) throws -> T {
        try withUnsafeFileSystemRepresentation {
            guard let path = $0 else { throw CaptureIntakeError.io }
            return try action(path)
        }
    }
}
