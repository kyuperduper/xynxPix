#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
import CoreGraphics
import Foundation

enum CullFrameKind: Hashable { case original, croppedOriginal, result }

struct CullFrameKey: Hashable {
    let photoID: UUID
    let kind: CullFrameKind
}

enum CullFrame {
    case image(CGImage)
    case unavailable(String)
}

struct CullRenderSpec {
    enum Content {
        case unavailable(String)
        case original(CGImage, CropTransform)
        case exact(CGImage)
        case render(CGImage, FaceROICache, PipelineParams, Bool)
    }

    let key: CullFrameKey
    let content: Content
}

final class CullPreviewTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}
#endif
