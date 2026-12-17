#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
import CoreGraphics
import CryptoKit
import Darwin
import Foundation

/// Independent of LatestProject: never restores an approval, only evidence
/// of a previously started output and its already-approved revision.
struct DeliveryReceipt: Codable, Equatable {
    static let maxFiles = 1_000
    let version: Int
    let id: UUID
    let folder: URL
    let identity: SafeDelivery.DirectoryIdentity
    let format: String
    let fileExtension: String
    let quality: Double
    let resolution: Int
    let metadata: SafeDelivery.Metadata
    var selectedOnly: Bool?  // absent in pre-cull v1 journals
    var rows: [Row]

    struct Row: Codable, Equatable, Identifiable {
        let id: UUID
        let fileName: String
        let outputName: String
        let sourceHash: String
        let sourceBytes: Int64
        /// Nil means the completed file can be verified, but an unwritten
        /// file with this working raster cannot be resumed by this revision.
        let revision: String?
        var bytesBeforePublish: SafeDelivery.Fingerprint? = nil
    }

    enum Issue: LocalizedError {
        case unreadable, locked, tooMany, stale

        var errorDescription: String? {
            switch self {
            case .unreadable: return "이전 출고 기록을 읽을 수 없습니다. 기존 파일은 손대지 않았습니다."
            case .locked: return "다른 XynxPix 창에서 출고 기록을 사용 중입니다."
            case .tooMany: return "한 출고 기록에는 최대 1,000장까지 넣을 수 있습니다. 범위를 나누어 주세요."
            case .stale: return "출고 기록 또는 폴더가 바뀌었습니다. 이전 출고를 다시 확인하세요."
            }
        }
    }

