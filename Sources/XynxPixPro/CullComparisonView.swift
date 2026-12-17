#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
import SwiftUI

/// A comparison shortlist, not an approval surface. At most two explicit
/// preview panes are ever rendered; marking a cut doesn't save/export pixels.
struct CullComparisonSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private enum Side: String, CaseIterable { case a = "A", b = "B" }
    private enum Mode: String, CaseIterable {
        case original = "A/B 원본"
        case result = "A/B 보정"
        case beforeAfter = "한 컷 전후"
    }
    private enum Shelf: String, CaseIterable {
        case all = "전체"
        case picks = "선정"
        case waiting = "미검토"
        case approved = "승인"
        case held = "보류"
    }
    private struct Version: Equatable {
        let key: CullFrameKey
        let edit: PhotoDeliveryStamp?
        let analyzed: Bool
    }

    @State private var aID: UUID?
    @State private var bID: UUID?
    @State private var focus: Side = .b
    @State private var mode: Mode = .original
    @State private var shelf: Shelf = .all
    @State private var search = ""
    @State private var panes: [CullFrameKey: CullFrame] = [:]
    @State private var lastComplete: [Version] = []
    @State private var pending: CullPreviewTicket?
    @State private var zoomed = false
    @State private var pan = CGPoint.zero
    @GestureState private var delta = CGPoint.zero
    @State private var pendingHold: UUID?
    @State private var confirmHold = false

    private var a: PhotoItem? { photo(aID) }
    private var b: PhotoItem? { photo(bID) }
    private var focused: PhotoItem? { focus == .a ? a : b }
    private var pickCount: Int { model.photos.filter(\.pickedForCull).count }
    private var candidates: [PhotoItem] {
        let rows = model.photos.filter { p in
            let match = search.isEmpty || p.fileName.localizedCaseInsensitiveContains(search)
            if !match { return false }
            switch shelf {
            case .all: return true
            case .picks: return p.pickedForCull
            case .waiting: return !p.heldForDelivery && !model.deliveryApproved(p)
            case .approved: return model.deliveryApproved(p)
            case .held: return p.heldForDelivery
            }
        }
        switch model.photoSort {
        case .added: return rows
        case .name: return rows.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        case .rating: return rows.sorted { $0.rating > $1.rating }
        }
    }

    private var intent: [Version] {
        switch mode {
        case .original: return [a, b].compactMap { version($0, .original) }
        case .result: return [a, b].compactMap { version($0, .result) }
        case .beforeAfter:
            return [version(focused, .croppedOriginal), version(focused, .result)].compactMap { $0 }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            top
            Divider()
            HStack(spacing: 0) {
                list
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        if mode == .beforeAfter {
                            pane(photo: focused, kind: .croppedOriginal, title: "원본 · 같은 크롭값", side: nil)
                            pane(photo: focused, kind: .result, title: "현재 보정 결과", side: nil)
                        } else {
                            let kind: CullFrameKind = mode == .original ? .original : .result
                            pane(photo: a, kind: kind, title: "A", side: .a)
                            pane(photo: b, kind: kind, title: "B", side: .b)
                        }
                    }
                    Text(mode == .original
                         ? "촬영본 전체를 비교합니다. 확대하면 두 화면을 함께 이동할 수 있습니다."
                         : "현재 컷의 실제 작업 미리보기입니다. 출고 파일을 열어 비교하는 화면은 아닙니다.")
                        .font(.caption2).foregroundStyle(.secondary)
                    if [a, b].contains(where: { $0?.sourceReference?.rawDevelopment != nil }) {
                        Text("RAW 원본 참조는 센서 데이터가 아닌 가져오기 때 현상된 작업 미리보기입니다.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    if mode == .beforeAfter, let focused, focused.sourceImage !== focused.originalSourceImage {
                        Text("합성한 컷은 같은 크롭값으로 보더라도 원본과 구도가 다를 수 있습니다.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    focusedTools
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            Divider()
            HStack {
                Text("선정 \(pickCount)장 · 선정은 출고 승인이 아닙니다.").font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("선정 컷만 출고 검토") { model.reviewCullSelection(preferred: focused?.id) }
                    .buttonStyle(.borderedProminent)
                    .disabled(pickCount == 0)
            }
            .padding(14)
        }
        .frame(minWidth: 780, idealWidth: 1040, minHeight: 530, idealHeight: 680)
        .onAppear {
            let visible = model.filteredPhotos.isEmpty ? model.photos : model.filteredPhotos
            if model.photoFilter == .picked { shelf = .picks }
            aID = (visible.first { $0.id == model.activePhotoID } ?? visible.first)?.id
            if let i = visible.firstIndex(where: { $0.id == aID }) {
                if i + 1 < visible.count { bID = visible[i + 1].id }
                else if i > 0 { bID = visible[i - 1].id }
            }
            focus = bID == nil ? .a : .b
        }
        .onChange(of: intent, initial: true) { _, current in render(current) }
        .onDisappear {
            pending?.cancel()
            pending = nil
        }
        .confirmationDialog("이 컷을 보류할까요?", isPresented: $confirmHold) {
            Button("보류") {
                if let pendingHold { model.setCullHold(true, for: pendingHold) }
                pendingHold = nil
            }
        } message: {
            Text("파일은 삭제하지 않습니다. 기존 출고 승인은 풀리고, 다시 검토할 때까지 내보내지 않습니다.")
        }
    }

    private var top: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Label("컷 비교", systemImage: "rectangle.split.2x1")
                    .font(.title2.weight(.semibold))
                Text("남길 컷을 고르고 나중에 출고 승인합니다.").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Picker("비교 대상", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 246)
            Button(zoomed ? "맞춤" : "미리보기 2×") { zoomed.toggle(); pan = .zero }
                .help("두 화면이 같은 비율로 확대됩니다. 2×는 원본 해상도 1:1 표시가 아닙니다.")
        }
        .padding(14)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("사진 목록", selection: $shelf) {
                ForEach(Shelf.allCases, id: \.self) { value in Text(value.rawValue).tag(value) }
            }
            .labelsHidden().pickerStyle(.segmented)
            TextField("파일 이름 검색", text: $search).textFieldStyle(.roundedBorder)
            Picker("채울 화면", selection: $focus) {
                ForEach(Side.allCases, id: \.self) { value in Text(value.rawValue).tag(value) }
            }
            .pickerStyle(.segmented)
            HStack {
                Button("이전 컷") { step(-1) }.keyboardShortcut(.leftArrow, modifiers: .option)
                Button("다음 컷") { step(1) }.keyboardShortcut(.rightArrow, modifiers: .option)
            }
            .controlSize(.small)
            .disabled(candidates.isEmpty)
            .help("선택한 화면의 사진을 바꿉니다. ⌥← / ⌥→")
            if candidates.isEmpty {
                Text("이 조건에 맞는 사진이 없습니다.").font(.caption).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollViewReader { scroller in
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(candidates) { candidate in
                                Button { assign(candidate.id) } label: {
                                    HStack(spacing: 7) {
                                        Image(decorative: candidate.thumbnail, scale: 1).resizable()
                                            .scaledToFill().frame(width: 37, height: 32).clipped()
                                            .clipShape(RoundedRectangle(cornerRadius: 4))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(candidate.fileName).lineLimit(1).truncationMode(.middle)
                                            Text(state(candidate)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer(minLength: 1)
                                        if candidate.id == aID || candidate.id == bID {
                                            Text(candidate.id == aID ? "A" : "B").font(.caption2.monospaced().bold())
                                        }
                                    }
                                    .padding(5)
                                    .frame(maxWidth: .infinity)
                                    .contentShape(Rectangle())
                                    .background(candidate.id == focused?.id ? Color.accentColor.opacity(0.17) : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 6))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(candidate.fileName), \(state(candidate))")
                                .accessibilityAddTraits(candidate.id == focused?.id ? .isSelected : [])
                                .id(candidate.id)
                            }
                        }
                    }
                    .onChange(of: focused?.id) { _, id in
                        if let id, candidates.contains(where: { $0.id == id }) { scroller.scrollTo(id) }
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 195)
    }

    private func pane(photo: PhotoItem?, kind: CullFrameKind, title: String, side: Side?) -> some View {
        let chosen = side == focus || side == nil
        let key = photo.map { CullFrameKey(photoID: $0.id, kind: kind) }
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                if let side {
                    Button(title) { focus = side }.font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .accessibilityLabel("\(title) 화면 선택")
                } else {
                    Text(title).font(.caption.weight(.semibold))
                }
                if let photo {
                    Text(photo.fileName).font(.caption).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 3)
            }
            ZStack {
                Color.black.opacity(0.85)
                if photo == nil {
                    Text("목록에서 비교할 사진을 선택하세요.").foregroundStyle(.secondary)
                } else if let key, lastComplete == intent, let frame = panes[key] {
                    switch frame {
                    case .image(let image):
                        imagePane(image)
                            .accessibilityLabel("\(title) 사진")
                    case .unavailable(let reason):
                        Text(reason).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                    }
                } else {
                    ProgressView("선택한 컷 준비 중")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(minHeight: 218)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(chosen ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: chosen ? 2 : 1))
            if let photo {
                Text(state(photo)).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func imagePane(_ image: CGImage) -> some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / CGFloat(image.width), proxy.size.height / CGFloat(image.height)) * (zoomed ? 2 : 1)
            let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
            let dx = zoomed ? min(0.5, max(-0.5, pan.x + delta.x)) * max(0, w - proxy.size.width) : 0
            let dy = zoomed ? min(0.5, max(-0.5, pan.y + delta.y)) * max(0, h - proxy.size.height) : 0
            Image(decorative: image, scale: 1).resizable()
                .frame(width: w, height: h)
                .position(x: proxy.size.width / 2 + dx, y: proxy.size.height / 2 + dy)
                .contentShape(Rectangle())
                .gesture(DragGesture()
                    .updating($delta) { event, value, _ in
                        if zoomed {
                            value = CGPoint(x: event.translation.width / max(1, proxy.size.width),
                                            y: event.translation.height / max(1, proxy.size.height))
                        }
                    }
                    .onEnded { event in
                        if zoomed {
                            pan.x = min(0.5, max(-0.5, pan.x + event.translation.width / max(1, proxy.size.width)))
                            pan.y = min(0.5, max(-0.5, pan.y + event.translation.height / max(1, proxy.size.height)))
                        }
                    })
        }
        .clipped()
    }

    private var focusedTools: some View {
        HStack(spacing: 7) {
            if let shot = focused {
                Button(shot.pickedForCull ? "선정 해제" : "이 컷 선정") {
                    model.setCullPick(!shot.pickedForCull, for: shot.id)
                }
                .keyboardShortcut("s", modifiers: .option)
                .help("⌥S · 출고 승인이 아닌 선정 표시")
                if shot.heldForDelivery {
                    Button("보류 해제") { model.setCullHold(false, for: shot.id) }
                } else {
                    Button("이 컷 보류…") {
                        pendingHold = shot.id
                        confirmHold = true
                    }
                    .keyboardShortcut("h", modifiers: .option)
                }
                Spacer()
                Text("대상: \(focus.rawValue) · \(shot.fileName)").font(.caption2)
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            } else {
                Text("대상 화면부터 선택하세요.").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
        }
        .controlSize(.small)
    }

    private func photo(_ id: UUID?) -> PhotoItem? {
        guard let id else { return nil }
        return model.photos.first { $0.id == id }
    }

    private func state(_ photo: PhotoItem) -> String {
        let review = photo.heldForDelivery ? "보류" : (model.deliveryApproved(photo) ? "승인" : "미검토")
        return photo.pickedForCull ? "선정 · \(review)" : review
    }

    private func assign(_ id: UUID) {
        if focus == .a {
            if id == bID { bID = aID }
            aID = id
        } else {
            if id == aID { aID = bID }
            bID = id
        }
        pan = .zero
    }

    private func step(_ direction: Int) {
        let pinned = focus == .a ? bID : aID
        let ids = candidates.map(\.id).filter { $0 != pinned }
        guard !ids.isEmpty else { return }
        if let id = focused?.id, let index = ids.firstIndex(of: id) {
            let next = (index + direction + ids.count) % ids.count
            assign(ids[next])
        } else if let next = direction > 0 ? ids.first : ids.last {
            assign(next)
        }
    }

    private func version(_ photo: PhotoItem?, _ kind: CullFrameKind) -> Version? {
        guard let photo else { return nil }
        return Version(key: CullFrameKey(photoID: photo.id, kind: kind),
                       edit: kind == .original ? nil : model.deliveryStamp(for: photo),
                       analyzed: kind == .result && photo.isAnalyzed)
    }

    private func render(_ current: [Version]) {
        pending?.cancel()
        panes = [:]
        lastComplete = []
        guard !current.isEmpty else { pending = nil; return }
        let ticket = CullPreviewTicket()
        pending = ticket
        model.makeCullFrames(current.map(\.key), ticket: ticket) { result in
            guard pending === ticket, current == intent else { return }
            panes = result
            lastComplete = current
            pending = nil
        }
    }
}
#endif
