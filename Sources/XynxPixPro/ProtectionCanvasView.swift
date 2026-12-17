#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
import SwiftUI

/// Display the same original-coordinate shape in the protection editor and preview.
struct ProtectionMaskOutline: View {
    let region: ManualProtectionRegion
    let fittedSize: CGSize
    let color: Color

    var body: some View {
        Canvas { context, _ in
            let scale = fittedSize
            func map(_ point: CGPoint) -> CGPoint {
                CGPoint(x: point.x * scale.width, y: point.y * scale.height)
            }
            if region.shape == .brush {
                let dots = region.stroke.map(map)
                guard let first = dots.first else { return }
                let r = CGFloat(region.radius) * min(scale.width, scale.height)
                let edge = r * (1 + 2 * CGFloat(region.feather))
                if dots.count == 1 || dots.allSatisfy({ $0 == first }) {
                    func circle(_ radius: CGFloat) -> Path {
                        Path(ellipseIn: CGRect(x: first.x - radius, y: first.y - radius,
                                               width: 2 * radius, height: 2 * radius))
                    }
                    context.fill(circle(edge), with: .color(color.opacity(0.10)))
                    context.fill(circle(r), with: .color(color.opacity(0.25)))
                    context.stroke(circle(r), with: .color(color), lineWidth: 1)
                } else {
                    var line = Path()
                    line.move(to: first)
                    for dot in dots.dropFirst() { line.addLine(to: dot) }
                    context.stroke(line, with: .color(color.opacity(0.10)),
                                   style: StrokeStyle(lineWidth: 2 * edge, lineCap: .round, lineJoin: .round))
                    context.stroke(line, with: .color(color.opacity(0.25)),
                                   style: StrokeStyle(lineWidth: 2 * r, lineCap: .round, lineJoin: .round))
                    context.stroke(line, with: .color(color),
                                   style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [4, 3]))
                }
            } else {
                let unit = region.unitRect
                let core = CGRect(x: unit.minX * scale.width, y: unit.minY * scale.height,
                                  width: unit.width * scale.width, height: unit.height * scale.height)
                let edge = core.insetBy(dx: -core.width * CGFloat(region.feather),
                                        dy: -core.height * CGFloat(region.feather))
                func shape(_ rect: CGRect) -> Path {
                    region.shape == .ellipse ? Path(ellipseIn: rect) : Path(rect)
                }
                if region.feather > 0 {
                    context.stroke(shape(edge), with: .color(color.opacity(0.75)),
                                   style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                context.fill(shape(core), with: .color(color.opacity(0.15)))
                context.stroke(shape(core), with: .color(color), lineWidth: 1.5)
            }
        }
        .frame(width: fittedSize.width, height: fittedSize.height)
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct FaceProtectionEditor: View {
    @EnvironmentObject private var model: AppModel
    let photoID: UUID

    @State private var tool: ManualProtectionShape = .ellipse
    @State private var draftShape: ManualProtectionShape = .ellipse
    @State private var feather = 0.15
    @State private var radius = 0.025
    @State private var draftStroke = [CGPoint]()
    @State private var liveStroke = [CGPoint]()
    @State private var strokeTooLong = false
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
    private var hasDraft: Bool { showFields || dragPreview != nil || !liveStroke.isEmpty }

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
                            Picker("보호 영역 도구", selection: $tool) {
                                ForEach([ManualProtectionShape.ellipse, .brush, .rectangle], id: \.self) { shape in
                                    Text(toolName(shape)).tag(shape)
                                }
                            }
                            .pickerStyle(.segmented).labelsHidden().frame(width: 198)
                            .disabled(hasDraft)
                            Toggle("사진 위에 그리기", isOn: $drawing)
                                .toggleStyle(.switch).controlSize(.small)
                                .onChange(of: drawing) { _, enabled in
                                    if enabled { strokeTooLong = false }
                                    if !enabled { liveStroke = []; dragPreview = nil }
                                }
                                .disabled(showFields || photo.manualProtectionRegions.count >= ManualProtectionRegion.limit)
                        }
                        if tool == .brush && !showFields {
                            HStack {
                                Slider(value: $radius, in: ManualProtectionRegion.radiusRange) {
                                    Text("브러시 크기")
                                }
                                .accessibilityValue("\(Int((radius * 200).rounded()))%, 사진 짧은 변 기준 지름")
                                Text("지름 \(Int((radius * 200).rounded()))%")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            .disabled(!liveStroke.isEmpty)
                        }
                        if strokeTooLong {
                            Text("브러시 선이 너무 깁니다. 저장하지 않았습니다. 짧은 선을 여러 번 나눠 그리세요.")
                                .font(.caption).foregroundStyle(.orange)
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

                ForEach(photo.manualProtectionRegions) { region in
                    ProtectionMaskOutline(region: region, fittedSize: fit.size, color: .orange)
                        .position(x: fit.midX, y: fit.midY)
                }
                if let draft = liveRegion ?? draftRegion {
                    ProtectionMaskOutline(region: draft, fittedSize: fit.size, color: .yellow)
                        .position(x: fit.midX, y: fit.midY)
                }
                if drawing {
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .frame(width: w, height: h).position(x: fit.midX, y: fit.midY)
                        .gesture(DragGesture(minimumDistance: tool == .brush ? 0 : 4,
                                             coordinateSpace: .named("protectionCanvas"))
                            .onChanged { value in updateGesture(value, in: fit) }
                            .onEnded { value in endGesture(value, in: fit) })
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
                    Button("\(index + 1). \(toolName(region.shape)) 편집") { editDraft(region) }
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
            Button { beginKeyboardDraft() } label: {
                Label("영역 추가 (좌표 입력)", systemImage: "plus")
            }
            .disabled(showFields || photo.manualProtectionRegions.count >= ManualProtectionRegion.limit)
            .accessibilityHint("원본 좌표 또는 브러시의 시작점과 끝점을 퍼센트로 입력합니다.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func coordinateEditor(_ photo: PhotoItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("\(toolName(draftShape)) \(editingID == nil ? "추가" : "편집")")
                .font(.subheadline.weight(.semibold))
            if draftShape != .brush || draftStroke.isEmpty {
                HStack {
                    coordinate(draftShape == .brush ? "시작 X" : "왼쪽", value: $x)
                    coordinate(draftShape == .brush ? "시작 Y" : "위쪽", value: $y)
                }
                HStack {
                    coordinate(draftShape == .brush ? "끝 X" : "너비", value: $width)
                    coordinate(draftShape == .brush ? "끝 Y" : "높이", value: $height)
                }
                if draftShape == .brush {
                    Text("시작과 끝을 같게 두면 한 점을 보호합니다.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            if draftShape == .brush {
                Slider(value: $radius, in: ManualProtectionRegion.radiusRange) {
                    Text("브러시 크기")
                }
                .accessibilityValue("\(Int((radius * 200).rounded()))%, 사진 짧은 변 기준 지름")
            }
            Slider(value: $feather, in: ManualProtectionRegion.featherRange, step: 0.01) {
                Text("가장자리 부드러움")
            }
            .accessibilityValue("\(Int((feather * 100).rounded()))%")
            Text("가장자리 \(Int((feather * 100).rounded()))% · 영역 안쪽은 원본 유지")
                .font(.caption2).foregroundStyle(.secondary)
            if saveError || draftRegion == nil {
                Text(saveError ? "영역을 저장하지 못했습니다. 원본과 사진 상태를 확인하세요." : "사진 안의 유효한 영역을 지정하세요.")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("취소") { clearDraft() }
                Spacer()
                Button("보호 영역 저장") {
                    guard let region = draftRegion else { return }
                    if model.saveManualProtection(in: photo.id, region: region, replacing: editingID) {
                        model.showFaceOverlay = true
                        clearDraft()
                    } else { saveError = true }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draftRegion == nil)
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

    private var draftRegion: ManualProtectionRegion? {
        guard showFields else { return nil }
        let id = editingID ?? draftID
        if draftShape == .brush, !draftStroke.isEmpty {
            return ManualProtectionRegion(id: id, stroke: draftStroke, radius: radius, feather: feather)
        }
        guard let a = parse(x), let b = parse(y), let c = parse(width), let d = parse(height) else { return nil }
        if draftShape == .brush {
            guard [a, b, c, d].allSatisfy({ (0...100).contains($0) }) else { return nil }
            let start = CGPoint(x: a / 100, y: b / 100), end = CGPoint(x: c / 100, y: d / 100)
            return ManualProtectionRegion(id: id, stroke: start == end ? [start] : [start, end],
                                          radius: radius, feather: feather)
        }
        guard a >= 0, b >= 0, c > 0, d > 0, a + c <= 100.000000001, b + d <= 100.000000001 else { return nil }
        let rect = CGRect(x: a / 100, y: b / 100, width: min(c / 100, 1 - a / 100),
                          height: min(d / 100, 1 - b / 100))
        return ManualProtectionRegion(id: id, unitRect: rect, shape: draftShape, feather: feather)
    }

    private var liveRegion: ManualProtectionRegion? {
        if let dragPreview { return ManualProtectionRegion(unitRect: dragPreview, shape: tool) }
        return ManualProtectionRegion(stroke: liveStroke, radius: radius)
    }

    @State private var draftID = UUID()

    private func parse(_ text: String) -> Double? {
        let number = Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        return number?.isFinite == true ? number : nil
    }

    private func toolName(_ shape: ManualProtectionShape) -> String {
        switch shape {
        case .ellipse: return "타원"
        case .rectangle: return "사각형"
        case .brush: return "브러시"
        }
    }

    private func beginKeyboardDraft() {
        startDraft(shape: tool)
        if tool == .brush {
            x = "50"; y = "50"; width = "50"; height = "50"
        } else {
            setRectFields(CGRect(x: 0.35, y: 0.30, width: 0.30, height: 0.40))
        }
    }

    private func editDraft(_ region: ManualProtectionRegion) {
        startDraft(shape: region.shape)
        editingID = region.id
        feather = region.feather
        if region.shape == .brush {
            radius = region.radius
            draftStroke = region.stroke
        } else {
            setRectFields(region.unitRect)
        }
    }

    private func setRectFields(_ rect: CGRect) {
        // Preserve exact source coordinates, notably at photo edges.
        x = String(Double(rect.minX * 100)); y = String(Double(rect.minY * 100))
        width = String(Double(rect.width * 100)); height = String(Double(rect.height * 100))
    }

    private func startDraft(shape: ManualProtectionShape) {
        draftID = UUID()
        editingID = nil
        draftShape = shape
        draftStroke = []
        drawing = false
        strokeTooLong = false
        saveError = false
        feather = 0.15
        showFields = true
    }

    private func clearDraft() {
        showFields = false
        editingID = nil
        draftStroke = []
        saveError = false
    }

    private func updateGesture(_ value: DragGesture.Value, in fit: CGRect, finishing: Bool = false) {
        guard drawing else { return }
        if tool != .brush {
            dragPreview = unitRect(start: value.startLocation, end: value.location, in: fit)
            return
        }
        guard !strokeTooLong else { return }
        if liveStroke.isEmpty { liveStroke.append(unitPoint(value.startLocation, in: fit)) }
        let point = unitPoint(value.location, in: fit)
        guard let last = liveStroke.last, point != last else { return }
        let distance = hypot((last.x - point.x) * fit.width, (last.y - point.y) * fit.height)
        guard finishing || distance >= 2.5 else { return }
        guard liveStroke.count < ManualProtectionRegion.maximumStrokePoints else {
            strokeTooLong = true
            liveStroke = []
            drawing = false
            return
        }
        liveStroke.append(point)
    }

    private func endGesture(_ value: DragGesture.Value, in fit: CGRect) {
        guard drawing else { return }
        updateGesture(value, in: fit, finishing: true)
        defer { liveStroke = []; dragPreview = nil }
        if tool == .brush {
            guard !strokeTooLong, !liveStroke.isEmpty else { return }
            startDraft(shape: .brush)
            draftStroke = liveStroke
        } else if let rect = dragPreview, ManualProtectionRegion(unitRect: rect, shape: tool) != nil {
            startDraft(shape: tool)
            setRectFields(rect)
        }
    }

    private func unitPoint(_ point: CGPoint, in fit: CGRect) -> CGPoint {
        CGPoint(x: min(1, max(0, (point.x - fit.minX) / fit.width)),
                y: min(1, max(0, (point.y - fit.minY) / fit.height)))
    }

    private func unitRect(start: CGPoint, end: CGPoint, in fit: CGRect) -> CGRect {
        func unit(_ a: CGFloat, _ origin: CGFloat, _ size: CGFloat) -> CGFloat { min(1, max(0, (a - origin) / size)) }
        let x1 = unit(start.x, fit.minX, fit.width), x2 = unit(end.x, fit.minX, fit.width)
        let y1 = unit(start.y, fit.minY, fit.height), y2 = unit(end.y, fit.minY, fit.height)
        return CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1))
    }
}
#endif
