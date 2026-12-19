#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
import AppKit
import CoreGraphics
import Foundation

/// This is a layout check on a single file, not cross-shot identity recognition.
struct PhotoFaceLayout: Codable, Equatable {
    var detector: String
    var rects: [[Int]]

    init(cache: FaceROICache) {
        detector = cache.detectorName
        rects = cache.faceBounds().map { rect in
            [rect.minX, rect.minY, rect.width, rect.height].map {
                $0.isFinite ? Int((min(1, max(0, $0)) * 1_000_000).rounded()) : -1
            }
        }
    }
}

private struct RecentProject: Codable {
    var version = 1
    var activeID: UUID?
    var portraitOn: Bool
    var photos: [RecentPhoto]
}

private struct RecentPhoto: Codable {
    var id: UUID
    var source: LocalProjectStore.SourceReference
    var current: RecentEdit
    var history: [RecentEdit]
    var cursor: Int
    var rating: Int
    var flagged: Bool
    var held: Bool
    var wasApproved: Bool
    var pickedForCull: Bool?
    var requiredVersion: Int {
        if pickedForCull == true { return 5 }
        if source.rawDevelopment != nil { return 4 }
        return max(current.requiredVersion, history.map(\.requiredVersion).max() ?? 1)
    }
}

/// Keep the existing JSON array representation, but reject oversized or
/// duplicate region lists before materializing every region in the document.
private struct RecentProtectionEntries: Codable {
    let items: [ManualProtectionRegion]

    init(_ items: [ManualProtectionRegion]) { self.items = items }

    init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        var decoded: [ManualProtectionRegion] = []
        var seen: Set<UUID> = []
        func invalid() -> DecodingError {
            .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid photo protection list"))
        }
        if let count = values.count, count > ManualProtectionRegion.limit { throw invalid() }
        while !values.isAtEnd {
            guard decoded.count < ManualProtectionRegion.limit else { throw invalid() }
            let item = try values.decode(ManualProtectionRegion.self)
            guard seen.insert(item.id).inserted else { throw invalid() }
            decoded.append(item)
        }
        items = decoded
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.unkeyedContainer()
        for item in items { try values.encode(item) }
    }
}

private struct RecentEdit: Codable {
    struct Spot: Codable {
        var x: Double
        var y: Double
        var radius: Double
    }

    var label: String
    var globals: [String: Double]
    var retouch: [[String: Double]]
    var warp: [[String: Double]]
    var spots: [Spot]
    var blemish: Double
    var moles: Bool
    var strength: Double
    var sections: Set<String>
    var crop: CropTransform
    var sourceAsset: String?
    var backgroundAsset: String?
    var backgroundName: String?
    var identitySafe: Bool
    var protectedFaces: Set<Int>
    // Missing in the earliest version-1 checkpoints; JSON stays an array.
    var manualProtectionRegions: RecentProtectionEntries?
    var manualRegions: [ManualProtectionRegion] { manualProtectionRegions?.items ?? [] }
    var faceTone: FaceToneEdits?
    var tonalEdits: FaceToneEdits { faceTone ?? FaceToneEdits() }
    var requiredVersion: Int {
        if !tonalEdits.isEmpty { return 3 }
        return manualRegions.contains { $0.shape != .rectangle || $0.feather != 0.15 } ? 2 : 1
    }
    var layout: PhotoFaceLayout?
    var needsProtectionReview: Bool

    init(_ snapshot: EditSnapshot, sourceAsset: String?, backgroundAsset: String?) {
        label = snapshot.label
        globals = snapshot.globals
        retouch = snapshot.facesRetouch
        warp = snapshot.facesWarp
        spots = snapshot.healSpots.map { Spot(x: $0.x, y: $0.y, radius: $0.radius) }
        blemish = snapshot.pyramidBlemish
        moles = snapshot.removeMoles
        strength = snapshot.masterStrength
        sections = snapshot.disabledSections
        crop = snapshot.crop
        self.sourceAsset = sourceAsset
        self.backgroundAsset = backgroundAsset
        backgroundName = snapshot.backgroundName
        identitySafe = snapshot.identitySafe
        protectedFaces = snapshot.protectedFaceIndices
        manualProtectionRegions = snapshot.manualProtectionRegions.isEmpty
            ? nil : RecentProtectionEntries(snapshot.manualProtectionRegions)
        faceTone = snapshot.faceTone.isEmpty ? nil : snapshot.faceTone
        layout = snapshot.protectionLayout
        needsProtectionReview = snapshot.protectionNeedsReview
    }

