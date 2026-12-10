// macOS SwiftUI front-end for the multi-pass XynxPixPro pipeline.
//
// Features:
//   - Single SwiftPM executable (`main.swift` launches GUI when no subcommand is given)
//   - FaceROICache computed once per loaded photo (fast slider drags + export reuse)
//   - Multi-face per-person controls (up to 6 faces)
//   - Manual spot-healing clicks + auto pyramid PatchMatch blemish removal
//   - Undo / Redo snapshot history
//   - Optional BiSeNet FaceParsing & MODNet Matting via OnnxDetector (Vision fallback)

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
                .frame(minWidth: 980, minHeight: 620)
        }
        .defaultSize(width: 1260, height: 800)
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button("실행 취소") { model.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!model.canUndo)
                Button("다시 실행") { model.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.canRedo)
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

// MARK: - Edit Snapshot (Undo / Redo)

struct EditSnapshot: Equatable {
    var globals: [String: Double]
    var facesRetouch: [[String: Double]]
    var facesWarp: [[String: Double]]
    var healSpots: [HealSpot]
    var pyramidBlemish: Double
}

// MARK: - Model

@MainActor
final class AppModel: ObservableObject {
    @Published var sourceImage: CGImage?        // full-res, used for export
    @Published var preview: CGImage?            // rendered (downscaled) preview
    @Published var status = "이미지를 열어 시작하세요"
    @Published var fileName = ""
    @Published var isRendering = false
    @Published var isReady = true

    // render & tool switches
    @Published var showOriginal = false
    @Published var split: Double = 0
    @Published var faceRetouchOn = true
    @Published var healMode = false
    @Published var healRadius: Double = 0.018
    @Published var pyramidBlemish: Double = 0

    // parameter state (multi-face up to 6)
    @Published var globals: [String: Double] = [:]
    @Published var facesRetouch: [[String: Double]] = [[:]]
    @Published var facesWarp: [[String: Double]] = [[:]]
    @Published var selectedFaceIndex: Int = 0
    @Published var healSpots: [HealSpot] = []

    // undo/redo history
    private var undoStack: [EditSnapshot] = []
    private var redoStack: [EditSnapshot] = []
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    // cached analysis for the loaded photo (FaceROICache reused across renders & export)
    @Published var faceCount = 0
    @Published var hasSegmentation = false
    @Published var hasFaceParsing = false
    @Published var hasBodySkin = false
    @Published var detectorLabel = ""
    private var roiCache = FaceROICache()

    #if canImport(ORTShim)
    private let onnxDetector: OnnxDetector?
    #endif

    private var previewSource: CGImage?
    private let queue = DispatchQueue(label: "pro.xynxpix.render", qos: .userInitiated)
    private var generation = 0
    private let pipeline: Pipeline?

    init() {
        pipeline = try? Pipeline()
        #if canImport(ORTShim)
        onnxDetector = try? OnnxDetector()
        #endif
        if pipeline == nil {
            isReady = false
            status = "Metal 초기화 실패 — 이 기기에서 렌더할 수 없습니다"
        }
    }

    // MARK: History helpers

    private func currentSnapshot() -> EditSnapshot {
        EditSnapshot(globals: globals, facesRetouch: facesRetouch, facesWarp: facesWarp,
                     healSpots: healSpots, pyramidBlemish: pyramidBlemish)
    }

    func commitHistoryCheckpoint() {
        let snap = currentSnapshot()
        if undoStack.last != snap {
            undoStack.append(snap)
            if undoStack.count > 40 { undoStack.removeFirst() }
            redoStack.removeAll()
        }
    }

    private func applySnapshot(_ s: EditSnapshot) {
        globals = s.globals
        facesRetouch = s.facesRetouch.isEmpty ? [[:]] : s.facesRetouch
        facesWarp = s.facesWarp.isEmpty ? [[:]] : s.facesWarp
        healSpots = s.healSpots
        pyramidBlemish = s.pyramidBlemish
        selectedFaceIndex = min(selectedFaceIndex, max(0, facesRetouch.count - 1))
        scheduleRender()
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(currentSnapshot())
        applySnapshot(prev)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(currentSnapshot())
        applySnapshot(next)
    }

    // MARK: Multi-face helpers

    private func ensureFaceSlot(_ idx: Int) {
        while facesRetouch.count <= idx { facesRetouch.append([:]) }
        while facesWarp.count <= idx { facesWarp.append([:]) }
    }

    // MARK: Bindings that re-render on change

    func grade(_ key: String) -> Binding<Double> {
        Binding(get: { self.globals[key] ?? 0 },
                set: { self.globals[key] = $0; self.scheduleRender() })
    }
    func retouch(_ key: String) -> Binding<Double> {
        Binding(get: {
            let i = self.selectedFaceIndex
            return i < self.facesRetouch.count ? (self.facesRetouch[i][key] ?? 0) : 0
        }, set: { val in
            let i = self.selectedFaceIndex
            self.ensureFaceSlot(i)
            self.facesRetouch[i][key] = val
            self.scheduleRender()
        })
    }
    func warp(_ key: String) -> Binding<Double> {
        Binding(get: {
            let i = self.selectedFaceIndex
            return i < self.facesWarp.count ? (self.facesWarp[i][key] ?? 0) : 0
        }, set: { val in
            let i = self.selectedFaceIndex
            self.ensureFaceSlot(i)
            self.facesWarp[i][key] = val
            self.scheduleRender()
        })
    }
    var pyramidBlemishBinding: Binding<Double> {
        Binding(get: { self.pyramidBlemish },
                set: { self.pyramidBlemish = $0; self.scheduleRender() })
    }
    var faceOn: Binding<Bool> {
        Binding(get: { self.faceRetouchOn },
                set: { self.faceRetouchOn = $0; self.scheduleRender() })
    }
    var original: Binding<Bool> {
        Binding(get: { self.showOriginal },
                set: { self.showOriginal = $0; self.scheduleRender() })
    }
    var splitBinding: Binding<Double> {
        Binding(get: { self.split },
                set: { self.split = $0; self.scheduleRender() })
    }

