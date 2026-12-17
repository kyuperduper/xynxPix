#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
import SwiftUI

struct FaceProtectionEditor: View {
    @EnvironmentObject private var model: AppModel
    let photoID: UUID

    @State private var drawing = false
    @State private var dragPreview: CGRect?
    @State private var editingID: UUID?
    @State private var x = ""
    @State private var y = ""
    @State private var width = ""
    @State private var height = ""
    @State private var showFields = false
    @State private var showDiscard = false
    @State private var saveError = false

    private let accent = Color(red: 0.37, green: 0.84, blue: 0.79)
    private var hasDraft: Bool { showFields || dragPreview != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label("얼굴 보호 편집", systemImage: "person.crop.rectangle")
                        .font(.title2.weight(.semibold))
                    Text("원본 기준으로 지정합니다. 크롭·회전은 보호가 적용된 뒤 반영됩니다.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button("닫기") {
                    if hasDraft { showDiscard = true } else { model.closeProtectionEditor() }
                }
                .keyboardShortcut(.cancelAction)
            }
            Divider()
            if let photo = model.photos.first(where: { $0.id == photoID }),
               photo.sourceImage === photo.originalSourceImage {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("원본 영역", systemImage: "viewfinder").font(.headline)
                            Spacer()
                            Toggle("드래그로 영역 추가", isOn: $drawing)
                                .toggleStyle(.switch).controlSize(.small)
                                .disabled(showFields || photo.manualProtectionRegions.count >= ManualProtectionRegion.limit)
                        }
                        canvas(photo)
                        HStack(spacing: 12) {
                            Label("감지한 얼굴", systemImage: "viewfinder").foregroundStyle(accent)
                            Label("직접 지정", systemImage: "rectangle.dashed").foregroundStyle(.orange)
                            Spacer()
                        }
                        .font(.caption)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                automaticList(photo)
                                Divider()
                                manualList(photo)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if showFields { coordinateEditor(photo) }
                    }
                    .frame(width: 260)
                }
                Text("선택한 영역만 보호합니다. 감지되지 않았거나 영역 밖에 있는 얼굴·몸은 보호를 보장하지 않습니다.")
                    .foregroundStyle(.secondary).font(.caption)
            } else {
                ContentUnavailableView("편집할 원본이 없습니다", systemImage: "photo",
                                       description: Text("이 창을 닫고 원본 사진을 다시 선택하세요."))
            }
        }
        .padding(20)
        .frame(minWidth: 850, idealWidth: 960, minHeight: 520, idealHeight: 620)
        .interactiveDismissDisabled(hasDraft)
        .confirmationDialog("저장하지 않은 영역을 버릴까요?", isPresented: $showDiscard, titleVisibility: .visible) {
            Button("영역을 버리고 닫기", role: .destructive) { model.closeProtectionEditor() }
            Button("계속 편집", role: .cancel) {}
        }
    }

    private func canvas(_ photo: PhotoItem) -> some View {
        GeometryReader { proxy in
            let image = photo.previewSource
            let ratio = min(proxy.size.width / CGFloat(image.width), proxy.size.height / CGFloat(image.height))
            let w = max(1, CGFloat(image.width) * ratio)
            let h = max(1, CGFloat(image.height) * ratio)
            let fit = CGRect(x: (proxy.size.width - w) / 2, y: (proxy.size.height - h) / 2,
                             width: w, height: h)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.40)
                Image(decorative: image, scale: 1).resizable().interpolation(.high)
                    .frame(width: w, height: h).position(x: fit.midX, y: fit.midY)
                    .accessibilityLabel("보호 영역 편집용 원본 사진")

                ForEach(Array(photo.roiCache.faceBounds().enumerated()), id: \.offset) { index, bounds in
                    let isProtected = photo.protectedFaceIndices.contains(index) && !photo.protectionNeedsReview
                    let frame = (PeopleProtection.region(index, in: photo.roiCache)?.inner ?? bounds)
                        .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                    if !frame.isEmpty {
                        if drawing {
                            marker(frame, in: fit, title: "얼굴 \(index + 1)", color: accent, solid: isProtected)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        } else {
                            Button {
                                model.protectFace(index, in: photoID)
                            } label: {
                                markerContent("얼굴 \(index + 1)", color: accent, solid: isProtected)
                            }
                            .buttonStyle(.plain)
                            .frame(width: frame.width * w, height: frame.height * h)
                            .position(x: fit.minX + frame.midX * w, y: fit.minY + frame.midY * h)
                            .disabled(!canToggle(photo, index))
                            .accessibilityLabel("감지한 얼굴 \(index + 1), \(isProtected ? "보호 중" : "보호 안 함")")
                        }
                    }
                }

                ForEach(Array(photo.manualProtectionRegions.enumerated()), id: \.element.id) { index, region in
                    marker(region.unitRect, in: fit, title: "직접 \(index + 1)", color: .orange, solid: true)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                if let draft = dragPreview ?? draftRect {
                    marker(draft, in: fit, title: "저장 전", color: .yellow, solid: false)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                if drawing {
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .frame(width: w, height: h).position(x: fit.midX, y: fit.midY)
                        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("protectionCanvas"))
                            .onChanged { value in dragPreview = unitRect(start: value.startLocation, end: value.location, in: fit) }
                            .onEnded { value in
                                dragPreview = nil
                                let rect = unitRect(start: value.startLocation, end: value.location, in: fit)
                                guard ManualProtectionRegion(unitRect: rect) != nil else { return }
                                setDraft(rect, editing: nil)
                                drawing = false
                            })
                        .accessibilityHidden(true)
                }
            }
            .coordinateSpace(name: "protectionCanvas")
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.12)).allowsHitTesting(false))
        }
        .frame(minHeight: 335)
    }

    private func marker(_ unit: CGRect, in fit: CGRect, title: String, color: Color, solid: Bool) -> some View {
        markerContent(title, color: color, solid: solid)
            .frame(width: unit.width * fit.width, height: unit.height * fit.height)
            .position(x: fit.minX + unit.midX * fit.width, y: fit.minY + unit.midY * fit.height)
    }

    private func markerContent(_ title: String, color: Color, solid: Bool) -> some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(color.opacity(solid ? 0.12 : 0.05))
            .overlay(RoundedRectangle(cornerRadius: 5)
                .strokeBorder(color, style: StrokeStyle(lineWidth: solid ? 2 : 1.5, dash: solid ? [] : [5, 3])))
            .overlay(alignment: .topLeading) {
                Text(title).font(.caption2.weight(.bold)).lineLimit(1)
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .foregroundStyle(.white).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 3))
                    .fixedSize()
            }
            .contentShape(Rectangle())
    }

    private func canToggle(_ photo: PhotoItem, _ index: Int) -> Bool {
        photo.analysisSucceeded && !photo.protectionNeedsReview && PeopleProtection.canProtect(index, in: photo.roiCache)
    }

    private func automaticList(_ photo: PhotoItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("감지한 얼굴 \(photo.faceCount)명", systemImage: "viewfinder")
                .font(.subheadline.weight(.semibold)).foregroundStyle(accent)
            if photo.faceCount == 0 {
                Text(photo.isAnalyzed ? "놓친 얼굴은 직접 영역을 추가하세요." : "얼굴 분석 중에도 영역을 직접 추가할 수 있습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if photo.protectionNeedsReview {
                Text("자동 보호를 다시 확인해야 합니다. 이전 자동 보호 확인은 출고 화면에서 진행하세요.")
                    .font(.caption).foregroundStyle(.orange)
            }
            ForEach(0..<photo.faceCount, id: \.self) { index in
                let on = photo.protectedFaceIndices.contains(index) && !photo.protectionNeedsReview
                Button { model.protectFace(index, in: photoID) } label: {
                    Label("얼굴 \(index + 1) · \(on ? "보호 중" : "보호 안 함")",
                          systemImage: on ? "checkmark.shield.fill" : "shield")
                }
                .disabled(!canToggle(photo, index))
                .accessibilityHint(on ? "이 얼굴의 자동 보호를 해제합니다." : "이 얼굴에 자동 보호를 적용합니다.")
            }
        }
    }

    private func manualList(_ photo: PhotoItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("직접 지정 \(photo.manualProtectionRegions.count)개", systemImage: "rectangle.dashed")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
            ForEach(Array(photo.manualProtectionRegions.enumerated()), id: \.element.id) { index, region in
                HStack {
                    Button("영역 \(index + 1) 편집") { setDraft(region.unitRect, editing: region.id) }
                        .disabled(showFields)
                    Spacer()
                    Button {
                        model.removeManualProtection(in: photoID, id: region.id)
                    } label: { Image(systemName: "trash") }
                        .accessibilityLabel("직접 지정 영역 \(index + 1) 제거")
                        .help("직접 지정 영역 제거. 실행 취소할 수 있습니다.")
                        .disabled(showFields)
                }
            }
            Button { setDraft(CGRect(x: 0.35, y: 0.30, width: 0.30, height: 0.40), editing: nil) } label: {
                Label("영역 추가 (좌표 입력)", systemImage: "plus")
            }
            .disabled(showFields || photo.manualProtectionRegions.count >= ManualProtectionRegion.limit)
            .accessibilityHint("원본의 왼쪽과 위쪽 위치, 너비, 높이를 퍼센트로 지정합니다.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func coordinateEditor(_ photo: PhotoItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(editingID == nil ? "새 영역 좌표 (%)" : "영역 좌표 수정 (%)").font(.subheadline.weight(.semibold))
            HStack {
                coordinate("왼쪽", value: $x)
                coordinate("위쪽", value: $y)
            }
            HStack {
                coordinate("너비", value: $width)
                coordinate("높이", value: $height)
            }
            if saveError || draftRect == nil {
                Text(saveError ? "영역을 저장하지 못했습니다. 원본과 사진 상태를 확인하세요." : "사진 안의 유효한 영역을 지정하세요.")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("취소") { clearDraft() }
                Spacer()
                Button("보호 영역 저장") {
                    guard let rect = draftRect else { return }
                    if model.saveManualProtection(in: photo.id, id: editingID, unitRect: rect) {
                        model.showFaceOverlay = true
                        clearDraft()
                    } else { saveError = true }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draftRect == nil)
            }
        }
        .padding(10).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private func coordinate(_ name: String, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.caption)
            TextField("", text: value).accessibilityLabel("\(name) 퍼센트")
                .textFieldStyle(.roundedBorder)
        }
    }

    private var draftRect: CGRect? {
        guard showFields,
              let left = parse(x), let top = parse(y), let w = parse(width), let h = parse(height),
              left >= 0, top >= 0, w > 0, h > 0, left + w <= 100.000000001, top + h <= 100.000000001 else { return nil }
        let rect = CGRect(x: left / 100, y: top / 100, width: min(w / 100, 1 - left / 100),
                          height: min(h / 100, 1 - top / 100))
        return ManualProtectionRegion(unitRect: rect)?.unitRect
    }

    private func parse(_ text: String) -> Double? {
        let number = Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        return number?.isFinite == true ? number : nil
    }

    private func setDraft(_ rect: CGRect, editing id: UUID?) {
        // Keep drag coordinates at full precision; rounding both an origin and a
        // dimension independently could push a valid edge region outside the photo.
        x = String(Double(rect.minX * 100)); y = String(Double(rect.minY * 100))
        width = String(Double(rect.width * 100)); height = String(Double(rect.height * 100))
        editingID = id
        drawing = false
        saveError = false
        showFields = true
    }

    private func clearDraft() {
        showFields = false
        editingID = nil
        saveError = false
    }

    private func unitRect(start: CGPoint, end: CGPoint, in fit: CGRect) -> CGRect {
        func unit(_ a: CGFloat, _ origin: CGFloat, _ size: CGFloat) -> CGFloat { min(1, max(0, (a - origin) / size)) }
        let x1 = unit(start.x, fit.minX, fit.width), x2 = unit(end.x, fit.minX, fit.width)
        let y1 = unit(start.y, fit.minY, fit.height), y2 = unit(end.y, fit.minY, fit.height)
        return CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1))
    }
}
#endif