    func snapshot(source: CGImage, background: CGImage?) -> EditSnapshot {
        var snapshot = EditSnapshot(
            label: label, globals: globals, facesRetouch: retouch, facesWarp: warp,
            healSpots: spots.map { HealSpot(x: $0.x, y: $0.y, radius: $0.radius) },
            pyramidBlemish: blemish, removeMoles: moles, masterStrength: strength,
            disabledSections: sections, crop: crop, source: source,
            background: background, backgroundName: backgroundName, identitySafe: identitySafe,
            protectedFaceIndices: protectedFaces, protectionLayout: layout,
            protectionNeedsReview: needsProtectionReview
        )
        snapshot.manualProtectionRegions = manualRegions
        snapshot.faceTone = tonalEdits
        return snapshot
    }
}

struct ProjectPhotoInput {
    let photo: PhotoItem
    let current: EditSnapshot
    let approved: Bool
}

private enum RecentProjectIssue: LocalizedError {
    case missingSource(String), decode(String), rawDecode(String, String), invalidProtection(String), invalidFaceTone(String), version, unresolved([String])

    var errorDescription: String? {
        switch self {
        case .missingSource(let name): return "\(name): 원본을 확인할 수 없습니다."
        case .decode(let name): return "\(name): 이미지 파일을 열 수 없습니다."
        case .rawDecode(let name, let detail): return "\(name): \(detail)"
        case .invalidProtection(let name):
            return "\(name): 저장된 수동 보호 영역을 원본에 안전하게 적용할 수 없습니다."
        case .invalidFaceTone(let name):
            return "\(name): 저장된 얼굴별 톤을 원본에 안전하게 적용할 수 없습니다."
        case .version: return "지원하지 않는 최근 작업 형식입니다."
        case .unresolved(let names):
            return "원본이 없거나 내용이 바뀐 사진 \(names.count)장: \(names.prefix(3).joined(separator: ", "))"
        }
    }
}

private func validateManualProtection(_ regions: [ManualProtectionRegion], originalOnly: Bool, name: String) throws {
    guard !regions.isEmpty else { return }
    guard originalOnly, regions.count <= ManualProtectionRegion.limit,
          Set(regions.map(\.id)).count == regions.count,
          regions.allSatisfy({ PeopleProtection.region($0) != nil }) else {
        throw RecentProjectIssue.invalidProtection(name)
    }
}

/// A single serial worker is used for capture, restore and checkpoint. Its memo
/// holds only media used by the last successful checkpoint.
final class ProjectCheckpointWorker: @unchecked Sendable {
    private typealias AssetMemo = [ObjectIdentifier: (image: CGImage, id: String)]
    private var media: AssetMemo = [:]

    func save(photos: [ProjectPhotoInput], activeID: UUID?, portraitOn: Bool) throws {
        let store = try LocalProjectStore()
        var nextMedia: AssetMemo = [:]
        func assetID(_ image: CGImage?) throws -> String? {
            guard let image else { return nil }
            let key = ObjectIdentifier(image)
            if let existing = nextMedia[key] { return existing.id }
            let value = try media[key]?.id ?? store.putImage(image)
            nextMedia[key] = (image, value)
            return value
        }
        func encode(_ snapshot: EditSnapshot, original: CGImage, name: String) throws -> RecentEdit {
            let baked = snapshot.source === original ? nil : snapshot.source
            try validateManualProtection(snapshot.manualProtectionRegions, originalOnly: baked == nil, name: name)
            guard baked == nil || snapshot.faceTone.isEmpty else { throw RecentProjectIssue.invalidFaceTone(name) }
            return RecentEdit(snapshot, sourceAsset: try assetID(baked),
                              backgroundAsset: try assetID(snapshot.background))
        }
        let documents = try photos.map { input in
            let photo = input.photo
            guard let source = photo.sourceReference else { throw RecentProjectIssue.missingSource(photo.fileName) }
            return RecentPhoto(
                id: photo.id, source: source,
                current: try encode(input.current, original: photo.originalSourceImage, name: photo.fileName),
                history: try photo.history.map { try encode($0, original: photo.originalSourceImage, name: photo.fileName) },
                cursor: photo.historyIndex, rating: photo.rating, flagged: photo.flagged,
                held: photo.heldForDelivery, wasApproved: input.approved, pickedForCull: photo.pickedForCull ? true : nil
            )
        }
        // Older builds must refuse newer masks/tones, not silently render
        // them differently or strip them when they save this history again.
        let version = documents.map(\.requiredVersion).max() ?? 1
        try store.save(RecentProject(version: version, activeID: activeID,
                                     portraitOn: portraitOn, photos: documents))
        store.pruneImages(keeping: Set(nextMedia.values.map(\.id)))
        media = nextMedia
    }

