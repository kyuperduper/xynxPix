import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO

/// Strict writer for reviewed local deliveries. The UI freezes the reviewed
/// sources, rendering settings, and target folder before making a plan.
enum SafeDelivery {
    struct Source: Sendable {
        let id: UUID
        let fileName: String
        let originalURL: URL?
    }

    enum Metadata: String, Codable, Equatable, Sendable {
        /// Encode only rendered pixels and their working color space. Do not
        /// read the original's EXIF, device details, GPS, IPTC, or XMP.
        case shareSafe
        case original
    }

    struct DirectoryIdentity: Codable, Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
    }

    struct Entry: Sendable, Identifiable {
        let id: UUID
        let fileName: String
        let originalURL: URL?
        let outputURL: URL
        fileprivate let folderAccessURL: URL
        fileprivate let folderURL: URL
        fileprivate let directoryIdentity: DirectoryIdentity
        fileprivate let outputName: String
        var fixedName: String { outputName }
        var destinationIdentity: DirectoryIdentity { directoryIdentity }
    }

    struct Fingerprint: Codable, Equatable, Sendable {
        let sha256: String
        let byteCount: Int64

        var isValid: Bool {
            sha256.utf8.count == 64 &&
            sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } &&
            byteCount > 0
        }
    }

    enum Evidence: Equatable {
        case absent, verified, unverified
    }

    enum Failure: LocalizedError {
        case emptySelection
        case invalidSourceSelection
        case invalidFormat
        case unavailableFolder
        case changedFolder
        case nameUnavailable(String)
        case encode
        case uncheckedOutput
        case fileSystem(String, Int32)

        var errorDescription: String? {
            switch self {
            case .emptySelection: return "내보낼 사진이 없습니다."
            case .invalidSourceSelection: return "내보낼 사진 목록에 중복 항목이 있습니다."
            case .invalidFormat: return "이 파일 형식으로 내보낼 수 없습니다."
            case .unavailableFolder: return "내보낼 폴더를 열 수 없습니다. 폴더와 쓰기 권한을 확인해 주세요."
            case .changedFolder: return "선택한 폴더가 이동되거나 바뀌었습니다. 폴더를 다시 선택해 주세요."
            case .nameUnavailable(let name): return "‘\(name)’ 이름이 이미 사용 중입니다. 기존 파일은 변경하지 않았습니다. 실패 항목을 다시 시도해 주세요."
            case .encode: return "이 사진을 저장 형식으로 변환하지 못했습니다."
            case .uncheckedOutput: return "결과 파일의 내용이 출고 기록과 일치하는지 확인하지 못했습니다. 파일을 덮어쓰지 않습니다."
            case .fileSystem(let step, let code):
                if code == ENOSPC || code == EDQUOT {
                    return "‘\(step)’ 단계에서 저장 공간이 부족합니다."
                }
                if code == EACCES || code == EPERM || code == EROFS {
                    return "‘\(step)’ 단계에서 폴더 쓰기 권한이 없습니다."
                }
                if code == ENOTSUP || code == ENOSYS || code == EXDEV {
                    return "이 드라이브에서는 덮어쓰기 없는 저장을 할 수 없었습니다. 다른 폴더를 선택해 주세요."
                }
                return "‘\(step)’ 단계에서 파일을 저장할 수 없습니다 (오류 \(code))."
            }
        }
    }

    /// Reserve stable names in selection order. Folder contents include
    /// directories and symlinks; they are occupied even on a case-sensitive
    /// volume so output behaves predictably when moved to another drive.
    static func plan(sources: [Source], destination: URL, suffix: String,
                     fileExtension: String, reservingOriginalURLs: [URL] = []) throws -> [Entry] {
        guard !sources.isEmpty else { throw Failure.emptySelection }
        guard Set(sources.map(\.id)).count == sources.count else { throw Failure.invalidSourceSelection }
        let ext = fileExtension.lowercased()
        guard ["jpg", "jpeg", "png", "heic", "tiff"].contains(ext) else { throw Failure.invalidFormat }
        guard destination.isFileURL else { throw Failure.unavailableFolder }

        let scoped = destination.startAccessingSecurityScopedResource()
        defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
        let folder = destination.standardizedFileURL.resolvingSymlinksInPath()
        let dir = try openFolder(folder)
        defer { _ = Darwin.close(dir) }
        let identity = try directoryIdentity(dir)

        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch {
            throw Failure.unavailableFolder
        }
        var used = Set(names.map(collisionKey))
        // Also reserve known original paths if they happen to disappear during
        // listing. Existing aliases and hard links are already reserved by name.
        for original in sources.compactMap(\.originalURL) + reservingOriginalURLs where original.isFileURL {
            for url in [original.standardizedFileURL, original.standardizedFileURL.resolvingSymlinksInPath()] {
                let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
                if parent.path == folder.path { used.insert(collisionKey(url.lastPathComponent)) }
            }
        }

        let tail = filePart(suffix)
        return sources.map { source in
            let basename = filePart((source.fileName as NSString).deletingPathExtension)
            let stem = (basename.isEmpty ? "사진" : basename) + tail
            var candidate = outputName(stem: stem, discriminator: "", ext: ext)
            var copy = 2
            while !used.insert(collisionKey(candidate)).inserted {
                candidate = outputName(stem: stem, discriminator: " (\(copy))", ext: ext)
                copy += 1
            }
            return Entry(id: source.id, fileName: source.fileName, originalURL: source.originalURL,
                         outputURL: folder.appendingPathComponent(candidate, isDirectory: false),
                         folderAccessURL: destination, folderURL: folder, directoryIdentity: identity,
                         outputName: candidate)
        }
    }

    /// Reuse the exact name, never choose a replacement filename while resuming.
    static func resumeEntry(source: Source, destination: URL, identity: DirectoryIdentity,
                            name: String, ext: String) throws -> Entry {
        guard destination.isFileURL, isFixedName(name, ext: ext) else { throw Failure.invalidFormat }
        let scoped = destination.startAccessingSecurityScopedResource()
        defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
        let folder = destination.standardizedFileURL.resolvingSymlinksInPath()
        let dir = try openFolder(folder)
        defer { _ = Darwin.close(dir) }
        guard try directoryIdentity(dir) == identity else { throw Failure.changedFolder }
        return Entry(id: source.id, fileName: source.fileName, originalURL: source.originalURL,
                     outputURL: folder.appendingPathComponent(name, isDirectory: false),
                     folderAccessURL: destination, folderURL: folder, directoryIdentity: identity,
                     outputName: name)
    }

    static func isFixedName(_ name: String, ext: String) -> Bool {
        guard ["jpg", "jpeg", "png", "heic", "tiff"].contains(ext), name.utf8.count <= 230,
              !name.hasPrefix("."), name.first != "/", name == (name as NSString).lastPathComponent,
              !(name as NSString).deletingPathExtension.isEmpty,
              (name as NSString).pathExtension == ext else { return false }
        return name == filePart(name)
    }

    /// A name alone is never evidence. Do not read an occupied name with no
    /// receipt, follow a symlink, truncate a file, or clean up old staging data.
    static func evidence(for entry: Entry, expected: Fingerprint?) throws -> Evidence {
        let scoped = entry.folderAccessURL.startAccessingSecurityScopedResource()
        defer { if scoped { entry.folderAccessURL.stopAccessingSecurityScopedResource() } }
        let dir = try openFolder(entry.folderURL)
        defer { _ = Darwin.close(dir) }
        guard try directoryIdentity(dir) == entry.directoryIdentity else { throw Failure.changedFolder }
        var status = stat()
        let listed = entry.outputName.withCString { Darwin.fstatat(dir, $0, &status, AT_SYMLINK_NOFOLLOW) }
        if listed != 0 {
            if errno == ENOENT { return .absent }
            throw Failure.uncheckedOutput
        }
        guard let expected, expected.isValid, status.st_size == expected.byteCount,
              (status.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { return .unverified }
        let fd = entry.outputName.withCString { Darwin.openat(dir, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK) }
        guard fd >= 0 else { return .unverified }
        defer { _ = Darwin.close(fd) }
        var opened = stat()
        guard Darwin.fstat(fd, &opened) == 0, opened.st_dev == status.st_dev, opened.st_ino == status.st_ino,
              opened.st_size == expected.byteCount,
              (opened.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              (try? fingerprint(fd)) == expected else { return .unverified }
        var current = stat()
        guard entry.outputName.withCString({ Darwin.fstatat(dir, $0, &current, AT_SYMLINK_NOFOLLOW) }) == 0,
              Self.sameFile(opened, current) else { return .unverified }
        let atPath = try openFolder(entry.folderURL)
        defer { _ = Darwin.close(atPath) }
        return try directoryIdentity(atPath) == entry.directoryIdentity ? .verified : .unverified
    }

    /// Write at exactly the supplied dimensions. Encode into a private staging
    /// directory on the selected volume, flush the closed-form image, then
    /// publish it with a single exclusive rename. Do not fall back to an
    /// ordinary move or overwrite-capable writer.
    @discardableResult
    static func write(_ image: CGImage, to entry: Entry, type: String, quality: Double,
                      metadata: Metadata = .shareSafe,
                      recordIntent: ((Fingerprint) throws -> Void)? = nil) throws -> URL {
        let matchingExtensions: [String: [String]] = [
            "public.jpeg": ["jpg", "jpeg"], "public.png": ["png"], "public.heic": ["heic"], "public.tiff": ["tiff"],
        ]
        guard matchingExtensions[type]?.contains(entry.outputURL.pathExtension) == true else { throw Failure.invalidFormat }
        let rawTIFFProfile: Data?
        if type == "public.tiff" {
            guard metadata == .shareSafe else { throw NativeRawTIFF.Issue.fixedOptions }
            guard image.bitsPerComponent == 16, image.colorSpace?.model == .rgb,
                  !image.bitmapInfo.contains(.floatComponents),
                  let expected = NativeRawTIFF.displayP3ICC,
                  let tagged = image.colorSpace?.copyICCData(), expected == tagged as Data else {
                throw NativeRawTIFF.Issue.precision
            }
            rawTIFFProfile = expected
        } else {
            rawTIFFProfile = nil
        }

        let folderScoped = entry.folderAccessURL.startAccessingSecurityScopedResource()
        defer { if folderScoped { entry.folderAccessURL.stopAccessingSecurityScopedResource() } }
        let dir = try openFolder(entry.folderURL)
        defer { _ = Darwin.close(dir) }
        guard try directoryIdentity(dir) == entry.directoryIdentity else { throw Failure.changedFolder }

        let stageName = ".xynxpix-delivery-\(UUID().uuidString)"
        guard stageName.withCString({ Darwin.mkdirat(dir, $0, 0o700) }) == 0 else {
            throw Failure.fileSystem("임시 폴더 만들기", errno)
        }
        defer { _ = stageName.withCString { Darwin.unlinkat(dir, $0, AT_REMOVEDIR) } }

        let stage = stageName.withCString { Darwin.openat(dir, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard stage >= 0 else { throw Failure.fileSystem("임시 폴더 열기", errno) }
        defer { _ = Darwin.close(stage) }
        let partialName = "image-partial"
        let output = partialName.withCString {
            Darwin.openat(stage, $0, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        guard output >= 0 else { throw Failure.fileSystem("임시 파일 만들기", errno) }
        defer {
            _ = Darwin.close(output)
            _ = partialName.withCString { Darwin.unlinkat(stage, $0, 0) }
        }

        try encode(image, to: output, type: type, quality: quality, metadata: metadata, original: entry.originalURL)
        try flush(output)
        if let rawTIFFProfile {
            try NativeRawTIFF.verifyStaged(output, width: image.width, height: image.height, profile: rawTIFFProfile)
        }
        if let recordIntent {
            // Persist bytes that are about to be published, before an exclusive
            // rename can succeed. A crash after rename is recoverable by hash.
            try recordIntent(fingerprint(output))
        }
        // All filesystem operations are relative to the pinned descriptors.
        // Check the selected pathname again so a moved folder is not normally
        // reported as a successful save to its old display location.
        let current = try openFolder(entry.folderURL)
        defer { _ = Darwin.close(current) }
        guard try directoryIdentity(current) == entry.directoryIdentity else { throw Failure.changedFolder }

        let published = partialName.withCString { src in
            entry.outputName.withCString { dest in
                Darwin.renameatx_np(stage, src, dir, dest, UInt32(RENAME_EXCL))
            }
        }
        guard published == 0 else {
            let code = errno
            if code == EEXIST || code == ENOTEMPTY || code == EISDIR || code == ELOOP {
                throw Failure.nameUnavailable(entry.outputName)
            }
            // exFAT, FAT and many network shares have no exclusive rename.
            // Fall back to an exclusive create and a verified copy: still
            // never overwrites, but the name is visible while it is written.
            if code == ENOTSUP || code == ENOSYS || code == EINVAL {
                try publishByExclusiveCopy(from: output, dir: dir, name: entry.outputName)
                return entry.outputURL
            }
            throw Failure.fileSystem("결과 파일 공개", code)
        }
        return entry.outputURL
    }

    /// Create `name` with O_EXCL (refused if anything already has that name),
    /// copy the staged bytes, flush, and check the hash. On any failure only
    /// the file this call created (same device and inode) is removed.
    private static func publishByExclusiveCopy(from source: Int32, dir: Int32, name: String) throws {
        let expected = try fingerprint(source)
        let dest = name.withCString { Darwin.openat(dir, $0, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600) }
        guard dest >= 0 else {
            let code = errno
            if code == EEXIST { throw Failure.nameUnavailable(name) }
            throw Failure.fileSystem("결과 파일 만들기", code)
        }
        var created = stat()
        guard Darwin.fstat(dest, &created) == 0 else {
            let code = errno
            _ = Darwin.close(dest)
            throw Failure.fileSystem("결과 파일 만들기", code)
        }
        var completed = false
        defer {
            _ = Darwin.close(dest)
            if !completed {
                var current = stat()
                if name.withCString({ Darwin.fstatat(dir, $0, &current, AT_SYMLINK_NOFOLLOW) }) == 0,
                   current.st_dev == created.st_dev, current.st_ino == created.st_ino {
                    _ = name.withCString { Darwin.unlinkat(dir, $0, 0) }
                }
            }
        }
        var buffer = [UInt8](repeating: 0, count: 1_048_576)
        var offset: off_t = 0
        while true {
            let n = buffer.withUnsafeMutableBytes { Darwin.pread(source, $0.baseAddress!, $0.count, offset) }
            if n < 0 {
                if errno == EINTR { continue }
                throw Failure.fileSystem("결과 파일 복사", errno)
            }
            if n == 0 { break }
            var written = 0
            while written < n {
                let m = buffer.withUnsafeBytes { Darwin.write(dest, $0.baseAddress!.advanced(by: written), n - written) }
                if m < 0 {
                    if errno == EINTR { continue }
                    throw Failure.fileSystem("결과 파일 복사", errno)
                }
                if m == 0 { throw Failure.fileSystem("결과 파일 복사", EIO) }
                written += m
            }
            offset += off_t(n)
        }
        try flush(dest)
        guard try fingerprint(dest) == expected else { throw Failure.uncheckedOutput }
        completed = true
    }

    private static func sameFile(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size &&
        a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
        a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }

    private static func fingerprint(_ fd: Int32) throws -> Fingerprint {
        var before = stat()
        guard Darwin.fstat(fd, &before) == 0, before.st_size > 0,
              (before.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { throw Failure.uncheckedOutput }
        var hash = SHA256()
        var offset: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 1_048_576)
        while offset < before.st_size {
            let count = Int(min(Int64(buffer.count), before.st_size - offset))
            let n = buffer.withUnsafeMutableBytes { Darwin.pread(fd, $0.baseAddress!, count, offset) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw Failure.uncheckedOutput }
            buffer.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(start: $0.baseAddress, count: n)) }
            offset += Int64(n)
        }
        var after = stat()
        guard Darwin.fstat(fd, &after) == 0, sameFile(before, after) else { throw Failure.uncheckedOutput }
        let hex = hash.finalize().map { String(format: "%02x", Int($0)) }.joined()
        return Fingerprint(sha256: hex, byteCount: offset)
    }

    private static func openFolder(_ url: URL) throws -> Int32 {
        let fd = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { throw Failure.unavailableFolder }
        return fd
    }

    private static func directoryIdentity(_ fd: Int32) throws -> DirectoryIdentity {
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0 else { throw Failure.unavailableFolder }
        return DirectoryIdentity(device: info.st_dev, inode: info.st_ino)
    }

    private static func collisionKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }

    private static func filePart(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = name.precomposedStringWithCanonicalMapping.components(separatedBy: forbidden).joined(separator: "_")
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    }

    private static func outputName(stem: String, discriminator: String, ext: String) -> String {
        // Bound in UTF-8 without breaking Korean, emoji, or combined glyphs.
        let ending = discriminator + "." + ext
        var head = ""
        var bytes = ending.utf8.count
        for char in stem {
            let width = String(char).utf8.count
            guard bytes + width <= 230 else { break }
            head.append(char)
            bytes += width
        }
        return (head.isEmpty ? "사진" : head) + ending
    }

    private static func flush(_ fd: Int32) throws {
        while Darwin.fsync(fd) != 0 {
            let code = errno
            if code != EINTR { throw Failure.fileSystem("파일 기록", code) }
        }
    }

    private final class Writer {
        let fd: Int32
        var failure: Int32?
        init(fd: Int32) { self.fd = fd }
    }

    private static func encode(_ image: CGImage, to fd: Int32, type: String,
                               quality: Double, metadata: Metadata, original: URL?) throws {
        let writer = Writer(fd: fd)
        let context = Unmanaged.passRetained(writer).toOpaque()
        var callbacks = CGDataConsumerCallbacks(putBytes: { raw, bytes, count in
            guard let raw else { return 0 }
            let writer = Unmanaged<Writer>.fromOpaque(raw).takeUnretainedValue()
            var offset = 0
            while offset < count && writer.failure == nil {
                let n = Darwin.write(writer.fd, bytes.advanced(by: offset), count - offset)
                if n > 0 {
                    offset += n
                } else if n == 0 {
                    writer.failure = EIO
                } else if errno != EINTR {
                    writer.failure = errno
                }
            }
            return offset
        }, releaseConsumer: { raw in
            if let raw { Unmanaged<Writer>.fromOpaque(raw).release() }
        })
        guard let consumer = CGDataConsumer(info: context, cbks: &callbacks) else {
            Unmanaged<Writer>.fromOpaque(context).release()
            throw Failure.encode
        }
        guard let destination = CGImageDestinationCreateWithDataConsumer(consumer, type as CFString, 1, nil) else {
            throw Failure.invalidFormat
        }

        var properties: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        if metadata == .original, let original {
            let scoped = original.startAccessingSecurityScopedResource()
            defer { if scoped { original.stopAccessingSecurityScopedResource() } }
            properties.merge(ImageMetadata.exportProperties(from: original, width: image.width, height: image.height)) { _, copied in copied }
        }
        if type == "public.tiff" {
            properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 1]
        } else if type != "public.png" {
            properties[kCGImageDestinationLossyCompressionQuality] = quality.isFinite ? min(1.0, max(0.5, quality)) : 0.94
        }
        // ImageIO receives the tagged rendered CGImage, not a source-image
        // reference. Color space is independent of the metadata policy.
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        let ok = CGImageDestinationFinalize(destination)
        if let failure = writer.failure { throw Failure.fileSystem("인코딩 데이터 기록", failure) }
        guard ok else { throw Failure.encode }
    }
}
