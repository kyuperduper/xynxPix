// Real MediaPipe Tasks Vision implementation of PortraitDetecting.
//
// This file is compiled ONLY where the MediaPipeTasksVision module is linked
// (the iOS/macOS app target that adds the SPM product from
// github.com/google-ai-edge/mediapipe, or the CocoaPods `MediaPipeTasksVision`
// pod). The plain `swift build` of the XynxPixPro CLI package skips it via the
// canImport guard and still builds. See XYNXPIXPRO.md for wiring.
//
// Models: the same open MediaPipe bundles the web branch uses
// (web/vendor/models/{face_landmarker.task, pose_landmarker_lite.task,
// selfie_multiclass_256x256.tflite}). Pass their on-disk paths to init.
// UIKit is used to bridge CGImage → MPImage, so this path targets iOS.

#if canImport(MediaPipeTasksVision) && canImport(UIKit)
import Foundation
import CoreGraphics
import UIKit
import MediaPipeTasksVision

final class MediaPipeDetector: PortraitDetecting {
    private let faceLandmarker: FaceLandmarker
    private let poseLandmarker: PoseLandmarker
    private let imageSegmenter: ImageSegmenter

    /// - Parameters point to the three model files on disk.
    init(faceModelPath: String, poseModelPath: String, segModelPath: String) throws {
        let faceOpts = FaceLandmarkerOptions()
        faceOpts.baseOptions.modelAssetPath = faceModelPath
        faceOpts.runningMode = .image
        faceOpts.numFaces = DetectConfig.maxFaces
        faceOpts.outputFaceBlendshapes = false
        faceOpts.outputFacialTransformationMatrixes = false
        faceLandmarker = try FaceLandmarker(options: faceOpts)

        let poseOpts = PoseLandmarkerOptions()
        poseOpts.baseOptions.modelAssetPath = poseModelPath
        poseOpts.runningMode = .image
        poseOpts.numPoses = 1
        poseOpts.minPoseDetectionConfidence = Float(DetectConfig.poseMinDetectionConfidence)
        poseOpts.minPosePresenceConfidence = Float(DetectConfig.poseMinPresenceConfidence)
        poseOpts.minTrackingConfidence = Float(DetectConfig.poseMinTrackingConfidence)
        poseLandmarker = try PoseLandmarker(options: poseOpts)

        let segOpts = ImageSegmenterOptions()
        segOpts.baseOptions.modelAssetPath = segModelPath
        segOpts.runningMode = .image
        segOpts.shouldOutputConfidenceMasks = true
        segOpts.shouldOutputCategoryMask = false
        imageSegmenter = try ImageSegmenter(options: segOpts)
    }

    // MARK: PortraitDetecting

    func detectFaces(_ image: CGImage) throws -> [DetectedFace] {
        let mp = try mpImage(image, maxSide: DetectConfig.faceMaxSide)
        let result = try faceLandmarker.detect(image: mp)
        var faces: [DetectedFace] = []
        for lms in result.faceLandmarks {
            let raw = lms.map { (x: Double($0.x), y: Double($0.y), z: Double($0.z)) }
            if let f = Detection.makeFace(raw) { faces.append(f) }
        }
        return Detection.sortedByArea(faces)
    }

    func detectPose(_ image: CGImage) throws -> PoseResult? {
        let mp = try mpImage(image, maxSide: DetectConfig.poseMaxSide)
        let result = try poseLandmarker.detect(image: mp)
        guard let lms = result.landmarks.first, !lms.isEmpty else {
            return PoseResult(landmarks: [], visibility: [], present: false)
        }
        return PoseResult(
            landmarks: lms.map { LMPoint(Double($0.x), Double($0.y)) },
            visibility: lms.map { $0.visibility?.doubleValue ?? 1 },
            present: true
        )
    }

    func segment(_ image: CGImage) throws -> SegmentationMask? {
        let mp = try mpImage(image, maxSide: DetectConfig.segMaxSide)
        let result = try imageSegmenter.segment(image: mp)
        guard let masks = result.confidenceMasks, masks.count > SegClass.clothes.rawValue else {
            return nil
        }
        let w = masks[0].width, h = masks[0].height
        func plane(_ c: SegClass) -> [Float] {
            let m = masks[c.rawValue]
            return Array(UnsafeBufferPointer(start: m.float32Data, count: m.width * m.height))
        }
        let bg = plane(.background)
        let person = bg.map { 1 - $0 }
        return SegmentationMask(width: w, height: h,
                                person: person, hair: plane(.hair), clothes: plane(.clothes))
    }

    // MARK: - CGImage → MPImage (aspect-fit to maxSide first)

    private func mpImage(_ image: CGImage, maxSide: Int) throws -> MPImage {
        let fit = Detection.fitSize(width: image.width, height: image.height, maxSide: maxSide)
        let cg = fit.scale < 1 ? (resize(image, width: fit.w, height: fit.h) ?? image) : image
        return try MPImage(uiImage: UIImage(cgImage: cg))
    }

    private func resize(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let cs = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}
#endif
