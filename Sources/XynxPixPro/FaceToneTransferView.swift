#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
import SwiftUI

/// A local transfer of two values. Each comparison and destination is chosen
/// explicitly; face number and identity are never inferred across images.
struct FaceToneTransferSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let source: FaceToneTransferSource

    @State private var search = ""
    @State private var photoID: UUID?
    @State private var face = -1
    @State private var request = UUID()
    @State private var loading = false
    @State private var comparison: FaceToneTransferPreview?
    @State private var replaceValues = false
    @State private var targets: [FaceToneTransferSelection] = []
    @State private var problem: String?
    @State private var confirming = false
    @State private var completedCount: Int?

    private var candidates: [PhotoItem] {
        model.photos.filter {
            $0.id != source.photoID && $0.sourceReference != nil &&
            $0.sourceReference?.sha256 != source.original.sha256 &&
            (search.isEmpty || $0.fileName.localizedCaseInsensitiveContains(search))
        }
    }
    private var selectedPhoto: PhotoItem? { model.photos.first { $0.id == photoID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Label("다른 사진에 얼굴 톤 적용", systemImage: "person.2")
                    .font(.title2.weight(.semibold))
                Text("기준: \(source.name) · 인물 \(source.slot + 1) · \(describe(source.tone))")
                    .font(.subheadline).lineLimit(2)
                Text("같은 사람인지는 직접 확인하세요. 사진마다 얼굴을 하나씩 고르고 미리 본 뒤 대상에 넣습니다. 피부·형태·보호는 복사하지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            Divider()
            if let completedCount {
                VStack(alignment: .leading, spacing: 8) {
                    Label("\(completedCount)장에 적용했습니다", systemImage: "checkmark.circle")
                        .font(.title3.weight(.semibold))
                    Text("기존 보류는 유지했습니다. 수정한 사진은 출고 전에 각각 다시 승인하세요. 사진마다 변경을 되돌릴 수 있습니다.")
                        .foregroundStyle(.secondary)
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                HStack(spacing: 0) {
                    sidebar
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if let photo = selectedPhoto { destination(photo) }
                            else { Label("왼쪽에서 대상 사진을 선택하세요.", systemImage: "photo.on.rectangle").font(.headline) }
                            if let problem {
                                Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                            }
                            Divider()
                            targetList
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(minWidth: 760, idealWidth: 940, minHeight: 580, idealHeight: 720)
        .onChange(of: photoID) { _, _ in clearFaceChoice() }
        .onChange(of: selectedPhoto?.roiCache.id) { _, _ in clearFaceChoice() }
        .onChange(of: face) { _, _ in clearPreview() }
        .onDisappear { request = UUID() }
        .confirmationDialog("대상 \(targets.count)장의 얼굴 톤을 바꿀까요?", isPresented: $confirming) {
            Button("대상에 적용") { apply() }
        } message: {
            Text("목록의 얼굴만 변경합니다. 기존 승인은 다시 검토로 바뀌며 보류는 유지됩니다. 파일을 출력하지 않습니다.")
        }
    }

    private var footer: some View {
        HStack {
            if completedCount == nil {
                Text("대상 \(targets.count)장 · 기존 값 교체 \(targets.filter(\.allowReplacement).count)장")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("취소") { dismiss() }
                Button("선택한 대상에 적용…") { confirming = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(targets.isEmpty || loading || model.deliveryInProgress)
            } else {
                Spacer()
                Button("닫기") { dismiss() }
                Button("변경한 사진 검토") {
                    if let first = targets.first {
                        model.workspaceMode = .delivery
                        model.selectPhoto(first.target.photoID)
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("대상 사진").font(.headline)
            TextField("파일 이름 검색", text: $search).textFieldStyle(.roundedBorder)
            if candidates.isEmpty {
                Text("다른 원본 사진을 먼저 가져오거나 검색어를 지우세요.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(candidates) { photo in
                            Button { photoID = photo.id } label: {
                                HStack(spacing: 8) {
                                    Image(decorative: photo.thumbnail, scale: 1)
                                        .resizable().aspectRatio(contentMode: .fill)
                                        .frame(width: 40, height: 33).clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(photo.fileName).lineLimit(1).truncationMode(.middle)
                                        if let chosen = targets.first(where: { $0.id == photo.id }) {
                                            Text("인물 \(chosen.target.slot + 1) 대상")
                                                .font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .background(photoID == photo.id ? Color.accentColor.opacity(0.17) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(photo.fileName)
                            .accessibilityAddTraits(photoID == photo.id ? .isSelected : [])
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 200)
    }

    @ViewBuilder
    private func destination(_ photo: PhotoItem) -> some View {
        Text(photo.fileName).font(.headline).lineLimit(1).truncationMode(.middle)
        if !photo.isAnalyzed {
            Text("얼굴 분석이 끝나면 선택할 수 있습니다.").foregroundStyle(.secondary)
        } else if !photo.canEditSourceProtection || !photo.analysisSucceeded || photo.protectionNeedsReview || photo.faceCount == 0 {
            Text("원본에 안전하게 연결된 얼굴을 이 사진에서 선택할 수 없습니다.").foregroundStyle(.secondary)
        } else {
            HStack(alignment: .top, spacing: 12) {
                faceMap(photo).frame(width: 178, height: 104)
                VStack(alignment: .leading, spacing: 8) {
                    Picker("대상 얼굴", selection: $face) {
                        Text("직접 선택").tag(-1)
                        ForEach(0..<photo.faceCount, id: \.self) { n in
                            Text("인물 \(n + 1)\(photo.protectedFaceIndices.contains(n) ? " · 보호" : "")").tag(n)
                        }
                    }
                    .controlSize(.small)
                    Button("대상 미리보기") { preview(photo.id, slot: face) }
                        .disabled(face < 0 || loading || model.deliveryInProgress)
                    if loading { ProgressView().controlSize(.small) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let comparison { previewCard(comparison) }
        }
    }

    private func faceMap(_ photo: PhotoItem) -> some View {
        GeometryReader { proxy in
            let img = photo.thumbnail
            let scale = min(proxy.size.width / CGFloat(img.width), proxy.size.height / CGFloat(img.height))
            let w = CGFloat(img.width) * scale, h = CGFloat(img.height) * scale
            let left = (proxy.size.width - w) / 2, top = (proxy.size.height - h) / 2
            ZStack {
                Image(decorative: img, scale: 1).resizable()
                    .frame(width: w, height: h).position(x: left + w / 2, y: top + h / 2)
                ForEach(Array(photo.roiCache.faceBounds().enumerated()), id: \.offset) { n, box in
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 3).strokeBorder(n == face ? Color.yellow : Color.white,
                                                                       lineWidth: n == face ? 2 : 1)
                        Text("\(n + 1)").font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 3).foregroundStyle(.white)
                            .background(Color.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 3))
                    }
                    .frame(width: box.width * w, height: box.height * h)
                    .position(x: left + box.midX * w, y: top + box.midY * h)
                }
            }
        }
        .background(Color.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 5))
        .clipped()
        .accessibilityHidden(true)
    }

    private func previewCard(_ preview: FaceToneTransferPreview) -> some View {
        let target = preview.target
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                renderTile("적용 전", preview.before)
                renderTile("적용 예상", preview.after)
            }
            Text("축소 비교 · 인물 \(target.slot + 1) · \(describe(target.previous)) → \(describe(source.tone))")
                .font(.caption2).foregroundStyle(.secondary)
            if target.approved {
                Label("승인한 사진입니다. 적용 후 다시 승인해야 합니다.", systemImage: "checkmark.seal")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if target.held {
                Label("현재 보류된 사진입니다. 적용 후에도 보류됩니다.", systemImage: "pause.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !target.previous.isZero {
                Toggle("이 얼굴의 기존 밝기·그림자를 교체", isOn: $replaceValues).controlSize(.small)
            }
            Button(targets.contains(where: { $0.id == target.id }) ? "이 사진의 대상 얼굴 바꾸기" : "이 얼굴을 대상에 추가") { add(preview) }
                .disabled((!target.previous.isZero && !replaceValues) ||
                          (!targets.contains(where: { $0.id == target.id }) && targets.count >= 60))
                .buttonStyle(.borderedProminent)
        }
    }

    private func renderTile(_ label: String, _ image: CGImage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.medium))
            Image(decorative: image, scale: 1).resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 155)
                .frame(height: 155)
                .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 5))
                .accessibilityLabel(label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var targetList: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("적용할 대상").font(.headline)
            if targets.isEmpty {
                Text("아직 없습니다. 사진과 얼굴을 고른 뒤 미리보기를 확인하세요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(targets) { row in
                let target = row.target
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(target.name) · 인물 \(target.slot + 1)").lineLimit(1)
                        Text(row.allowReplacement ? "기존 값 교체 확인" : "새 얼굴 톤")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("빼기") { targets.removeAll { $0.id == row.id } }
                        .accessibilityLabel("\(target.name) 대상에서 빼기")
                }
            }
        }
    }

    private func describe(_ tone: FaceLocalTone) -> String {
        "밝기 \(tone.light > 0 ? "+" : "")\(tone.light) · 그림자 \(tone.shadow > 0 ? "+" : "")\(tone.shadow)"
    }

    private func clearFaceChoice() { face = -1; clearPreview() }

    private func clearPreview() {
        request = UUID()
        loading = false
        comparison = nil
        replaceValues = false
        problem = nil
    }

    private func preview(_ id: UUID, slot: Int) {
        clearPreview()
        let token = request
        loading = true
        model.previewFaceToneTransfer(source, targetID: id, slot: slot) { result in
            guard request == token, photoID == id, face == slot else { return }
            loading = false
            switch result {
            case .success(let value): comparison = value
            case .failure(let error): problem = error.localizedDescription
            }
        }
    }

    private func add(_ preview: FaceToneTransferPreview) {
        let target = preview.target
        guard target.photoID == photoID, target.slot == face,
              target.previous.isZero || replaceValues else { return }
        let row = FaceToneTransferSelection(target: target, allowReplacement: !target.previous.isZero && replaceValues)
        if let i = targets.firstIndex(where: { $0.id == target.id }) {
            targets[i] = row
        } else if targets.count < 60 {
            targets.append(row)
        }
        comparison = nil
        replaceValues = false
    }

    private func apply() {
        do {
            completedCount = try model.applyFaceToneTransfer(source, selections: targets)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }
}
#endif