    // MARK: Manual Spot Healing (PyramidInpainter)

    func addHealSpot(nx: Double, ny: Double) {
        guard sourceImage != nil else { return }
        commitHistoryCheckpoint()
        healSpots.append(HealSpot(x: min(1, max(0, nx)), y: min(1, max(0, ny)), radius: healRadius))
        scheduleRender()
    }

    func undoLastSpot() {
        guard !healSpots.isEmpty else { return }
        commitHistoryCheckpoint()
        healSpots.removeLast()
        scheduleRender()
    }

    func clearSpots() {
        guard !healSpots.isEmpty else { return }
        commitHistoryCheckpoint()
        healSpots.removeAll()
        scheduleRender()
    }

    // MARK: File I/O

    func openImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic, .image]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }
        sourceImage = img
        previewSource = Self.downscale(img, maxDim: 1600)
        fileName = url.lastPathComponent
        status = "\(img.width)×\(img.height)  ·  \(url.lastPathComponent)  ·  분석 중…"
        roiCache = FaceROICache()
        faceCount = 0; hasSegmentation = false; hasFaceParsing = false; hasBodySkin = false
        selectedFaceIndex = 0
        healSpots.removeAll(); undoStack.removeAll(); redoStack.removeAll()
        facesRetouch = [[:]]; facesWarp = [[:]]
        detectThenRender()
    }

    /// Build FaceROICache once for the loaded photo off the main thread, then render.
    private func detectThenRender() {
        guard let pipeline, let src = previewSource else { return }
        isRendering = true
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
                self.roiCache = builtCache
                self.faceCount = builtCache.faces.count
                self.hasSegmentation = (builtCache.segmentation != nil)
                self.hasFaceParsing = builtCache.hasFaceParsing
                self.hasBodySkin = !(builtCache.segmentation?.bodySkin.isEmpty ?? true)
                self.detectorLabel = builtCache.detectorName
                let count = max(1, builtCache.faces.count)
                self.facesRetouch = Array(repeating: [:], count: count)
                self.facesWarp = Array(repeating: [:], count: count)
                self.selectedFaceIndex = 0

                var parts = [self.fileName, "얼굴 \(builtCache.faces.count)개",
                             builtCache.segmentation != nil ? "배경 분리 ✓" : "배경 분리 없음"]
                if builtCache.hasFaceParsing { parts.append("FaceParsing ✓") }
                self.status = parts.filter { !$0.isEmpty }.joined(separator: "  ·  ")
                self.scheduleRender()
            }
        }
    }

    func export() {
        guard let pipeline, let full = sourceImage else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.nameFieldStringValue = "xynxpix-export.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let params = currentParams()
        let cache = self.roiCache
        let faceEnabled = self.faceRetouchOn
        status = "내보내는 중…"
        queue.async {
            guard let out = try? pipeline.process(full, cache: cache, params: params, faceEnabled: faceEnabled) else {
                DispatchQueue.main.async { self.status = "렌더 실패" }
                return
            }
            let ext = url.pathExtension.lowercased()
            let type = (ext == "jpg" || ext == "jpeg") ? "public.jpeg" : "public.png"
            let ok = Self.write(out, to: url, type: type)
            DispatchQueue.main.async {
                self.status = ok ? "저장됨 · \(url.lastPathComponent)" : "저장 실패"
            }
        }
    }

    func reset() {
        commitHistoryCheckpoint()
        globals.removeAll()
        let count = max(1, faceCount)
        facesRetouch = Array(repeating: [:], count: count)
        facesWarp = Array(repeating: [:], count: count)
        healSpots.removeAll()
        pyramidBlemish = 0
        split = 0; showOriginal = false
        scheduleRender()
    }

    // MARK: Rendering

    func scheduleRender() {
        guard let pipeline, let src = previewSource else { return }
        generation += 1
        let gen = generation
        let params = currentParams()
        let cache = self.roiCache
        let faceEnabled = self.faceRetouchOn
        isRendering = true
        queue.async {
            let out = try? pipeline.process(src, cache: cache, params: params, faceEnabled: faceEnabled)
            DispatchQueue.main.async {
                guard gen == self.generation else { return }   // drop stale frames
                self.isRendering = false
                if let out { self.preview = out }
            }
        }
    }

    private func currentParams() -> PipelineParams {
        var p = PipelineParams()
        p.globals = globals
        p.showOriginal = showOriginal
        p.split = Float(split / 100)
        p.healSpots = healSpots
        p.pyramidBlemish = pyramidBlemish
        if faceRetouchOn {
            p.facesWarp = facesWarp
            p.facesRetouch = facesRetouch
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

    nonisolated static func write(_ img: CGImage, to url: URL, type: String) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL, type as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest)
    }
}

extension Pipeline: @unchecked Sendable {}
extension FaceROICache: @unchecked Sendable {}
#endif
