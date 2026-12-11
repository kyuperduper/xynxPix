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
                Button("사진 열기…") { model.openImages() }
                    .keyboardShortcut("o", modifiers: .command)
                Button("현재 사진 내보내기…") { model.openExportSheet(batch: false) }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(model.activePhoto == nil || !model.isReady)
                Button("전체 사진 일괄 내보내기…") { model.openExportSheet(batch: true) }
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
    var id: String { rawValue }

    var uti: String {
        switch self {
        case .jpeg: return "public.jpeg"
        case .png:  return "public.png"
        case .heic: return "public.heic"
        }
    }
    var ext: String {
        switch self {
        case .jpeg: return "jpg"
        case .png:  return "png"
        case .heic: return "heic"
        }
    }
    var utType: UTType {
        switch self {
        case .jpeg: return .jpeg
        case .png:  return .png
        case .heic: return .heic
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

    static func == (lhs: EditSnapshot, rhs: EditSnapshot) -> Bool {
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
    let id = UUID()
    var url: URL?
    var fileName: String
    var sourceImage: CGImage
    var previewSource: CGImage
    var thumbnail: CGImage
    var renderedPreview: CGImage?
    var stats: ImageToneStats

    var roiCache = FaceROICache()
    var isAnalyzed = false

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

    // Per-photo linear history (index 0 = initial state)
    var history: [EditSnapshot] = []
    var historyIndex: Int = 0

    var faceCount: Int { roiCache.faces.count }
    var hasSegmentation: Bool { roiCache.segmentation != nil }
    var hasFaceParsing: Bool { roiCache.hasFaceParsing }
    var hasBodySkin: Bool { !(roiCache.segmentation?.bodySkin.isEmpty ?? true) }
    var isEdited: Bool {
        !globals.values.allSatisfy({ $0 == 0 }) ||
        !healSpots.isEmpty || pyramidBlemish > 0 || removeMoles || !crop.isIdentity ||
        facesRetouch.contains(where: { dict in dict.contains(where: { $0.key != "skinTexture" && $0.value != 0 }) }) ||
        facesWarp.contains(where: { dict in dict.values.contains(where: { $0 != 0 }) })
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
    @Published var faceRetouchOn = true
    @Published var showFaceOverlay = false
    @Published var healRadius: Double = 0.018

    // Library / Filmstrip filter & sort
    @Published var photoFilter: PhotoFilter = .all
    @Published var photoSort: PhotoSort = .added
    @Published var copiedRecipe: AdjustmentRecipe? = nil

    // Presets
    @Published var presetTab: Int = 0             // 0 = 추천, 1 = 내 프리셋
    @Published var presetSearch: String = ""
    @Published var customPresets: [StudioPreset] = []
    @Published var showSavePresetSheet = false
    @Published var newPresetName = ""

    // Export options sheet
    @Published var showExportSheet = false
    @Published var exportIsBatch = false
    @Published var exportFormat: ExportFormat = .jpeg
    @Published var exportQuality: Double = 0.94
    @Published var exportResize: ExportResize = .original
    @Published var exportSuffix: String = "_xynxpix"

    #if canImport(ORTShim)
    private let onnxDetector: OnnxDetector?
    #endif
    private let queue = DispatchQueue(label: "pro.xynxpix.render", qos: .userInitiated)
    private var generation = 0
    private let pipeline: Pipeline?

    init() {
        pipeline = try? Pipeline()
        #if canImport(ORTShim)
        onnxDetector = try? OnnxDetector()
        #endif
        customPresets = Presets.loadCustomPresets()
        if pipeline == nil {
            isReady = false
            status = "Metal 초기화 실패 — 이 기기에서 렌더할 수 없습니다"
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
        }
        switch photoSort {
        case .added:  return base
        case .rating: return base.sorted { $0.rating > $1.rating }
        case .name:   return base.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        }
    }

    func removePhoto(_ id: UUID) {
        guard let idx = photos.firstIndex(where: { $0.id == id }) else { return }
        let removed = photos.remove(at: idx)
        pipeline?.evictCache(removed.roiCache.id)
        if activePhotoID == id {
            if photos.isEmpty {
                activePhotoID = nil
                activeHistogram = .empty
                lastRenderMs = 0
                status = "사진을 열거나 창에 드래그해 시작하세요"
            } else {
                let nextIdx = min(idx, photos.count - 1)
                activePhotoID = photos[nextIdx].id
                updateStatus(for: photos[nextIdx])
                if photos[nextIdx].renderedPreview == nil { scheduleRender() }
            }
        }
    }

    func selectPhoto(_ id: UUID) {
        guard activePhotoID != id else { return }
        activePhotoID = id
        resetZoom()
        if let p = activePhoto {
            updateStatus(for: p)
            if p.renderedPreview == nil { scheduleRender() }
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

    private func makeSnapshot(for p: PhotoItem, label: String) -> EditSnapshot {
        EditSnapshot(
            label: label, globals: p.globals, facesRetouch: p.facesRetouch,
            facesWarp: p.facesWarp, healSpots: p.healSpots,
            pyramidBlemish: p.pyramidBlemish, removeMoles: p.removeMoles,
            masterStrength: p.masterStrength, disabledSections: p.disabledSections,
            crop: p.crop)
    }

    func pushHistory(_ label: String = "조정") {
        guard let idx = activeIndex else { return }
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
        photos[idx].globals = s.globals
        photos[idx].facesRetouch = s.facesRetouch.isEmpty ? [["skinTexture": 55]] : s.facesRetouch
        photos[idx].facesWarp = s.facesWarp.isEmpty ? [[:]] : s.facesWarp
        photos[idx].healSpots = s.healSpots
        photos[idx].pyramidBlemish = s.pyramidBlemish
        photos[idx].removeMoles = s.removeMoles
        photos[idx].masterStrength = s.masterStrength
        photos[idx].disabledSections = s.disabledSections
        photos[idx].crop = s.crop
        photos[idx].selectedFaceIndex = min(photos[idx].selectedFaceIndex, max(0, photos[idx].facesRetouch.count - 1))
        scheduleRender()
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
                self.scheduleRender()
            })
    }

    var masterStrengthBinding: Binding<Double> {
        Binding(
            get: { self.activePhoto?.masterStrength ?? 100 },
            set: { val in
                guard let idx = self.activeIndex else { return }
                self.photos[idx].masterStrength = val
                self.scheduleRender()
            })
    }

    var pyramidBlemishBinding: Binding<Double> {
        Binding(
            get: { self.activePhoto?.pyramidBlemish ?? 0 },
            set: { val in
                guard let idx = self.activeIndex else { return }
                self.photos[idx].pyramidBlemish = val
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
    }

    func toggleFlag() {
        guard let idx = activeIndex else { return }
        photos[idx].flagged.toggle()
    }

    func resetAll() {
        guard let idx = activeIndex else { return }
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
        var addedIDs: [UUID] = []
        for url in urls {
            guard let img = Presets.loadOrientedImage(url: url) else { continue }
            let prev = Self.downscale(img, maxDim: 1600)
            let thumb = Self.downscale(img, maxDim: 160)
            let stats = Presets.analyzeStats(thumb)
            var item = PhotoItem(
                url: url, fileName: url.lastPathComponent,
                sourceImage: img, previewSource: prev, thumbnail: thumb,
                renderedPreview: nil, stats: stats)
            item.history = [makeSnapshot(for: item, label: "원본")]
            item.historyIndex = 0
            photos.append(item)
            addedIDs.append(item.id)
        }
        guard let firstNew = addedIDs.first else { return }
        activePhotoID = firstNew
        resetZoom()
        for id in addedIDs { analyzePhoto(id: id) }
    }

    private func analyzePhoto(id: UUID) {
        guard let pipeline, let idx = photos.firstIndex(where: { $0.id == id }) else { return }
        let src = photos[idx].previewSource
        let fileName = photos[idx].fileName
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
            let builtCache = (try? pipeline.prepareCache(src, detector: detector, detectorName: name))
                ?? FaceROICache(detectorName: name)
            DispatchQueue.main.async {
                guard let curIdx = self.photos.firstIndex(where: { $0.id == id }) else { return }
                self.photos[curIdx].roiCache = builtCache
                self.photos[curIdx].isAnalyzed = true
                let count = max(1, builtCache.faces.count)
                if self.photos[curIdx].facesRetouch.count < count {
                    let base = self.photos[curIdx].facesRetouch.first ?? ["skinTexture": 55]
                    self.photos[curIdx].facesRetouch = Array(repeating: base, count: count)
                }
                if self.photos[curIdx].facesWarp.count < count {
                    let base = self.photos[curIdx].facesWarp.first ?? [:]
                    self.photos[curIdx].facesWarp = Array(repeating: base, count: count)
                }
                if self.photos[curIdx].history.isEmpty {
                    self.photos[curIdx].history = [self.makeSnapshot(for: self.photos[curIdx], label: "원본")]
                    self.photos[curIdx].historyIndex = 0
                }
                if self.activePhotoID == id {
                    self.updateStatus(for: self.photos[curIdx])
                    self.scheduleRender()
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

    func openExportSheet(batch: Bool) {
        exportIsBatch = batch
        showExportSheet = true
    }

    func executeExport() {
        if exportIsBatch { exportAll() } else { export() }
    }

    func export() {
        guard let pipeline, let photo = activePhoto else { return }
        let fmt = exportFormat
        let quality = exportQuality
        let resizeDim = exportResize.rawValue
        let suffix = exportSuffix

        let panel = NSSavePanel()
        panel.allowedContentTypes = [fmt.utType]
        let baseName = (photo.fileName as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(baseName)\(suffix).\(fmt.ext)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let params = buildPipelineParams(for: photo, exportMode: true)
        let cache = photo.roiCache
        let faceOn = faceRetouchOn
        let full = photo.sourceImage
        status = "원본 해상도 내보내는 중…"
        queue.async {
            guard var out = try? pipeline.process(full, cache: cache, params: params, faceEnabled: faceOn) else {
                DispatchQueue.main.async { self.status = "내보내기 렌더 실패" }
                return
            }
            if resizeDim > 0 { out = Self.downscale(out, maxDim: resizeDim) }
            let ok = Self.write(out, to: url, type: fmt.uti, quality: quality)
            DispatchQueue.main.async {
                self.status = ok ? "내보내기 완료 · \(url.lastPathComponent)" : "저장 실패"
            }
        }
    }

    func exportAll() {
        guard let pipeline, !photos.isEmpty else { return }
        let fmt = exportFormat
        let quality = exportQuality
        let resizeDim = exportResize.rawValue
        let suffix = exportSuffix
        let targets = filteredPhotos.isEmpty ? photos : filteredPhotos

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "이 폴더에 \(targets.count)장 내보내기"
        guard panel.runModal() == .OK, let dirURL = panel.url else { return }
        let jobs = targets.map { photo in
            (
                fileName: photo.fileName,
                image: photo.sourceImage,
                cache: photo.roiCache,
                params: buildPipelineParams(for: photo, exportMode: true)
            )
        }
        let faceOn = faceRetouchOn
        status = "\(jobs.count)장 일괄 내보내는 중…"
        queue.async {
            var saved = 0
            for (i, job) in jobs.enumerated() {
                if var out = try? pipeline.process(job.image, cache: job.cache, params: job.params, faceEnabled: faceOn) {
                    if resizeDim > 0 { out = Self.downscale(out, maxDim: resizeDim) }
                    let base = (job.fileName as NSString).deletingPathExtension
                    let dst = dirURL.appendingPathComponent("\(base)\(suffix).\(fmt.ext)")
                    if Self.write(out, to: dst, type: fmt.uti, quality: quality) { saved += 1 }
                }
                let done = i + 1
                DispatchQueue.main.async {
                    self.status = "일괄 내보내기 \(done)/\(jobs.count)…"
                }
            }
            DispatchQueue.main.async {
                self.status = "일괄 내보내기 완료 · \(saved)/\(jobs.count)장 저장됨 (\(fmt.rawValue))"
            }
        }
    }

    // MARK: Rendering

    func scheduleRender() {
        guard let pipeline, let photo = activePhoto else { return }
        generation += 1
        let gen = generation
        let targetID = photo.id
        let params = buildPipelineParams(for: photo, exportMode: false)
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
                if let out, let idx = self.photos.firstIndex(where: { $0.id == targetID }) {
                    self.photos[idx].renderedPreview = out
                }
                if let hist { self.activeHistogram = hist }
            }
        }
    }

    private func buildPipelineParams(for photo: PhotoItem, exportMode: Bool) -> PipelineParams {
        var p = PipelineParams()
        p.globals = photo.globals
        p.showOriginal = exportMode ? false : showOriginal
        p.split = (!exportMode && compareSplitOn) ? Float(splitPos) : 0
        p.healSpots = photo.healSpots
        p.bgImage = photo.customBgImage
        p.crop = photo.crop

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
        return p
    }

    // MARK: Helpers

    nonisolated static func downscale(_ img: CGImage, maxDim: Int) -> CGImage {
        let w = img.width, h = img.height
        let scale = min(1.0, Double(maxDim) / Double(max(w, h)))
        if scale >= 1 { return img }
        let nw = max(1, Int(Double(w) * scale)), nh = max(1, Int(Double(h) * scale))
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return img }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: nw, height: nh))
        return ctx.makeImage() ?? img
    }

    nonisolated static func write(_ img: CGImage, to url: URL, type: String, quality: Double = 0.94) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL, type as CFString, 1, nil) else { return false }
        let opts: CFDictionary? = (type == "public.png")
            ? nil
            : ([kCGImageDestinationLossyCompressionQuality: max(0.5, min(1.0, quality))] as CFDictionary)
        CGImageDestinationAddImage(dest, img, opts)
        return CGImageDestinationFinalize(dest)
    }
}

extension Pipeline: @unchecked Sendable {}
extension FaceROICache: @unchecked Sendable {}
#endif