    func reopen(candidateURLs: [URL]) throws -> (photos: [PhotoItem], active: UUID?, portraitOn: Bool, toReview: Int)? {
        let store = try LocalProjectStore()
        guard let document = try store.load(RecentProject.self) else { return nil }
        guard (1...5).contains(document.version),
              document.photos.allSatisfy({ $0.requiredVersion <= document.version }),
              Set(document.photos.map(\.id)).count == document.photos.count else { throw RecentProjectIssue.version }
        // Hash selected replacement candidates first; never select based on name.
        var candidates: [String: LocalProjectStore.SourceReference] = [:]
        for url in candidateURLs {
            if let pin = try? LocalProjectStore.captureSource(url), candidates[pin.sha256] == nil {
                candidates[pin.sha256] = pin
            }
        }
        var nextMedia: [String: CGImage] = [:]
        func asset(_ id: String?) throws -> CGImage? {
            guard let id else { return nil }
            if let cached = nextMedia[id] { return cached }
            let image = try store.image(for: id)
            nextMedia[id] = image
            return image
        }
        var unavailable: [String] = []
        var loaded: [PhotoItem] = []
        for record in document.photos {
            var reference = record.source
            var data = try? LocalProjectStore.readVerifiedSource(reference)
            if data == nil, let candidate = candidates[reference.sha256],
               candidate.byteCount == reference.byteCount {
                reference = reference.moved(to: candidate)
                data = try? LocalProjectStore.readVerifiedSource(reference)
            }
            guard let data else {
                unavailable.append(record.source.url.lastPathComponent)
                continue
            }
            let original: CGImage
            if let recipe = reference.rawDevelopment {
                do {
                    original = try RAWPhotoDevelopment.restore(data, recipe: recipe)
                } catch {
                    throw RecentProjectIssue.rawDecode(reference.url.lastPathComponent, error.localizedDescription)
                }
            } else if let image = Presets.loadOrientedImage(data: data) {
                // Existing checkpoints without a RAW recipe keep their old decoder;
                // upgrading an original must not silently move protection regions.
                original = image
            } else {
                unavailable.append(record.source.url.lastPathComponent)
                continue
            }
            func decode(_ edit: RecentEdit) throws -> EditSnapshot {
                // The caller has verified the original bytes; a baked edit has a
                // different raster and must never inherit original-image regions.
                try validateManualProtection(edit.manualRegions,
                                             originalOnly: edit.sourceAsset == nil,
                                             name: reference.url.lastPathComponent)
                guard edit.sourceAsset == nil || edit.tonalEdits.isEmpty else {
                    throw RecentProjectIssue.invalidFaceTone(reference.url.lastPathComponent)
                }
                return try edit.snapshot(source: asset(edit.sourceAsset) ?? original,
                                  background: asset(edit.backgroundAsset))
            }
            let current = try decode(record.current)
            let working = current.source ?? original
            let preview = AppModel.downscale(working, maxDim: 1600)
            let thumb = AppModel.downscale(working, maxDim: 160)
            var photo = PhotoItem(id: record.id, url: reference.url, sourceReference: reference,
                                  fileName: reference.url.lastPathComponent, originalSourceImage: original,
                                  sourceImage: working, previewSource: preview, thumbnail: thumb,
                                  renderedPreview: nil, stats: Presets.analyzeStats(thumb))
            photo.globals = current.globals
            photo.facesRetouch = current.facesRetouch.isEmpty ? [["skinTexture": 55]] : current.facesRetouch
            photo.facesWarp = current.facesWarp.isEmpty ? [[:]] : current.facesWarp
            photo.healSpots = current.healSpots
            photo.pyramidBlemish = current.pyramidBlemish
            photo.removeMoles = current.removeMoles
            photo.masterStrength = current.masterStrength
            photo.disabledSections = current.disabledSections
            photo.crop = current.crop
            photo.customBgImage = current.background
            photo.customBgName = current.backgroundName
            photo.identitySafe = current.identitySafe
            photo.protectedFaceIndices = current.protectedFaceIndices
            photo.manualProtectionRegions = current.manualProtectionRegions
            photo.faceTone = current.faceTone
            photo.protectionLayout = current.protectionLayout
            photo.protectionNeedsReview = current.protectionNeedsReview
            photo.flagged = record.flagged
            photo.pickedForCull = record.pickedForCull ?? false
            photo.rating = min(5, max(0, record.rating))
            photo.heldForDelivery = record.held
            photo.wasApprovedBeforeRestore = record.wasApproved
            photo.history = try record.history.suffix(60).map(decode)
            if photo.history.isEmpty { photo.history = [current] }
            photo.historyIndex = min(max(0, record.cursor), photo.history.count - 1)
            loaded.append(photo)
        }
        // A partial restore must never replace the only complete checkpoint.
        guard unavailable.isEmpty else { throw RecentProjectIssue.unresolved(unavailable) }
        media = Dictionary(uniqueKeysWithValues: nextMedia.map { (ObjectIdentifier($0.value), ($0.value, $0.key)) })
        return (loaded, document.activeID, document.portraitOn, document.photos.filter(\.wasApproved).count)
    }

