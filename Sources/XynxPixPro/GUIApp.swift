// macOS SwiftUI Pro Studio Application Model (`XynxPixPro`).
//
// Full studio workflow:
//   - Multi-photo library + filmstrip + drag-and-drop + ratings/flags
//   - Built-in & custom persistent presets + One-Click Auto image tone analysis
//   - Master portrait strength slider (0..100) + per-section bypass (eye) & reset
//   - Individual (up to 6 faces) or All-faces application mode
//   - Synchronize adjustments across all photos in the filmstrip
//   - FaceROICache per photo + PyramidInpainter manual click spots & auto mole/acne
//   - Zoom / pan / draggable Before-After split + per-photo Undo/Redo history list

#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
import SwiftUI
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// MARK: - App entry (invoked from main.swift via XynxPixApp.main())

struct XynxPixApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("XynxPix Pro") {
            ContentView()
                .environmentObject(model)
                .onAppear {
                    delegate.flushProject = { model.flushProjectCheckpoint() }
                    model.restoreRecentProject()
                }
                .preferredColorScheme(.dark)
                .frame(minWidth: 1120, minHeight: 700)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1460, height: 900)
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button("실행 취소") { model.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!model.canUndo)
                Button("다시 실행") { model.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.canRedo)
            }
            CommandGroup(after: .newItem) {
                Button("최근 작업 다시 열기") { model.restoreRecentProject() }
                    .disabled(!model.canTryProjectRestore)
                Button("최근 작업 저장") { model.saveProjectNow() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!model.canSaveProject)
                Button("사진 열기…") { model.openImages() }
                    .keyboardShortcut("o", modifiers: .command)
                Button("촬영 수신…") { model.showCaptureStudio = true }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                Button("현재 사진 내보내기…") { model.openExportSheet(batch: false) }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(model.activePhoto == nil || !model.isReady)
                Button("필터에 표시된 승인 사진 내보내기…") { model.openExportSheet(batch: true) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(model.photos.isEmpty || !model.isReady)
            }
            CommandGroup(after: .pasteboard) {
                Button("보정값 복사") { model.copyAdjustments() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(model.activePhoto == nil)
                Button("보정값 붙여넣기") { model.pasteAdjustments() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    .disabled(model.activePhoto == nil || model.copiedRecipe == nil)
            }
            CommandMenu("보기") {
                Button("원본 / 보정 전환") {
                    model.showOriginal.toggle()
                    model.scheduleRender()
                }
                .keyboardShortcut("\\", modifiers: [])
                .disabled(model.activePhoto == nil)
                Button("전/후 분할 비교") { model.toggleCompareSplit() }
                    .keyboardShortcut("b", modifiers: .command)
                    .disabled(model.activePhoto == nil)
                Button("얼굴 영역 표시 전환") { model.showFaceOverlay.toggle() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(model.activePhoto == nil)
                Divider()
                Button("화면에 맞춤") { model.setZoomFit() }
                    .keyboardShortcut("0", modifiers: .command)
                Button("1:1 원본 배율") { model.setZoom100() }
                    .keyboardShortcut("1", modifiers: .command)
                Button("확대") { model.zoomStep(1.25) }
                    .keyboardShortcut("=", modifiers: .command)
                Button("축소") { model.zoomStep(0.8) }
                    .keyboardShortcut("-", modifiers: .command)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var flushProject: (() -> Bool)?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard flushProject?() == false else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "최근 작업을 저장하지 못했습니다"
        alert.informativeText = "마지막으로 저장된 체크포인트는 유지됩니다. 창으로 돌아가 저장을 다시 시도할 수 있습니다."
        alert.addButton(withTitle: "돌아가기")
        alert.addButton(withTitle: "저장하지 않고 종료")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - Workspace Modes & Tool Enums

enum WorkspaceMode: String, CaseIterable {
    case library = "라이브러리"
    case retouch = "보정"
    case delivery = "검토·출고"
}

enum LeftPanelTab: String, CaseIterable {
    case presets = "프리셋"
    case history = "히스토리"
}

enum RightToolCategory: String, CaseIterable, Identifiable {
    case aiLab    = "AI"
    case color    = "색감"
    case portrait = "인물 보정"
    case hair     = "헤어"
    case body     = "바디·의상"
    case scene    = "배경·조명"
    case crop     = "크롭·회전"
    case heal     = "스팟 힐링"
    var id: String { rawValue }
}

enum CanvasTool: String, CaseIterable {
    case hand = "이동"
    case heal = "스팟 힐링"
    case compare = "비교 분할"
}

enum PortraitSection: String, CaseIterable, Identifiable {
    case blemish  = "피부 결점 제거"
    case skin     = "피부 보정"
    case wrinkle  = "주름 완화"
    case shape    = "얼굴형 · 윤곽"
    case eyes     = "눈 · 입 · 치아"
    case makeup   = "메이크업"
    var id: String { rawValue }
}

enum PhotoFilter: String, CaseIterable, Identifiable {
    case all     = "전체"
    case flagged = "플래그"
    case rated3  = "★3+"
    case edited  = "보정됨"
    case picked  = "선정"
    var id: String { rawValue }
}

enum PhotoSort: String, CaseIterable, Identifiable {
    case added  = "추가순"
    case rating = "별점순"
    case name   = "이름순"
    var id: String { rawValue }
}

enum ExportFormat: String, CaseIterable, Identifiable {
    case jpeg = "JPEG"
    case png  = "PNG"
    case heic = "HEIC"
    case rawTIFF16 = "RAW 16비트 TIFF"
    var id: String { rawValue }

    var uti: String {
        switch self {
        case .jpeg: return "public.jpeg"
        case .png:  return "public.png"
        case .heic: return "public.heic"
        case .rawTIFF16: return "public.tiff"
        }
    }
    var ext: String {
        switch self {
        case .jpeg: return "jpg"
        case .png:  return "png"
        case .heic: return "heic"
        case .rawTIFF16: return "tiff"
        }
    }
    var utType: UTType {
        switch self {
        case .jpeg: return .jpeg
        case .png:  return .png
        case .heic: return .heic
        case .rawTIFF16: return .tiff
        }
    }
}

enum ExportResize: Int, CaseIterable, Identifiable {
    case original = 0
    case px4000   = 4000
    case px2400   = 2400
    case px1600   = 1600
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .original: return "원본 해상도"
        case .px4000:   return "긴 변 4000px"
        case .px2400:   return "긴 변 2400px"
        case .px1600:   return "긴 변 1600px"
        }
    }
}

struct AdjustmentRecipe {
    var globals: [String: Double]
    var faceRetouch: [String: Double]
    var faceWarp: [String: Double]
    var pyramidBlemish: Double
    var removeMoles: Bool
    var masterStrength: Double
    var disabledSections: Set<String>
}

// MARK: - History Snapshot & Multi-Photo Item

struct EditSnapshot: Identifiable, Equatable {
    let id = UUID()
    var label: String
    var globals: [String: Double]
    var facesRetouch: [[String: Double]]
    var facesWarp: [[String: Double]]
    var healSpots: [HealSpot]
    var pyramidBlemish: Double
    var removeMoles: Bool
    var masterStrength: Double
    var disabledSections: Set<String>
    var crop: CropTransform = CropTransform()
    /// Working image at this point. AI Lab bakes replace the photo's pixels, so
    /// undo has to bring the earlier image back, not only the slider values.
    /// Only a reference: identical images share memory across snapshots.
    var source: CGImage? = nil
    var background: CGImage? = nil
    var backgroundName: String? = nil
    var identitySafe = false
    var protectedFaceIndices: Set<Int> = []
    var manualProtectionRegions: [ManualProtectionRegion] = []
    var faceTone = FaceToneEdits()
    var protectionLayout: PhotoFaceLayout? = nil
    var protectionNeedsReview = false

    static func == (lhs: EditSnapshot, rhs: EditSnapshot) -> Bool {
        lhs.source === rhs.source &&
        lhs.background === rhs.background &&
        lhs.backgroundName == rhs.backgroundName &&
        lhs.identitySafe == rhs.identitySafe &&
        lhs.protectedFaceIndices == rhs.protectedFaceIndices &&
        lhs.manualProtectionRegions == rhs.manualProtectionRegions &&
        lhs.faceTone == rhs.faceTone &&
        lhs.protectionLayout == rhs.protectionLayout &&
        lhs.protectionNeedsReview == rhs.protectionNeedsReview &&
        lhs.globals == rhs.globals &&
        lhs.facesRetouch == rhs.facesRetouch &&
        lhs.facesWarp == rhs.facesWarp &&
        lhs.healSpots == rhs.healSpots &&
        lhs.pyramidBlemish == rhs.pyramidBlemish &&
        lhs.removeMoles == rhs.removeMoles &&
        lhs.masterStrength == rhs.masterStrength &&
        lhs.disabledSections == rhs.disabledSections &&
        lhs.crop == rhs.crop
    }
}

struct PhotoItem: Identifiable {
    var id = UUID()
    var url: URL?
    var sourceReference: LocalProjectStore.SourceReference? = nil
    var fileName: String
    var originalSourceImage: CGImage
    var sourceImage: CGImage
    var previewSource: CGImage
    var thumbnail: CGImage
    var renderedPreview: CGImage?
    var stats: ImageToneStats

    var roiCache = FaceROICache()
    var isAnalyzed = false
    var analysisSucceeded = false
    var analysisRequestID = UUID()
    var identitySafe = false
    var protectedFaceIndices: Set<Int> = []
    var manualProtectionRegions: [ManualProtectionRegion] = []
    var faceTone = FaceToneEdits()
    var protectionLayout: PhotoFaceLayout? = nil
    var protectionNeedsReview = false
    var heldForDelivery = false
    var wasApprovedBeforeRestore = false
    var approval: PhotoDeliveryStamp? = nil
    var approvalPreviewDigest: String? = nil
    var previewStamp: PhotoDeliveryStamp? = nil

    // Per-photo adjustments
    var globals: [String: Double] = [:]
    var facesRetouch: [[String: Double]] = [["skinTexture": 55]]
    var facesWarp: [[String: Double]] = [[:]]
    var selectedFaceIndex: Int = 0
    var applyAllFaces: Bool = true
    var healSpots: [HealSpot] = []
    var pyramidBlemish: Double = 0
    var removeMoles: Bool = false
    var masterStrength: Double = 100
    var activePresetId: String? = nil
    var activeSubjectProfile: SubjectProfile? = nil
    var disabledSections: Set<String> = []
    var crop: CropTransform = CropTransform()
    var customBgImage: CGImage? = nil
    var customBgName: String? = nil

    // Library metadata
    var rating: Int = 0
    var flagged: Bool = false
    var pickedForCull: Bool = false

    // Per-photo linear history (index 0 = initial state)
    var history: [EditSnapshot] = []
    var historyIndex: Int = 0

    var faceCount: Int { roiCache.faces.count }
    var hasSegmentation: Bool { roiCache.segmentation != nil }
    var hasFaceProtection: Bool { !protectedFaceIndices.isEmpty || !manualProtectionRegions.isEmpty }
    var canEditSourceProtection: Bool { sourceImage === originalSourceImage && sourceReference != nil }
    var hasFaceParsing: Bool { roiCache.hasFaceParsing }
    var hasBodySkin: Bool { !(roiCache.segmentation?.bodySkin.isEmpty ?? true) }
    var isEdited: Bool {
        !globals.values.allSatisfy({ $0 == 0 }) ||
        !healSpots.isEmpty || pyramidBlemish > 0 || removeMoles || !crop.isIdentity || !faceTone.isEmpty ||
        facesRetouch.contains(where: { dict in dict.contains(where: { $0.key != "skinTexture" && $0.value != 0 }) }) ||
        facesWarp.contains(where: { dict in dict.values.contains(where: { $0 != 0 }) })
    }
}

struct PhotoDeliveryStamp: Equatable {
    let settings: EditSnapshot
    let detectionID: UUID
    let portraitOn: Bool
}

enum DeliveryFileState: Equatable {
    case ready, rendering, saved, failed, paused
}

struct DeliveryFileResult: Identifiable {
    let id: UUID
    let fileName: String
    let outputURL: URL
    var state: DeliveryFileState = .ready
    var detail: String = ""
}

private struct FrozenRenderJob {
    let source: SafeDelivery.Source
    let reference: LocalProjectStore.SourceReference
    let approved: PhotoDeliveryStamp
    let workingImage: CGImage
    let cache: FaceROICache
    let params: PipelineParams
    let faceEnabled: Bool
    let approvedPreview: String?
    let revision: String?
    let rawTIFFPlan: NativeRawTIFF.Plan?
}

private struct FrozenDelivery {
    var entries: [SafeDelivery.Entry]
    let jobs: [UUID: FrozenRenderJob]
    let directory: URL
    let format: ExportFormat
    let quality: Double
    let resolution: Int
    let suffix: String
    let metadata: SafeDelivery.Metadata
    var prior: DeliveryReceipt? = nil
    var onlyPicked = false
}

private struct CheckedDelivery {
    let receipt: DeliveryReceipt
    let folder: URL
    let waiting: Set<UUID>
}

private final class DeliveryStopRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var requested = false
    func stop() { lock.lock(); requested = true; lock.unlock() }
    var shouldStop: Bool { lock.lock(); defer { lock.unlock() }; return requested }
}

private enum DeliveryRenderIssue: LocalizedError {
    case texture, explicitResize, unreviewed
    var errorDescription: String? {
        switch self {
        case .texture: return "원본 해상도가 이 기기의 렌더 한도를 넘습니다. 해상도를 직접 지정해 다시 계획하세요."
        case .explicitResize: return "요청한 해상도를 만들 수 없습니다. 더 낮은 해상도를 선택해 주세요."
        case .unreviewed: return "계획 뒤 승인, 선정 또는 보정·보호 상태가 바뀌었습니다. 다시 검토해 주세요."
        }
    }
}

// MARK: - AppModel

@MainActor
final class AppModel: ObservableObject {
    @Published var photos: [PhotoItem] = []
    @Published var activePhotoID: UUID? = nil

    @Published var workspaceMode: WorkspaceMode = .retouch
    @Published var leftPanelOpen = true
    @Published var leftTab: LeftPanelTab = .presets
    @Published var rightCategory: RightToolCategory = .portrait
    @Published var canvasTool: CanvasTool = .hand

    @Published var status = "사진을 열거나 창에 드래그해 시작하세요"
    @Published var isRendering = false
    @Published var isReady = true
    @Published var lastRenderMs: Double = 0
    @Published var activeHistogram: HistogramData = .empty

    // Viewport state
    @Published var showOriginal = false
    @Published var compareSplitOn = false
    @Published var splitPos: Double = 0.5
    @Published var zoomScale: Double = 1.0        // 1.0 = fit; >1.0 zoomed
    @Published var zoomPresetLabel: String = "맞춤"
    @Published var panOffset: CGSize = .zero
    @Published var faceRetouchOn = true {
        didSet { if oldValue != faceRetouchOn { queueProjectCheckpoint() } }
    }
    @Published var showFaceOverlay = false
    @Published var healRadius: Double = 0.018

    // Library / Filmstrip filter & sort
    @Published var photoFilter: PhotoFilter = .all
    @Published var photoSort: PhotoSort = .added
    @Published var copiedRecipe: AdjustmentRecipe? = nil

    // Presets
    @Published var presetTab: Int = 0             // 0 = 추천, 1 = 내 프리셋
    @Published var presetCategory: PresetCategory = .all
    @Published var presetSearch: String = ""
    @Published var customPresets: [StudioPreset] = []
    @Published var presetThumbnails: [String: CGImage] = [:]
    @Published var defaultSamplePortrait: CGImage? = nil
    @Published var showSavePresetSheet = false
    @Published var newPresetName = ""

    // AI Lab full-window dedicated workspace (`AI 배경 혼합` — cutout, transform, mask brush, scenes, presets)
    @Published var aiLabModeOpen = false
    @Published var aiLabRightTab: Int = 0           // 0 = AI 배경 혼합, 1 = 프리셋
    @Published var aiLabBgSourceTab: Int = 0        // 0 = 추천, 1 = 커스텀
    @Published var aiLabCategory: AILabCategory = .all
    @Published var aiLabCutoutMode: AILabCutoutMode = .subjectOnly
    @Published var aiLabSelectedSceneID: String? = nil
    @Published var aiLabCustomScenes: [AILabScene] = []
    @Published var aiLabScenePresets: [AILabScenePreset] = []
    @Published var aiLabTransform: AILabSubjectTransform = AILabSubjectTransform()
    @Published var aiLabHarmonize: Double = 45
    @Published var aiLabEdgeFeather: Double = 35
    @Published var aiLabShadow: Double = 28
    @Published var aiLabMask: AILabEditableMask? = nil
    @Published var aiLabMaskBrushOn = false
    @Published var aiLabMaskErase = false
    @Published var aiLabMaskBrushRadius: Double = 0.045
    @Published var aiLabCropSubjectOn = false
    @Published var aiLabCompositePreview: CGImage? = nil
    @Published var aiLabIsGrid = false
    @Published var aiLabZoomScale: Double = 1.0
    @Published var aiLabZoomLabel: String = "맞춤"
    @Published var aiLabRendering = false
    @Published var aiLabSubjectBox: CGRect = CGRect(x: 0.12, y: 0.08, width: 0.76, height: 0.84)

    // Right-rail local AI quick tool state
    @Published var aiColorRefImage: CGImage? = nil
    @Published var aiColorRefName: String = ""
    @Published var aiColorStrength: Double = 85
    @Published var aiBlemishLevel: Int = 1        // 0=약하게, 1=표준, 2=강하게
    @Published var aiRelightStyle: Int = 0        // 0=정면 소프트박스, 1=좌측 렘브란트, 2=우측 키라이트, 3=하이키 글로우
    @Published var aiIDCropOn: Bool = false

    // Export options sheet
    @Published var showExportSheet = false
    @Published var exportIsBatch = false
    @Published var exportFormat: ExportFormat = .jpeg
    @Published var exportQuality: Double = 0.94
    @Published var exportResize: ExportResize = .original
    @Published var exportSuffix: String = "_xynxpix"
    @Published var exportKeepOriginalMetadata = false
    @Published var showDeliveryResults = false
    @Published var showCullComparison = false
    @Published var deliveryResults: [DeliveryFileResult] = []
    @Published var deliveryInProgress = false
    @Published var deliveryRecoveryBusy = false
    let captureStudio = CaptureStudio()
    @Published var showCaptureStudio = false
    @Published var projectSaveLabel = "최근 작업 확인 중"
    @Published var projectBusy = true
    @Published var projectRestoreBlocked = false
    @Published var projectLoadingPhotos = false
    /// A region editing action always references this original photo, not whatever
    /// happens to become active during a drop, keyboard navigation or project change.
    @Published private(set) var protectionEditorPhotoID: UUID? = nil

    let projectQueue = DispatchQueue(label: "pro.xynxpix.project", qos: .utility)
    let projectCheckpointWorker = ProjectCheckpointWorker()
    var projectRestoreTried = false
    var projectHasChanges = false
    var projectSaveGeneration = 0
    var projectSaveTask: DispatchWorkItem?
    var pendingRestoreFiles: [URL] = []
    var pendingProjectImports = 0
    private var frozenDelivery: FrozenDelivery?
    private var checkedDelivery: CheckedDelivery?
    private var deliveryStopRequest: DeliveryStopRequest?

    #if canImport(ORTShim)
    private let onnxDetector: OnnxDetector?
    #endif
    private let queue = DispatchQueue(label: "pro.xynxpix.render", qos: .userInitiated)
    private let thumbQueue = DispatchQueue(label: "pro.xynxpix.presetthumbs", qos: .utility)
    /// Exports run here so the preview keeps rendering during a long batch.
    private let exportQueue = DispatchQueue(label: "pro.xynxpix.export", qos: .userInitiated)
    private var generation = 0
    private var presetThumbGen = 0
    private var aiLabGen = 0
    private var defaultSampleCache: FaceROICache? = nil
    private var defaultSampleStats: ImageToneStats = ImageToneStats()
    private let pipeline: Pipeline?

    init() {
        pipeline = try? Pipeline()
        #if canImport(ORTShim)
        onnxDetector = try? OnnxDetector()
        #endif
        customPresets = Presets.loadCustomPresets()
        aiLabCustomScenes = AILabCompositor.loadCustomScenes()
        aiLabScenePresets = AILabCompositor.loadScenePresets()
        if let sample = Presets.loadBundledSample(named: "portrait_female.jpg") {
            let scaled = Self.downscale(sample, maxDim: 240)
            defaultSamplePortrait = scaled
            defaultSampleStats = Presets.analyzeStats(scaled)
        }
        if pipeline == nil {
            isReady = false
            status = "Metal 초기화 실패 — 이 기기에서 렌더할 수 없습니다"
        } else {
            refreshPresetThumbnails()
        }
    }

    // MARK: Active photo accessors

    var activeIndex: Int? {
        guard let id = activePhotoID else { return nil }
        return photos.firstIndex(where: { $0.id == id })
    }

    var activePhoto: PhotoItem? {
        guard let idx = activeIndex else { return nil }
        return photos[idx]
    }

    var canUndo: Bool { (activePhoto?.historyIndex ?? 0) > 0 }
    var canRedo: Bool {
        guard let p = activePhoto else { return false }
        return p.historyIndex + 1 < p.history.count
    }

    var filteredPhotos: [PhotoItem] {
        let base: [PhotoItem]
        switch photoFilter {
        case .all:     base = photos
        case .flagged: base = photos.filter { $0.flagged }
        case .rated3:  base = photos.filter { $0.rating >= 3 }
        case .edited:  base = photos.filter { $0.isEdited }
        case .picked:  base = photos.filter { $0.pickedForCull }
        }
        switch photoSort {
        case .added:  return base
        case .rating: return base.sorted { $0.rating > $1.rating }
        case .name:   return base.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        }
    }

    func removePhoto(_ id: UUID) {
        guard let idx = photos.firstIndex(where: { $0.id == id }) else { return }
        if protectionEditorPhotoID == id { closeProtectionEditor() }
        let removed = photos.remove(at: idx)
        queueProjectCheckpoint()
        if activePhotoID == id { generation += 1 }
        pipeline?.evictCache(removed.roiCache.id)
        if activePhotoID == id {
            if photos.isEmpty {
                activePhotoID = nil
                isRendering = false
                activeHistogram = .empty
                lastRenderMs = 0
                status = "사진을 열거나 창에 드래그해 시작하세요"
                refreshPresetThumbnails()
            } else {
                let nextIdx = min(idx, photos.count - 1)
                activePhotoID = photos[nextIdx].id
                updateStatus(for: photos[nextIdx])
                scheduleRender()
                refreshPresetThumbnails()
            }
        }
    }

    func selectPhoto(_ id: UUID) {
        guard activePhotoID != id else { return }
        if protectionEditorPhotoID != nil { closeProtectionEditor() }
        activePhotoID = id
        queueProjectCheckpoint()
        resetZoom()
        if let p = activePhoto {
            updateStatus(for: p)
            scheduleRender()
            refreshPresetThumbnails()
            if aiLabModeOpen { initAILabForActivePhoto() }
        }
    }

    // MARK: Zoom & Compare

    func setZoomFit() {
        zoomScale = 1.0; panOffset = .zero; zoomPresetLabel = "맞춤"
    }

    func setZoom100() {
        guard let p = activePhoto else { return }
        let ratio = max(1.5, Double(p.sourceImage.width) / 900.0)
        zoomScale = min(4.0, ratio); panOffset = .zero; zoomPresetLabel = "1:1"
    }

    func setZoomPercent(_ pct: Double) {
        zoomScale = max(0.5, min(4.0, pct / 100.0))
        if zoomScale <= 1.0 { panOffset = .zero }
        zoomPresetLabel = "\(Int((zoomScale * 100).rounded()))%"
    }

    func zoomStep(_ factor: Double) {
        guard activePhoto != nil else { return }
        let next = max(0.5, min(4.0, zoomScale * factor))
        zoomScale = next
        if zoomScale <= 1.0 { panOffset = .zero }
        zoomPresetLabel = abs(zoomScale - 1.0) < 0.03 ? "맞춤" : "\(Int((zoomScale * 100).rounded()))%"
    }

    func resetZoom() { setZoomFit() }

    func toggleCompareSplit() {
        compareSplitOn.toggle()
        if compareSplitOn { canvasTool = .compare; showOriginal = false }
        else if canvasTool == .compare { canvasTool = .hand }
        scheduleRender()
    }

    // MARK: History

    func makeSnapshot(for p: PhotoItem, label: String) -> EditSnapshot {
        EditSnapshot(
            label: label, globals: p.globals, facesRetouch: p.facesRetouch,
            facesWarp: p.facesWarp, healSpots: p.healSpots,
            pyramidBlemish: p.pyramidBlemish, removeMoles: p.removeMoles,
            masterStrength: p.masterStrength, disabledSections: p.disabledSections,
            crop: p.crop, source: p.sourceImage, background: p.customBgImage,
            backgroundName: p.customBgName, identitySafe: p.identitySafe,
            protectedFaceIndices: p.protectedFaceIndices, manualProtectionRegions: p.manualProtectionRegions,
            faceTone: p.faceTone, protectionLayout: p.protectionLayout,
            protectionNeedsReview: p.protectionNeedsReview)
    }

    func pushHistory(_ label: String = "조정") {
        guard let idx = activeIndex else { return }
        pushHistory(label, at: idx)
        queueProjectCheckpoint()
    }

    private func pushHistory(_ label: String, at idx: Int) {
        let snap = makeSnapshot(for: photos[idx], label: label)
        if photos[idx].history.isEmpty {
            photos[idx].history = [snap]
            photos[idx].historyIndex = 0
            return
        }
        let cur = min(photos[idx].historyIndex, photos[idx].history.count - 1)
        if photos[idx].history[cur] == snap { return }
        if cur + 1 < photos[idx].history.count {
            photos[idx].history.removeSubrange((cur + 1)..<photos[idx].history.count)
        }
        photos[idx].history.append(snap)
        if photos[idx].history.count > 60 {
            photos[idx].history.removeFirst()
        }
        photos[idx].historyIndex = photos[idx].history.count - 1
    }

    /// Back-compat alias called by slider onEnd / discrete actions AFTER mutating state.
    func commitCheckpoint(_ label: String = "조정") {
        pushHistory(label)
    }

    private func applySnapshot(_ s: EditSnapshot, at idx: Int) {
        let manualChanged = photos[idx].manualProtectionRegions != s.manualProtectionRegions
        let faceToneChanged = photos[idx].faceTone != s.faceTone
        let automaticChanged = photos[idx].protectedFaceIndices != s.protectedFaceIndices ||
            photos[idx].protectionLayout != s.protectionLayout ||
            photos[idx].protectionNeedsReview != s.protectionNeedsReview
        if let src = s.source, src !== photos[idx].sourceImage {
            replaceWorkingImage(src, at: idx)
        }
        photos[idx].globals = s.globals
        photos[idx].facesRetouch = s.facesRetouch.isEmpty ? [["skinTexture": 55]] : s.facesRetouch
        photos[idx].facesWarp = s.facesWarp.isEmpty ? [[:]] : s.facesWarp
        photos[idx].healSpots = s.healSpots
        photos[idx].pyramidBlemish = s.pyramidBlemish
        photos[idx].removeMoles = s.removeMoles
        photos[idx].masterStrength = s.masterStrength
        photos[idx].disabledSections = s.disabledSections
        photos[idx].crop = s.crop
        photos[idx].customBgImage = s.background
        photos[idx].customBgName = s.backgroundName
        photos[idx].identitySafe = s.identitySafe
        let sameOriginal = photos[idx].canEditSourceProtection
        let validAutomatic = s.protectedFaceIndices.isEmpty || !photos[idx].isAnalyzed ||
            (s.protectionLayout == PhotoFaceLayout(cache: photos[idx].roiCache) &&
             s.protectedFaceIndices.allSatisfy { PeopleProtection.canProtect($0, in: photos[idx].roiCache) })
        photos[idx].protectedFaceIndices = sameOriginal && validAutomatic ? s.protectedFaceIndices : []
        photos[idx].manualProtectionRegions = sameOriginal ? s.manualProtectionRegions : []
        photos[idx].faceTone = sameOriginal ? s.faceTone : FaceToneEdits()
        photos[idx].protectionLayout = photos[idx].protectedFaceIndices.isEmpty ? nil : s.protectionLayout
        photos[idx].protectionNeedsReview = s.protectionNeedsReview || !validAutomatic ||
            (!sameOriginal && (!s.manualProtectionRegions.isEmpty || !s.protectedFaceIndices.isEmpty))
        if manualChanged || automaticChanged || faceToneChanged { invalidateProtectionApproval(at: idx) }
        queueProjectCheckpoint()
        photos[idx].selectedFaceIndex = min(photos[idx].selectedFaceIndex, max(0, photos[idx].facesRetouch.count - 1))
        scheduleRender()
    }

    /// Swap the photo's working pixels (AI Lab bake, undo/redo across a bake,
    /// reset) and rebuild everything derived from them.
    private func replaceWorkingImage(_ img: CGImage, at idx: Int) {
        pipeline?.evictCache(photos[idx].roiCache.id)
        if img !== photos[idx].originalSourceImage {
            photos[idx].identitySafe = false
            photos[idx].faceTone = FaceToneEdits()
            invalidateProtectionApproval(at: idx)
        }
        if photos[idx].hasFaceProtection {
            photos[idx].protectionNeedsReview = true
            photos[idx].protectedFaceIndices = []
            photos[idx].manualProtectionRegions = []
            photos[idx].protectionLayout = nil
            invalidateProtectionApproval(at: idx)
        }
        photos[idx].isAnalyzed = false
        photos[idx].analysisSucceeded = false
        photos[idx].previewStamp = nil
        photos[idx].sourceImage = img
        photos[idx].previewSource = Self.downscale(img, maxDim: 1600)
        photos[idx].thumbnail = Self.downscale(img, maxDim: 160)
        photos[idx].stats = Presets.analyzeStats(photos[idx].thumbnail)
        photos[idx].renderedPreview = nil
        analyzePhoto(id: photos[idx].id)
    }

    func undo() {
        guard let idx = activeIndex, photos[idx].historyIndex > 0 else { return }
        photos[idx].historyIndex -= 1
        let target = photos[idx].history[photos[idx].historyIndex]
        applySnapshot(target, at: idx)
    }

    func redo() {
        guard let idx = activeIndex, photos[idx].historyIndex + 1 < photos[idx].history.count else { return }
        photos[idx].historyIndex += 1
        let target = photos[idx].history[photos[idx].historyIndex]
        applySnapshot(target, at: idx)
    }

    func jumpToHistory(index pos: Int) {
        guard let idx = activeIndex, pos >= 0, pos < photos[idx].history.count else { return }
        photos[idx].historyIndex = pos
        applySnapshot(photos[idx].history[pos], at: idx)
    }

    // MARK: Parameter Bindings

    func grade(_ key: String) -> Binding<Double> {
        Binding(
            get: { self.activePhoto?.globals[key] ?? 0 },
            set: { val in
                guard let idx = self.activeIndex else { return }
                self.photos[idx].globals[key] = val
                self.queueProjectCheckpoint()
                self.scheduleRender()
            })
    }

    func retouch(_ key: String, defaultVal: Double = 0) -> Binding<Double> {
        Binding(
            get: {
                guard let p = self.activePhoto else { return defaultVal }
                let i = p.applyAllFaces ? 0 : p.selectedFaceIndex
                return i < p.facesRetouch.count ? (p.facesRetouch[i][key] ?? defaultVal) : defaultVal
            },
            set: { val in
                guard let idx = self.activeIndex else { return }
                let count = max(1, self.photos[idx].faceCount)
                while self.photos[idx].facesRetouch.count < count {
                    self.photos[idx].facesRetouch.append(["skinTexture": 55])
                }
                if self.photos[idx].applyAllFaces {
                    for f in 0..<self.photos[idx].facesRetouch.count {
                        self.photos[idx].facesRetouch[f][key] = val
                    }
                } else {
                    let f = min(self.photos[idx].selectedFaceIndex, self.photos[idx].facesRetouch.count - 1)
                    self.photos[idx].facesRetouch[f][key] = val
                }
                self.queueProjectCheckpoint()
                self.scheduleRender()
            })
    }

    func warp(_ key: String) -> Binding<Double> {
        Binding(
            get: {
                guard let p = self.activePhoto else { return 0 }
                let i = p.applyAllFaces ? 0 : p.selectedFaceIndex
                return i < p.facesWarp.count ? (p.facesWarp[i][key] ?? 0) : 0
            },
            set: { val in
                guard let idx = self.activeIndex else { return }
                let count = max(1, self.photos[idx].faceCount)
                while self.photos[idx].facesWarp.count < count {
                    self.photos[idx].facesWarp.append([:])
                }
                if self.photos[idx].applyAllFaces {
                    for f in 0..<self.photos[idx].facesWarp.count {
                        self.photos[idx].facesWarp[f][key] = val
                    }
                } else {
                    let f = min(self.photos[idx].selectedFaceIndex, self.photos[idx].facesWarp.count - 1)
                    self.photos[idx].facesWarp[f][key] = val
                }
                self.queueProjectCheckpoint()
                self.scheduleRender()
            })
    }

    var masterStrengthBinding: Binding<Double> {
        Binding(
            get: { self.activePhoto?.masterStrength ?? 100 },
            set: { val in
                guard let idx = self.activeIndex else { return }
                self.photos[idx].masterStrength = val
                self.queueProjectCheckpoint()
                self.scheduleRender()
            })
    }

    var pyramidBlemishBinding: Binding<Double> {
        Binding(
            get: { self.activePhoto?.pyramidBlemish ?? 0 },
            set: { val in
                guard let idx = self.activeIndex else { return }
                self.photos[idx].pyramidBlemish = val
                self.queueProjectCheckpoint()
                self.scheduleRender()
            })
    }

    var removeMolesBinding: Binding<Bool> {
        Binding(
            get: { self.activePhoto?.removeMoles ?? false },
            set: { val in
                guard let idx = self.activeIndex else { return }
                self.photos[idx].removeMoles = val
                self.pushHistory("얼굴 점 제거")
                self.scheduleRender()
            })
    }

    // MARK: Section toggles & resets

    func isSectionEnabled(_ sec: PortraitSection) -> Bool {
        !(activePhoto?.disabledSections.contains(sec.rawValue) ?? false)
    }

    func toggleSection(_ sec: PortraitSection) {
        guard let idx = activeIndex else { return }
        if photos[idx].disabledSections.contains(sec.rawValue) {
            photos[idx].disabledSections.remove(sec.rawValue)
        } else {
            photos[idx].disabledSections.insert(sec.rawValue)
        }
        pushHistory("\(sec.rawValue) 전환")
        scheduleRender()
    }

    func resetKeys(retouch keysR: [String] = [], warp keysW: [String] = [], globals keysG: [String] = [], label: String) {
        guard let idx = activeIndex else { return }
        for k in keysG { photos[idx].globals.removeValue(forKey: k) }
        for f in 0..<photos[idx].facesRetouch.count {
            for k in keysR {
                if k == "skinTexture" { photos[idx].facesRetouch[f][k] = 55 }
                else { photos[idx].facesRetouch[f].removeValue(forKey: k) }
            }
        }
        for f in 0..<photos[idx].facesWarp.count {
            for k in keysW { photos[idx].facesWarp[f].removeValue(forKey: k) }
        }
        if keysR.contains("pyramidBlemish") { photos[idx].pyramidBlemish = 0; photos[idx].removeMoles = false }
        pushHistory("\(label) 초기화")
        scheduleRender()
    }

    // MARK: Presets & Sync

    func applyPreset(_ preset: StudioPreset) {
        guard let idx = activeIndex else { return }
        let hasFace = photos[idx].faceCount > 0
        let resolved = Presets.resolve(preset, stats: photos[idx].stats, hasFace: hasFace)
        photos[idx].globals = resolved.globals
        let count = max(1, photos[idx].faceCount)
        var r = resolved.retouch
        if r["skinTexture"] == nil { r["skinTexture"] = 55 }
        photos[idx].facesRetouch = Array(repeating: r, count: count)
        photos[idx].facesWarp = Array(repeating: resolved.warp, count: count)
        photos[idx].pyramidBlemish = resolved.pyramid
        photos[idx].activePresetId = preset.id
        photos[idx].disabledSections.removeAll()
        pushHistory("프리셋: \(preset.name)")
        status = "프리셋 적용됨 · \(preset.name)"
        scheduleRender()
    }

    func saveCurrentAsPreset(name: String) {
        guard let p = activePhoto else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? "내 프리셋 \(customPresets.count + 1)" : trimmed
        let preset = StudioPreset(
            id: "custom_\(UUID().uuidString.prefix(8))",
            name: title,
            desc: "사용자 저장 프리셋",
            swatchHexA: "#f2c94c", swatchHexB: "#2d3436",
            isAuto: false, isCustom: true,
            globals: p.globals,
            faceRetouch: p.facesRetouch.first ?? [:],
            faceWarp: p.facesWarp.first ?? [:],
            pyramidBlemish: p.pyramidBlemish)
        customPresets.insert(preset, at: 0)
        Presets.saveCustomPresets(customPresets)
        presetTab = 1
        status = "프리셋 저장됨 · \(title)"
        refreshPresetThumbnails()
    }

    func deleteCustomPreset(_ id: String) {
        customPresets.removeAll { $0.id == id }
        Presets.saveCustomPresets(customPresets)
    }

    /// Copy active photo's adjustments to all other photos in the filmstrip.
    func syncToAllPhotos() {
        guard let srcIdx = activeIndex, photos.count > 1 else {
            status = "동기화할 다른 사진이 없습니다"
            return
        }
        let src = photos[srcIdx]
        let baseRetouch = src.facesRetouch.first ?? ["skinTexture": 55]
        let baseWarp = src.facesWarp.first ?? [:]
        var updated = 0
        for i in photos.indices where i != srcIdx {
            photos[i].globals = src.globals
            let count = max(1, photos[i].faceCount)
            photos[i].facesRetouch = Array(repeating: baseRetouch, count: count)
            photos[i].facesWarp = Array(repeating: baseWarp, count: count)
            photos[i].pyramidBlemish = src.pyramidBlemish
            photos[i].removeMoles = src.removeMoles
            photos[i].masterStrength = src.masterStrength
            photos[i].disabledSections = src.disabledSections
            photos[i].activePresetId = src.activePresetId
            photos[i].renderedPreview = nil
            let snap = makeSnapshot(for: photos[i], label: "동기화 적용")
            let cur = min(photos[i].historyIndex, max(0, photos[i].history.count - 1))
            if photos[i].history.isEmpty {
                photos[i].history = [snap]
                photos[i].historyIndex = 0
            } else {
                if cur + 1 < photos[i].history.count {
                    photos[i].history.removeSubrange((cur + 1)..<photos[i].history.count)
                }
                photos[i].history.append(snap)
                photos[i].historyIndex = photos[i].history.count - 1
            }
            updated += 1
        }
        queueProjectCheckpoint()
        status = "\(updated)장의 사진에 현재 보정값을 동기화했습니다"
    }

    func copyAdjustments() {
        guard let p = activePhoto else { return }
        copiedRecipe = AdjustmentRecipe(
            globals: p.globals,
            faceRetouch: p.facesRetouch.first ?? ["skinTexture": 55],
            faceWarp: p.facesWarp.first ?? [:],
            pyramidBlemish: p.pyramidBlemish,
            removeMoles: p.removeMoles,
            masterStrength: p.masterStrength,
            disabledSections: p.disabledSections)
        status = "현재 보정값을 클립보드에 복사했습니다 (⇧⌘V로 붙여넣기)"
    }

    func pasteAdjustments() {
        guard let idx = activeIndex, let r = copiedRecipe else { return }
        photos[idx].globals = r.globals
        let count = max(1, photos[idx].faceCount)
        photos[idx].facesRetouch = Array(repeating: r.faceRetouch, count: count)
        photos[idx].facesWarp = Array(repeating: r.faceWarp, count: count)
        photos[idx].pyramidBlemish = r.pyramidBlemish
        photos[idx].removeMoles = r.removeMoles
        photos[idx].masterStrength = r.masterStrength
        photos[idx].disabledSections = r.disabledSections
        pushHistory("보정값 붙여넣기")
        status = "복사한 보정값을 적용했습니다"
        scheduleRender()
    }

    func applySubjectProfile(_ profile: SubjectProfile) {
        guard let idx = activeIndex else { return }
        let recipe = Presets.subjectProfileRecipe(profile)
        let count = max(1, photos[idx].faceCount)
        while photos[idx].facesRetouch.count < count { photos[idx].facesRetouch.append(["skinTexture": 55]) }
        while photos[idx].facesWarp.count < count { photos[idx].facesWarp.append([:]) }
        if photos[idx].applyAllFaces {
            for f in 0..<photos[idx].facesRetouch.count {
                photos[idx].facesRetouch[f] = recipe.retouch
                photos[idx].facesWarp[f] = recipe.warp
            }
        } else {
            let f = min(photos[idx].selectedFaceIndex, photos[idx].facesRetouch.count - 1)
            photos[idx].facesRetouch[f] = recipe.retouch
            photos[idx].facesWarp[f] = recipe.warp
        }
        photos[idx].pyramidBlemish = recipe.pyramid
        photos[idx].activeSubjectProfile = profile
        photos[idx].disabledSections.removeAll()
        pushHistory("인물 프로파일: \(profile.rawValue)")
        status = "\(profile.rawValue) 맞춤 인물 보정 적용"
        scheduleRender()
    }

    func exportPresetsJSON() {
        guard !customPresets.isEmpty, let data = Presets.exportCustomPresetsJSON(customPresets) else {
            status = "내보낼 사용자 프리셋이 없습니다"
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "XynxPixPro_Presets.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            status = "프리셋 \(customPresets.count)개 내보내기 완료"
        } catch {
            status = "프리셋 저장 실패"
        }
    }

    func importPresetsJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url) else { return }
        let imported = Presets.importCustomPresetsJSON(data)
        guard !imported.isEmpty else {
            status = "유효한 프리셋 JSON이 아닙니다"
            return
        }
        let existingIDs = Set(customPresets.map { $0.id })
        let unique = imported.filter { !existingIDs.contains($0.id) }
        customPresets.insert(contentsOf: unique, at: 0)
        Presets.saveCustomPresets(customPresets)
        presetTab = 1
        status = "프리셋 \(unique.count)개를 가져왔습니다"
        refreshPresetThumbnails()
    }

    // MARK: Real GPU Preset Preview Thumbnails & Bundled Sample Loader

    func loadBundledSample(named fileName: String) {
        guard let url = Presets.bundledSampleURL(named: fileName) else {
            status = "샘플 이미지를 찾을 수 없습니다: \(fileName)"
            return
        }
        loadURLs([url])
    }

    /// Render real Metal GPU preview thumbnails for every built-in & custom preset.
    /// Before any photo is loaded, uses the bundled studio portrait so cards look alive immediately;
    /// once a photo is active, re-renders every preset card live on that photo.
    func refreshPresetThumbnails() {
        guard let pipeline else { return }
        presetThumbGen += 1
        let gen = presetThumbGen
        let allPresets = Presets.builtIn + customPresets
        let active = activePhoto
        let baseImg: CGImage? = active.map { Self.downscale($0.previewSource, maxDim: 220) } ?? defaultSamplePortrait
        guard let src = baseImg else { return }
        let baseStats = active?.stats ?? defaultSampleStats
        let existingCache: FaceROICache? = (active?.isAnalyzed == true) ? active?.roiCache : (active == nil ? defaultSampleCache : nil)
        let isDefaultSample = (active == nil)
        #if canImport(ORTShim)
        let onnx = self.onnxDetector
        #endif

        thumbQueue.async {
            var workingCache: FaceROICache
            if let existing = existingCache {
                workingCache = existing
                workingCache.id = UUID() // isolate 220px session from 1600px preview cache
            } else {
                var detector: PortraitDetecting = NullDetector()
                #if canImport(ORTShim)
                if let onnx { detector = onnx }
                #endif
                #if canImport(Vision)
                if detector is NullDetector { detector = VisionDetector() }
                #endif
                workingCache = (try? pipeline.prepareCache(src, detector: detector, detectorName: "thumb")) ?? FaceROICache()
                if isDefaultSample {
                    let saved = workingCache
                    DispatchQueue.main.async { self.defaultSampleCache = saved }
                }
            }

            let hasFace = !workingCache.faces.isEmpty
            let faceSlots = max(1, workingCache.faces.count)
            var rendered: [String: CGImage] = [:]
            for preset in allPresets {
                let res = Presets.resolve(preset, stats: baseStats, hasFace: hasFace)
                var p = PipelineParams()
                p.globals = res.globals
                p.facesRetouch = Array(repeating: res.retouch, count: faceSlots)
                p.facesWarp = Array(repeating: res.warp, count: faceSlots)
                p.pyramidBlemish = 0 // keep thumbnail loop pure GPU (<1.5ms/preset)
                if let hg = res.retouch["hairGloss"], hg > 0 {
                    p.globals["hairGlossGlobal"] = max(p.globals["hairGlossGlobal"] ?? 0, hg)
                }
                if let out = try? pipeline.process(src, cache: workingCache, params: p, faceEnabled: hasFace) {
                    rendered[preset.id] = out
                }
            }
            pipeline.evictCache(workingCache.id)

            DispatchQueue.main.async {
                guard gen == self.presetThumbGen else { return }
                self.presetThumbnails = rendered
            }
        }
    }

    // MARK: AI Lab Studio Workflows (8 Real Local AI Tools)

    /// 1. AI Smart Portrait: auto WB + exposure + intelligent portrait skin/eye/symmetry polish.
    func aiSmartPortrait() {
        guard let idx = activeIndex else { return }
        // First analyze WB & Exposure
        let thumb = photos[idx].thumbnail
        let st = photos[idx].stats
        let range = max(0.05, st.p95 - st.p05)
        func cl(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, v)).rounded() }
        var wbTemp = 0.0, wbTint = 0.0
        if let rgba = try? Pipeline.cgToRGBA(thumb), thumb.width * thumb.height > 0 {
            let n = thumb.width * thumb.height
            var sr = 0.0, sg = 0.0, sb = 0.0
            for i in 0..<n {
                let o = i * 4
                sr += Double(rgba[o]); sg += Double(rgba[o + 1]); sb += Double(rgba[o + 2])
            }
            let mr = sr / Double(n), mg = sg / Double(n), mb = sb / Double(n)
            let avg = max(1.0, (mr + mg + mb) / 3.0)
            wbTemp = max(-24, min(24, ((mb - mr) / avg) * 36)).rounded()
            wbTint = max(-18, min(18, ((avg - mg) / avg) * 42)).rounded()
        }
        photos[idx].globals["exposure"]   = cl((0.52 - st.meanLuma) * 110, -28, 32)
        photos[idx].globals["contrast"]   = cl((0.62 - range) * 48, -12, 22)
        photos[idx].globals["highlights"] = cl(-st.clipHigh * 240, -30, 8)
        photos[idx].globals["shadows"]    = cl((0.06 - st.clipLow) * 140 + 8, -8, 28)
        photos[idx].globals["temperature"] = wbTemp
        photos[idx].globals["tint"]        = wbTint
        photos[idx].globals["vibrance"]    = cl((0.18 - st.saturation) * 100, -10, 18)
        photos[idx].globals["clarity"]     = 8

        let count = max(1, photos[idx].faceCount)
        if photos[idx].faceCount > 0 {
            let retouch: [String: Double] = [
                "skinSmooth": 40, "skinTexture": 58, "foggySmooth": 30, "skinDB": 32, "greaseRemove": 42,
                "skinTone": 34, "skinGlow": 14, "redness": 24, "darkCircles": 32, "blemishRemove": 28,
                "eyeBrighten": 16, "eyeClarity": 24, "eyeWhiten": 26, "irisEnhance": 24,
                "teethWhite": 26, "faceStereo": 22, "hairGloss": 20, "strayHair": 28,
            ]
            let warp: [String: Double] = ["jawline": 8, "faceWidth": 4, "faceSymmetry": 18, "eyeSymmetry": 16, "smile": 4]
            photos[idx].facesRetouch = Array(repeating: retouch, count: count)
            photos[idx].facesWarp = Array(repeating: warp, count: count)
            photos[idx].pyramidBlemish = 30
        }
        photos[idx].activePresetId = "auto"
        photos[idx].disabledSections.removeAll()
        pushHistory("AI 원클릭 풀 리터칭")
        status = "AI 스마트 풀 리터칭 적용 완료 (얼굴 \(photos[idx].faceCount)명)"
        scheduleRender()
    }

    /// 2. AI Color Look Transfer: pick any external reference image or filmstrip shot.
    func pickReferenceForColorMatch() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .image]
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let ref = Presets.loadOrientedImage(url: url) else { return }
        aiColorRefImage = Self.downscale(ref, maxDim: 240)
        aiColorRefName = url.lastPathComponent
        applyAIColorMatch()
    }

    func selectFilmstripPhotoAsColorRef(_ id: UUID) {
        guard let refPhoto = photos.first(where: { $0.id == id }) else { return }
        aiColorRefImage = refPhoto.renderedPreview.map { Self.downscale($0, maxDim: 240) } ?? refPhoto.thumbnail
        aiColorRefName = refPhoto.fileName
        applyAIColorMatch()
    }

    func applyAIColorMatch() {
        guard let idx = activeIndex, let ref = aiColorRefImage else { return }
        let matched = Presets.matchColorLook(
            source: photos[idx].thumbnail,
            reference: ref,
            strength: aiColorStrength / 100.0)
        for (k, v) in matched {
            photos[idx].globals[k] = v
        }
        pushHistory("AI 컬러 매칭 (\(aiColorRefName))")
        status = "AI 컬러 매칭 적용 · 레퍼런스 '\(aiColorRefName)' (강도 \(Int(aiColorStrength))%)"
        scheduleRender()
    }

    /// 3. AI Studio Backdrop & Optional ID/Passport Framing.
    func applyAIStudioBackdrop(style: Int, idCrop: Bool = false) {
        guard let idx = activeIndex else { return }
        let label: String
        switch style {
        case 0: // 화이트 스튜디오
            photos[idx].globals["bgReplaceMode"] = 2
            photos[idx].globals["bgColorR"] = 0.98; photos[idx].globals["bgColorG"] = 0.98; photos[idx].globals["bgColorB"] = 0.99
            photos[idx].globals["bgColor2R"] = 0.89; photos[idx].globals["bgColor2G"] = 0.90; photos[idx].globals["bgColor2B"] = 0.92
            label = "화이트 스튜디오"
        case 1: // 그레이 시클로라마
            photos[idx].globals["bgReplaceMode"] = 2
            photos[idx].globals["bgColorR"] = 0.56; photos[idx].globals["bgColorG"] = 0.57; photos[idx].globals["bgColorB"] = 0.60
            photos[idx].globals["bgColor2R"] = 0.25; photos[idx].globals["bgColor2G"] = 0.26; photos[idx].globals["bgColor2B"] = 0.29
            label = "그레이 시클로라마"
        case 2: // 증명사진 스카이블루
            photos[idx].globals["bgReplaceMode"] = 1
            photos[idx].globals["bgColorR"] = 0.80; photos[idx].globals["bgColorG"] = 0.89; photos[idx].globals["bgColorB"] = 0.97
            label = "증명 스카이블루"
        case 3: // 웜 베이지 그라데이션
            photos[idx].globals["bgReplaceMode"] = 2
            photos[idx].globals["bgColorR"] = 0.95; photos[idx].globals["bgColorG"] = 0.90; photos[idx].globals["bgColorB"] = 0.83
            photos[idx].globals["bgColor2R"] = 0.78; photos[idx].globals["bgColor2G"] = 0.69; photos[idx].globals["bgColor2B"] = 0.59
            label = "웜 베이지"
        default: // 다크 시네마
            photos[idx].globals["bgReplaceMode"] = 2
            photos[idx].globals["bgColorR"] = 0.22; photos[idx].globals["bgColorG"] = 0.24; photos[idx].globals["bgColorB"] = 0.30
            photos[idx].globals["bgColor2R"] = 0.08; photos[idx].globals["bgColor2G"] = 0.09; photos[idx].globals["bgColor2B"] = 0.12
            label = "다크 시네마"
        }
        photos[idx].globals["bgEdgeFeather"] = 55
        if idCrop {
            let src = photos[idx].previewSource
            let deg = CropTransform.autoEyeLevelAngle(faces: photos[idx].roiCache.faces, imageWidth: src.width, imageHeight: src.height)
            photos[idx].crop.rotationDegrees = (deg * 10).rounded() / 10
            photos[idx].crop.aspect = .passport
            photos[idx].crop.autoFramePortrait(faces: photos[idx].roiCache.faces, imageWidth: src.width, imageHeight: src.height, headshot: true)
        }
        pushHistory("AI 스튜디오 배경: \(label)")
        status = idCrop ? "AI 배경 교체(\(label)) + 여권·증명 자동 프레이밍 적용" : "AI 스튜디오 배경 적용 · \(label)"
        scheduleRender()
    }

    /// 4. AI Studio Relighting (4 studio lighting rigs).
    func applyAIRelighting(style: Int) {
        guard let idx = activeIndex else { return }
        aiRelightStyle = style
        let label: String
        switch style {
        case 0: // 정면 소프트박스
            photos[idx].globals["studioLight"] = 42; photos[idx].globals["studioDir"] = 0
            photos[idx].globals["studioBlendMode"] = 0; photos[idx].globals["glow"] = 12
            photos[idx].globals["shadows"] = max(photos[idx].globals["shadows"] ?? 0, 14)
            label = "정면 소프트박스"
        case 1: // 좌측 렘브란트
            photos[idx].globals["studioLight"] = 56; photos[idx].globals["studioDir"] = 1
            photos[idx].globals["studioBlendMode"] = 0; photos[idx].globals["vignette"] = 18
            label = "좌측 렘브란트"
        case 2: // 우측 키라이트
            photos[idx].globals["studioLight"] = 56; photos[idx].globals["studioDir"] = 2
            photos[idx].globals["studioBlendMode"] = 0; photos[idx].globals["vignette"] = 18
            label = "우측 키라이트"
        default: // 하이키 글로우
            photos[idx].globals["studioLight"] = 52; photos[idx].globals["studioDir"] = 0
            photos[idx].globals["studioBlendMode"] = 2; photos[idx].globals["glow"] = 34
            photos[idx].globals["exposure"] = max(photos[idx].globals["exposure"] ?? 0, 10)
            label = "하이키 글로우"
        }
        if photos[idx].faceCount > 0 {
            for f in 0..<photos[idx].facesRetouch.count {
                photos[idx].facesRetouch[f]["faceStereo"] = max(photos[idx].facesRetouch[f]["faceStereo"] ?? 0, style == 0 ? 24 : 36)
            }
        }
        pushHistory("AI 리라이팅: \(label)")
        status = "AI 스튜디오 조명 리라이팅 적용 · \(label)"
        scheduleRender()
    }

    /// 5. AI Auto Blemish & PatchMatch Scan (3 sensitivity levels).
    func applyAIAutoBlemishScan(level: Int) {
        guard let idx = activeIndex else { return }
        aiBlemishLevel = level
        let pyr: Double = (level == 0) ? 28 : (level == 1 ? 52 : 78)
        let spot: Double = (level == 0) ? 28 : (level == 1 ? 48 : 70)
        let grease: Double = (level == 0) ? 30 : (level == 1 ? 46 : 62)
        let dc: Double = (level == 0) ? 22 : (level == 1 ? 36 : 52)
        photos[idx].pyramidBlemish = pyr
        photos[idx].removeMoles = (level >= 1)
        for f in 0..<photos[idx].facesRetouch.count {
            photos[idx].facesRetouch[f]["blemishRemove"] = spot
            photos[idx].facesRetouch[f]["greaseRemove"] = grease
            photos[idx].facesRetouch[f]["darkCircles"] = dc
            photos[idx].facesRetouch[f]["skinDB"] = max(photos[idx].facesRetouch[f]["skinDB"] ?? 0, spot * 0.7)
        }
        let tag = (level == 0) ? "약하게" : (level == 1 ? "표준" : "강하게")
        pushHistory("AI 잡티·점 자동 제거 (\(tag))")
        status = "AI 멀티스케일 피라미드 잡티·점 탐지 적용 (\(tag))"
        scheduleRender()
    }

    /// 6. AI Optical & Dental Cleanup (glasses glare, red-eye, sclera, iris, teeth).
    func applyAIOpticalDentalCleanup() {
        guard let idx = activeIndex else { return }
        for f in 0..<photos[idx].facesRetouch.count {
            photos[idx].facesRetouch[f]["glassesGlare"] = 70
            photos[idx].facesRetouch[f]["redEyeRemove"] = 65
            photos[idx].facesRetouch[f]["eyeWhiten"] = 36
            photos[idx].facesRetouch[f]["eyeClarity"] = 32
            photos[idx].facesRetouch[f]["irisEnhance"] = 32
            photos[idx].facesRetouch[f]["teethWhite"] = 38
            photos[idx].facesRetouch[f]["teethRefine"] = 32
        }
        pushHistory("AI 안경반사·눈·치아 클린업")
        status = "AI 안경 반사·적목·공막·치아 원클릭 클린업 적용"
        scheduleRender()
    }

    /// 7. AI Wardrobe & Hair Polish.
    func applyAIWardrobeHairPolish() {
        guard let idx = activeIndex else { return }
        photos[idx].globals["clothesSmooth"] = 58
        photos[idx].globals["clothesLint"] = 45
        photos[idx].globals["clothesMoire"] = 35
        photos[idx].globals["hairSmooth"] = 38
        photos[idx].globals["bgClean"] = max(photos[idx].globals["bgClean"] ?? 0, 28)
        for f in 0..<photos[idx].facesRetouch.count {
            photos[idx].facesRetouch[f]["strayHair"] = 48
            photos[idx].facesRetouch[f]["hairGloss"] = 34
        }
        for f in 0..<photos[idx].facesWarp.count {
            photos[idx].facesWarp[f]["hairTopVolume"] = max(photos[idx].facesWarp[f]["hairTopVolume"] ?? 0, 22)
        }
        pushHistory("AI 의상·헤어 원클릭 정리")
        status = "AI 의상 주름·보풀·모아레 및 헤어 볼륨 정리 적용"
        scheduleRender()
    }

    /// 8. AI Batch Smart Sync: sync look to all photos while individually auto-matching each photo's Exposure & WB.
    func applyAIBatchSmartSync() {
        guard let src = activePhoto, photos.count > 1 else {
            status = "스마트 일괄 동기화는 2장 이상의 사진이 필요합니다"
            return
        }
        let refThumb = src.renderedPreview.map { Self.downscale($0, maxDim: 160) } ?? src.thumbnail
        let baseRetouch = src.facesRetouch.first ?? ["skinTexture": 55]
        let baseWarp = src.facesWarp.first ?? [:]
        var synced = 0
        for i in 0..<photos.count where photos[i].id != src.id {
            var g = src.globals
            // Individually re-balance exposure & WB toward the active reference shot
            let match = Presets.matchColorLook(source: photos[i].thumbnail, reference: refThumb, strength: 0.72)
            for k in ["exposure", "temperature", "tint", "shadows", "highlights"] {
                if let mv = match[k] { g[k] = mv }
            }
            photos[i].globals = g
            let c = max(1, photos[i].faceCount)
            photos[i].facesRetouch = Array(repeating: baseRetouch, count: c)
            photos[i].facesWarp = Array(repeating: baseWarp, count: c)
            photos[i].pyramidBlemish = src.pyramidBlemish
            photos[i].removeMoles = src.removeMoles
            photos[i].masterStrength = src.masterStrength
            photos[i].disabledSections = src.disabledSections
            photos[i].activePresetId = src.activePresetId
            photos[i].renderedPreview = nil
            photos[i].previewStamp = nil
            pushHistory("스마트 일괄 동기화", at: i)
            synced += 1
        }
        queueProjectCheckpoint()
        status = "AI 스마트 일괄 동기화 완료 · \(synced)장에 보정 + 개별 노출·색온도 균일화 적용"
    }

    // MARK: AI Lab Full Workspace (`AI 배경 혼합` — Cutout, Mask Brush, Transform, Scenes, Presets)

    var aiLabAllScenes: [AILabScene] {
        AILabCompositor.builtInScenes + aiLabCustomScenes
    }

    var aiLabSelectedScene: AILabScene? {
        guard let id = aiLabSelectedSceneID else { return nil }
        return aiLabAllScenes.first(where: { $0.id == id })
    }

    func openAILabWorkspace() {
        aiLabModeOpen = true
        aiLabRightTab = 0
        aiLabMaskBrushOn = false
        aiLabCropSubjectOn = false
        aiLabZoomScale = 1.0
        aiLabZoomLabel = "맞춤"
        initAILabForActivePhoto()
    }

    func closeAILabWorkspace() {
        aiLabModeOpen = false
        aiLabMaskBrushOn = false
        aiLabCropSubjectOn = false
    }

    func initAILabForActivePhoto() {
        guard let p = activePhoto else {
            aiLabMask = nil
            aiLabCompositePreview = nil
            return
        }
        aiLabTransform = AILabSubjectTransform()
        aiLabSelectedSceneID = nil
        aiLabCutoutMode = .subjectOnly
        let mask = AILabEditableMask(from: p.roiCache.segmentation, mode: aiLabCutoutMode, size: 256)
        aiLabMask = mask
        aiLabSubjectBox = mask.subjectBounds()
        refreshAILabPreview()
    }

    func aiLabSetCutoutMode(_ mode: AILabCutoutMode) {
        aiLabCutoutMode = mode
        guard let p = activePhoto else { return }
        let mask = AILabEditableMask(from: p.roiCache.segmentation, mode: mode, size: 256)
        aiLabMask = mask
        aiLabSubjectBox = mask.subjectBounds()
        refreshAILabPreview()
    }

    func aiLabSelectScene(_ id: String?) {
        aiLabSelectedSceneID = (aiLabSelectedSceneID == id) ? nil : id
        refreshAILabPreview()
    }

    func aiLabFlipH() {
        aiLabTransform.flipH.toggle()
        refreshAILabPreview()
    }

    func aiLabFlipV() {
        aiLabTransform.flipV.toggle()
        refreshAILabPreview()
    }

    func aiLabQuickSelect() {
        guard var mask = aiLabMask else { return }
        mask.quickRefine()
        aiLabMask = mask
        aiLabSubjectBox = mask.subjectBounds()
        status = "AI Lab 빠른 선택 · 피사체 경계 정밀 정리 완료"
        refreshAILabPreview()
    }

    func aiLabResetMask() {
        guard var mask = aiLabMask else { return }
        mask.reset()
        aiLabMask = mask
        aiLabSubjectBox = mask.subjectBounds()
        refreshAILabPreview()
    }

    func aiLabResetTransform() {
        aiLabTransform = AILabSubjectTransform()
        refreshAILabPreview()
    }

    func aiLabPaintMask(canvasU: Double, canvasV: Double) {
        guard var mask = aiLabMask else { return }
        let invScale = 1.0 / max(0.25, aiLabTransform.scale)
        var su = (canvasU - 0.5 - aiLabTransform.offsetX) * invScale + 0.5
        var sv = (canvasV - 0.5 - aiLabTransform.offsetY) * invScale + 0.5
        if aiLabTransform.flipH { su = 1.0 - su }
        if aiLabTransform.flipV { sv = 1.0 - sv }
        guard su >= 0 && su <= 1 && sv >= 0 && sv <= 1 else { return }
        mask.paint(nx: su, ny: sv, radius: aiLabMaskBrushRadius * invScale, hardness: 0.5, erase: aiLabMaskErase)
        aiLabMask = mask
        refreshAILabPreview()
    }

    func refreshAILabPreview() {
        guard let p = activePhoto, let mask = aiLabMask else { return }
        aiLabGen += 1
        let gen = aiLabGen
        let src = p.previewSource
        let xform = aiLabTransform
        let scene = aiLabSelectedScene
        let harm = aiLabHarmonize
        let feather = aiLabEdgeFeather
        let shadow = aiLabShadow
        aiLabRendering = true
        queue.async {
            let out = AILabCompositor.composite(
                source: src, mask: mask, transform: xform, scene: scene,
                harmonizeStrength: harm, edgeFeather: feather, shadowStrength: shadow,
                outputMaxDim: 780)
            DispatchQueue.main.async {
                guard gen == self.aiLabGen else { return }
                self.aiLabRendering = false
                if let out { self.aiLabCompositePreview = out }
            }
        }
    }

    func aiLabImportCustomBackground() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .image]
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let scene = AILabCompositor.importCustomBackground(from: url) else { return }
        aiLabCustomScenes.insert(scene, at: 0)
        AILabCompositor.saveCustomScenes(aiLabCustomScenes)
        aiLabRightTab = 0
        aiLabBgSourceTab = 1
        aiLabSelectedSceneID = scene.id
        status = "커스텀 배경 추가됨 · \(scene.name)"
        refreshAILabPreview()
    }

    func aiLabDeleteCustomScene(_ id: String) {
        aiLabCustomScenes.removeAll { $0.id == id }
        AILabCompositor.saveCustomScenes(aiLabCustomScenes)
        if aiLabSelectedSceneID == id {
            aiLabSelectedSceneID = nil
            refreshAILabPreview()
        }
    }

    func aiLabSaveCurrentAsPreset() {
        guard let scene = aiLabSelectedScene else {
            status = "프리셋으로 저장하기 전에 배경을 먼저 적용하세요"
            return
        }
        let preset = AILabScenePreset(
            id: "ailab_p_\(UUID().uuidString.prefix(8))",
            name: "\(scene.name) 프리셋",
            sceneID: scene.id,
            cutoutMode: aiLabCutoutMode,
            transform: aiLabTransform,
            harmonizeStrength: aiLabHarmonize,
            edgeFeather: aiLabEdgeFeather,
            shadowStrength: aiLabShadow)
        aiLabScenePresets.insert(preset, at: 0)
        AILabCompositor.saveScenePresets(aiLabScenePresets)
        aiLabRightTab = 1
        status = "AI Lab 장면 프리셋 저장됨 · \(preset.name)"
    }

    func aiLabApplyScenePreset(_ preset: AILabScenePreset) {
        aiLabSelectedSceneID = preset.sceneID
        aiLabCutoutMode = preset.cutoutMode
        aiLabTransform = preset.transform
        aiLabHarmonize = preset.harmonizeStrength
        aiLabEdgeFeather = preset.edgeFeather
        aiLabShadow = preset.shadowStrength
        if let p = activePhoto {
            let mask = AILabEditableMask(from: p.roiCache.segmentation, mode: preset.cutoutMode, size: 256)
            aiLabMask = mask
            aiLabSubjectBox = mask.subjectBounds()
        }
        status = "AI Lab 프리셋 적용됨 · \(preset.name)"
        refreshAILabPreview()
    }

    func aiLabDeleteScenePreset(_ id: String) {
        aiLabScenePresets.removeAll { $0.id == id }
        AILabCompositor.saveScenePresets(aiLabScenePresets)
    }

    /// Composite at full resolution, apply to active photo (preserving originalSourceImage),
    /// re-run AI face analysis on the new composite so main Retouch sliders track moved/flipped faces,
    /// and return cleanly to the main Retouch workspace.
    func aiLabApplyToPhoto() {
        guard let idx = activeIndex, let mask = aiLabMask else { return }
        guard !photos[idx].hasFaceProtection, !photos[idx].protectionNeedsReview,
              !photos[idx].identitySafe, photos[idx].faceTone.isEmpty else {
            status = "얼굴 보호, 자연 보정 또는 얼굴별 톤이 적용된 사진에는 배경을 합성할 수 없습니다."
            return
        }
        let targetID = photos[idx].id
        let fullSrc = photos[idx].sourceImage
        let xform = aiLabTransform
        let scene = aiLabSelectedScene
        let harm = aiLabHarmonize
        let feather = aiLabEdgeFeather
        let shadow = aiLabShadow
        let sceneTitle = scene?.name ?? "컷아웃"
        aiLabRendering = true
        status = "AI Lab 고해상도 배경 혼합 적용 중…"
        queue.async {
            let maxDim = max(fullSrc.width, fullSrc.height)
            let baked = AILabCompositor.composite(
                source: fullSrc, mask: mask, transform: xform, scene: scene,
                harmonizeStrength: harm, edgeFeather: feather, shadowStrength: shadow,
                outputMaxDim: maxDim)
            DispatchQueue.main.async {
                self.aiLabRendering = false
                guard let baked, let curIdx = self.photos.firstIndex(where: { $0.id == targetID }),
                      self.photos[curIdx].sourceImage === fullSrc,
                      !self.photos[curIdx].hasFaceProtection,
                      !self.photos[curIdx].protectionNeedsReview,
                      !self.photos[curIdx].identitySafe, self.photos[curIdx].faceTone.isEmpty else {
                    self.status = "AI Lab 합성에 실패했습니다"
                    return
                }
                if self.photos[curIdx].history.isEmpty {
                    self.photos[curIdx].history = [self.makeSnapshot(for: self.photos[curIdx], label: "원본")]
                    self.photos[curIdx].historyIndex = 0
                }
                self.photos[curIdx].globals["bgReplaceMode"] = 0
                self.replaceWorkingImage(baked, at: curIdx)
                self.aiLabModeOpen = false
                self.pushHistory("AI Lab: \(sceneTitle)", at: curIdx)
                self.queueProjectCheckpoint()
                self.status = "AI Lab 배경 혼합 적용 완료 · \(sceneTitle) · ⌘Z로 되돌릴 수 있어요"
            }
        }
    }

    // MARK: AI Color, HSL, Background Replacement & Crop/Rotate Actions

    func autoWhiteBalance() {
        guard let idx = activeIndex else { return }
        let thumb = photos[idx].thumbnail
        let w = thumb.width, h = thumb.height
        guard let rgba = try? Pipeline.cgToRGBA(thumb), w * h > 0 else { return }
        var sr = 0.0, sg = 0.0, sb = 0.0
        let n = w * h
        for i in 0..<n {
            let o = i * 4
            sr += Double(rgba[o]); sg += Double(rgba[o + 1]); sb += Double(rgba[o + 2])
        }
        let mr = sr / Double(n), mg = sg / Double(n), mb = sb / Double(n)
        let avg = max(1.0, (mr + mg + mb) / 3.0)
        // Warm/cool balance & green/magenta tint (clamped to tasteful range)
        let temp = max(-35, min(35, ((mb - mr) / avg) * 45)).rounded()
        let tint = max(-25, min(25, ((avg - mg) / avg) * 55)).rounded()
        photos[idx].globals["temperature"] = temp
        photos[idx].globals["tint"] = tint
        pushHistory("AI 화이트밸런스")
        status = "AI 자동 화이트밸런스 적용 (색온도 \(Int(temp)), 틴트 \(Int(tint)))"
        scheduleRender()
    }

    func autoExposure() {
        guard let idx = activeIndex else { return }
        let st = photos[idx].stats
        let range = max(0.05, st.p95 - st.p05)
        func cl(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, v)).rounded() }
        photos[idx].globals["exposure"]   = cl((0.52 - st.meanLuma) * 115, -30, 34)
        photos[idx].globals["contrast"]   = cl((0.62 - range) * 50, -14, 24)
        photos[idx].globals["highlights"] = cl(-st.clipHigh * 250, -32, 8)
        photos[idx].globals["shadows"]    = cl((0.06 - st.clipLow) * 150 + 6, -10, 30)
        photos[idx].globals["whites"]     = cl((0.92 - st.p95) * 80, -18, 22)
        photos[idx].globals["blacks"]     = cl((0.05 - st.p05) * 60, -18, 18)
        pushHistory("AI 노출 자동")
        status = "AI 자동 노출·톤 보정 적용"
        scheduleRender()
    }

    func resetHSL() {
        guard let idx = activeIndex else { return }
        for b in 0..<8 {
            photos[idx].globals.removeValue(forKey: "hsl_\(b)_h")
            photos[idx].globals.removeValue(forKey: "hsl_\(b)_s")
            photos[idx].globals.removeValue(forKey: "hsl_\(b)_l")
        }
        pushHistory("HSL 초기화")
        scheduleRender()
    }

    func setBgPreset(mode: Double, r1: Double, g1: Double, b1: Double,
                     r2: Double = 0.80, g2: Double = 0.83, b2: Double = 0.88, label: String) {
        guard let idx = activeIndex else { return }
        photos[idx].globals["bgReplaceMode"] = mode
        photos[idx].globals["bgColorR"] = r1
        photos[idx].globals["bgColorG"] = g1
        photos[idx].globals["bgColorB"] = b1
        photos[idx].globals["bgColor2R"] = r2
        photos[idx].globals["bgColor2G"] = g2
        photos[idx].globals["bgColor2B"] = b2
        pushHistory("배경: \(label)")
        status = "배경 교체 적용 · \(label)"
        scheduleRender()
    }

    func pickCustomBackgroundImage() {
        guard let idx = activeIndex else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .image]
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let bg = Presets.loadOrientedImage(url: url) else { return }
        photos[idx].customBgImage = Self.downscale(bg, maxDim: 2048)
        photos[idx].customBgName = url.lastPathComponent
        photos[idx].globals["bgReplaceMode"] = 3
        pushHistory("배경 이미지 교체")
        status = "배경 이미지 적용 · \(url.lastPathComponent)"
        scheduleRender()
    }

    func setCropAspect(_ aspect: CropAspect) {
        guard let idx = activeIndex else { return }
        let src = photos[idx].previewSource
        if aspect.isHeadshotPreset && photos[idx].faceCount > 0 {
            photos[idx].crop.aspect = aspect
            photos[idx].crop.autoFramePortrait(
                faces: photos[idx].roiCache.faces,
                imageWidth: src.width, imageHeight: src.height, headshot: true)
        } else {
            photos[idx].crop.applyCenteredAspect(aspect, imageWidth: src.width, imageHeight: src.height)
        }
        pushHistory("크롭: \(aspect.rawValue)")
        scheduleRender()
    }

    func autoEyeStraighten() {
        guard let idx = activeIndex else { return }
        let src = photos[idx].previewSource
        let deg = CropTransform.autoEyeLevelAngle(
            faces: photos[idx].roiCache.faces, imageWidth: src.width, imageHeight: src.height)
        photos[idx].crop.rotationDegrees = (deg * 10).rounded() / 10
        pushHistory("AI 눈 수평 회전")
        status = String(format: "AI 눈 수평 자동 보정 · %.1f°", deg)
        scheduleRender()
    }

    func autoFramePortrait(headshot: Bool) {
        guard let idx = activeIndex else { return }
        let src = photos[idx].previewSource
        photos[idx].crop.autoFramePortrait(
            faces: photos[idx].roiCache.faces,
            imageWidth: src.width, imageHeight: src.height, headshot: headshot)
        pushHistory(headshot ? "AI 증명 프레이밍" : "AI 인물 프레이밍")
        scheduleRender()
    }

    func rotateQuarter(_ delta: Int) {
        guard let idx = activeIndex else { return }
        photos[idx].crop.quarterTurns = ((photos[idx].crop.quarterTurns + delta) % 4 + 4) % 4
        pushHistory("90° 회전")
        scheduleRender()
    }

    func toggleFlipH() {
        guard let idx = activeIndex else { return }
        photos[idx].crop.flipH.toggle()
        pushHistory("좌우 반전")
        scheduleRender()
    }

    func toggleFlipV() {
        guard let idx = activeIndex else { return }
        photos[idx].crop.flipV.toggle()
        pushHistory("상하 반전")
        scheduleRender()
    }

    var rotationDegreesBinding: Binding<Double> {
        Binding(
            get: { self.activePhoto?.crop.rotationDegrees ?? 0 },
            set: { val in
                guard let idx = self.activeIndex else { return }
                self.photos[idx].crop.rotationDegrees = val
                self.scheduleRender()
            })
    }

    var protectBeardBinding: Binding<Bool> {
        Binding(
            get: { (self.retouch("protectBeard").wrappedValue) > 0.5 },
            set: { val in
                self.retouch("protectBeard").wrappedValue = val ? 1 : 0
                self.pushHistory("수염 보호")
            })
    }

    func resetCrop() {
        guard let idx = activeIndex else { return }
        photos[idx].crop.reset()
        pushHistory("크롭·회전 초기화")
        scheduleRender()
    }

    // MARK: Manual Spot Healing

    func addHealSpot(nx: Double, ny: Double) {
        guard let idx = activeIndex else { return }
        photos[idx].healSpots.append(HealSpot(x: min(1, max(0, nx)), y: min(1, max(0, ny)), radius: healRadius))
        pushHistory("스팟 힐링")
        scheduleRender()
    }

    func undoLastSpot() {
        guard let idx = activeIndex, !photos[idx].healSpots.isEmpty else { return }
        photos[idx].healSpots.removeLast()
        pushHistory("스팟 취소")
        scheduleRender()
    }

    func clearSpots() {
        guard let idx = activeIndex, !photos[idx].healSpots.isEmpty else { return }
        photos[idx].healSpots.removeAll()
        pushHistory("스팟 전체 삭제")
        scheduleRender()
    }

    func setRating(_ stars: Int) {
        guard let idx = activeIndex else { return }
        photos[idx].rating = (photos[idx].rating == stars) ? 0 : stars
        queueProjectCheckpoint()
    }

    func toggleFlag() {
        guard let idx = activeIndex else { return }
        photos[idx].flagged.toggle()
        queueProjectCheckpoint()
    }

    func resetAll() {
        guard let idx = activeIndex else { return }
        // If AI Lab replaced the working image, restore original untouched image cleanly
        if photos[idx].sourceImage !== photos[idx].originalSourceImage {
            replaceWorkingImage(photos[idx].originalSourceImage, at: idx)
        }
        let count = max(1, photos[idx].faceCount)
        photos[idx].globals.removeAll()
        photos[idx].facesRetouch = Array(repeating: ["skinTexture": 55], count: count)
        photos[idx].facesWarp = Array(repeating: [:], count: count)
        photos[idx].healSpots.removeAll()
        photos[idx].pyramidBlemish = 0
        photos[idx].removeMoles = false
        photos[idx].masterStrength = 100
        photos[idx].disabledSections.removeAll()
        photos[idx].activePresetId = nil
        photos[idx].activeSubjectProfile = nil
        photos[idx].crop.reset()
        photos[idx].customBgImage = nil
        photos[idx].customBgName = nil
        photos[idx].identitySafe = false
        photos[idx].protectedFaceIndices = []
        photos[idx].manualProtectionRegions = []
        photos[idx].faceTone = FaceToneEdits()
        photos[idx].protectionLayout = nil
        photos[idx].protectionNeedsReview = false
        invalidateProtectionApproval(at: idx)
        showOriginal = false
        pushHistory("전체 초기화")
        scheduleRender()
    }

    // MARK: File I/O (Multi-photo Open, Drop, Export)

    func openImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic, .image]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        loadURLs(panel.urls)
    }

    func loadURLs(_ urls: [URL]) {
        importProjectPhotos(urls)
    }

    func analyzePhoto(id: UUID) {
        guard let pipeline, let idx = photos.firstIndex(where: { $0.id == id }) else { return }
        let src = photos[idx].previewSource
        let fileName = photos[idx].fileName
        let request = UUID()
        photos[idx].analysisRequestID = request
        photos[idx].isAnalyzed = false
        photos[idx].analysisSucceeded = false
        if activePhotoID == id {
            isRendering = true
            status = "\(photos[idx].sourceImage.width)×\(photos[idx].sourceImage.height) · \(fileName) · AI 분석 중…"
        }
        #if canImport(ORTShim)
        let onnx = self.onnxDetector
        #endif
        queue.async {
            var detector: PortraitDetecting = NullDetector()
            var name = "none"
            #if canImport(ORTShim)
            if let onnx {
                detector = onnx
                var tags = ["MediaPipe(ONNX)"]
                if onnx.hasFaceParsingModel { tags.append("FaceParsing") }
                if onnx.hasHighResMattingModel { tags.append("Matting") }
                name = tags.joined(separator: "+")
            }
            #endif
            #if canImport(Vision)
            if name == "none" {
                detector = VisionDetector()
                name = "Vision"
            }
            #endif
            let analyzedCache = try? pipeline.prepareCache(src, detector: detector, detectorName: name)
            let builtCache = analyzedCache ?? FaceROICache(detectorName: name)
            DispatchQueue.main.async {
                guard let curIdx = self.photos.firstIndex(where: { $0.id == id }),
                      self.photos[curIdx].analysisRequestID == request else {
                    pipeline.evictCache(builtCache.id)
                    return
                }
                self.photos[curIdx].roiCache = builtCache
                self.photos[curIdx].isAnalyzed = true
                self.photos[curIdx].analysisSucceeded = analyzedCache != nil && name != "none"
                let layout = PhotoFaceLayout(cache: builtCache)
                if !self.photos[curIdx].protectedFaceIndices.isEmpty,
                   self.photos[curIdx].protectionLayout != layout ||
                   !self.photos[curIdx].protectedFaceIndices.allSatisfy({ PeopleProtection.canProtect($0, in: builtCache) }) {
                    self.photos[curIdx].protectedFaceIndices = []
                    self.photos[curIdx].protectionLayout = nil
                    self.photos[curIdx].protectionNeedsReview = true
                    self.invalidateProtectionApproval(at: curIdx)
                    self.queueProjectCheckpoint()
                }
                let count = max(1, builtCache.faces.count)
                if self.photos[curIdx].facesRetouch.count < count {
                    let base = self.photos[curIdx].facesRetouch.first ?? ["skinTexture": 55]
                    self.photos[curIdx].facesRetouch.append(contentsOf: repeatElement(base, count: count - self.photos[curIdx].facesRetouch.count))
                }
                if self.photos[curIdx].facesWarp.count < count {
                    let base = self.photos[curIdx].facesWarp.first ?? [:]
                    self.photos[curIdx].facesWarp.append(contentsOf: repeatElement(base, count: count - self.photos[curIdx].facesWarp.count))
                }
                if self.photos[curIdx].history.isEmpty {
                    self.photos[curIdx].history = [self.makeSnapshot(for: self.photos[curIdx], label: "원본")]
                    self.photos[curIdx].historyIndex = 0
                }
                if self.activePhotoID == id {
                    self.updateStatus(for: self.photos[curIdx])
                    self.scheduleRender()
                    self.refreshPresetThumbnails()
                    if self.aiLabModeOpen { self.initAILabForActivePhoto() }
                }
            }
        }
    }

    private func updateStatus(for p: PhotoItem) {
        var parts = [
            "\(p.sourceImage.width)×\(p.sourceImage.height)",
            p.fileName,
            "얼굴 \(p.faceCount)명",
            p.hasSegmentation ? "매트 ✓" : "매트 없음",
        ]
        if p.hasFaceParsing { parts.append("FaceParsing ✓") }
        status = parts.joined(separator: " · ")
    }

    // MARK: Review and frozen delivery

    func deliveryStamp(for photo: PhotoItem) -> PhotoDeliveryStamp {
        PhotoDeliveryStamp(settings: makeSnapshot(for: photo, label: "출고"),
                           detectionID: photo.roiCache.id, portraitOn: faceRetouchOn)
    }

    func deliveryApproved(_ photo: PhotoItem) -> Bool {
        guard let approved = photo.approval, !photo.heldForDelivery,
              photo.isAnalyzed, !photo.protectionNeedsReview,
              faceToneIssue(for: photo) == nil else { return false }
        return approved == deliveryStamp(for: photo)
    }

    var canApproveDelivery: Bool {
        guard protectionEditorPhotoID == nil, !showCullComparison,
              let photo = activePhoto, photo.isAnalyzed, photo.sourceReference != nil,
              !photo.protectionNeedsReview, faceToneIssue(for: photo) == nil,
              !showOriginal, !compareSplitOn, !isRendering,
              photo.renderedPreview != nil, let preview = photo.previewStamp else { return false }
        return preview == deliveryStamp(for: photo)
    }

    func approveDelivery(advance: Bool = false) {
        guard canApproveDelivery, let i = activeIndex else { return }
        photos[i].heldForDelivery = false
        photos[i].wasApprovedBeforeRestore = false
        photos[i].approval = deliveryStamp(for: photos[i])
        photos[i].approvalPreviewDigest = photos[i].renderedPreview.flatMap { try? DeliveryRevision.preview($0) }
        queueProjectCheckpoint()
        let approvedID = photos[i].id
        if advance, let next = filteredPhotos.first(where: { $0.id != approvedID && !$0.heldForDelivery && !deliveryApproved($0) }) {
            selectPhoto(next.id)
        }
    }

    func holdDelivery() {
        guard let activePhotoID else { return }
        setCullHold(true, for: activePhotoID)
    }

    func setCullHold(_ hold: Bool, for id: UUID) {
        guard !deliveryInProgress, let i = photos.firstIndex(where: { $0.id == id }),
              photos[i].heldForDelivery != hold else { return }
        photos[i].heldForDelivery = hold
        photos[i].wasApprovedBeforeRestore = false
        photos[i].approval = nil
        photos[i].approvalPreviewDigest = nil
        queueProjectCheckpoint()
    }

    func setCullPick(_ picked: Bool, for id: UUID) {
        guard !deliveryInProgress, let i = photos.firstIndex(where: { $0.id == id }),
              photos[i].pickedForCull != picked else { return }
        photos[i].pickedForCull = picked
        queueProjectCheckpoint()
    }

    func openCull() {
        guard !photos.isEmpty, protectionEditorPhotoID == nil, !deliveryInProgress else { return }
        showCullComparison = true
    }

    func reviewCullSelection(preferred id: UUID?) {
        guard photos.contains(where: \.pickedForCull) else { return }
        photoFilter = .picked
        workspaceMode = .delivery
        canvasTool = .hand
        showFaceOverlay = true
        let needsFullPreview = showOriginal || compareSplitOn
        showOriginal = false
        compareSplitOn = false
        showCullComparison = false
        if let preferred = filteredPhotos.first(where: { $0.id == id }) ?? filteredPhotos.first(where: { !$0.heldForDelivery }) ?? filteredPhotos.first {
            if activePhotoID == preferred.id {
                if needsFullPreview { scheduleRender() }
            } else {
                selectPhoto(preferred.id)
            }
        }
    }

    /// Does not select the photo, alter its preview cache, grant approval, or
    /// request work for any photo outside the two visible panes.
    func makeCullFrames(_ requested: [CullFrameKey], ticket: CullPreviewTicket,
                        completion: @escaping ([CullFrameKey: CullFrame]) -> Void) {
        guard requested.count <= 2 else { return }
        let unique = Array(Set(requested))
        let pipeline = self.pipeline
        let specs = unique.map { key -> CullRenderSpec in
            guard let photo = photos.first(where: { $0.id == key.photoID }) else {
                return CullRenderSpec(key: key, content: .unavailable("이 사진을 더 이상 프로젝트에 찾을 수 없습니다."))
            }
            switch key.kind {
            case .original:
                return CullRenderSpec(key: key, content: .original(photo.originalSourceImage, CropTransform()))
            case .croppedOriginal:
                return CullRenderSpec(key: key, content: .original(photo.originalSourceImage, photo.crop))
            case .result:
                guard photo.isAnalyzed else {
                    return CullRenderSpec(key: key, content: .unavailable("분석 대기 · 끝나면 현재 보정을 표시합니다."))
                }
                guard !photo.protectionNeedsReview else {
                    return CullRenderSpec(key: key, content: .unavailable("출고 검토에서 얼굴 보호를 다시 지정해야 합니다."))
                }
                if let issue = faceToneIssue(for: photo) {
                    return CullRenderSpec(key: key, content: .unavailable(issue))
                }
                if photo.previewStamp == deliveryStamp(for: photo), let exact = photo.renderedPreview {
                    return CullRenderSpec(key: key, content: .exact(exact))
                }
                return CullRenderSpec(key: key, content: .render(photo.previewSource, photo.roiCache,
                                      buildPipelineParams(for: photo, exportMode: true), faceRetouchOn))
            }
        }
        queue.async {
            var frames: [CullFrameKey: CullFrame] = [:]
            for spec in specs {
                guard !ticket.isCancelled else { return }
                switch spec.content {
                case .unavailable(let message): frames[spec.key] = .unavailable(message)
                case .original(let image, let crop):
                    let proxy = Pipeline.scaled(image, maxDim: 1600)
                    frames[spec.key] = .image(crop.isIdentity ? proxy : CropTransform.apply(proxy, transform: crop))
                case .exact(let image): frames[spec.key] = .image(image)
                case .render(let source, var cache, let params, let portraitOn):
                    guard let pipeline else {
                        frames[spec.key] = .unavailable("이 기기에서 현재 보정 미리보기를 만들 수 없습니다.")
                        continue
                    }
                    cache.id = UUID()
                    defer { pipeline.evictCache(cache.id) }
                    do {
                        let image = try pipeline.process(source, cache: cache, params: params, faceEnabled: portraitOn)
                        frames[spec.key] = .image(image)
                    } catch {
                        frames[spec.key] = .unavailable("현재 보정 미리보기를 만들지 못했습니다.")
                    }
                }
            }
            let result = frames
            DispatchQueue.main.async {
                guard !ticket.isCancelled else { return }
                completion(result)
            }
        }
    }

    func resetDeliveryReview() {
        guard let i = activeIndex else { return }
        photos[i].heldForDelivery = false
        photos[i].wasApprovedBeforeRestore = false
        photos[i].approval = nil
        queueProjectCheckpoint()
    }

    func setIdentitySafe(_ enabled: Bool) {
        guard let i = activeIndex else { return }
        guard !enabled || photos[i].sourceImage === photos[i].originalSourceImage else {
            status = "이미 합성한 픽셀에는 얼굴을 그대로 유지하는 자연 보정을 적용할 수 없습니다. 먼저 원본으로 돌아가세요."
            return
        }
        photos[i].identitySafe = enabled
        pushHistory(enabled ? "자연 보정 켜기" : "자연 보정 끄기")
        scheduleRender()
    }

    func openProtectionEditor() {
        guard let photo = activePhoto, photo.canEditSourceProtection else {
            status = "원본에 연결된 사진에서만 얼굴 보호를 지정할 수 있습니다. 합성 전 원본으로 돌아가세요."
            return
        }
        protectionEditorPhotoID = photo.id
    }

    func closeProtectionEditor() {
        protectionEditorPhotoID = nil
    }

    func protectFace(_ index: Int) {
        guard let id = activePhotoID else { return }
        protectFace(index, in: id)
    }

    func protectFace(_ index: Int, in photoID: UUID) {
        guard photoID == activePhotoID, let i = activeIndex, photos[i].analysisSucceeded,
              photos[i].canEditSourceProtection,
              PeopleProtection.canProtect(index, in: photos[i].roiCache) else {
            status = "현재 원본의 유효한 얼굴 위치를 확인할 수 없습니다. 수동 영역을 사용할 수 있습니다."
            return
        }
        if photos[i].protectedFaceIndices.contains(index) {
            photos[i].protectedFaceIndices.remove(index)
        } else {
            photos[i].protectedFaceIndices.insert(index)
        }
        photos[i].protectionLayout = photos[i].protectedFaceIndices.isEmpty ? nil : PhotoFaceLayout(cache: photos[i].roiCache)
        photos[i].protectionNeedsReview = false
        finishProtectionEdit("자동 얼굴 보호 변경", at: i)
    }

    /// Original top-left coordinates, independent of display zoom, crop, and
    /// detector slots. Updates require the exact original region's UUID.
    @discardableResult
    func saveManualProtection(in photoID: UUID, region: ManualProtectionRegion,
                              replacing existingID: UUID? = nil) -> Bool {
        guard protectionEditorPhotoID == photoID, activePhotoID == photoID, let i = activeIndex,
              photos[i].canEditSourceProtection else {
            status = "보호할 원본이 바뀌었습니다. 해당 사진의 보호 편집기를 다시 여세요."
            return false
        }
        guard PeopleProtection.region(region) != nil else {
            status = "이 보호 영역을 그릴 수 없습니다. 위치와 크기를 다시 확인하세요."
            return false
        }
        if let existingID {
            guard existingID == region.id,
                  let index = photos[i].manualProtectionRegions.firstIndex(where: { $0.id == existingID }) else {
                status = "수정할 영역이 바뀌었습니다. 목록에서 다시 선택하세요."
                return false
            }
            let current = photos[i].manualProtectionRegions[index]
            // An existing rectangle is not silently turned into a smaller ellipse,
            // or a saved stroke replaced by a different shape during edge editing.
            guard current.shape == region.shape else {
                status = "기존 보호의 모양은 유지됩니다. 다른 모양은 새 영역으로 추가하세요."
                return false
            }
            if current == region { return true }
            photos[i].manualProtectionRegions[index] = region
        } else {
            guard photos[i].manualProtectionRegions.count < ManualProtectionRegion.limit else {
                status = "이 사진에 보호 영역을 더 추가할 수 없습니다."
                return false
            }
            guard !photos[i].manualProtectionRegions.contains(where: { $0.id == region.id }) else {
                status = "이미 저장된 영역입니다. 목록에서 해당 영역을 열어 주세요."
                return false
            }
            photos[i].manualProtectionRegions.append(region)
        }
        finishProtectionEdit(existingID == nil ? "수동 얼굴 보호 추가" : "수동 얼굴 보호 수정", at: i)
        return true
    }

    func removeManualProtection(in photoID: UUID, id: UUID) {
        guard protectionEditorPhotoID == photoID, activePhotoID == photoID, let i = activeIndex,
              let j = photos[i].manualProtectionRegions.firstIndex(where: { $0.id == id }) else { return }
        photos[i].manualProtectionRegions.remove(at: j)
        finishProtectionEdit("수동 얼굴 보호 제거", at: i)
    }

    private func invalidateProtectionApproval(at i: Int) {
        photos[i].approval = nil
        photos[i].approvalPreviewDigest = nil
        photos[i].wasApprovedBeforeRestore = false
        photos[i].previewStamp = nil
    }

    private func finishProtectionEdit(_ label: String, at i: Int) {
        invalidateProtectionApproval(at: i)
        pushHistory(label, at: i)
        queueProjectCheckpoint()
        scheduleRender()
    }

    /// Release unmatched detector slots only. Source-anchored manual regions stay.
    func acknowledgeProtectionReview() {
        guard let i = activeIndex, photos[i].protectionNeedsReview else { return }
        photos[i].protectedFaceIndices = []
        photos[i].protectionLayout = nil
        photos[i].protectionNeedsReview = false
        finishProtectionEdit("이전 자동 얼굴 보호 해제", at: i)
    }

    // Face tone is a separate photo-local colour step, not the legacy portrait
    // retouch toggle or master strength. Nothing is copied to other photos.
    func faceToneIssue(for photo: PhotoItem) -> String? {
        guard !photo.faceTone.isEmpty else { return nil }
        return faceToneIssue(for: photo, params: buildPipelineParams(for: photo, exportMode: true,
                                                                    includeFaceTone: false))
    }

    private func faceToneIssue(for photo: PhotoItem, params raw: PipelineParams) -> String? {
        guard !photo.faceTone.isEmpty else { return nil }
        guard photo.canEditSourceProtection, photo.isAnalyzed, photo.analysisSucceeded,
              let patches = try? photo.faceTone.resolved(in: photo.roiCache) else {
            return "이전 얼굴 위치를 다시 확인할 수 없어 얼굴별 톤을 적용하거나 출고할 수 없습니다. 이전 톤을 지운 뒤 현재 얼굴을 선택하세요."
        }
        guard patches.contains(where: { !raw.protectedFaceIndices.contains($0.slot) }) else { return nil }
        let warp = PeopleProtection.effectiveParams(raw).facesWarp
        if !warp.isEmpty &&
            !Warp.buildWarpSplats(Detection.facesForWarp(photo.roiCache.faces), params: .perFace(warp)).isEmpty {
            return "얼굴 형태 보정과 얼굴별 톤은 함께 적용할 수 없습니다. 형태 보정을 끄거나 얼굴별 톤을 지운 뒤 다시 확인하세요."
        }
        return nil
    }

    @discardableResult
    func saveFaceTone(_ tone: FaceLocalTone, slot: Int, photoID: UUID, detectionID: UUID) -> Bool {
        guard activePhotoID == photoID, !deliveryInProgress, let i = activeIndex,
              photos[i].roiCache.id == detectionID, photos[i].canEditSourceProtection,
              photos[i].isAnalyzed, photos[i].analysisSucceeded, !photos[i].protectionNeedsReview,
              tone.isZero || !photos[i].protectedFaceIndices.contains(slot) else {
            status = "얼굴이나 원본이 바뀌었거나 보호 중입니다. 화면의 얼굴을 다시 선택하세요."
            return false
        }
        var changes = photos[i].faceTone
        // Clearing a stale selection must not infer a new face from the old slot.
        // The separate reset below can clear all unresolved records explicitly.
        guard (try? changes.resolved(in: photos[i].roiCache)) != nil else {
            status = "이전 얼굴별 톤을 지운 뒤 현재 얼굴을 선택하세요."
            return false
        }
        do {
            try changes.set(tone, for: slot, in: photos[i].roiCache)
        } catch {
            status = error.localizedDescription
            return false
        }
        guard changes != photos[i].faceTone else { return true }
        if !tone.isZero {
            var draft = photos[i]
            draft.faceTone = changes
            if let issue = faceToneIssue(for: draft) { status = issue; return false }
        }
        photos[i].faceTone = changes
        finishProtectionEdit("인물 \(slot + 1) · 얼굴 톤", at: i)
        return true
    }

    func resetFaceTone(in photoID: UUID) {
        guard activePhotoID == photoID, !deliveryInProgress, let i = activeIndex,
              !photos[i].faceTone.isEmpty else { return }
        photos[i].faceTone = FaceToneEdits()
        finishProtectionEdit("얼굴별 톤 지우기", at: i)
    }

    // MARK: Reviewed transfer of two tonal values (no matching across photos)

    func openFaceToneTransfer(photoID: UUID, slot: Int, detectionID: UUID) throws -> FaceToneTransferSource {
        guard !deliveryInProgress, !projectBusy else { throw FaceToneTransferIssue.busy }
        guard activePhotoID == photoID, let photo = activePhoto,
              photo.roiCache.id == detectionID, let original = photo.sourceReference else { throw FaceToneTransferIssue.source }
        let source = FaceToneTransferSource(photoID: photoID, name: photo.fileName, slot: slot,
                                            detectionID: detectionID, original: original,
                                            tone: photo.faceTone.tone(for: slot))
        try validateFaceToneTransfer(source)
        return source
    }

    private func validateFaceToneTransfer(_ source: FaceToneTransferSource) throws {
        guard !deliveryInProgress, !projectBusy else { throw FaceToneTransferIssue.busy }
        guard let photo = photos.first(where: { $0.id == source.photoID }),
              photo.roiCache.id == source.detectionID, photo.sourceReference == source.original,
              !source.tone.isZero, source.tone.isValid,
              photo.faceTone.tone(for: source.slot) == source.tone,
              faceToneIssue(for: photo) == nil else { throw FaceToneTransferIssue.source }
        _ = try faceToneTransferArea(in: photo, slot: source.slot)
    }

    private func faceToneTransferArea(in photo: PhotoItem, slot: Int) throws -> CGRect {
        guard photo.canEditSourceProtection, photo.isAnalyzed, photo.analysisSucceeded,
              !photo.protectionNeedsReview else { throw FaceToneTransferIssue.target(photo.fileName) }
        let area = try FaceToneEdits.area(for: slot, in: photo.roiCache)
        guard !photo.protectedFaceIndices.contains(slot),
              !photo.manualProtectionRegions.contains(where: { item in
                  // An unresolvable mask, too, must never be treated as permission.
                  guard let mask = PeopleProtection.region(item) else { return true }
                  return mask.outer.intersects(area)
              }) else { throw FaceToneTransferIssue.protected }
        return area
    }

    private func faceToneTransferCandidate(_ source: FaceToneTransferSource, to photo: PhotoItem,
                                           slot: Int) throws -> PhotoItem {
        guard photo.id != source.photoID, let original = photo.sourceReference,
              original.sha256 != source.original.sha256 else { throw FaceToneTransferIssue.sameOriginal }
        _ = try faceToneTransferArea(in: photo, slot: slot)
        guard (try? photo.faceTone.resolved(in: photo.roiCache)) != nil else {
            throw FaceToneTransferIssue.target(photo.fileName)
        }
        guard photo.faceTone.tone(for: slot) != source.tone else { throw FaceToneTransferIssue.unchanged }
        var changed = photo
        try changed.faceTone.set(source.tone, for: slot, in: photo.roiCache)
        if let issue = faceToneIssue(for: changed) {
            throw MetalRendererError.pipeline(issue)
        }
        return changed
    }

    /// The comparison uses the same source-coordinate tone and crop as export.
    /// It never writes a file or swaps the active photograph.
    func previewFaceToneTransfer(_ source: FaceToneTransferSource, targetID: UUID, slot: Int,
                                 completion: @escaping (Result<FaceToneTransferPreview, Error>) -> Void) {
        do {
            try validateFaceToneTransfer(source)
            guard let pipeline, let photo = photos.first(where: { $0.id == targetID }),
                  let original = photo.sourceReference else { throw FaceToneTransferIssue.target("대상 사진") }
            let candidate = try faceToneTransferCandidate(source, to: photo, slot: slot)
            let target = FaceToneTransferTarget(photoID: targetID, name: photo.fileName, slot: slot,
                                                original: original, stamp: deliveryStamp(for: photo),
                                                previous: photo.faceTone.tone(for: slot),
                                                approved: deliveryApproved(photo), held: photo.heldForDelivery)
            let before = buildPipelineParams(for: photo, exportMode: true)
            let after = buildPipelineParams(for: candidate, exportMode: true)
            let src = photo.previewSource, sourceCache = photo.roiCache, faceOn = faceRetouchOn
            queue.async {
                let result = Result { () throws -> FaceToneTransferPreview in
                    // Use the same working preview resolution as the main canvas
                    // so e.g. healing radii do not change while judging this effect.
                    var cache = sourceCache
                    cache.id = UUID()
                    defer { pipeline.evictCache(cache.id) }
                    let first = try pipeline.process(src, cache: cache, params: before, faceEnabled: faceOn)
                    let second = try pipeline.process(src, cache: cache, params: after, faceEnabled: faceOn)
                    return FaceToneTransferPreview(target: target, before: Pipeline.scaled(first, maxDim: 660),
                                                    after: Pipeline.scaled(second, maxDim: 660))
                }
                DispatchQueue.main.async { completion(result) }
            }
        } catch {
            completion(.failure(error))
        }
    }

    /// Preflight every explicitly reviewed target against its own snapshot before
    /// touching any record. A stale target rejects the whole plan rather than
    /// partially applying, changing face numbers, or replacing unchecked values.
    @discardableResult
    func applyFaceToneTransfer(_ source: FaceToneTransferSource, selections: [FaceToneTransferSelection]) throws -> Int {
        try validateFaceToneTransfer(source)
        guard !selections.isEmpty, selections.count <= 60, Set(selections.map(\.id)).count == selections.count else {
            throw FaceToneTransferIssue.draft
        }
        let prepared = try selections.map { entry -> (index: Int, tone: FaceToneEdits) in
            let target = entry.target
            guard let index = photos.firstIndex(where: { $0.id == target.photoID }),
                  photos[index].sourceReference == target.original,
                  deliveryStamp(for: photos[index]) == target.stamp,
                  photos[index].heldForDelivery == target.held,
                  deliveryApproved(photos[index]) == target.approved else { throw FaceToneTransferIssue.target(target.name) }
            guard target.previous.isZero || entry.allowReplacement else { throw FaceToneTransferIssue.replacement }
            let changed = try faceToneTransferCandidate(source, to: photos[index], slot: target.slot)
            return (index, changed.faceTone)
        }
        for item in prepared {
            let i = item.index
            if photos[i].history.isEmpty { pushHistory("적용 전", at: i) }
            photos[i].faceTone = item.tone
            invalidateProtectionApproval(at: i)
            photos[i].renderedPreview = nil
            pushHistory("선택 얼굴 톤 받기", at: i)
        }
        queueProjectCheckpoint()
        if let activeIndex, prepared.contains(where: { $0.index == activeIndex }) { scheduleRender() }
        status = "\(prepared.count)장에 선택한 얼굴 톤 적용 · 변경한 사진은 다시 승인하세요."
        return prepared.count
    }

    /// Apply a subtle, photo-local recipe only to visible, unheld draft photos.
    func naturalizeVisibleDrafts() {
        let targetIDs = Set(filteredPhotos.filter { !$0.heldForDelivery && !deliveryApproved($0) }.map(\.id))
        var count = 0
        for i in photos.indices where targetIDs.contains(photos[i].id) {
            guard photos[i].sourceImage === photos[i].originalSourceImage else { continue }
            photos[i].identitySafe = true
            for face in photos[i].facesRetouch.indices where !photos[i].protectedFaceIndices.contains(face) {
                photos[i].facesRetouch[face]["skinSmooth"] = 11
                photos[i].facesRetouch[face]["greaseRemove"] = 5
            }
            photos[i].previewStamp = nil
            photos[i].renderedPreview = nil
            pushHistory("자연 보정 · 검토 대기", at: i)
            count += 1
        }
        if count > 0 {
            queueProjectCheckpoint()
            scheduleRender()
        }
        status = "자연 보정 \(count)장 · 얼굴과 결과를 확인한 뒤 각각 승인하세요."
    }

    var approvedVisibleCount: Int { filteredPhotos.filter(deliveryApproved).count }
    var canExportCurrent: Bool { activePhoto.map(deliveryApproved) ?? false }
    var deliveryTargetCount: Int { exportIsBatch ? approvedVisibleCount : (canExportCurrent ? 1 : 0) }
    var deliveryCanStart: Bool {
        guard protectionEditorPhotoID == nil, !deliveryInProgress, !deliveryRecoveryBusy,
              let plan = frozenDelivery, !plan.entries.isEmpty else { return false }
        return plan.entries.allSatisfy { entry in deliveryResults.contains { $0.id == entry.id && $0.state == .ready } }
    }
    var deliveryCanRetry: Bool {
        !deliveryInProgress && !deliveryRecoveryBusy &&
        (checkedDelivery != nil || deliveryResults.contains { $0.state == .failed || $0.state == .paused })
    }
    var deliveryIsRecovery: Bool { checkedDelivery != nil }
    var deliveryHasWaitingRecovery: Bool { !(checkedDelivery?.waiting.isEmpty ?? true) }
    var eligibleRecoveryCount: Int {
        guard let checkedDelivery else { return 0 }
        return checkedDelivery.receipt.rows.filter { row in
            guard checkedDelivery.waiting.contains(row.id),
                  let photo = photos.first(where: { $0.id == row.id }),
                  let source = photo.sourceReference, source.sha256 == row.sourceHash,
                  source.byteCount == row.sourceBytes,
                  (checkedDelivery.receipt.selectedOnly != true || photo.pickedForCull),
                  deliveryApproved(photo) else { return false }
            if checkedDelivery.receipt.version == 3 {
                guard let plan = try? rawTIFFPlan(for: photo, resolution: checkedDelivery.receipt.resolution),
                      let preview = photo.approvalPreviewDigest else { return false }
                return DeliveryRevision.raw(plan: plan, source: source, portraitOn: faceRetouchOn, preview: preview) == row.revision
            }
            return true
        }.count
    }

    private func rawTIFFPlan(for photo: PhotoItem, resolution: Int) throws -> NativeRawTIFF.Plan {
        try NativeRawTIFF.plan(for: photo, approved: deliveryApproved(photo),
                               portraitOn: faceRetouchOn, resolution: resolution)
    }

    private var currentDeliveryPhotos: [PhotoItem] {
        if exportIsBatch { return filteredPhotos.filter(deliveryApproved) }
        return activePhoto.map { deliveryApproved($0) ? [$0] : [] } ?? []
    }

    var rawTIFFSelectionIssue: String? {
        let approved = currentDeliveryPhotos
        if approved.isEmpty { return "현재 범위에 승인한 사진이 없습니다." }
        if approved.count > DeliveryReceipt.maxRAWFiles { return DeliveryReceipt.Issue.tooManyRAW.localizedDescription }
        for photo in approved {
            do {
                let plan = try rawTIFFPlan(for: photo, resolution: exportResize.rawValue)
                guard let reference = photo.sourceReference, let digest = photo.approvalPreviewDigest,
                      DeliveryRevision.raw(plan: plan, source: reference, portraitOn: faceRetouchOn, preview: digest) != nil
                else { return "\(photo.fileName): 승인 화면을 다시 검토해 주세요." }
            } catch { return "\(photo.fileName): \(error.localizedDescription)" }
        }
        return nil
    }

    private func makeFrozenJob(for photo: PhotoItem, format: ExportFormat = .jpeg, resolution: Int) -> FrozenRenderJob? {
        guard let reference = photo.sourceReference, let stamp = photo.approval else { return nil }
        let source = SafeDelivery.Source(id: photo.id, fileName: photo.fileName, originalURL: photo.url)
        let params = buildPipelineParams(for: photo, exportMode: true)
        let rawTIFFPlan = format == .rawTIFF16
            ? try? self.rawTIFFPlan(for: photo, resolution: resolution) : nil
        if format == .rawTIFF16 && rawTIFFPlan == nil { return nil }
        var revision: String?
        if let rawTIFFPlan {
            guard let digest = photo.approvalPreviewDigest,
                  let proof = DeliveryRevision.raw(plan: rawTIFFPlan, source: reference, portraitOn: faceRetouchOn,
                                                     preview: digest) else { return nil }
            revision = proof
        // Legacy raster resume requires an unchanged decoded working raster.
        } else if photo.sourceImage === photo.originalSourceImage, params.bgImage == nil,
           ["jpg", "jpeg", "heic", "heif", "png"].contains(reference.url.pathExtension.lowercased()),
           let digest = photo.approvalPreviewDigest {
            revision = DeliveryRevision.make(params: params, cache: photo.roiCache,
                                             portraitOn: faceRetouchOn, preview: digest)
        }
        return FrozenRenderJob(source: source, reference: reference, approved: stamp, workingImage: photo.sourceImage,
                               cache: photo.roiCache, params: params, faceEnabled: faceRetouchOn,
                               approvedPreview: photo.approvalPreviewDigest,
                               revision: revision, rawTIFFPlan: rawTIFFPlan)
    }

    func openExportSheet(batch: Bool) {
        guard protectionEditorPhotoID == nil else { return }
        guard !deliveryInProgress else { showDeliveryResults = true; return }
        guard !deliveryRecoveryBusy else { return }
        exportIsBatch = batch
        exportKeepOriginalMetadata = false
        showExportSheet = true
    }

    func executeExport() {
        guard protectionEditorPhotoID == nil, !deliveryInProgress, !deliveryRecoveryBusy else { return }
        let approved = currentDeliveryPhotos
        guard !approved.isEmpty else {
            status = "현재 범위에 승인한 사진이 없습니다."
            return
        }
        let format = exportFormat
        if format == .rawTIFF16, let issue = rawTIFFSelectionIssue { status = issue; return }
        let onlyPicked = exportIsBatch && photoFilter == .picked
        guard approved.count <= DeliveryReceipt.maxFiles else {
            status = DeliveryReceipt.Issue.tooMany.localizedDescription
            return
        }
        // Snapshot before a folder panel or a later edit can change the selection.
        let jobs = Dictionary(uniqueKeysWithValues: approved.compactMap { photo in
            makeFrozenJob(for: photo, format: format, resolution: exportResize.rawValue).map { (photo.id, $0) }
        })
        guard jobs.count == approved.count else {
            status = "일부 사진의 원본 정보가 없어 내보낼 수 없습니다."
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "이 폴더 검토"
        panel.message = "승인한 \(approved.count)장만 저장합니다. 선택한 뒤 파일명을 검토할 수 있습니다."
        let quality = format == .rawTIFF16 ? 1 : (exportQuality.isFinite ? max(0.50, min(1.0, exportQuality)) : 0.94)
        let resize = exportResize.rawValue
        let suffix = exportSuffix
        let metadata: SafeDelivery.Metadata = exportKeepOriginalMetadata && format != .rawTIFF16 ? .original : .shareSafe
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            let entries = try SafeDelivery.plan(sources: approved.compactMap { jobs[$0.id]?.source },
                                                destination: folder, suffix: suffix, fileExtension: format.ext,
                                                reservingOriginalURLs: photos.compactMap(\.url))
            checkedDelivery = nil
            frozenDelivery = FrozenDelivery(entries: entries, jobs: jobs, directory: folder, format: format,
                                            quality: quality, resolution: resize, suffix: suffix, metadata: metadata,
                                            onlyPicked: onlyPicked)
            deliveryResults = entries.map { DeliveryFileResult(id: $0.id, fileName: $0.fileName, outputURL: $0.outputURL) }
            showDeliveryResults = true
        } catch {
            status = error.localizedDescription
        }
    }

    func startPreparedDelivery() {
        guard deliveryCanStart, let plan = frozenDelivery, let pipeline else { return }
        let invalid = plan.entries.filter { entry in
            guard let photo = photos.first(where: { $0.id == entry.id }),
                  let job = plan.jobs[entry.id] else { return true }
            if plan.format == .rawTIFF16 {
                guard plan.entries.count <= DeliveryReceipt.maxRAWFiles,
                      let rawPlan = job.rawTIFFPlan, let digest = photo.approvalPreviewDigest,
                      let source = photo.sourceReference, source == job.reference,
                      (try? rawTIFFPlan(for: photo, resolution: plan.resolution)) == rawPlan,
                      DeliveryRevision.raw(plan: rawPlan, source: source, portraitOn: faceRetouchOn, preview: digest) == job.revision
                else { return true }
            }
            return !deliveryApproved(photo) || photo.approval != job.approved || (plan.onlyPicked && !photo.pickedForCull)
        }
        guard invalid.isEmpty else {
            for entry in invalid {
                updateDeliveryResult(id: entry.id, state: .failed, detail: DeliveryRenderIssue.unreviewed.localizedDescription)
            }
            deliveryResults.indices.filter { deliveryResults[$0].state == .ready }.forEach {
                deliveryResults[$0].state = .paused
                deliveryResults[$0].detail = "승인 변경을 확인하기 위해 아직 저장하지 않았습니다."
            }
            return
        }
        // The journal can only continue what the project can restore. Link
        // the approved render state before permitting the first publication.
        guard !projectBusy, !projectLoadingPhotos, flushProjectCheckpoint() else {
            status = "최근 작업을 먼저 저장할 수 없어 출고하지 않았습니다. 저장 상태를 확인하세요."
            return
        }
        let stopped = DeliveryStopRequest()
        deliveryStopRequest = stopped
        deliveryInProgress = true
        // Re-check against the durable receipt after this run. The previous
        // waiting set is no longer authoritative once a write may start.
        checkedDelivery = nil
        status = "승인 \(plan.entries.count)장 출고 기록 준비 중"
        exportQueue.async {
            do {
                let store = try DeliveryReceiptStore()
                var receipt: DeliveryReceipt
                if let prior = plan.prior {
                    // A parallel app instance or a later output changes this
                    // receipt. Do not resume a plan with stale evidence.
                    let current = try store.read(prior.id)
                    guard current == prior else { throw DeliveryReceipt.Issue.stale }
                    receipt = current
                } else {
                    receipt = try Self.newReceipt(for: plan)
                    try store.write(receipt)
                }
                for entry in plan.entries {
                    if stopped.shouldStop {
                        DispatchQueue.main.async {
                            self.updateDeliveryResult(id: entry.id, state: .paused, detail: "중지됨 · 아직 저장하지 않음")
                        }
                        continue
                    }
                    guard let job = plan.jobs[entry.id],
                          let r = receipt.rows.firstIndex(where: { $0.id == entry.id }),
                          receipt.rows[r].bytesBeforePublish == nil else { throw DeliveryReceipt.Issue.stale }
                    DispatchQueue.main.async { self.updateDeliveryResult(id: entry.id, state: .rendering, detail: "렌더링 및 출고 증거 기록 중") }
                    do {
                        let url: URL
                        if plan.format == .rawTIFF16 {
                            let raw = try Self.rawPublicationJob(entry: entry, job: job)
                            url = try RAWDeliveryPublication.publish(raw, receipt: &receipt, store: store)
                        } else {
                            // Names stay immutable, even across crashes or collisions.
                            guard try SafeDelivery.evidence(for: entry, expected: nil) == .absent else {
                                throw SafeDelivery.Failure.nameUnavailable(entry.fixedName)
                            }
                            try LocalProjectStore.verifySource(job.reference)
                            let image = try Self.renderDelivery(job: job, pipeline: pipeline, maxSide: plan.resolution)
                            try LocalProjectStore.verifySource(job.reference)
                            url = try SafeDelivery.write(image, to: entry, type: plan.format.uti, quality: plan.quality,
                                                         metadata: plan.metadata) { hash in
                                if plan.metadata == .original { try LocalProjectStore.verifySource(job.reference) }
                                var next = receipt
                                next.rows[r].bytesBeforePublish = hash
                                try store.write(next)
                                receipt = next
                            }
                            guard let hash = receipt.rows[r].bytesBeforePublish,
                                  try SafeDelivery.evidence(for: entry, expected: hash) == .verified else {
                                throw SafeDelivery.Failure.uncheckedOutput
                            }
                        }
                        DispatchQueue.main.async {
                            self.updateDeliveryResult(id: entry.id, state: .saved, detail: "SHA-256 확인 · \(url.lastPathComponent)")
                        }
                    } catch {
                        stopped.stop()
                        let detail = error.localizedDescription
                        DispatchQueue.main.async {
                            self.updateDeliveryResult(id: entry.id, state: .failed, detail: detail)
                        }
                    }
                }
                DispatchQueue.main.async {
                    self.deliveryInProgress = false
                    self.deliveryStopRequest = nil
                    let saved = self.deliveryResults.filter { $0.state == .saved }.count
                    let pending = self.deliveryResults.count - saved
                    self.status = pending > 0 ? "해시 확인 \(saved)장 · 다시 확인 \(pending)장" : "해시 확인된 출고 \(saved)장"
                }
            } catch {
                let reason = error.localizedDescription
                DispatchQueue.main.async {
                    self.deliveryInProgress = false
                    self.deliveryStopRequest = nil
                    for entry in plan.entries where self.deliveryResults.first(where: { $0.id == entry.id })?.state == .ready {
                        self.updateDeliveryResult(id: entry.id, state: .paused, detail: reason)
                    }
                    self.status = reason
                }
            }
        }
    }

    nonisolated private static func rawPublicationJob(entry: SafeDelivery.Entry, job: FrozenRenderJob)
        throws -> RAWDeliveryPublication.Job {
        guard let rawPlan = job.rawTIFFPlan, let revision = job.revision, let preview = job.approvedPreview
        else { throw DeliveryReceipt.Issue.stale }
        return RAWDeliveryPublication.Job(entry: entry, source: job.reference, plan: rawPlan,
                                          previewDigest: preview, portraitOn: job.faceEnabled, revision: revision)
    }

    nonisolated private static func newReceipt(for plan: FrozenDelivery) throws -> DeliveryReceipt {
        if plan.format == .rawTIFF16 {
            guard plan.resolution == 0, plan.metadata == .shareSafe else { throw NativeRawTIFF.Issue.fixedOptions }
            let jobs = try plan.entries.map { entry in
                guard let job = plan.jobs[entry.id] else { throw DeliveryReceipt.Issue.stale }
                return try rawPublicationJob(entry: entry, job: job)
            }
            return try RAWDeliveryPublication.receipt(for: jobs, folder: plan.directory, selectedOnly: plan.onlyPicked)
        }
        guard let first = plan.entries.first else { throw SafeDelivery.Failure.emptySelection }
        let rows = try plan.entries.map { entry -> DeliveryReceipt.Row in
            guard let job = plan.jobs[entry.id], entry.destinationIdentity == first.destinationIdentity else {
                throw DeliveryReceipt.Issue.stale
            }
            return DeliveryReceipt.Row(id: entry.id, fileName: entry.fileName, outputName: entry.fixedName,
                                       sourceHash: job.reference.sha256, sourceBytes: job.reference.byteCount,
                                       revision: job.revision)
        }
        return DeliveryReceipt(version: plan.onlyPicked ? 2 : 1, id: UUID(), folder: plan.directory, identity: first.destinationIdentity,
                               format: plan.format.rawValue, fileExtension: plan.format.ext, quality: plan.quality,
                               resolution: plan.resolution, metadata: plan.metadata,
                               selectedOnly: plan.onlyPicked ? true : nil, rows: rows)
    }

    func stopDelivery() { deliveryStopRequest?.stop() }

    /// Always deliberate; startup never scans output folders or initiates writes.
    func openPreviousDelivery() {
        guard protectionEditorPhotoID == nil, !deliveryInProgress, !deliveryRecoveryBusy else { return }
        deliveryRecoveryBusy = true
        status = "이전 출고 기록 확인 중"
        exportQueue.async {
            let result = Result { try DeliveryReceiptStore().latest() }
            DispatchQueue.main.async {
                switch result {
                case .success(let receipt?):
                    self.chooseRecoveryFolder(receipt)
                case .success(nil):
                    self.deliveryRecoveryBusy = false
                    self.status = "이전 출고 기록이 없습니다."
                case .failure(let error):
                    self.deliveryRecoveryBusy = false
                    self.status = error.localizedDescription
                }
            }
        }
    }

    private func chooseRecoveryFolder(_ receipt: DeliveryReceipt) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.directoryURL = receipt.folder
        panel.prompt = "이전 폴더 확인"
        panel.message = "출고에 사용한 같은 폴더를 선택하면 기존 파일의 해시만 확인합니다."
        guard panel.runModal() == .OK, let folder = panel.url else {
            deliveryRecoveryBusy = false
            status = "이전 출고 확인을 취소했습니다."
            return
        }
        exportQueue.async {
            let result = Result { () throws -> (CheckedDelivery, [DeliveryFileResult]) in
                let store = try DeliveryReceiptStore()
                guard try store.read(receipt.id) == receipt else { throw DeliveryReceipt.Issue.stale }
                var waiting: Set<UUID> = []
                let rows = try receipt.rows.map { row -> DeliveryFileResult in
                    let entry = try receipt.entry(for: row, in: folder)
                    let evidence = try SafeDelivery.evidence(for: entry, expected: row.bytesBeforePublish)
                    var result = DeliveryFileResult(id: row.id, fileName: row.fileName, outputURL: entry.outputURL)
                    switch RAWDeliveryPublication.classify(evidence: evidence, row: row) {
                    case .published:
                        result.state = .saved
                        result.detail = "SHA-256 확인 · 다시 쓰지 않음"
                    case .waiting:
                        waiting.insert(row.id)
                        result.state = .paused
                        result.detail = "아직 공개하지 않음 · 같은 편집을 다시 승인한 뒤 이어갈 수 있습니다."
                    case .blocked:
                        result.state = .failed
                        if evidence == .unverified {
                            result.detail = "같은 이름 파일의 출고 증거가 없거나 해시가 다릅니다. 기존 파일에는 손대지 않습니다."
                        } else if row.bytesBeforePublish != nil {
                            result.detail = "저장 준비 기록이 있지만 결과 파일이 없습니다. 자동으로 다시 내보내지 않습니다."
                        } else {
                            result.detail = "이 원본 형식이나 합성 편집은 같은 수정본으로 이어갈 수 없습니다. 별도 출고에서 다시 검토하세요."
                        }
                    }
                    return result
                }
                return (CheckedDelivery(receipt: receipt, folder: folder, waiting: waiting), rows)
            }
            DispatchQueue.main.async {
                self.deliveryRecoveryBusy = false
                switch result {
                case .success(let (checked, rows)):
                    self.checkedDelivery = checked
                    self.frozenDelivery = nil
                    self.deliveryResults = rows
                    self.showDeliveryResults = true
                    self.status = "이전 출고 확인 · 해시 일치 \(rows.filter { $0.state == .saved }.count)장 · 미공개 \(checked.waiting.count)장"
                case .failure(let error):
                    self.status = error.localizedDescription
                }
            }
        }
    }

    func prepareFailedDelivery() {
        guard deliveryCanRetry else { return }
        guard let checkedDelivery else { openPreviousDelivery(); return }
        guard let format = ExportFormat(rawValue: checkedDelivery.receipt.format) else { return }
        var entries: [SafeDelivery.Entry] = []
        var jobs: [UUID: FrozenRenderJob] = [:]
        do {
            for row in checkedDelivery.receipt.rows where checkedDelivery.waiting.contains(row.id) {
                guard let photo = photos.first(where: { $0.id == row.id }), deliveryApproved(photo),
                      let job = makeFrozenJob(for: photo, format: format, resolution: checkedDelivery.receipt.resolution) else { continue }
                if checkedDelivery.receipt.selectedOnly == true && !photo.pickedForCull {
                    updateDeliveryResult(id: row.id, state: .paused,
                                         detail: "선정 컷 출고에 포함된 사진입니다. 현재 선정 목록에서 빠져 이어가지 않습니다.")
                    continue
                }
                guard job.reference.sha256 == row.sourceHash, job.reference.byteCount == row.sourceBytes,
                      let priorRevision = row.revision, job.revision == priorRevision else {
                    updateDeliveryResult(id: row.id, state: .paused,
                                         detail: "승인 당시 원본·편집 또는 분석 결과와 다릅니다. 새 출고에서 검토하세요.")
                    continue
                }
                entries.append(try checkedDelivery.receipt.entry(for: row, in: checkedDelivery.folder,
                                                                 original: job.reference.url))
                jobs[row.id] = job
            }
            guard !entries.isEmpty else {
                status = "이전과 같은 미공개 사진을 다시 승인한 뒤 이어가세요."
                return
            }
            frozenDelivery = FrozenDelivery(entries: entries, jobs: jobs, directory: checkedDelivery.folder,
                                            format: format, quality: checkedDelivery.receipt.quality,
                                            resolution: checkedDelivery.receipt.resolution, suffix: "",
                                            metadata: checkedDelivery.receipt.metadata, prior: checkedDelivery.receipt,
                                            onlyPicked: checkedDelivery.receipt.selectedOnly == true)
            for entry in entries {
                updateDeliveryResult(id: entry.id, state: .ready, detail: "같은 수정본 재승인 · 아직 저장하지 않음")
            }
            status = "같은 수정본 \(entries.count)장만 계획했습니다. 확인 후 직접 저장을 시작하세요."
        } catch {
            status = error.localizedDescription
        }
    }

    func reviewRecoveryPhoto(_ id: UUID) {
        guard !deliveryInProgress, photos.contains(where: { $0.id == id }) else { return }
        workspaceMode = .delivery
        selectPhoto(id)
        showDeliveryResults = false
    }

    private func updateDeliveryResult(id: UUID, state: DeliveryFileState, detail: String) {
        guard let i = deliveryResults.firstIndex(where: { $0.id == id }) else { return }
        deliveryResults[i].state = state
        deliveryResults[i].detail = detail
    }

    nonisolated private static func renderDelivery(job: FrozenRenderJob, pipeline: Pipeline, maxSide: Int) throws -> CGImage {
        let source = job.workingImage
        let maxFull = max(source.width, source.height)
        let target = maxSide > 0 ? min(maxSide, maxFull) : maxFull
        guard target <= MetalRenderer.maxTextureDimension else { throw DeliveryRenderIssue.texture }
        let input = target < maxFull ? Pipeline.scaled(source, maxDim: target) : source
        guard max(input.width, input.height) <= target else { throw DeliveryRenderIssue.explicitResize }
        var cache = pipeline.exportCache(from: job.cache, for: input)
        // Always own export texture residency independently of the preview.
        cache.id = UUID()
        defer {
            pipeline.evictCache(cache.id)
            pipeline.renderer.releaseTargets(largerThan: 2200)
        }
        return try pipeline.process(input, cache: cache, params: job.params, faceEnabled: job.faceEnabled)
    }

    // MARK: Rendering

    func scheduleRender() {
        guard let pipeline, let photo = activePhoto else { return }
        generation += 1
        let gen = generation
        let targetID = photo.id
        let params = buildPipelineParams(for: photo, exportMode: false)
        let stamp = (!showOriginal && !compareSplitOn && photo.isAnalyzed) ? deliveryStamp(for: photo) : nil
        if let idx = activeIndex { photos[idx].previewStamp = nil }
        let cache = photo.roiCache
        let faceOn = faceRetouchOn
        let src = photo.previewSource
        isRendering = true
        queue.async {
            let t0 = CFAbsoluteTimeGetCurrent()
            let out = try? pipeline.process(src, cache: cache, params: params, faceEnabled: faceOn)
            let dtMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            let hist = out.map { Presets.computeHistogram($0) }
            DispatchQueue.main.async {
                guard gen == self.generation else { return }
                self.isRendering = false
                self.lastRenderMs = dtMs
                if let idx = self.photos.firstIndex(where: { $0.id == targetID }) {
                    self.photos[idx].renderedPreview = out
                    self.photos[idx].previewStamp = out == nil ? nil : stamp
                }
                if let hist { self.activeHistogram = hist }
            }
        }
    }

    private func buildPipelineParams(for photo: PhotoItem, exportMode: Bool,
                                     includeFaceTone: Bool = true) -> PipelineParams {
        var p = PipelineParams()
        p.globals = photo.globals
        p.showOriginal = exportMode ? false : showOriginal
        p.split = (!exportMode && compareSplitOn) ? Float(splitPos) : 0
        p.healSpots = photo.healSpots
        p.bgImage = photo.customBgImage
        p.crop = photo.crop
        if !photo.protectionNeedsReview {
            p.protectedFaceIndices = photo.protectedFaceIndices
        }
        // Manual source regions do not depend on the current detector layout.
        p.manualProtectionRegions = photo.manualProtectionRegions
        p.identitySafe = photo.identitySafe

        let master = max(0, min(1, photo.masterStrength / 100))
        let blemishDisabled = photo.disabledSections.contains(PortraitSection.blemish.rawValue)
        let skinDisabled    = photo.disabledSections.contains(PortraitSection.skin.rawValue)
        let wrinkleDisabled = photo.disabledSections.contains(PortraitSection.wrinkle.rawValue)
        let shapeDisabled   = photo.disabledSections.contains(PortraitSection.shape.rawValue)
        let eyesDisabled    = photo.disabledSections.contains(PortraitSection.eyes.rawValue)
        let makeupDisabled  = photo.disabledSections.contains(PortraitSection.makeup.rawValue)

        // Auto pyramid blemish + optional mole removal boost
        let moleBoost = photo.removeMoles ? 55.0 : 0.0
        p.pyramidBlemish = blemishDisabled ? 0 : max(photo.pyramidBlemish, moleBoost) * master

        if faceRetouchOn {
            let blemishKeys: Set<String> = ["blemishRemove", "greaseRemove", "darkCircles", "eyeBags", "lipWrinkles", "glassesGlare"]
            let skinKeys: Set<String>    = ["skinSmooth", "skinTexture", "foggySmooth", "skinDB", "skinTone", "skinTemp", "skinGlow", "redness"]
            let wrinkleKeys: Set<String> = ["foreheadWrinkles", "nasolabial", "eyeWrinkles", "neckWrinkles", "neckRefine", "doubleChin"]
            let eyeKeys: Set<String>     = ["eyeBrighten", "eyeClarity", "eyeWhiten", "irisEnhance", "redEyeRemove", "teethWhite", "teethRefine"]
            let makeupKeys: Set<String>  = ["lipMakeup", "blush", "eyeMakeup", "lashLine", "eyebrowEnhance"]
            let rawIndexKeys: Set<String> = ["lipColor", "blushTone", "makeupBlendMode", "protectBeard"]

            p.facesRetouch = photo.facesRetouch.map { dict in
                var scaled: [String: Double] = [:]
                for (k, v) in dict {
                    if blemishDisabled && blemishKeys.contains(k) { continue }
                    if skinDisabled && skinKeys.contains(k) { continue }
                    if wrinkleDisabled && wrinkleKeys.contains(k) { continue }
                    if eyesDisabled && eyeKeys.contains(k) { continue }
                    if makeupDisabled && makeupKeys.contains(k) { continue }
                    if shapeDisabled && k == "faceStereo" { continue }
                    scaled[k] = rawIndexKeys.contains(k) ? v : (v * master)
                }
                if !blemishDisabled && photo.removeMoles {
                    scaled["blemishRemove"] = max(scaled["blemishRemove"] ?? 0, 50 * master)
                }
                return scaled
            }
            p.facesWarp = photo.facesWarp.map { dict in
                if shapeDisabled { return [:] }
                var scaled: [String: Double] = [:]
                for (k, v) in dict { scaled[k] = v * master }
                return scaled
            }
            // Propagate hairGloss to hairGlossGlobal so hair outside the face bbox
            // (crown, long hair in selfie_multiclass hair matte) receives full gloss.
            let maxHairGloss = p.facesRetouch.compactMap { $0["hairGloss"] }.max() ?? 0
            if maxHairGloss > 0 {
                p.globals["hairGlossGlobal"] = max(p.globals["hairGlossGlobal"] ?? 0, maxHairGloss)
            }
        }
        if includeFaceTone, faceToneIssue(for: photo, params: p) == nil {
            p.faceTone = photo.faceTone
        }
        return p
    }

    // MARK: Helpers

    nonisolated static func downscale(_ img: CGImage, maxDim: Int) -> CGImage {
        let w = img.width, h = img.height
        let scale = min(1.0, Double(maxDim) / Double(max(w, h)))
        if scale >= 1 { return img }
        let nw = max(1, Int(Double(w) * scale)), nh = max(1, Int(Double(h) * scale))
        let cs = ColorManagement.workingSpace(for: img)
        guard let ctx = CGContext(
            data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return img }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: nw, height: nh))
        return ctx.makeImage() ?? img
    }


}

extension Pipeline: @unchecked Sendable {}
extension FaceROICache: @unchecked Sendable {}
#endif
