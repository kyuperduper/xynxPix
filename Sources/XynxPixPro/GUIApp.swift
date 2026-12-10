// macOS SwiftUI front-end for the equivalent-reimplementation pipeline.
//
// Single SwiftPM executable: `main.swift` launches this App when run with no
// CLI subcommand (or `gui`), so `swift build` / `swift run` still produce the
// CLI too. The window drives Pipeline.process: open a photo, adjust the web-UI
// grade/face sliders, see a live preview, export full-resolution.
//
// Detection: NullDetector by default (global grade / background / studio light
// apply with no face). The "얼굴(데모)" toggle injects SyntheticDetector so the
// mask + face-retouch path is exercised; a real MediaPipe/Vision detector is
// the next integration (MediaPipeDetector is already guarded in the core).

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
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1180, height: 760)
    }
}

/// A bare SwiftPM executable can launch as an accessory; force a normal,
/// foreground, Dock-visible app and activate it.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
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

    // render switches
    @Published var showOriginal = false
    @Published var split: Double = 0
    @Published var faceRetouchOn = true

    // parameter dictionaries (web-UI keys)
    @Published var globals: [String: Double] = [:]
    @Published var faceRetouch: [String: Double] = [:]
    @Published var faceWarp: [String: Double] = [:]

    // cached detection for the loaded photo (normalized → reused for export)
    @Published var faceCount = 0
    @Published var hasSegmentation = false
    private var detFaces: [DetectedFace] = []
    private var detSeg: SegmentationMask?
    #if canImport(ORTShim)
    // MediaPipe-over-ONNX detector (478 mesh + multiclass seg). Loaded once and
    // reused across photos; falls back to Vision if the models fail to load.
    private lazy var onnxDetector: OnnxDetector? = try? OnnxDetector()
    #endif
    private var detectorName = "Vision"

    private var previewSource: CGImage?         // downscaled source for live render
    private let queue = DispatchQueue(label: "pro.xynxpix.render", qos: .userInitiated)
    private var generation = 0
    private let pipeline: Pipeline?

    init() {
        pipeline = try? Pipeline()
        if pipeline == nil {
            isReady = false
            status = "Metal 초기화 실패 — 이 기기에서 렌더할 수 없습니다"
        }
    }

    // MARK: Bindings that re-render on change

    func grade(_ key: String) -> Binding<Double> {
        Binding(get: { self.globals[key] ?? 0 },
                set: { self.globals[key] = $0; self.scheduleRender() })
    }
    func retouch(_ key: String) -> Binding<Double> {
        Binding(get: { self.faceRetouch[key] ?? 0 },
                set: { self.faceRetouch[key] = $0; self.scheduleRender() })
    }
    var faceOn: Binding<Bool> {
        Binding(get: { self.faceRetouchOn }, set: { self.faceRetouchOn = $0; self.scheduleRender() })
    }
    var original: Binding<Bool> {
        Binding(get: { self.showOriginal }, set: { self.showOriginal = $0; self.scheduleRender() })
    }
    var splitBinding: Binding<Double> {
        Binding(get: { self.split }, set: { self.split = $0; self.scheduleRender() })
    }
    func warp(_ key: String) -> Binding<Double> {
        Binding(get: { self.faceWarp[key] ?? 0 },
                set: { self.faceWarp[key] = $0; self.scheduleRender() })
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
        detFaces = []; detSeg = nil; faceCount = 0; hasSegmentation = false
        detectThenRender()
    }

    /// Detect faces + person segmentation once for the loaded photo (Vision runs
    /// off the main thread), cache the result, then render.
    private func detectThenRender() {
        guard let src = previewSource else { return }
        isRendering = true
        queue.async {
            var faces: [DetectedFace] = []
            var seg: SegmentationMask?
            var name = "none"
            #if canImport(ORTShim)
            if let onnx = self.onnxDetector {
                faces = (try? onnx.detectFaces(src)) ?? []
                seg = (try? onnx.segment(src)) ?? nil
                name = "MediaPipe(ONNX)"
            }
            #endif
            #if canImport(Vision)
            if name == "none" {
                let det = VisionDetector()
                faces = (try? det.detectFaces(src)) ?? []
                seg = (try? det.segment(src)) ?? nil
                name = "Vision"
            }
            #endif
            DispatchQueue.main.async {
                self.detFaces = faces
                self.detSeg = seg
                self.detectorName = name
                self.faceCount = faces.count
                self.hasSegmentation = (seg != nil)
                let parts = [self.fileName,
                             "얼굴 \(faces.count)개",
                             seg != nil ? "배경 분리 ✓" : "배경 분리 없음"]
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
        let detector = PrecomputedDetector(faces: faceRetouchOn ? detFaces : [], seg: detSeg)
        status = "내보내는 중…"
        queue.async {
            guard let out = try? pipeline.process(full, detector: detector, params: params) else {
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
        globals.removeAll(); faceRetouch.removeAll(); faceWarp.removeAll()
        split = 0; showOriginal = false
        scheduleRender()
    }

    // MARK: Rendering

    func scheduleRender() {
        guard let pipeline, let src = previewSource else { return }
        generation += 1
        let gen = generation
        let params = currentParams()
        let detector = PrecomputedDetector(faces: faceRetouchOn ? detFaces : [], seg: detSeg)
        isRendering = true
        queue.async {
            let out = try? pipeline.process(src, detector: detector, params: params)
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
        if faceRetouchOn {
            p.facesWarp = [faceWarp]
            p.facesRetouch = [faceRetouch]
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

// All renders are serialized on AppModel.queue, so the single Pipeline/renderer
// is never touched concurrently; the capture across that queue is safe.
extension Pipeline: @unchecked Sendable {}
#endif
