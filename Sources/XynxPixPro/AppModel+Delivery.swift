// AppModel: review, approval, person protection, per-face tone and
// approved delivery. Split out of GUIApp.swift so the studio model, the
// delivery workflow and the protection editor can change independently.
// Pure code motion: same type, same members, same behaviour.

#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
import SwiftUI
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

extension AppModel {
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

    func invalidateProtectionApproval(at i: Int) {
        photos[i].approval = nil
        photos[i].approvalPreviewDigest = nil
        photos[i].wasApprovedBeforeRestore = false
        photos[i].previewStamp = nil
    }

    func finishProtectionEdit(_ label: String, at i: Int) {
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

    func faceToneIssue(for photo: PhotoItem, params raw: PipelineParams) -> String? {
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

    func validateFaceToneTransfer(_ source: FaceToneTransferSource) throws {
        guard !deliveryInProgress, !projectBusy else { throw FaceToneTransferIssue.busy }
        guard let photo = photos.first(where: { $0.id == source.photoID }),
              photo.roiCache.id == source.detectionID, photo.sourceReference == source.original,
              !source.tone.isZero, source.tone.isValid,
              photo.faceTone.tone(for: source.slot) == source.tone,
              faceToneIssue(for: photo) == nil else { throw FaceToneTransferIssue.source }
        _ = try faceToneTransferArea(in: photo, slot: source.slot)
    }

    func faceToneTransferArea(in photo: PhotoItem, slot: Int) throws -> CGRect {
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

    func faceToneTransferCandidate(_ source: FaceToneTransferSource, to photo: PhotoItem,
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

    func rawTIFFPlan(for photo: PhotoItem, resolution: Int) throws -> NativeRawTIFF.Plan {
        try NativeRawTIFF.plan(for: photo, approved: deliveryApproved(photo),
                               portraitOn: faceRetouchOn, resolution: resolution)
    }

    var currentDeliveryPhotos: [PhotoItem] {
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

    func makeFrozenJob(for photo: PhotoItem, format: ExportFormat = .jpeg, resolution: Int) -> FrozenRenderJob? {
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

    func chooseRecoveryFolder(_ receipt: DeliveryReceipt) {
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

    func updateDeliveryResult(id: UUID, state: DeliveryFileState, detail: String) {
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
}
#endif