    func capture(_ url: URL) throws -> PhotoItem {
        let capture = try LocalProjectStore.captureSourceWithData(url)
        var reference = capture.reference
        let image: CGImage
        do {
            if let raw = try RAWPhotoDevelopment.developIfRAW(capture.data, named: url) {
                reference.rawDevelopment = raw.recipe
                image = raw.image
            } else if let raster = Presets.loadOrientedImage(data: capture.data) {
                image = raster
            } else {
                throw RecentProjectIssue.decode(url.lastPathComponent)
            }
        } catch let error as RAWPhotoDevelopment.Issue {
            throw RecentProjectIssue.rawDecode(url.lastPathComponent, error.localizedDescription)
        }
        let preview = AppModel.downscale(image, maxDim: 1600)
        let thumb = AppModel.downscale(image, maxDim: 160)
        return PhotoItem(url: reference.url, sourceReference: reference,
                         fileName: url.lastPathComponent, originalSourceImage: image, sourceImage: image,
                         previewSource: preview, thumbnail: thumb, renderedPreview: nil,
                         stats: Presets.analyzeStats(thumb))
    }
}

private enum CaptureProjectIssue: LocalizedError {
    case restoreFirst
    var errorDescription: String? { "최근 작업 복구를 먼저 끝내야 합니다." }
}

extension AppModel {
    var canSaveProject: Bool { projectRestoreTried && !projectBusy && !projectRestoreBlocked }
    var canTryProjectRestore: Bool { photos.isEmpty && !projectLoadingPhotos && (!projectRestoreTried || projectRestoreBlocked) }

    func restoreRecentProject() {
        guard canTryProjectRestore else { return }
        projectRestoreTried = true
        projectBusy = true
        projectSaveLabel = "최근 작업 여는 중"
        let selected = pendingRestoreFiles
        pendingRestoreFiles = []
        let worker = projectCheckpointWorker
        projectQueue.async {
            let result = Result { try worker.reopen(candidateURLs: selected) }
            DispatchQueue.main.async {
                self.projectBusy = false
                switch result {
                case .success(let restored):
                    self.projectRestoreBlocked = false
                    guard let restored else {
                        self.projectSaveLabel = "최근 작업 없음"
                        return
                    }
                    self.projectBusy = true
                    self.photos = restored.photos
                    self.faceRetouchOn = restored.portraitOn
                    self.projectBusy = false
                    self.activePhotoID = restored.active.flatMap { id in
                        restored.photos.contains(where: { $0.id == id }) ? id : nil
                    } ?? restored.photos.first?.id
                    self.projectSaveLabel = restored.toReview > 0
                        ? "복구됨 · 이전 승인 \(restored.toReview)장 다시 확인"
                        : "최근 작업 복구됨"
                    self.resetZoom()
                    self.refreshPresetThumbnails()
                    for item in restored.photos { self.analyzePhoto(id: item.id) }
                    if !selected.isEmpty { self.queueProjectCheckpoint() }
                case .failure(let error):
                    self.projectRestoreBlocked = true
                    self.projectSaveLabel = "복구 대기 · \(error.localizedDescription)"
                    self.status = self.projectSaveLabel
                }
            }
        }
    }

    func reconnectProjectSources() {
        guard projectRestoreBlocked, !projectBusy else { return }
        let panel = NSOpenPanel()
        panel.message = "이전 작업의 원본을 선택하세요. 파일 내용이 정확히 같을 때만 연결합니다."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        pendingRestoreFiles = panel.urls
        restoreRecentProject()
    }

