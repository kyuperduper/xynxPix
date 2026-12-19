#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
import Foundation

extension NativeRawTIFF {
    static func plan(for photo: PhotoItem, approved: Bool, portraitOn: Bool, resolution: Int) throws -> Plan {
        guard approved else { throw Issue.single }
        // Validate stored state, not merely what the current detector or
        // preview happens to suppress; no partial export can remove effects.
        let otherEdits =
            photo.sourceImage !== photo.originalSourceImage || photo.identitySafe ||
            photo.customBgImage != nil || photo.customBgName != nil ||
            photo.masterStrength != 100 || !photo.disabledSections.isEmpty ||
            !photo.healSpots.isEmpty || photo.pyramidBlemish != 0 ||
            photo.removeMoles || !photo.faceTone.isEmpty ||
            // Detected faces alone are not an edit: with every portrait value at
            // its neutral default the retouch shader leaves the face untouched.
            // Only refuse when a face slider actually moved (checked below).
            photo.facesRetouch.contains { face in
                face.contains { key, value in value != (key == "skinTexture" ? 55 : 0) }
            } ||
            photo.facesWarp.contains { $0.values.contains { $0 != 0 } }
        guard !photo.protectionNeedsReview,
              photo.manualProtectionRegions.count <= ManualProtectionRegion.limit,
              Set(photo.manualProtectionRegions.map(\.id)).count == photo.manualProtectionRegions.count else {
            throw Issue.protection
        }
        if !photo.protectedFaceIndices.isEmpty {
            guard photo.analysisSucceeded, photo.protectionLayout == PhotoFaceLayout(cache: photo.roiCache) else {
                throw Issue.protection
            }
        }
        let automatic = try photo.protectedFaceIndices.sorted().map { index -> SourceProtectionGeometry.Region in
            guard let region = PeopleProtection.region(index, in: photo.roiCache) else { throw Issue.protection }
            return region
        }
        let manual = try photo.manualProtectionRegions.map { area -> SourceProtectionGeometry.Region in
            guard let region = SourceProtectionGeometry.region(area) else { throw Issue.protection }
            return region
        }
        return try plan(approvedCount: 1, batch: false, recipe: photo.sourceReference?.rawDevelopment,
                        globals: photo.globals, carriesOtherEdits: otherEdits, resolution: resolution,
                        crop: photo.crop, protection: automatic + manual)
    }
}
#endif
