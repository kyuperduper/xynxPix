// Detection abstraction: the seam between MediaPipe Tasks and the XynxPix
// retouch/warp core. These types and helpers are pure (no MediaPipe import),
// so they compile in the macOS CLI package and are unit-testable. The real
// MediaPipe-backed detector lives in MediaPipeDetector.swift, compiled only
// where the MediaPipeTasksVision module is linked (the iOS/macOS app target).
//
// Contract mirrors the web branch (web/js/face/{detector,pose,segmenter}.js)
// so native and browser produce the same inputs for Retouch/Warp.
// License boundary: MediaPipe open models are reused as-is; no Evoto binary.

import Foundation
import CoreGraphics

// MARK: - Config (matches the web detectors)

enum DetectConfig {
    static let maxFaces = 32
    static let faceMinLandmarks = 400       // drop partial faces (<400 of 478)
    static let faceMaxSide = 1100
    static let poseMaxSide = 1100
    static let poseLandmarkCount = 33
    static let poseMinDetectionConfidence = 0.4
    static let poseMinPresenceConfidence = 0.4
    static let poseMinTrackingConfidence = 0.4
    static let segMaxSide = 768
}

// MARK: - Result types

/// One detected face: normalized Face Mesh landmarks (+ per-point z).
struct DetectedFace {
    var landmarks: [LMPoint]   // x, y normalized (0..1)
    var z: [Double]            // per-landmark depth (optional use)
    var bboxArea: Double
}

/// selfie_multiclass_256x256 class order.
enum SegClass: Int {
    case background = 0, hair = 1, bodySkin = 2, faceSkin = 3, clothes = 4, others = 5
}

/// Per-pixel 0..1 coverage masks (person = 1 − background).
struct SegmentationMask {
    var width: Int
    var height: Int
    var person: [Float]
    var hair: [Float]
    var clothes: [Float]
    var bodySkin: [Float] = []
    var faceSkin: [Float] = []

    /// Nearest-neighbour sample of a plane at normalized (u, v).
    func sample(_ plane: [Float], u: Double, v: Double) -> Float {
        guard width > 0, height > 0, !plane.isEmpty else { return 0 }
        let xi = min(width - 1, max(0, Int(u * Double(width))))
        let yi = min(height - 1, max(0, Int(v * Double(height))))
        let idx = yi * width + xi
        return idx >= 0 && idx < plane.count ? plane[idx] : 0
    }
}

/// CelebAMask-HQ 19-class pixel-accurate face parsing mask for one face ROI.
/// ROI is a normalized box in full-image coordinates (x0..x1, y0..y1).
struct FaceParsingMask {
    enum ClassID: UInt8 {
        case background = 0, skin = 1, lBrow = 2, rBrow = 3
        case lEye = 4, rEye = 5, glasses = 6, lEar = 7, rEar = 8
        case earRing = 9, nose = 10, mouth = 11, uLip = 12, lLip = 13
        case neck = 14, necklace = 15, cloth = 16, hair = 17, hat = 18
    }

    var faceIndex: Int
    var x0: Double, y0: Double, x1: Double, y1: Double
    var size: Int
    var classes: [UInt8]   // size × size, row-major top-left

    func classAt(u: Double, v: Double) -> UInt8 {
        guard size > 0, classes.count >= size * size,
              u >= x0, u <= x1, v >= y0, v <= y1 else { return 0 }
        let lu = (u - x0) / max(1e-6, x1 - x0)
        let lv = (v - y0) / max(1e-6, y1 - y0)
        let xi = min(size - 1, max(0, Int(lu * Double(size))))
        let yi = min(size - 1, max(0, Int(lv * Double(size))))
        return classes[yi * size + xi]
    }
}

/// Cached per-photo analysis shared across live preview slider drags and full-res export.
struct FaceROICache {
    var id: UUID = UUID()
    var faces: [DetectedFace] = []
    var segmentation: SegmentationMask? = nil
    var parsings: [FaceParsingMask] = []
    var maskBitmaps: MaskBitmaps? = nil
    var detectorName: String = "none"
    var hasFaceParsing: Bool { !parsings.isEmpty }

    /// Normalized (0..1) bounding box for each detected face (largest first).
    func faceBounds() -> [CGRect] {
        faces.map { face in
            let bb = Warp.bbox(face.landmarks)
            let padX = bb.w * 0.10
            let padY = bb.h * 0.12
            let x0 = max(0, bb.x0 - padX)
            let y0 = max(0, bb.y0 - padY * 1.35)
            let x1 = min(1, bb.x1 + padX)
            let y1 = min(1, bb.y1 + padY * 0.75)
            return CGRect(x: x0, y: y0, width: max(0.01, x1 - x0), height: max(0.01, y1 - y0))
        }
    }
}