    func importCapturedPhoto(_ url: URL, pinnedSHA: String) async throws {
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
            importProjectPhotos([url], pinnedCaptureSHA: pinnedSHA) { issue in
                if let issue { result.resume(throwing: issue) }
                else { result.resume(returning: ()) }
            }
        }
    }

    func importProjectPhotos(_ urls: [URL], pinnedCaptureSHA: String? = nil,
                             completion: ((Error?) -> Void)? = nil) {
        guard canSaveProject else {
            status = "최근 작업 복구를 먼저 끝내야 합니다."
            completion?(CaptureProjectIssue.restoreFirst)
            return
        }
        if let pinnedCaptureSHA, photos.contains(where: { $0.sourceReference?.sha256 == pinnedCaptureSHA }) {
            completion?(nil)
            return
        }
        projectLoadingPhotos = true
        pendingProjectImports += 1
        let worker = projectCheckpointWorker
        projectQueue.async {
            var captured: [PhotoItem] = []
            var missing: [String] = []
            var captureError: Error?
            for url in urls {
                do {
                    let photo = try worker.capture(url)
                    if let pinnedCaptureSHA, photo.sourceReference?.sha256 != pinnedCaptureSHA {
                        throw CaptureIntakeError.missing
                    }
                    captured.append(photo)
                } catch {
                    missing.append(error.localizedDescription)
                    captureError = error
                }
            }
            DispatchQueue.main.async {
                self.pendingProjectImports -= 1
                self.projectLoadingPhotos = self.pendingProjectImports > 0
                var ids: [UUID] = []
                for var item in captured {
                    if let pinnedCaptureSHA, self.photos.contains(where: { $0.sourceReference?.sha256 == pinnedCaptureSHA }) {
                        continue
                    }
                    item.history = [self.makeSnapshot(for: item, label: "원본")]
                    ids.append(item.id)
                    self.photos.append(item)
                }
                if let id = ids.first {
                    if pinnedCaptureSHA == nil || self.activePhotoID == nil { self.selectPhoto(id) }
                    self.queueProjectCheckpoint()
                    for id in ids { self.analyzePhoto(id: id) }
                }
                if !missing.isEmpty {
                    self.status = "가져오지 못한 사진 \(missing.count)장 · \(missing.prefix(2).joined(separator: " / "))"
                } else {
                    let rawCount = captured.filter { $0.sourceReference?.rawDevelopment != nil }.count
                    if rawCount > 0 && pinnedCaptureSHA == nil {
                        self.status = "RAW \(rawCount)장 현상 · 원본은 그대로, 편집·내보내기는 RGB 8비트"
                    }
                }
                completion?(captureError)
            }
        }
    }

    func queueProjectCheckpoint() {
        guard canSaveProject else { return }
        projectHasChanges = true
        projectSaveTask?.cancel()
        projectSaveGeneration += 1
        let revision = projectSaveGeneration
        let task = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.projectSaveGeneration == revision else { return }
                self.beginProjectCheckpoint(revision: revision)
            }
        }
        projectSaveTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: task)
    }

    func saveProjectNow() {
        guard canSaveProject else { return }
        projectHasChanges = true
        projectSaveTask?.cancel()
        projectSaveGeneration += 1
        beginProjectCheckpoint(revision: projectSaveGeneration)
    }

    @discardableResult
    func flushProjectCheckpoint() -> Bool {
        guard !projectLoadingPhotos else { return false }
        if !projectHasChanges { return true }
        guard canSaveProject else { return false }
        projectSaveTask?.cancel()
        projectSaveGeneration += 1
        let inputs = currentProjectInputs(), active = activePhotoID, face = faceRetouchOn
        let worker = projectCheckpointWorker
        let result = projectQueue.sync { Result { try worker.save(photos: inputs, activeID: active, portraitOn: face) } }
        return finishProjectCheckpoint(result)
    }

    private func currentProjectInputs() -> [ProjectPhotoInput] {
        photos.map { ProjectPhotoInput(photo: $0, current: makeSnapshot(for: $0, label: "최근 작업"),
                                        approved: deliveryApproved($0) || $0.wasApprovedBeforeRestore) }
    }

    private func beginProjectCheckpoint(revision: Int) {
        let inputs = currentProjectInputs(), active = activePhotoID, face = faceRetouchOn
        let worker = projectCheckpointWorker
        projectSaveLabel = "이 Mac에 작업 저장 중"
        projectQueue.async {
            let result = Result { try worker.save(photos: inputs, activeID: active, portraitOn: face) }
            DispatchQueue.main.async {
                guard self.projectSaveGeneration == revision else { return }
                self.finishProjectCheckpoint(result)
            }
        }
    }

    @discardableResult
    private func finishProjectCheckpoint(_ result: Result<Void, Error>) -> Bool {
        switch result {
        case .success:
            projectHasChanges = false
            projectSaveLabel = "이 Mac에 최근 작업 저장됨"
            return true
        case .failure(let error):
            projectHasChanges = true
            projectSaveLabel = "작업 저장 실패 · \(error.localizedDescription)"
            return false
        }
    }
}
#endif