    static func validHash(_ hash: String) -> Bool {
        hash.utf8.count == 64 && hash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func validate() throws {
        guard ((version == 1 && selectedOnly != true) || (version == 2 && selectedOnly == true)),
              folder.isFileURL, !rows.isEmpty, rows.count <= Self.maxFiles,
              Set(rows.map(\.id)).count == rows.count,
              Set(rows.map { $0.outputName.precomposedStringWithCanonicalMapping
                  .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")) }).count == rows.count,
              let format = ExportFormat(rawValue: self.format), fileExtension == format.ext,
              quality.isFinite, (0.50...1.0).contains(quality),
              ExportResize(rawValue: resolution) != nil,
              rows.allSatisfy({ row in
                  SafeDelivery.isFixedName(row.outputName, ext: fileExtension) &&
                  Self.validHash(row.sourceHash) && row.sourceBytes > 0 &&
                  (row.revision.map(Self.validHash) ?? true) &&
                  (row.bytesBeforePublish?.isValid ?? true)
              }) else { throw Issue.unreadable }
        if format == .rawTIFF16 {
            guard rows.count == 1, rows[0].revision == nil, version == 1, resolution == 0,
                  metadata == .shareSafe else { throw Issue.unreadable }
        }
    }

    func entry(for row: Row, in destination: URL, original: URL? = nil) throws -> SafeDelivery.Entry {
        try SafeDelivery.resumeEntry(source: SafeDelivery.Source(id: row.id, fileName: row.fileName, originalURL: original),
                                     destination: destination, identity: identity, name: row.outputName, ext: fileExtension)
    }
}

/// Single-writer receipt per open user account. Older batches stay on disk;
/// the app offers its newest started batch rather than merging unrelated jobs.
final class DeliveryReceiptStore {
    private let store: LocalProjectStore
    private let directory: URL
    private let lock: Int32
    private static let maxBytes = 8 * 1024 * 1024

    init() throws {
        let store = try LocalProjectStore()
        let directory = try store.privateDeliveryReceiptDirectory()
        let lock = directory.appendingPathComponent("Writer.lock").withUnsafeFileSystemRepresentation { pointer in
            guard let pointer else { return Int32(-1) }
            return Darwin.open(pointer, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | O_NONBLOCK, 0o600)
        }
        guard lock >= 0 else {
            if errno == EWOULDBLOCK || errno == EAGAIN { throw DeliveryReceipt.Issue.locked }
            throw DeliveryReceipt.Issue.unreadable
        }
        var info = stat()
        guard Darwin.fstat(lock, &info) == 0, info.st_uid == geteuid(),
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            Darwin.close(lock)
            throw DeliveryReceipt.Issue.unreadable
        }
        self.store = store
        self.directory = directory
        self.lock = lock
    }
    deinit { Darwin.close(lock) }

    func latest() throws -> DeliveryReceipt? {
        let contents = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        let files = contents.compactMap { url -> (UUID, Date)? in
            guard url.pathExtension == "json",
                  let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
            return (id, date)
        }
        guard let id = files.max(by: { $0.1 < $1.1 })?.0 else { return nil }
        return try read(id)
    }

    func read(_ id: UUID) throws -> DeliveryReceipt {
        let url = directory.appendingPathComponent(id.uuidString + ".json")
        let fd = url.withUnsafeFileSystemRepresentation { pointer in
            guard let pointer else { return Int32(-1) }
            return Darwin.open(pointer, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { throw DeliveryReceipt.Issue.unreadable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0, info.st_uid == geteuid(),
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              (1...Int64(Self.maxBytes)).contains(info.st_size),
              let data = try handle.read(upToCount: Self.maxBytes + 1), data.count == Int(info.st_size),
              let value = try? JSONDecoder().decode(DeliveryReceipt.self, from: data), value.id == id
        else { throw DeliveryReceipt.Issue.unreadable }
        try value.validate()
        return value
    }

    func write(_ value: DeliveryReceipt) throws {
        try value.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard data.count <= Self.maxBytes else { throw DeliveryReceipt.Issue.tooMany }
        try store.writeDeliveryReceipt(data, id: value.id, directory: directory)
    }
}

enum DeliveryRevision {
    private struct Recipe: Encodable {
        let algorithm: String
        let approvalPreview: String
        let portraitOn: Bool
        let globals: [String: Double]
        let retouch: [[String: Double]]
        let warp: [[String: Double]]
        let healing: [[Double]]
        let blemish: Double
        let crop: CropTransform
        let automaticProtection: [Int]
        let manualProtection: [ManualProtectionRegion]
        let faceTone: FaceToneEdits
        let identitySafe: Bool
        let detector: String
        let coordinates: [[[Double]]]
    }

    /// An approval's exact same-sized decoded preview, not a thumbnail
    /// appearance estimate. No preview pixels are persisted by the journal.
    static func preview(_ image: CGImage) throws -> String {
        var hasher = SHA256()
        let label = ColorManagement.label(for: ColorManagement.workingSpace(for: image))
        hasher.update(data: Data("\(image.width)x\(image.height):\(label):".utf8))
        let rgba = try Pipeline.cgToRGBA(image)
        rgba.withUnsafeBytes { hasher.update(bufferPointer: $0) }
        return hex(hasher.finalize())
    }

    static func make(params: PipelineParams, cache: FaceROICache, portraitOn: Bool, preview: String) -> String? {
        let appBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development"
        let runtime = ProcessInfo.processInfo.operatingSystemVersionString
        let recipe = Recipe(algorithm: "native-reviewed-delivery-1|\(appBuild)|\(runtime)",
                            approvalPreview: preview, portraitOn: portraitOn,
                            globals: params.globals, retouch: params.facesRetouch, warp: params.facesWarp,
                            healing: params.healSpots.map { [$0.x, $0.y, $0.radius] }, blemish: params.pyramidBlemish,
                            crop: params.crop, automaticProtection: params.protectedFaceIndices.sorted(),
                            manualProtection: params.manualProtectionRegions, faceTone: params.faceTone,
                            identitySafe: params.identitySafe, detector: cache.detectorName,
                            coordinates: cache.faces.map { $0.landmarks.map { [$0.x, $0.y] } })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(recipe) else { return nil }
        return hex(SHA256.hash(data: data))
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", Int($0)) }.joined()
    }
}
#endif
