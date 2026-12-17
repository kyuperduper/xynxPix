#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
import CoreGraphics
import Foundation

/// UI consent and comparison artifacts are transient. Only the validated
/// destination's own anchored edit is added to its regular checkpoint/history.
struct FaceToneTransferSource: Identifiable {
    var id: UUID { photoID }
    let photoID: UUID
    let name: String
    let slot: Int
    let detectionID: UUID
    let original: LocalProjectStore.SourceReference
    let tone: FaceLocalTone
}

struct FaceToneTransferTarget: Identifiable {
    var id: UUID { photoID }
    let photoID: UUID
    let name: String
    let slot: Int
    let original: LocalProjectStore.SourceReference
    let stamp: PhotoDeliveryStamp
    let previous: FaceLocalTone
    let approved: Bool
    let held: Bool
}

struct FaceToneTransferPreview {
    let target: FaceToneTransferTarget
    let before: CGImage
    let after: CGImage
}

struct FaceToneTransferSelection: Identifiable {
    var id: UUID { target.id }
    let target: FaceToneTransferTarget
    let allowReplacement: Bool
}

enum FaceToneTransferIssue: LocalizedError {
    case busy, source, sameOriginal, target(String), protected, unchanged, replacement, draft

    var errorDescription: String? {
        switch self {
        case .busy: return "프로젝트를 여는 중이거나 출고 중에는 적용할 수 없습니다."
        case .source: return "기준 사진이나 얼굴 톤이 바뀌었습니다. 창을 닫고 기준 얼굴을 다시 고르세요."
        case .sameOriginal: return "기준과 바이트가 같은 원본에는 복사하지 않습니다."
        case .target(let label): return "\(label): 현재 얼굴이나 편집 상태가 바뀌었습니다. 이 대상을 다시 미리보기 하세요."
        case .protected: return "자동 보호 얼굴이나 수동 보호 영역에 닿는 얼굴은 일괄 적용하지 않습니다."
        case .unchanged: return "이 얼굴에는 이미 같은 밝기·그림자 값이 적용되어 있습니다."
        case .replacement: return "이 얼굴의 이전 값을 바꾸려면 먼저 교체를 명시적으로 확인하세요."
        case .draft: return "대상은 사진당 한 얼굴씩, 최대 60장까지 고를 수 있습니다."
        }
    }
}
#endif