/// Whole-body pose: 33 normalized landmarks (empty / present=false when none).
struct PoseResult {
    var landmarks: [LMPoint]
    var visibility: [Double]
    var present: Bool
}

/// Everything one still image yields.
struct DetectionResult {
    var faces: [DetectedFace]          // largest bbox first
    var pose: PoseResult?
    var segmentation: SegmentationMask?
}

// MARK: - Detector protocol

/// Implemented by MediaPipeDetector (app target) or a mock (tests).
protocol PortraitDetecting {
    func detectFaces(_ image: CGImage) throws -> [DetectedFace]
    func detectPose(_ image: CGImage) throws -> PoseResult?
    func segment(_ image: CGImage) throws -> SegmentationMask?
    func parseFaces(_ image: CGImage, faces: [DetectedFace]) throws -> [FaceParsingMask]
}

extension PortraitDetecting {
    func parseFaces(_ image: CGImage, faces: [DetectedFace]) throws -> [FaceParsingMask] { [] }

    /// Convenience: run all three and assemble a DetectionResult.
    func detectAll(_ image: CGImage) throws -> DetectionResult {
        DetectionResult(
            faces: try detectFaces(image),
            pose: try detectPose(image),
            segmentation: try segment(image)
        )
    }
}

// MARK: - Pure helpers

enum Detection {
    /// Bounding-box area of a landmark set in normalized units.
    static func bboxArea(_ pts: [LMPoint]) -> Double {
        guard !pts.isEmpty else { return 0 }
        var x0 = 1.0, y0 = 1.0, x1 = 0.0, y1 = 0.0
        for p in pts {
            if p.x < x0 { x0 = p.x }
            if p.y < y0 { y0 = p.y }
            if p.x > x1 { x1 = p.x }
            if p.y > y1 { y1 = p.y }
        }
        return max(0, x1 - x0) * max(0, y1 - y0)
    }

    /// Sort faces by bbox area, largest first (matches sortFacesByArea).
    static func sortedByArea(_ faces: [DetectedFace]) -> [DetectedFace] {
        faces.sorted { $0.bboxArea > $1.bboxArea }
    }

    /// Extract the `[[LMPoint]]` that Warp.buildWarpSplats consumes.
    static func facesForWarp(_ faces: [DetectedFace]) -> [[LMPoint]] {
        faces.map { $0.landmarks }
    }

    /// Build a DetectedFace from raw (x, y, z) landmark triples, dropping faces
    /// with fewer than `faceMinLandmarks` points (partial detections).
    static func makeFace(_ raw: [(x: Double, y: Double, z: Double)]) -> DetectedFace? {
        guard raw.count >= DetectConfig.faceMinLandmarks else { return nil }
        let pts = raw.map { LMPoint($0.x, $0.y) }
        return DetectedFace(landmarks: pts, z: raw.map { $0.z }, bboxArea: bboxArea(pts))
    }

    /// Aspect-preserving fit: the target size whose long side is `maxSide`
    /// (never upscales). Used before detection to match the web `maxSide` caps.
    static func fitSize(width: Int, height: Int, maxSide: Int) -> (w: Int, h: Int, scale: Double) {
        let longSide = max(width, height)
        guard longSide > 0 else { return (width, height, 1) }
        let scale = min(1.0, Double(maxSide) / Double(longSide))
        return (max(1, Int((Double(width) * scale).rounded())),
                max(1, Int((Double(height) * scale).rounded())),
                scale)
    }
}

/// A no-op detector for pipeline wiring and tests (no model needed).
struct NullDetector: PortraitDetecting {
    func detectFaces(_ image: CGImage) throws -> [DetectedFace] { [] }
    func detectPose(_ image: CGImage) throws -> PoseResult? { nil }
    func segment(_ image: CGImage) throws -> SegmentationMask? { nil }
}

/// Returns detection results computed earlier (ignores the image). Lets the GUI
/// detect once per loaded photo and reuse it across every slider render, and —
/// because landmarks/segmentation are normalized — reuse preview-scale results
/// for the full-resolution export too.
struct PrecomputedDetector: PortraitDetecting {
    var faces: [DetectedFace] = []
    var seg: SegmentationMask?
    var parsings: [FaceParsingMask] = []
    func detectFaces(_ image: CGImage) throws -> [DetectedFace] { faces }
    func detectPose(_ image: CGImage) throws -> PoseResult? { nil }
    func segment(_ image: CGImage) throws -> SegmentationMask? { seg }
    func parseFaces(_ image: CGImage, faces: [DetectedFace]) throws -> [FaceParsingMask] { parsings }
}
