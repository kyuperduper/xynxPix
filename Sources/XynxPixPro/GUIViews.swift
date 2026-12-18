// Pro Dark Studio SwiftUI Workspace for XynxPixPro:
//   - Top studio header bar (tools, Library / Retouch mode, Export gold CTA)
//   - Left collapsible sidebar (Presets 2-col cards + custom save + History stack)
//   - Center black viewport (zoom/pan, draggable Before/After split, click-to-heal)
//     + Bottom multi-photo filmstrip (ratings, flags, zoom presets, drag-and-drop)
//   - Right studio inspector (Master strength, Individual/All faces, 6 collapsible
//     portrait sections with per-section eye bypass & reset, colour swatches,
//     Save Preset & Sync All) + Far-right vertical icon rail.

#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Studio Theme Palette

private enum StudioTheme {
    static let canvasBg    = Color.black
    static let barBg       = Color(red: 0.085, green: 0.088, blue: 0.098)
    static let panelBg     = Color(red: 0.105, green: 0.108, blue: 0.120)
    static let cardBg      = Color(red: 0.145, green: 0.150, blue: 0.165)
    static let railBg      = Color(red: 0.075, green: 0.078, blue: 0.086)
    static let border      = Color.white.opacity(0.08)
    static let textPrimary = Color.white.opacity(0.92)
    static let textMuted   = Color.white.opacity(0.54)
    static let accentGold  = Color(red: 0.96, green: 0.83, blue: 0.16)
    static let accentBlue  = Color(red: 0.34, green: 0.65, blue: 0.98)

    static func color(hex: String) -> Color {
        let h = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var v: UInt64 = 0
        Scanner(string: h).scanHexInt64(&v)
        let r = Double((v >> 16) & 0xFF) / 255
        let g = Double((v >> 8) & 0xFF) / 255
        let b = Double(v & 0xFF) / 255
        return Color(red: r, green: g, blue: b)
    }
}

// MARK: - Root Studio ContentView

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var isDropTargeted = false
    @State private var wantsDeliveryPlan = false

    var body: some View {
        Group {
            if model.aiLabModeOpen {
                AILabWorkspaceView()
            } else {
                VStack(spacing: 0) {
                    TopStudioBar()
                    Divider().background(StudioTheme.border)

                    ProjectRecoveryBanner()
                    if model.workspaceMode == .delivery {
                        HStack(spacing: 0) {
                            DeliveryReviewLane().frame(width: 252)
                            Divider()
                            VStack(spacing: 0) {
                                StudioCanvasViewport()
                                Divider()
                                FilmstripBar().frame(height: 112)
                            }
                            Divider()
                            DeliveryReviewInspector().frame(width: 306)
                        }
                    } else if model.workspaceMode == .library {
                        LibraryGridView()
                    } else {
                        HStack(spacing: 0) {
                            if model.leftPanelOpen {
                                LeftSidebarView()
                                    .frame(width: 256)
                                Divider().background(StudioTheme.border)
                            }
                            VStack(spacing: 0) {
                                StudioCanvasViewport()
                                Divider().background(StudioTheme.border)
                                FilmstripBar()
                                    .frame(height: 112)
                            }
                            Divider().background(StudioTheme.border)
                            RightInspectorView()
                                .frame(width: 316)
                            Divider().background(StudioTheme.border)
                            RightIconRail()
                                .frame(width: 44)
                        }
                    }
                }
            }
        }
        .background(StudioTheme.canvasBg)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(StudioTheme.accentGold, lineWidth: 3)
                    .background(StudioTheme.accentGold.opacity(0.08))
                    .overlay(
                        Label("사진을 놓아 프로젝트에 추가", systemImage: "photo.badge.plus")
                            .font(.title3.bold())
                            .foregroundStyle(StudioTheme.accentGold)
                            .padding(16)
                            .background(.black.opacity(0.8), in: Capsule())
                    )
                    .padding(12)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers)
        }
        .sheet(isPresented: $model.showCaptureStudio) {
            CaptureIntakeView(studio: model.captureStudio,
                              projectHashes: Set(model.photos.compactMap { $0.sourceReference?.sha256 }))
                .onAppear { [model] in
                    model.captureStudio.bindImport { [weak model] url, hash in
                        guard let model else { throw CancellationError() }
                        try await model.importCapturedPhoto(url, pinnedSHA: hash)
                    }
                }
        }
        .sheet(isPresented: $model.showSavePresetSheet) {
            SavePresetSheet()
                .environmentObject(model)
        }
        .sheet(isPresented: $model.showExportSheet, onDismiss: {
            guard wantsDeliveryPlan else { return }
            wantsDeliveryPlan = false
            model.executeExport()
        }) {
            ExportOptionsSheet { wantsDeliveryPlan = true }
                .environmentObject(model)
        }
        .sheet(isPresented: $model.showDeliveryResults) {
            DeliveryResultsSheet().environmentObject(model)
        }
        .sheet(isPresented: $model.showCullComparison) {
            CullComparisonSheet().environmentObject(model)
        }
        .sheet(isPresented: Binding(
            get: { model.protectionEditorPhotoID != nil },
            set: { if !$0 { model.closeProtectionEditor() } }
        )) {
            if let id = model.protectionEditorPhotoID {
                FaceProtectionEditor(photoID: id).id(id).environmentObject(model)
            }
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        var found = false
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            found = true
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var url: URL? = nil
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else if let u = item as? URL { url = u }
                if let url {
                    DispatchQueue.main.async { model.loadURLs([url]) }
                }
            }
        }
        return found
    }
}

// MARK: - Top Studio Header Bar

private struct TopStudioBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            // Left: Panel toggle, Add photos, Undo/Redo, Tools
            HStack(spacing: 6) {
                iconBtn("sidebar.left", help: "좌측 패널 토글", active: model.leftPanelOpen) {
                    model.leftPanelOpen.toggle()
                }
                iconBtn("plus", help: "사진 추가 (⌘O)") {
                    model.openImages()
                }
                CaptureIntakeButton(studio: model.captureStudio) { model.showCaptureStudio = true }
                Divider().frame(height: 16).background(StudioTheme.border)
                iconBtn("arrow.uturn.backward", help: "실행 취소 (⌘Z)", disabled: !model.canUndo) {
                    model.undo()
                }
                iconBtn("arrow.uturn.forward", help: "다시 실행 (⇧⌘Z)", disabled: !model.canRedo) {
                    model.redo()
                }
                Divider().frame(height: 16).background(StudioTheme.border)
                iconBtn("hand.raised", help: "이동 / 줌 도구", active: model.canvasTool == .hand && !model.compareSplitOn) {
                    model.canvasTool = .hand
                    model.compareSplitOn = false
                    model.scheduleRender()
                }
                iconBtn("bandage", help: "수동 스팟 힐링 (피라미드 PatchMatch)", active: model.canvasTool == .heal) {
                    model.canvasTool = (model.canvasTool == .heal) ? .hand : .heal
                    if model.canvasTool == .heal { model.compareSplitOn = false; model.rightCategory = .heal }
                }
                iconBtn("rectangle.split.2x1", help: "전/후 분할 비교", active: model.compareSplitOn) {
                    model.toggleCompareSplit()
                }

                // AI Lab full-window workspace pill (AI 배경 혼합 · 컷아웃 · 마스크 브러시)
                Button {
                    model.openAILabWorkspace()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "wand.and.stars.inverse")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(
                                LinearGradient(colors: [Color(red: 0.45, green: 0.80, blue: 1.0),
                                                        Color(red: 0.72, green: 0.56, blue: 1.0)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing))
                        Text("AI Lab")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 4.5)
                    .background(
                        LinearGradient(colors: [Color(red: 0.14, green: 0.18, blue: 0.28),
                                                Color(red: 0.19, green: 0.14, blue: 0.28)],
                                       startPoint: .leading, endPoint: .trailing),
                        in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(LinearGradient(colors: [StudioTheme.accentBlue.opacity(0.65),
                                                            Color.purple.opacity(0.55)],
                                                   startPoint: .leading, endPoint: .trailing), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("AI Lab 스튜디오 열기 (컬러 매칭 · 배경 · 리라이팅 · 원클릭 보정)")

                // Quick 1-click AI Auto pill
                Button {
                    model.aiSmartPortrait()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.caption.bold())
                            .foregroundStyle(StudioTheme.accentGold)
                        Text("AI 자동")
                            .font(.caption.bold())
                            .foregroundStyle(StudioTheme.textPrimary)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(StudioTheme.cardBg, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(StudioTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(model.activePhoto == nil)
                .help("사진 톤·화이트밸런스·인물 원클릭 스마트 보정")
            }

            Spacer()

            // Center: Library / Retouch mode switch
            HStack(spacing: 24) {
                ForEach(WorkspaceMode.allCases, id: \.self) { mode in
                    Button {
                        model.workspaceMode = mode
                        if mode == .delivery {
                            model.canvasTool = .hand
                            model.showFaceOverlay = true
                        }
                    } label: {
                        VStack(spacing: 4) {
                            Text(mode.rawValue)
                                .font(.system(size: 13, weight: model.workspaceMode == mode ? .bold : .medium))
                                .foregroundStyle(model.workspaceMode == mode ? .white : StudioTheme.textMuted)
                            Rectangle()
                                .fill(model.workspaceMode == mode ? StudioTheme.accentGold : .clear)
                                .frame(width: 28, height: 2)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            // Right: Copy/Paste, Reset & Gold Export CTA
            HStack(spacing: 6) {
                iconBtn("doc.on.doc", help: "보정값 복사 (⇧⌘C)", disabled: model.activePhoto == nil) {
                    model.copyAdjustments()
                }
                iconBtn("doc.on.clipboard", help: "보정값 붙여넣기 (⇧⌘V)", active: model.copiedRecipe != nil, disabled: model.activePhoto == nil || model.copiedRecipe == nil) {
                    model.pasteAdjustments()
                }
                Divider().frame(height: 16).background(StudioTheme.border)
                Button {
                    model.resetAll()
                } label: {
                    Label("초기화", systemImage: "arrow.counterclockwise")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(StudioTheme.textMuted)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(StudioTheme.cardBg, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .disabled(model.activePhoto == nil)

                Menu {
                    Button("현재 승인 사진 내보내기…") { model.openExportSheet(batch: false) }
                        .disabled(!model.canExportCurrent || model.deliveryInProgress)
                    Button("필터 내 승인 \(model.approvedVisibleCount)장 내보내기…") { model.openExportSheet(batch: true) }
                        .disabled(model.approvedVisibleCount == 0 || !model.isReady || model.deliveryInProgress)
                    Button("컷 비교·선별…") { model.openCull() }
                        .disabled(model.photos.isEmpty || model.deliveryInProgress)
                    Button("검토·출고 열기") {
                        model.workspaceMode = .delivery
                        model.canvasTool = .hand
                        model.showFaceOverlay = true
                    }
                    Button(model.deliveryRecoveryBusy ? "이전 출고 확인 중…" : "이전 출고 확인·이어가기…") {
                        model.openPreviousDelivery()
                    }
                    .disabled(model.deliveryInProgress || model.deliveryRecoveryBusy)
                    if !model.deliveryResults.isEmpty {
                        Button(model.deliveryInProgress ? "저장 진행률 보기" : "최근 저장 결과 보기") {
                            model.showDeliveryResults = true
                        }
                    }
                } label: {
                    Text("출고 ▾")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(StudioTheme.accentGold, in: RoundedRectangle(cornerRadius: 7))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .padding(.leading, 78)
        .padding(.trailing, 12)
        .frame(height: 44)
        .background(StudioTheme.barBg)
    }

    private func iconBtn(_ sys: String, help: String, active: Bool = false, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: sys)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(disabled ? Color.white.opacity(0.22) : (active ? StudioTheme.accentGold : StudioTheme.textPrimary))
                .frame(width: 28, height: 26)
                .background(active ? StudioTheme.accentGold.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }
}

// MARK: - Left Sidebar (Icon Strip + Presets Grid / History Stack)

private struct LeftSidebarView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            // Far-left mini icon strip
            VStack(spacing: 12) {
                leftRailBtn("slider.horizontal.3", tab: .presets, help: "프리셋")
                leftRailBtn("clock.arrow.circlepath", tab: .history, help: "편집 히스토리")
                Spacer()
            }
            .padding(.top, 12)
            .frame(width: 36)
            .background(StudioTheme.railBg)

            Divider().background(StudioTheme.border)

            if model.leftTab == .presets {
                PresetsSidebarContent()
            } else {
                HistorySidebarContent()
            }
        }
        .background(StudioTheme.panelBg)
    }

    private func leftRailBtn(_ icon: String, tab: LeftPanelTab, help: String) -> some View {
        Button { model.leftTab = tab } label: {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(model.leftTab == tab ? StudioTheme.accentGold : StudioTheme.textMuted)
                .frame(width: 28, height: 28)
                .background(model.leftTab == tab ? StudioTheme.accentGold.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct PresetsSidebarContent: View {
    @EnvironmentObject var model: AppModel
    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 6) {
                Text("프리셋")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(StudioTheme.textPrimary)
                Spacer()
                Button {
                    model.newPresetName = ""
                    model.showSavePresetSheet = true
                } label: {
                    Image(systemName: "plus.rectangle.on.rectangle")
                        .font(.system(size: 12))
                        .foregroundStyle(StudioTheme.textMuted)
                }
                .buttonStyle(.plain)
                .disabled(model.activePhoto == nil)
                .help("현재 보정값을 내 프리셋으로 저장")

                Menu {
                    Button("프리셋 JSON 가져오기…") { model.importPresetsJSON() }
                    Button("내 프리셋 JSON 내보내기…") { model.exportPresetsJSON() }
                        .disabled(model.customPresets.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(StudioTheme.textMuted)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(.horizontal, 10)
            .padding(.top, 12)
            .padding(.bottom, 8)

            // Segmented: 추천 / 내 프리셋
            HStack(spacing: 4) {
                segPill("추천 (\(Presets.builtIn.count))", active: model.presetTab == 0) { model.presetTab = 0 }
                segPill("내 프리셋 (\(model.customPresets.count))", active: model.presetTab == 1) { model.presetTab = 1 }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)

            // Category filter dropdown (when viewing 추천 presets)
            if model.presetTab == 0 {
                Menu {
                    ForEach(PresetCategory.allCases) { cat in
                        Button {
                            model.presetCategory = cat
                        } label: {
                            HStack {
                                Text(cat.rawValue)
                                if model.presetCategory == cat { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .font(.caption2)
                            .foregroundStyle(StudioTheme.accentGold)
                        Text(model.presetCategory.rawValue)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(StudioTheme.textPrimary)
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(StudioTheme.textMuted)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(StudioTheme.cardBg, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(StudioTheme.border, lineWidth: 1))
                }
                .menuStyle(.borderlessButton)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            }

            // Search bar
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").font(.caption2).foregroundStyle(StudioTheme.textMuted)
                TextField("프리셋 검색…", text: $model.presetSearch)
                    .textFieldStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(StudioTheme.textPrimary)
                if !model.presetSearch.isEmpty {
                    Button { model.presetSearch = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.caption2).foregroundStyle(StudioTheme.textMuted)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(StudioTheme.cardBg, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(StudioTheme.border, lineWidth: 1))
            .padding(.horizontal, 10)
            .padding(.bottom, 8)

            // Preset 2-col grid
            ScrollView {
                let baseList: [StudioPreset] = {
                    if model.presetTab == 1 { return model.customPresets }
                    if model.presetCategory == .all { return Presets.builtIn }
                    return Presets.builtIn.filter { $0.category == model.presetCategory || $0.isAuto }
                }()
                let q = model.presetSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let list = q.isEmpty ? baseList : baseList.filter {
                    $0.name.lowercased().contains(q) || $0.desc.lowercased().contains(q) || $0.category.rawValue.lowercased().contains(q)
                }
                if list.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "bookmark.slash").font(.title3).foregroundStyle(StudioTheme.textMuted)
                        Text(model.presetTab == 1
                             ? "저장된 프리셋이 없습니다.\n우측 하단 '현재 프리셋 저장'을 눌러 추가하세요."
                             : "검색 조건에 맞는 프리셋이 없습니다.")
                            .font(.caption2)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(StudioTheme.textMuted)
                    }
                    .padding(.top, 36)
                    .padding(.horizontal, 12)
                } else {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(list) { preset in
                            PresetCard(preset: preset,
                                       isSelected: model.activePhoto?.activePresetId == preset.id,
                                       renderedThumb: model.presetThumbnails[preset.id]
                                           ?? model.activePhoto?.thumbnail
                                           ?? model.defaultSamplePortrait)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 12)
                }
            }

            Divider().background(StudioTheme.border)

            // Bottom pinned: 인물 보정 강도 (Master Strength)
            VStack(spacing: 4) {
                StudioSliderRow(
                    label: "인물 보정 강도",
                    value: model.masterStrengthBinding,
                    range: 0...100,
                    defaultValue: 100,
                    onEnd: { model.commitCheckpoint("마스터 강도") })
            }
            .padding(10)
            .background(StudioTheme.barBg)
        }
    }

    private func segPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(active ? .bold : .medium))
                .foregroundStyle(active ? .white : StudioTheme.textMuted)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(active ? StudioTheme.cardBg : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }
}

private struct PresetCard: View {
    @EnvironmentObject var model: AppModel
    let preset: StudioPreset
    let isSelected: Bool
    let renderedThumb: CGImage?

    var body: some View {
        Button {
            if model.activePhoto != nil {
                model.applyPreset(preset)
            } else {
                model.status = "사진을 열거나 샘플 인물을 선택해 '\(preset.name)' 프리셋을 적용하세요"
            }
        } label: {
            ZStack(alignment: .bottomLeading) {
                GeometryReader { geo in
                    ZStack {
                        LinearGradient(
                            colors: [StudioTheme.color(hex: preset.swatchHexA), StudioTheme.color(hex: preset.swatchHexB)],
                            startPoint: .topLeading, endPoint: .bottomTrailing)
                        if let renderedThumb {
                            Image(decorative: renderedThumb, scale: 1)
                                .resizable()
                                .scaledToFill()
                                .frame(width: geo.size.width, height: geo.size.height)
                                .clipped()
                        }
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.18), .black.opacity(0.84)],
                            startPoint: .top, endPoint: .bottom)
                    }
                }
                .frame(height: 88)
                .clipped()

                VStack {
                    HStack {
                        Spacer()
                        if preset.isAuto {
                            Image(systemName: "sparkles")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.black)
                                .padding(4)
                                .background(StudioTheme.accentGold, in: Circle())
                        }
                    }
                    Spacer()
                }
                .padding(5)

                Text(preset.name)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .shadow(color: .black.opacity(0.75), radius: 2, y: 1)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 5)
            }
            .frame(height: 88)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(isSelected ? StudioTheme.accentGold : StudioTheme.border, lineWidth: isSelected ? 2 : 1)
            )
            .contextMenu {
                if preset.isCustom {
                    Button("프리셋 삭제", role: .destructive) { model.deleteCustomPreset(preset.id) }
                }
            }
        }
        .buttonStyle(.plain)
        .help("\(preset.name) · \(preset.desc)")
    }
}

private struct HistorySidebarContent: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("히스토리")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(StudioTheme.textPrimary)
                .padding(12)
            Divider().background(StudioTheme.border)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    let items = model.activePhoto?.history ?? []
                    let curIdx = model.activePhoto?.historyIndex ?? 0
                    if items.isEmpty {
                        Text("편집 기록이 없습니다.")
                            .font(.caption)
                            .foregroundStyle(StudioTheme.textMuted)
                            .padding(12)
                    } else {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, snap in
                            let isCurrent = (idx == curIdx)
                            let isFuture = (idx > curIdx)
                            Button { model.jumpToHistory(index: idx) } label: {
                                HStack {
                                    Text("\(idx + 1).")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(isCurrent ? StudioTheme.accentGold : StudioTheme.textMuted)
                                    Text(snap.label)
                                        .font(.caption.weight(isCurrent ? .semibold : .regular))
                                        .foregroundStyle(isFuture ? StudioTheme.textMuted.opacity(0.6) : StudioTheme.textPrimary)
                                    Spacer()
                                    if isCurrent {
                                        Circle().fill(StudioTheme.accentGold).frame(width: 6, height: 6)
                                    }
                                }
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(isCurrent ? StudioTheme.cardBg : .clear,
                                            in: RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(8)
            }
        }
    }
}

// MARK: - Center Canvas Viewport (Zoom/Pan, Draggable Split, Click-to-Heal)

private struct StudioCanvasViewport: View {
    @EnvironmentObject var model: AppModel
    @State private var dragStartPan: CGSize = .zero
    @State private var pinchBaseZoom: Double? = nil
    @State private var healHoverLoc: CGPoint? = nil

    var body: some View {
        ZStack {
            StudioTheme.canvasBg

            if let photo = model.activePhoto, let img = photo.renderedPreview ?? Optional(photo.previewSource) {
                GeometryReader { geo in
                    let baseRect = fitRect(imgW: CGFloat(img.width), imgH: CGFloat(img.height),
                                           in: geo.size, inset: 20)
                    let scaledW = baseRect.width * model.zoomScale
                    let scaledH = baseRect.height * model.zoomScale
                    let centerX = geo.size.width * 0.5 + model.panOffset.width
                    let centerY = geo.size.height * 0.5 + model.panOffset.height
                    let activeRect = CGRect(x: centerX - scaledW * 0.5, y: centerY - scaledH * 0.5,
                                            width: scaledW, height: scaledH)

                    ZStack(alignment: .topLeading) {
                        Image(decorative: img, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: activeRect.width, height: activeRect.height)
                            .position(x: activeRect.midX, y: activeRect.midY)
                            .onTapGesture(count: 2) {
                                if model.canvasTool != .heal {
                                    if model.zoomScale > 1.05 { model.setZoomFit() } else { model.setZoom100() }
                                }
                            }
                            .gesture(
                                DragGesture(coordinateSpace: .named("viewport"))
                                    .onChanged { val in
                                        if model.canvasTool == .hand && model.zoomScale > 1.0 {
                                            model.panOffset = CGSize(
                                                width: dragStartPan.width + val.translation.width,
                                                height: dragStartPan.height + val.translation.height)
                                        }
                                    }
                                    .onEnded { _ in dragStartPan = model.panOffset }
                            )
                            .simultaneousGesture(
                                MagnifyGesture()
                                    .onChanged { val in
                                        let base = pinchBaseZoom ?? model.zoomScale
                                        if pinchBaseZoom == nil { pinchBaseZoom = base }
                                        let next = max(0.5, min(4.0, base * Double(val.magnification)))
                                        model.zoomScale = next
                                        if next <= 1.0 { model.panOffset = .zero }
                                        model.zoomPresetLabel = abs(next - 1.0) < 0.03 ? "맞춤" : "\(Int((next * 100).rounded()))%"
                                    }
                                    .onEnded { _ in pinchBaseZoom = nil }
                            )

                        // Interactive Clickable Face Bounding Box Overlay (Individual mode or Face Overlay toggle)
                        if model.canvasTool != .heal && photo.crop.isIdentity &&
                            (model.showFaceOverlay || (model.workspaceMode != .delivery && !photo.applyAllFaces && photo.faceCount > 0)) {
                            let bounds = photo.roiCache.faceBounds()
                            ForEach(Array(bounds.enumerated()), id: \.offset) { fi, box in
                                let isSelectedFace = (!photo.applyAllFaces && photo.selectedFaceIndex == fi)
                                let isProtected = photo.protectedFaceIndices.contains(fi) && !photo.protectionNeedsReview
                                let outline = isProtected ? StudioTheme.accentBlue : (isSelectedFace ? StudioTheme.accentGold : Color.white.opacity(0.65))
                                let rx = activeRect.minX + box.minX * activeRect.width
                                let ry = activeRect.minY + box.minY * activeRect.height
                                let rw = box.width * activeRect.width
                                let rh = box.height * activeRect.height
                                ZStack(alignment: .topLeading) {
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(outline, style: StrokeStyle(lineWidth: isProtected || isSelectedFace ? 2.2 : 1.3,
                                                                              dash: isProtected || isSelectedFace ? [] : [5, 3]))
                                    Text(isProtected ? "인물 \(fi + 1) · 보호" : "인물 \(fi + 1)")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(isSelectedFace ? .black : .white)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(isProtected ? StudioTheme.accentBlue.opacity(0.7) :
                                                        (isSelectedFace ? StudioTheme.accentGold : Color.black.opacity(0.72)), in: Capsule())
                                        .offset(x: 4, y: -18)
                                }
                                .frame(width: max(20, rw), height: max(20, rh))
                                .position(x: rx + rw * 0.5, y: ry + rh * 0.5)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if let idx = model.activeIndex {
                                        model.photos[idx].applyAllFaces = false
                                        model.photos[idx].selectedFaceIndex = fi
                                    }
                                }
                            }
                        }

                        if model.showFaceOverlay && photo.crop.isIdentity && model.canvasTool != .heal {
                            ForEach(Array(photo.manualProtectionRegions.enumerated()), id: \.element.id) { index, region in
                                let box = region.unitRect
                                ProtectionMaskOutline(region: region, fittedSize: activeRect.size, color: .orange)
                                    .frame(width: activeRect.width, height: activeRect.height)
                                    .clipped()
                                    .position(x: activeRect.midX, y: activeRect.midY)
                                    .allowsHitTesting(false).accessibilityHidden(true)
                                Text("직접 \(index + 1) · 보호")
                                    .font(.caption2.weight(.bold)).foregroundStyle(.white)
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(.black.opacity(0.76), in: Capsule())
                                    .fixedSize()
                                    .position(x: activeRect.minX + box.midX * activeRect.width,
                                              y: activeRect.minY + box.minY * activeRect.height + 10)
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }

                        // Interactive Spot Healing Overlay + Live Brush Hover Ring
                        if model.canvasTool == .heal {
                            ForEach(Array(photo.healSpots.enumerated()), id: \.offset) { _, s in
                                let r = CGFloat(s.radius) * max(activeRect.width, activeRect.height)
                                Circle()
                                    .stroke(StudioTheme.accentGold.opacity(0.85), lineWidth: 1.4)
                                    .background(Circle().fill(StudioTheme.accentGold.opacity(0.14)))
                                    .frame(width: max(8, r * 2), height: max(8, r * 2))
                                    .position(x: activeRect.minX + CGFloat(s.x) * activeRect.width,
                                              y: activeRect.minY + CGFloat(s.y) * activeRect.height)
                                    .allowsHitTesting(false)
                            }
                            if let hover = healHoverLoc, activeRect.contains(hover) {
                                let hr = CGFloat(model.healRadius) * max(activeRect.width, activeRect.height)
                                Circle()
                                    .stroke(Color.white.opacity(0.95), lineWidth: 1.5)
                                    .background(Circle().fill(StudioTheme.accentGold.opacity(0.16)))
                                    .frame(width: max(10, hr * 2), height: max(10, hr * 2))
                                    .position(hover)
                                    .allowsHitTesting(false)
                            }
                            Color.clear
                                .contentShape(Rectangle())
                                .frame(width: activeRect.width, height: activeRect.height)
                                .position(x: activeRect.midX, y: activeRect.midY)
                                .onContinuousHover(coordinateSpace: .named("viewport")) { phase in
                                    switch phase {
                                    case .active(let pt): healHoverLoc = pt
                                    case .ended: healHoverLoc = nil
                                    }
                                }
                                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("viewport")).onEnded { val in
                                    let nx = Double((val.location.x - activeRect.minX) / max(1, activeRect.width))
                                    let ny = Double((val.location.y - activeRect.minY) / max(1, activeRect.height))
                                    if nx >= 0 && nx <= 1 && ny >= 0 && ny <= 1 {
                                        model.addHealSpot(nx: nx, ny: ny)
                                    }
                                })
                        }

                        // Full-Height Draggable Before/After Split Divider + Badges
                        if model.compareSplitOn {
                            let splitX = activeRect.minX + CGFloat(model.splitPos) * activeRect.width

                            // Top badges ("원본" left | "보정" right)
                            Text("원본")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Color.black.opacity(0.72), in: Capsule())
                                .position(x: max(activeRect.minX + 28, splitX - 30), y: activeRect.minY + 18)
                                .allowsHitTesting(false)

                            Text("보정")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(StudioTheme.accentGold.opacity(0.92), in: Capsule())
                                .position(x: min(activeRect.maxX - 28, splitX + 30), y: activeRect.minY + 18)
                                .allowsHitTesting(false)

                            ZStack {
                                Color.clear.frame(width: 28, height: activeRect.height)
                                Rectangle()
                                    .fill(Color.white.opacity(0.9))
                                    .frame(width: 1.5, height: activeRect.height)
                                ZStack {
                                    Circle().fill(Color.black.opacity(0.78)).frame(width: 30, height: 30)
                                    Circle().stroke(Color.white, lineWidth: 1.5).frame(width: 30, height: 30)
                                    Image(systemName: "arrow.left.and.right")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .contentShape(Rectangle())
                            .position(x: splitX, y: activeRect.midY)
                            .gesture(DragGesture(coordinateSpace: .named("viewport")).onChanged { val in
                                let nx = Double((val.location.x - activeRect.minX) / max(1, activeRect.width))
                                model.splitPos = min(0.98, max(0.02, nx))
                                model.scheduleRender()
                            })
                        }
                    }
                    .coordinateSpace(name: "viewport")
                    .onChange(of: model.panOffset) { _, newVal in
                        if newVal == .zero { dragStartPan = .zero }
                    }
                }
                .clipped()
            } else {
                VStack(spacing: 16) {
                    if let sample = model.defaultSamplePortrait {
                        Image(decorative: sample, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 112, height: 112)
                            .clipShape(Circle())
                            .overlay(Circle().stroke(StudioTheme.accentGold.opacity(0.55), lineWidth: 2))
                            .shadow(color: .black.opacity(0.6), radius: 14)
                    } else {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 54))
                            .foregroundStyle(Color.white.opacity(0.18))
                    }
                    VStack(spacing: 4) {
                        Text("사진을 열거나 여기로 드래그하세요")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(StudioTheme.textPrimary)
                        Text("최대 32인 동시 인식 · 100% 로컬 Metal GPU · 워터마크 없음")
                            .font(.caption)
                            .foregroundStyle(StudioTheme.textMuted)
                    }
                    HStack(spacing: 10) {
                        Button { model.openImages() } label: {
                            Label("사진 열기 (다중 선택)", systemImage: "folder.badge.plus")
                                .font(.caption.bold())
                                .foregroundStyle(.black)
                                .padding(.horizontal, 16).padding(.vertical, 8)
                                .background(StudioTheme.accentGold, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)

                        Button { model.openAILabWorkspace() } label: {
                            Label("AI Lab (배경 혼합)", systemImage: "wand.and.stars")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(StudioTheme.cardBg, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(StudioTheme.accentBlue.opacity(0.55), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    VStack(spacing: 6) {
                        Text("또는 내장 샘플 인물로 바로 테스트")
                            .font(.caption2)
                            .foregroundStyle(StudioTheme.textMuted)
                        HStack(spacing: 8) {
                            sampleChip("여성 스튜디오", file: "portrait_female.jpg")
                            sampleChip("남성 스튜디오", file: "portrait_male.jpg")
                            sampleChip("단체 사진 (다인물)", file: "group_sample.jpg")
                        }
                    }
                    .padding(.top, 4)
                }
            }

            // Floating HUD overlays (top-left progress/tool hint, bottom-left status, bottom-right compare)
            VStack {
                HStack {
                    if model.isRendering {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("렌더링…").font(.caption2).foregroundStyle(.white)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(.black.opacity(0.65), in: Capsule())
                    }
                    if model.canvasTool == .heal {
                        Text("스팟 힐링 모드 · 잡티를 클릭해 피라미드 복원")
                            .font(.caption2.bold())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(StudioTheme.accentGold, in: Capsule())
                    }
                    Spacer()
                }
                Spacer()
                HStack(spacing: 6) {
                    Text(model.status)
                        .font(.caption2)
                        .foregroundStyle(StudioTheme.textMuted)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(StudioTheme.barBg.opacity(0.88), in: Capsule())
                        .overlay(Capsule().stroke(StudioTheme.border, lineWidth: 1))
                    if model.lastRenderMs > 0 {
                        Text(String(format: "Metal %.0fms", model.lastRenderMs))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.green.opacity(0.88))
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(StudioTheme.barBg.opacity(0.88), in: Capsule())
                            .overlay(Capsule().stroke(StudioTheme.border, lineWidth: 1))
                    }
                    Spacer()
                    if let p = model.activePhoto {
                        HStack(spacing: 6) {
                            if p.sourceImage === p.originalSourceImage {
                                Button { model.openProtectionEditor() } label: {
                                    Image(systemName: "lock.shield")
                                        .font(.caption)
                                        .foregroundStyle(p.manualProtectionRegions.isEmpty && p.protectedFaceIndices.isEmpty
                                                         ? .white : StudioTheme.accentGold)
                                        .frame(width: 28, height: 26)
                                        .background(StudioTheme.barBg.opacity(0.9), in: RoundedRectangle(cornerRadius: 6))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("얼굴 보호 편집")
                                .help("감지한 얼굴을 선택하거나 놓친 얼굴을 원본 위에서 직접 지정")
                            }
                            if p.crop.isIdentity && (p.faceCount > 0 || !p.manualProtectionRegions.isEmpty) {
                                Button { model.showFaceOverlay.toggle() } label: {
                                    Image(systemName: "person.viewfinder")
                                        .font(.caption)
                                        .foregroundStyle(model.showFaceOverlay ? StudioTheme.accentGold : .white)
                                        .frame(width: 28, height: 26)
                                        .background(StudioTheme.barBg.opacity(0.9), in: RoundedRectangle(cornerRadius: 6))
                                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(StudioTheme.border, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                .help("검출된 얼굴 영역 표시 (⇧⌘F)")
                            }
                            Button {
                                model.showOriginal.toggle()
                                model.scheduleRender()
                            } label: {
                                Text(model.showOriginal ? "원본 표시 중" : "활성화")
                                    .font(.caption2.bold())
                                    .foregroundStyle(model.showOriginal ? .white : StudioTheme.accentGold)
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(StudioTheme.barBg.opacity(0.9), in: Capsule())
                                    .overlay(Capsule().stroke(model.showOriginal ? StudioTheme.border : StudioTheme.accentGold.opacity(0.8), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .help("원본 / 보정 전환 (\\)")

                            Button { model.toggleCompareSplit() } label: {
                                Image(systemName: "rectangle.split.2x1")
                                    .font(.caption)
                                    .foregroundStyle(model.compareSplitOn ? StudioTheme.accentGold : .white)
                                    .frame(width: 28, height: 26)
                                    .background(StudioTheme.barBg.opacity(0.9), in: RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(StudioTheme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .help("좌/우 분할 비교 (⌘B)")
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    private func sampleChip(_ title: String, file: String) -> some View {
        Button {
            model.loadBundledSample(named: file)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "person.crop.rectangle")
                    .font(.system(size: 10))
                    .foregroundStyle(StudioTheme.accentGold)
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(StudioTheme.textPrimary)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(StudioTheme.cardBg, in: Capsule())
            .overlay(Capsule().stroke(StudioTheme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func fitRect(imgW: CGFloat, imgH: CGFloat, in container: CGSize, inset: CGFloat) -> CGRect {
        let availW = max(1, container.width - inset * 2)
        let availH = max(1, container.height - inset * 2)
        let scale = min(availW / max(1, imgW), availH / max(1, imgH))
        let w = imgW * scale, h = imgH * scale
        return CGRect(x: (container.width - w) * 0.5, y: (container.height - h) * 0.5, width: w, height: h)
    }
}

// MARK: - Bottom Multi-Photo Filmstrip Bar

private struct FilmstripBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            // Metadata + Filter/Sort + Rating + Zoom bar
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Menu {
                        ForEach(PhotoFilter.allCases) { f in
                            Button(model.photoFilter == f ? "✓ \(f.rawValue)" : f.rawValue) { model.photoFilter = f }
                        }
                    } label: {
                        Image(systemName: model.photoFilter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                            .font(.caption)
                            .foregroundStyle(model.photoFilter == .all ? StudioTheme.textMuted : StudioTheme.accentGold)
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("사진 필터 (\(model.photoFilter.rawValue))")

                    Menu {
                        ForEach(PhotoSort.allCases) { s in
                            Button(model.photoSort == s ? "✓ \(s.rawValue)" : s.rawValue) { model.photoSort = s }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 10))
                            .foregroundStyle(StudioTheme.textMuted)
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("정렬 (\(model.photoSort.rawValue))")

                    let shownCount = model.filteredPhotos.count
                    Text(model.photoFilter == .all ? "\(model.photos.count)장 사진" : "\(shownCount)/\(model.photos.count)장 (\(model.photoFilter.rawValue))")
                        .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                    if let p = model.activePhoto {
                        Text("· \(p.fileName)")
                            .font(.caption2).foregroundStyle(StudioTheme.textPrimary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if let p = model.activePhoto {
                    // Flag & 5-star rating
                    Button { model.toggleFlag() } label: {
                        Image(systemName: p.flagged ? "flag.fill" : "flag")
                            .font(.caption2)
                            .foregroundStyle(p.flagged ? StudioTheme.accentGold : StudioTheme.textMuted)
                    }.buttonStyle(.plain)

                    HStack(spacing: 2) {
                        ForEach(1...5, id: \.self) { star in
                            Button { model.setRating(star) } label: {
                                Image(systemName: star <= p.rating ? "star.fill" : "star")
                                    .font(.system(size: 10))
                                    .foregroundStyle(star <= p.rating ? StudioTheme.accentGold : StudioTheme.textMuted.opacity(0.5))
                            }.buttonStyle(.plain)
                        }
                    }

                    Divider().frame(height: 12).background(StudioTheme.border)

                    // Zoom controls (맞춤 / 1:1 / %)
                    HStack(spacing: 4) {
                        zoomChip("맞춤", active: model.zoomPresetLabel == "맞춤") { model.setZoomFit() }
                        zoomChip("1:1", active: model.zoomPresetLabel == "1:1") { model.setZoom100() }
                        Menu {
                            Button("50%") { model.setZoomPercent(50) }
                            Button("100% (맞춤)") { model.setZoomFit() }
                            Button("150%") { model.setZoomPercent(150) }
                            Button("200%") { model.setZoomPercent(200) }
                            Button("300%") { model.setZoomPercent(300) }
                        } label: {
                            Text(model.zoomPresetLabel)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(StudioTheme.textPrimary)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(StudioTheme.cardBg, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(StudioTheme.barBg)

            Divider().background(StudioTheme.border)

            // Thumbnail strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.filteredPhotos) { photo in
                        let selected = (photo.id == model.activePhotoID)
                        Button { model.selectPhoto(photo.id) } label: {
                            ZStack(alignment: .topTrailing) {
                                Image(decorative: photo.thumbnail, scale: 1)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 62, height: 62)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                                HStack(spacing: 2) {
                                    if photo.flagged {
                                        Image(systemName: "flag.fill")
                                            .font(.system(size: 8))
                                            .foregroundStyle(StudioTheme.accentGold)
                                    }
                                    if photo.isEdited {
                                        Circle()
                                            .fill(StudioTheme.accentGold)
                                            .frame(width: 7, height: 7)
                                    }
                                }
                                .padding(4)
                            }
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(selected ? StudioTheme.accentGold : StudioTheme.border,
                                            lineWidth: selected ? 2 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("목록에서 제거", role: .destructive) { model.removePhoto(photo.id) }
                        }
                    }

                    Button { model.openImages() } label: {
                        VStack(spacing: 3) {
                            Image(systemName: "plus").font(.caption.bold())
                            Text("추가").font(.system(size: 9))
                        }
                        .foregroundStyle(StudioTheme.textMuted)
                        .frame(width: 54, height: 62)
                        .background(StudioTheme.cardBg, in: RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(StudioTheme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .background(StudioTheme.panelBg)
        }
    }

    private func zoomChip(_ text: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.caption2.weight(active ? .bold : .regular))
                .foregroundStyle(active ? StudioTheme.accentGold : StudioTheme.textMuted)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(active ? StudioTheme.cardBg : .clear, in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Right Studio Inspector + Bottom Save Preset / Sync Bar

private struct RightInspectorView: View {
    @EnvironmentObject var model: AppModel
    @State private var expandedSections: Set<PortraitSection> = [.blemish, .skin, .wrinkle, .shape, .eyes, .makeup]
    @State private var selectedHSLBand: Int = 0

    var body: some View {
        VStack(spacing: 0) {
            // Inspector header
            HStack {
                Image(systemName: iconFor(model.rightCategory))
                    .foregroundStyle(StudioTheme.accentGold)
                    .font(.system(size: 13))
                Text(model.rightCategory.rawValue)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(StudioTheme.textPrimary)
                Spacer()
                if let p = model.activePhoto {
                    Text(p.faceCount > 0 ? "얼굴 \(p.faceCount)" : "인물 없음")
                        .font(.caption2)
                        .foregroundStyle(p.faceCount > 0 ? Color.green : StudioTheme.textMuted)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.white.opacity(0.06), in: Capsule())
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(StudioTheme.barBg)

            Divider().background(StudioTheme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    switch model.rightCategory {
                    case .aiLab:    aiLabSection
                    case .color:    colorSection
                    case .portrait: portraitSection
                    case .hair:     hairSection
                    case .body:     bodySection
                    case .scene:    sceneSection
                    case .crop:     cropSection
                    case .heal:     healSection
                    }
                }
                .padding(12)
            }

            Divider().background(StudioTheme.border)

            // Bottom pinned action buttons (현재 프리셋 저장 | 동기화)
            HStack(spacing: 8) {
                Button {
                    model.newPresetName = ""
                    model.showSavePresetSheet = true
                } label: {
                    Text("현재 프리셋 저장")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(StudioTheme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(StudioTheme.cardBg, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(StudioTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(model.activePhoto == nil)

                Button {
                    model.syncToAllPhotos()
                } label: {
                    Text("동기화")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(StudioTheme.textPrimary)
                        .frame(width: 74)
                        .padding(.vertical, 7)
                        .background(StudioTheme.cardBg, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(StudioTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(model.photos.count < 2)
                .help("공통 보정값만 다른 사진에 적용합니다. 얼굴별 톤과 보호 영역은 복사하지 않습니다.")
            }
            .padding(10)
            .background(StudioTheme.barBg)
        }
        .background(StudioTheme.panelBg)
    }

    // MARK: Portrait Inspector (matching reference layout)

    private var portraitSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let idx = model.activeIndex {
                // Subject-specific smart profile chips (여성 / 남성 / 어린이 / 시니어)
                HStack(spacing: 5) {
                    ForEach(SubjectProfile.allCases) { prof in
                        targetChip(prof.rawValue, active: model.photos[idx].activeSubjectProfile == prof) {
                            model.applySubjectProfile(prof)
                        }
                    }
                    Spacer()
                }

                // Target chips: 모두 / 개별 + Face Retouch master toggle
                HStack(spacing: 5) {
                    targetChip("모두", active: model.photos[idx].applyAllFaces) {
                        model.photos[idx].applyAllFaces = true
                    }
                    targetChip("개별", active: !model.photos[idx].applyAllFaces) {
                        model.photos[idx].applyAllFaces = false
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { model.faceRetouchOn },
                        set: { model.faceRetouchOn = $0; model.scheduleRender() }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                }

                if model.photos[idx].isAnalyzed && model.photos[idx].faceCount == 0 {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle").font(.caption2).foregroundStyle(.orange)
                        Text("검출된 얼굴이 없어 인물 보정이 적용되지 않습니다.")
                            .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                    }
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }

                if !model.photos[idx].applyAllFaces && model.photos[idx].faceCount > 0 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(0..<min(DetectConfig.maxFaces, model.photos[idx].faceCount), id: \.self) { f in
                                targetChip("인물 \(f + 1)", active: model.photos[idx].selectedFaceIndex == f) {
                                    model.photos[idx].selectedFaceIndex = f
                                }
                            }
                        }
                    }
                }
            }

            if let photo = model.activePhoto {
                LocalFaceToneCard(photo: photo)
            }

            // Master Portrait Strength Slider
            VStack(spacing: 4) {
                StudioSliderRow(
                    label: "마스터 슬라이더",
                    value: model.masterStrengthBinding,
                    range: 0...100,
                    defaultValue: 100,
                    onEnd: { model.commitCheckpoint("마스터 슬라이더") })
            }
            .padding(8)
            .background(StudioTheme.cardBg, in: RoundedRectangle(cornerRadius: 7))

            // 1. 피부 결점 제거
            collapsiblePortraitSection(.blemish, resetAction: {
                model.resetKeys(retouch: ["blemishRemove", "pyramidBlemish", "greaseRemove", "darkCircles", "eyeBags", "lipWrinkles", "glassesGlare", "protectBeard"], label: "피부 결점 제거")
            }) {
                StudioSliderRow(label: "잡티 제거", value: model.retouch("blemishRemove"), range: 0...100,
                                onEnd: { model.commitCheckpoint("잡티 제거") })
                StudioSliderRow(label: "여드름 제거(피라미드)", value: model.pyramidBlemishBinding, range: 0...100,
                                onEnd: { model.commitCheckpoint("여드름 제거") })
                HStack {
                    Text("얼굴 점 제거").font(.caption).foregroundStyle(StudioTheme.textPrimary)
                    Spacer()
                    Toggle("", isOn: model.removeMolesBinding)
                        .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                }
                StudioSliderRow(label: "얼굴 기름기 제거", value: model.retouch("greaseRemove"), range: 0...100,
                                onEnd: { model.commitCheckpoint("기름기 제거") })
                StudioSliderRow(label: "다크서클 제거", value: model.retouch("darkCircles"), range: 0...100,
                                onEnd: { model.commitCheckpoint("다크서클 제거") })
                StudioSliderRow(label: "눈밑 지방 제거(애교살 보존)", value: model.retouch("eyeBags"), range: 0...100,
                                onEnd: { model.commitCheckpoint("눈밑 지방") })
                StudioSliderRow(label: "입술 주름·각질 제거", value: model.retouch("lipWrinkles"), range: 0...100,
                                onEnd: { model.commitCheckpoint("입술 각질") })
                StudioSliderRow(label: "안경 반사광 제거", value: model.retouch("glassesGlare"), range: 0...100,
                                onEnd: { model.commitCheckpoint("안경 반사광") })
                HStack {
                    Text("수염 보호").font(.caption).foregroundStyle(StudioTheme.textPrimary)
                    Spacer()
                    Toggle("", isOn: model.protectBeardBinding)
                        .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                }
            }

            // 2. 피부 보정
            collapsiblePortraitSection(.skin, resetAction: {
                model.resetKeys(retouch: ["skinSmooth", "skinTexture", "foggySmooth", "skinDB", "skinTone", "skinTemp", "skinGlow", "redness"], label: "피부 보정")
            }) {
                StudioSliderRow(label: "주파수 분리 (피부결)", value: model.retouch("skinSmooth"), range: 0...100,
                                onEnd: { model.commitCheckpoint("피부결") })
                StudioSliderRow(label: "질감 유지 (고주파)", value: model.retouch("skinTexture", defaultVal: 55), range: 0...100,
                                defaultValue: 55,
                                onEnd: { model.commitCheckpoint("질감 유지") })
                StudioSliderRow(label: "부드러운 피부 (Foggy)", value: model.retouch("foggySmooth"), range: 0...100,
                                onEnd: { model.commitCheckpoint("부드러운 피부") })
                StudioSliderRow(label: "닷지 앤 번 평면화", value: model.retouch("skinDB"), range: 0...100,
                                onEnd: { model.commitCheckpoint("닷지 앤 번") })
                StudioSliderRow(label: "피부 톤 균일화", value: model.retouch("skinTone"), range: 0...100,
                                onEnd: { model.commitCheckpoint("피부 톤") })
                StudioSliderRow(label: "피부 색온도", value: model.retouch("skinTemp"), range: -50...50,
                                onEnd: { model.commitCheckpoint("피부 색온도") })
                StudioSliderRow(label: "피부 광채", value: model.retouch("skinGlow"), range: 0...100,
                                onEnd: { model.commitCheckpoint("피부 광채") })
                StudioSliderRow(label: "붉은기 완화", value: model.retouch("redness"), range: 0...100,
                                onEnd: { model.commitCheckpoint("붉은기 완화") })
            }

            // 3. 주름 완화
            collapsiblePortraitSection(.wrinkle, resetAction: {
                model.resetKeys(retouch: ["foreheadWrinkles", "nasolabial", "eyeWrinkles", "neckWrinkles", "neckRefine", "doubleChin"], label: "주름 완화")
            }) {
                StudioSliderRow(label: "이마·미간 주름", value: model.retouch("foreheadWrinkles"), range: 0...100,
                                onEnd: { model.commitCheckpoint("이마 주름") })
                StudioSliderRow(label: "팔자주름", value: model.retouch("nasolabial"), range: 0...100,
                                onEnd: { model.commitCheckpoint("팔자주름") })
                StudioSliderRow(label: "눈가 주름", value: model.retouch("eyeWrinkles"), range: 0...100,
                                onEnd: { model.commitCheckpoint("눈가 주름") })
                StudioSliderRow(label: "목주름", value: model.retouch("neckWrinkles"), range: 0...100,
                                onEnd: { model.commitCheckpoint("목주름") })
                StudioSliderRow(label: "목주름 정밀 (V3)", value: model.retouch("neckRefine"), range: 0...100,
                                onEnd: { model.commitCheckpoint("목주름 정밀") })
                StudioSliderRow(label: "이중턱 음영", value: model.retouch("doubleChin"), range: 0...100,
                                onEnd: { model.commitCheckpoint("이중턱 음영") })
            }

            // 4. 얼굴형 · 입체 윤곽 · 대칭
            collapsiblePortraitSection(.shape, resetAction: {
                model.resetKeys(retouch: ["faceStereo"], warp: [
                    "faceSymmetry", "eyeSymmetry", "faceSize", "headSize", "jawline", "faceWidth",
                    "cheekbone", "temple", "chinLength", "eyeSize", "noseWidth", "noseLength",
                    "mouthWidth", "smile", "forehead", "doubleChin"
                ], label: "얼굴형")
            }) {
                StudioSliderRow(label: "얼굴 좌우 대칭", value: model.warp("faceSymmetry"), range: 0...100,
                                onEnd: { model.commitCheckpoint("좌우 대칭") })
                StudioSliderRow(label: "눈 대칭", value: model.warp("eyeSymmetry"), range: 0...100,
                                onEnd: { model.commitCheckpoint("눈 대칭") })
                StudioSliderRow(label: "얼굴 크기", value: model.warp("faceSize"), range: -50...50,
                                onEnd: { model.commitCheckpoint("얼굴 크기") })
                StudioSliderRow(label: "브이라인 (턱선)", value: model.warp("jawline"), range: 0...100,
                                onEnd: { model.commitCheckpoint("브이라인") })
                StudioSliderRow(label: "얼굴 너비", value: model.warp("faceWidth"), range: 0...100,
                                onEnd: { model.commitCheckpoint("얼굴 너비") })
                StudioSliderRow(label: "광대 축소/확대", value: model.warp("cheekbone"), range: -50...50,
                                onEnd: { model.commitCheckpoint("광대") })
                StudioSliderRow(label: "관자놀이 채움", value: model.warp("temple"), range: -50...50,
                                onEnd: { model.commitCheckpoint("관자놀이") })
                StudioSliderRow(label: "턱끝 길이", value: model.warp("chinLength"), range: -50...50,
                                onEnd: { model.commitCheckpoint("턱끝 길이") })
                StudioSliderRow(label: "눈 크기", value: model.warp("eyeSize"), range: 0...100,
                                onEnd: { model.commitCheckpoint("눈 크기") })
                StudioSliderRow(label: "코 폭", value: model.warp("noseWidth"), range: 0...100,
                                onEnd: { model.commitCheckpoint("코 폭") })
                StudioSliderRow(label: "코 길이", value: model.warp("noseLength"), range: -50...50,
                                onEnd: { model.commitCheckpoint("코 길이") })
                StudioSliderRow(label: "입 너비", value: model.warp("mouthWidth"), range: -50...50,
                                onEnd: { model.commitCheckpoint("입 너비") })
                StudioSliderRow(label: "입꼬리 미소", value: model.warp("smile"), range: 0...100,
                                onEnd: { model.commitCheckpoint("미소") })
                StudioSliderRow(label: "이마 비율", value: model.warp("forehead"), range: -100...100,
                                onEnd: { model.commitCheckpoint("이마 비율") })
                StudioSliderRow(label: "이중턱 정리", value: model.warp("doubleChin"), range: 0...100,
                                onEnd: { model.commitCheckpoint("이중턱") })
                StudioSliderRow(label: "닷지 앤 번 입체화 (3D)", value: model.retouch("faceStereo"), range: 0...100,
                                onEnd: { model.commitCheckpoint("3D 입체 윤곽") })
            }

            // 5. 눈 · 입 · 치아
            collapsiblePortraitSection(.eyes, resetAction: {
                model.resetKeys(retouch: ["eyeBrighten", "eyeClarity", "eyeWhiten", "irisEnhance", "redEyeRemove", "teethWhite", "teethRefine"], label: "눈·치아")
            }) {
                StudioSliderRow(label: "눈 밝기", value: model.retouch("eyeBrighten"), range: 0...100,
                                onEnd: { model.commitCheckpoint("눈 밝기") })
                StudioSliderRow(label: "눈 선명도", value: model.retouch("eyeClarity"), range: 0...100,
                                onEnd: { model.commitCheckpoint("눈 선명도") })
                StudioSliderRow(label: "흰자(공막) 미백", value: model.retouch("eyeWhiten"), range: 0...100,
                                onEnd: { model.commitCheckpoint("공막 미백") })
                StudioSliderRow(label: "홍채 보정·캐치라이트", value: model.retouch("irisEnhance"), range: 0...100,
                                onEnd: { model.commitCheckpoint("홍채 보정") })
                StudioSliderRow(label: "적목 제거", value: model.retouch("redEyeRemove"), range: 0...100,
                                onEnd: { model.commitCheckpoint("적목 제거") })
                StudioSliderRow(label: "치아 미백", value: model.retouch("teethWhite"), range: 0...100,
                                onEnd: { model.commitCheckpoint("치아 미백") })
                StudioSliderRow(label: "치아 보완(치간 틈)", value: model.retouch("teethRefine"), range: 0...100,
                                onEnd: { model.commitCheckpoint("치아 보완") })
            }

            // 6. 메이크업 (LayerBlend 5모드 + 스와치)
            collapsiblePortraitSection(.makeup, resetAction: {
                model.resetKeys(retouch: ["makeupBlendMode", "lipColor", "lipMakeup", "blushTone", "blush", "eyeMakeup", "lashLine", "eyebrowEnhance"], label: "메이크업")
            }) {
                HStack {
                    Text("블렌드 모드").font(.caption).foregroundStyle(StudioTheme.textMuted)
                    Spacer()
                    Picker("", selection: model.retouch("makeupBlendMode")) {
                        Text("자동").tag(0.0); Text("Normal").tag(1.0); Text("Multiply").tag(2.0)
                        Text("Screen").tag(3.0); Text("Darken").tag(4.0); Text("Lighten").tag(5.0)
                    }.labelsHidden().frame(width: 110)
                }
                StudioSliderRow(label: "아이브로우 (눈썹)", value: model.retouch("eyebrowEnhance"), range: 0...100,
                                onEnd: { model.commitCheckpoint("아이브로우") })
                SwatchRow(label: "립 컬러", colors: ["#c2566b", "#e0705a", "#bf2a3c", "#8e2b52", "#c98f7e", "#6f2f52"],
                          selection: model.retouch("lipColor"))
                StudioSliderRow(label: "립 메이크업", value: model.retouch("lipMakeup"), range: 0...100,
                                onEnd: { model.commitCheckpoint("립 메이크업") })
                SwatchRow(label: "블러셔 톤", colors: ["#e8a07f", "#d97f92", "#e79bb3", "#e6b183"],
                          selection: model.retouch("blushTone"))
                StudioSliderRow(label: "블러셔", value: model.retouch("blush"), range: 0...100,
                                onEnd: { model.commitCheckpoint("블러셔") })
                StudioSliderRow(label: "아이 섀도우", value: model.retouch("eyeMakeup"), range: 0...100,
                                onEnd: { model.commitCheckpoint("아이 섀도우") })
                StudioSliderRow(label: "속눈썹 라인", value: model.retouch("lashLine"), range: 0...100,
                                onEnd: { model.commitCheckpoint("속눈썹 라인") })
            }
        }
    }

    // MARK: Other Rail Categories

    private var aiLabSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                model.openAILabWorkspace()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkerboard.rectangle")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                    Text("AI Lab 열기 (피사체 컷아웃 · 배경 혼합)")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                    Spacer()
                    Image(systemName: "arrow.up.right.square")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                }
                .padding(.horizontal, 10).padding(.vertical, 9)
                .background(
                    LinearGradient(colors: [Color(red: 0.22, green: 0.34, blue: 0.72),
                                            Color(red: 0.42, green: 0.24, blue: 0.68)],
                                   startPoint: .leading, endPoint: .trailing),
                    in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)

            studioBox("AI 엔진 상태 (100% 로컬)") {
                if let p = model.activePhoto {
                    infoRow("검출 엔진", p.roiCache.detectorName)
                    infoRow("검출된 얼굴", "\(p.faceCount)명 (최대 32인)")
                    infoRow("인물 매트", p.hasSegmentation ? "활성 ✓" : "미검출")
                    infoRow("바디 피부", p.hasBodySkin ? "활성 ✓" : "미검출")
                    infoRow("FaceParsing", p.hasFaceParsing ? "19-class 활성 ✓" : "랜드마크 폴백")
                } else {
                    Text("사진을 열면 AI 분석 상태가 표시됩니다.").font(.caption).foregroundStyle(StudioTheme.textMuted)
                }
            }

            studioBox("1. AI 원클릭 풀 리터칭") {
                Button {
                    model.aiSmartPortrait()
                } label: {
                    Label("톤 · 화이트밸런스 · 피부 · 대칭 자동", systemImage: "sparkles")
                        .font(.caption.bold())
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(StudioTheme.accentGold, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .disabled(model.activePhoto == nil)
            }

            studioBox("2. AI 컬러 매칭 (레퍼런스 룩)") {
                if let ref = model.aiColorRefImage {
                    HStack(spacing: 8) {
                        Image(decorative: ref, scale: 1)
                            .resizable().scaledToFill()
                            .frame(width: 42, height: 42)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.aiColorRefName).font(.caption2.weight(.semibold)).lineLimit(1)
                            Text("강도 \(Int(model.aiColorStrength))%").font(.caption2).foregroundStyle(StudioTheme.textMuted)
                        }
                        Spacer()
                        Button("재적용") { model.applyAIColorMatch() }
                            .font(.caption2.bold())
                            .buttonStyle(.borderedProminent)
                            .tint(StudioTheme.accentBlue)
                            .disabled(model.activePhoto == nil)
                    }
                }
                HStack(spacing: 6) {
                    Text("매칭 강도").font(.caption2).foregroundStyle(StudioTheme.textMuted)
                    Slider(value: $model.aiColorStrength, in: 15...100)
                        .tint(StudioTheme.accentBlue)
                        .onChange(of: model.aiColorStrength) { _, _ in
                            if model.aiColorRefImage != nil && model.activePhoto != nil { model.applyAIColorMatch() }
                        }
                }
                Button { model.pickReferenceForColorMatch() } label: {
                    Label("레퍼런스 사진 불러오기…", systemImage: "photo.badge.arrow.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(StudioTheme.textPrimary)
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .background(StudioTheme.barBg, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(StudioTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(model.activePhoto == nil)
            }

            studioBox("3. AI 스튜디오 배경 · 증명사진") {
                Toggle("여권·증명 자동 수평·크롭 포함", isOn: $model.aiIDCropOn)
                    .toggleStyle(.switch).controlSize(.mini)
                    .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                HStack(spacing: 6) {
                    aiBgDot("화이트", hex: "#f5f6f8", style: 0)
                    aiBgDot("그레이", hex: "#7c8087", style: 1)
                    aiBgDot("증명블루", hex: "#cce3f7", style: 2)
                    aiBgDot("베이지", hex: "#ebdcca", style: 3)
                    aiBgDot("시네마", hex: "#232836", style: 4)
                }
            }

            studioBox("4. AI 스튜디오 조명 리라이팅") {
                HStack(spacing: 4) {
                    aiMiniBtn("소프트박스", active: model.aiRelightStyle == 0) { model.applyAIRelighting(style: 0) }
                    aiMiniBtn("좌측 렘브란트", active: model.aiRelightStyle == 1) { model.applyAIRelighting(style: 1) }
                }
                HStack(spacing: 4) {
                    aiMiniBtn("우측 키라이트", active: model.aiRelightStyle == 2) { model.applyAIRelighting(style: 2) }
                    aiMiniBtn("하이키 글로우", active: model.aiRelightStyle == 3) { model.applyAIRelighting(style: 3) }
                }
            }

            studioBox("5. AI 원클릭 전문 클린업") {
                HStack(spacing: 4) {
                    aiMiniBtn("잡티(약)", active: model.aiBlemishLevel == 0) { model.applyAIAutoBlemishScan(level: 0) }
                    aiMiniBtn("잡티(표준)", active: model.aiBlemishLevel == 1) { model.applyAIAutoBlemishScan(level: 1) }
                    aiMiniBtn("잡티(강)", active: model.aiBlemishLevel == 2) { model.applyAIAutoBlemishScan(level: 2) }
                }
                HStack(spacing: 4) {
                    aiMiniBtn("안경·적목·치아", active: false) { model.applyAIOpticalDentalCleanup() }
                    aiMiniBtn("의상·헤어 정리", active: false) { model.applyAIWardrobeHairPolish() }
                }
                Button { model.applyAIBatchSmartSync() } label: {
                    Label("AI 스마트 일괄 동기화 (노출·WB 개별 보정)", systemImage: "rectangle.stack.badge.play")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(StudioTheme.textPrimary)
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .background(StudioTheme.barBg, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(StudioTheme.accentGold.opacity(0.4), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(model.photos.count < 2)
            }
        }
    }

    private func aiBgDot(_ name: String, hex: String, style: Int) -> some View {
        Button {
            model.applyAIStudioBackdrop(style: style, idCrop: model.aiIDCropOn)
        } label: {
            VStack(spacing: 3) {
                Circle()
                    .fill(StudioTheme.color(hex: hex))
                    .frame(width: 24, height: 24)
                    .overlay(Circle().stroke(Color.white.opacity(0.28), lineWidth: 1))
                Text(name)
                    .font(.system(size: 8.5))
                    .foregroundStyle(StudioTheme.textMuted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .disabled(model.activePhoto == nil)
    }

    private func aiMiniBtn(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(active ? .bold : .medium))
                .foregroundStyle(active ? .black : StudioTheme.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5.5)
                .background(active ? StudioTheme.accentGold : StudioTheme.barBg, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(StudioTheme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(model.activePhoto == nil)
    }

    private var colorSection: some View {
        let hslMeta: [(name: String, hex: String)] = [
            ("레드", "#e74c3c"), ("오렌지", "#e67e22"), ("옐로우", "#f1c40f"), ("그린", "#2ecc71"),
            ("아쿠아", "#1abc9c"), ("블루", "#3498db"), ("퍼플", "#9b59b6"), ("마젠타", "#e84393"),
        ]
        return VStack(alignment: .leading, spacing: 10) {
            studioBox("실시간 히스토그램 (RGB · 휘도)") {
                LiveHistogramView(data: model.activeHistogram)
                    .frame(height: 68)
                HStack(spacing: 6) {
                    Button { model.autoWhiteBalance() } label: {
                        Label("AI 화이트밸런스", systemImage: "wand.and.stars")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(StudioTheme.textPrimary)
                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                            .background(StudioTheme.barBg, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(StudioTheme.border, lineWidth: 1))
                    }.buttonStyle(.plain).disabled(model.activePhoto == nil)

                    Button { model.autoExposure() } label: {
                        Label("AI 노출", systemImage: "sun.max")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(StudioTheme.textPrimary)
                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                            .background(StudioTheme.barBg, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(StudioTheme.border, lineWidth: 1))
                    }.buttonStyle(.plain).disabled(model.activePhoto == nil)
                }
            }
            studioBox("빛 · 톤 커브", onReset: {
                model.resetKeys(globals: ["exposure", "contrast", "highlights", "shadows", "whites", "blacks"], label: "빛")
            }) {
                StudioSliderRow(label: "노출", value: model.grade("exposure"), range: -100...100, onEnd: { model.commitCheckpoint("노출") })
                StudioSliderRow(label: "대비", value: model.grade("contrast"), range: -100...100, onEnd: { model.commitCheckpoint("대비") })
                StudioSliderRow(label: "하이라이트", value: model.grade("highlights"), range: -100...100, onEnd: { model.commitCheckpoint("하이라이트") })
                StudioSliderRow(label: "섀도우", value: model.grade("shadows"), range: -100...100, onEnd: { model.commitCheckpoint("섀도우") })
                StudioSliderRow(label: "흰색 계열", value: model.grade("whites"), range: -100...100, onEnd: { model.commitCheckpoint("흰색 계열") })
                StudioSliderRow(label: "검정 계열", value: model.grade("blacks"), range: -100...100, onEnd: { model.commitCheckpoint("검정 계열") })
            }
            studioBox("색감 · 화이트밸런스", onReset: {
                model.resetKeys(globals: ["temperature", "tint", "vibrance", "saturation"], label: "색감")
            }) {
                StudioSliderRow(label: "색온도", value: model.grade("temperature"), range: -100...100, onEnd: { model.commitCheckpoint("색온도") })
                StudioSliderRow(label: "틴트", value: model.grade("tint"), range: -100...100, onEnd: { model.commitCheckpoint("틴트") })
                StudioSliderRow(label: "생동감(피부 보호)", value: model.grade("vibrance"), range: -100...100, onEnd: { model.commitCheckpoint("생동감") })
                StudioSliderRow(label: "채도", value: model.grade("saturation"), range: -100...100, onEnd: { model.commitCheckpoint("채도") })
            }
            studioBox("HSL 컬러 믹서 (\(hslMeta[selectedHSLBand].name))", onReset: {
                model.resetHSL()
            }) {
                HStack(spacing: 7) {
                    ForEach(0..<8, id: \.self) { b in
                        let active = (selectedHSLBand == b)
                        Button { selectedHSLBand = b } label: {
                            Circle()
                                .fill(StudioTheme.color(hex: hslMeta[b].hex))
                                .frame(width: 18, height: 18)
                                .overlay(Circle().stroke(active ? Color.white : Color.white.opacity(0.2), lineWidth: active ? 2.2 : 1))
                        }
                        .buttonStyle(.plain)
                        .help(hslMeta[b].name)
                    }
                    Spacer()
                }
                StudioSliderRow(label: "색조 (Hue)", value: model.grade("hsl_\(selectedHSLBand)_h"), range: -100...100,
                                onEnd: { model.commitCheckpoint("HSL 색조") })
                StudioSliderRow(label: "채도 (Sat)", value: model.grade("hsl_\(selectedHSLBand)_s"), range: -100...100,
                                onEnd: { model.commitCheckpoint("HSL 채도") })
                StudioSliderRow(label: "휘도 (Lum)", value: model.grade("hsl_\(selectedHSLBand)_l"), range: -100...100,
                                onEnd: { model.commitCheckpoint("HSL 휘도") })
            }
            studioBox("외관 · 글로우 · 필름", onReset: {
                model.resetKeys(globals: ["texture", "clarity", "dehaze", "glow", "vignette", "grain"], label: "효과")
            }) {
                StudioSliderRow(label: "질감", value: model.grade("texture"), range: -100...100, onEnd: { model.commitCheckpoint("질감") })
                StudioSliderRow(label: "선명도", value: model.grade("clarity"), range: -100...100, onEnd: { model.commitCheckpoint("선명도") })
                StudioSliderRow(label: "디헤이즈", value: model.grade("dehaze"), range: -100...100, onEnd: { model.commitCheckpoint("디헤이즈") })
                StudioSliderRow(label: "하이라이트 글로우", value: model.grade("glow"), range: 0...100, onEnd: { model.commitCheckpoint("글로우") })
                StudioSliderRow(label: "비네팅", value: model.grade("vignette"), range: 0...100, onEnd: { model.commitCheckpoint("비네팅") })
                StudioSliderRow(label: "필름 그레인", value: model.grade("grain"), range: 0...100, onEnd: { model.commitCheckpoint("필름 그레인") })
            }
        }
    }

    private var hairSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            studioBox("헤어 볼륨 · 헤어라인", onReset: {
                model.resetKeys(warp: ["hairTopVolume", "hairSideVolume", "hairline"], label: "헤어 모양")
            }) {
                StudioSliderRow(label: "뿌리(윗) 볼륨", value: model.warp("hairTopVolume"), range: 0...100, onEnd: { model.commitCheckpoint("뿌리 볼륨") })
                StudioSliderRow(label: "옆볼륨", value: model.warp("hairSideVolume"), range: -50...50, onEnd: { model.commitCheckpoint("옆볼륨") })
                StudioSliderRow(label: "헤어라인 내리기", value: model.warp("hairline"), range: -50...50, onEnd: { model.commitCheckpoint("헤어라인") })
            }
            studioBox("머릿결 · 윤기 · 새치 보정", onReset: {
                model.resetKeys(retouch: ["strayHair", "hairGloss", "hairSeam"], globals: ["hairSmooth", "grayHairRemove"], label: "헤어 질감")
            }) {
                StudioSliderRow(label: "잔머리 제거", value: model.retouch("strayHair"), range: 0...100, onEnd: { model.commitCheckpoint("잔머리") })
                StudioSliderRow(label: "부드러운 머릿결", value: model.grade("hairSmooth"), range: 0...100, onEnd: { model.commitCheckpoint("머릿결") })
                StudioSliderRow(label: "윤기나는 머릿결", value: model.retouch("hairGloss"), range: 0...100, onEnd: { model.commitCheckpoint("모발 윤기") })
                StudioSliderRow(label: "가르마 채우기", value: model.retouch("hairSeam"), range: 0...100, onEnd: { model.commitCheckpoint("가르마") })
                StudioSliderRow(label: "새치 제거", value: model.grade("grayHairRemove"), range: 0...100, onEnd: { model.commitCheckpoint("새치 제거") })
            }
        }
    }

    private var bodySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            studioBox("체형 리셰이핑", onReset: {
                model.resetKeys(warp: ["headSize", "neckSlim", "shoulderSlim", "waistSlim"], label: "체형 보정")
            }) {
                StudioSliderRow(label: "머리 크기", value: model.warp("headSize"), range: -50...50, onEnd: { model.commitCheckpoint("머리 크기") })
                StudioSliderRow(label: "목 슬림", value: model.warp("neckSlim"), range: 0...100, onEnd: { model.commitCheckpoint("목 슬림") })
                StudioSliderRow(label: "어깨선 슬림", value: model.warp("shoulderSlim"), range: 0...100, onEnd: { model.commitCheckpoint("어깨선") })
                StudioSliderRow(label: "허리 슬림", value: model.warp("waistSlim"), range: 0...100, onEnd: { model.commitCheckpoint("허리 슬림") })
            }
            studioBox("손 · 바디 피부 보정", onReset: {
                model.resetKeys(globals: ["bodySkinSmooth", "handVeins"], label: "손·바디 피부")
            }) {
                StudioSliderRow(label: "손·바디 피부 평면화", value: model.grade("bodySkinSmooth"), range: 0...100, onEnd: { model.commitCheckpoint("바디 피부") })
                StudioSliderRow(label: "손 혈관 완화", value: model.grade("handVeins"), range: 0...100, onEnd: { model.commitCheckpoint("손 혈관") })
            }
            studioBox("의상 보정", onReset: {
                model.resetKeys(globals: ["clothesSmooth", "clothesLint", "clothesMoire"], label: "의상 보정")
            }) {
                StudioSliderRow(label: "의상 주름 제거", value: model.grade("clothesSmooth"), range: 0...100, onEnd: { model.commitCheckpoint("옷 주름") })
                StudioSliderRow(label: "의상 보풀·잡티 제거", value: model.grade("clothesLint"), range: 0...100, onEnd: { model.commitCheckpoint("보풀 제거") })
                StudioSliderRow(label: "의류 모아레 제거", value: model.grade("clothesMoire"), range: 0...100, onEnd: { model.commitCheckpoint("모아레 제거") })
            }
        }
    }

    private var sceneSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let p = model.activePhoto, p.isAnalyzed && !p.hasSegmentation {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle").font(.caption2).foregroundStyle(.orange)
                    Text("인물 매트가 없어 배경 분리 효과가 제한됩니다.")
                        .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                }
                .padding(7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
            studioBox("배경 교체 (증명 · 프로필)", onReset: {
                model.resetKeys(globals: ["bgReplaceMode", "bgColorR", "bgColorG", "bgColorB", "bgColor2R", "bgColor2G", "bgColor2B", "bgEdgeFeather"], label: "배경 교체")
            }) {
                let curMode = Int((model.activePhoto?.globals["bgReplaceMode"] ?? 0).rounded())
                Picker("", selection: model.grade("bgReplaceMode")) {
                    Text("원본").tag(0.0); Text("단색").tag(1.0); Text("그라데이션").tag(2.0); Text("이미지").tag(3.0)
                }.labelsHidden().pickerStyle(.segmented)

                // Quick studio backdrop swatches
                HStack(spacing: 6) {
                    bgSwatch("순백", hex: "#f7f7f8") { model.setBgPreset(mode: 1, r1: 0.97, g1: 0.97, b1: 0.98, label: "순백") }
                    bgSwatch("그레이", hex: "#cfd4dc") { model.setBgPreset(mode: 1, r1: 0.81, g1: 0.83, b1: 0.86, label: "라이트그레이") }
                    bgSwatch("증명블루", hex: "#4a89dc") { model.setBgPreset(mode: 1, r1: 0.29, g1: 0.54, b1: 0.86, label: "증명블루") }
                    bgSwatch("크림", hex: "#efe6d8") { model.setBgPreset(mode: 1, r1: 0.94, g1: 0.90, b1: 0.85, label: "웜크림") }
                    bgSwatch("차콜", hex: "#2c3038") { model.setBgPreset(mode: 1, r1: 0.17, g1: 0.19, b1: 0.22, label: "차콜") }
                    bgSwatch("스튜디오", hex: "#dce3ed") { model.setBgPreset(mode: 2, r1: 0.95, g1: 0.96, b1: 0.98, r2: 0.72, g2: 0.76, b2: 0.82, label: "스튜디오 그라데이션") }
                }

                if curMode == 3 {
                    Button { model.pickCustomBackgroundImage() } label: {
                        Label(model.activePhoto?.customBgName ?? "배경 이미지 선택…", systemImage: "photo")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                            .background(StudioTheme.accentGold, in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain).disabled(model.activePhoto == nil)
                }

                if curMode > 0 {
                    StudioSliderRow(label: "경계 정제", value: model.grade("bgEdgeFeather"), range: 0...100, defaultValue: 35,
                                    onEnd: { model.commitCheckpoint("배경 경계") })
                }
            }
            studioBox("배경 분리 · 커널 보케", onReset: {
                model.resetKeys(globals: ["lensBlur", "bgBlur", "bgDim", "bgClean"], label: "배경")
            }) {
                StudioSliderRow(label: "디스크 렌즈 보케", value: model.grade("lensBlur"), range: 0...100, onEnd: { model.commitCheckpoint("렌즈 보케") })
                StudioSliderRow(label: "배경 흐림", value: model.grade("bgBlur"), range: 0...100, onEnd: { model.commitCheckpoint("배경 흐림") })
                StudioSliderRow(label: "배경 어둡게", value: model.grade("bgDim"), range: 0...100, onEnd: { model.commitCheckpoint("배경 어둡게") })
                StudioSliderRow(label: "배경 정리", value: model.grade("bgClean"), range: 0...100, onEnd: { model.commitCheckpoint("배경 정리") })
            }
            studioBox("스튜디오 조명", onReset: {
                model.resetKeys(globals: ["studioLight", "studioDir", "studioBlendMode"], label: "조명")
            }) {
                StudioSliderRow(label: "조명 강도", value: model.grade("studioLight"), range: 0...100, onEnd: { model.commitCheckpoint("스튜디오광") })
                HStack {
                    Text("조명 방향").font(.caption).foregroundStyle(StudioTheme.textMuted)
                    Spacer()
                    Picker("", selection: model.grade("studioDir")) {
                        Text("정면").tag(0.0); Text("좌").tag(1.0); Text("우").tag(2.0)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 140)
                }
                HStack {
                    Text("블렌드").font(.caption).foregroundStyle(StudioTheme.textMuted)
                    Spacer()
                    Picker("", selection: model.grade("studioBlendMode")) {
                        Text("Screen").tag(0.0); Text("Normal").tag(1.0); Text("Lighten").tag(3.0)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 170)
                }
            }
        }
    }

    private var cropSection: some View {
        let curAspect = model.activePhoto?.crop.aspect ?? .original
        let cols = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]
        return VStack(alignment: .leading, spacing: 10) {
            studioBox("크롭 비율 · 증명사진 규격", onReset: { model.resetCrop() }) {
                LazyVGrid(columns: cols, spacing: 6) {
                    ForEach(CropAspect.allCases) { asp in
                        targetChip(asp.rawValue, active: curAspect == asp) {
                            model.setCropAspect(asp)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            studioBox("AI 자동 수평 · 프레이밍") {
                Button { model.autoEyeStraighten() } label: {
                    Label("눈 수평 기준 자동 회전", systemImage: "eye.trianglebadge.exclamationmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity).padding(.vertical, 7)
                        .background(StudioTheme.accentGold, in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain).disabled((model.activePhoto?.faceCount ?? 0) == 0)

                HStack(spacing: 6) {
                    Button { model.autoFramePortrait(headshot: false) } label: {
                        Text("AI 인물 중앙").font(.caption2.weight(.semibold))
                            .foregroundStyle(StudioTheme.textPrimary)
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                            .background(StudioTheme.barBg, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(StudioTheme.border, lineWidth: 1))
                    }.buttonStyle(.plain).disabled((model.activePhoto?.faceCount ?? 0) == 0)

                    Button { model.autoFramePortrait(headshot: true) } label: {
                        Text("AI 증명/여권 구도").font(.caption2.weight(.semibold))
                            .foregroundStyle(StudioTheme.textPrimary)
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                            .background(StudioTheme.barBg, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(StudioTheme.border, lineWidth: 1))
                    }.buttonStyle(.plain).disabled((model.activePhoto?.faceCount ?? 0) == 0)
                }
            }
            studioBox("회전 · 반전", onReset: { model.resetCrop() }) {
                HStack(spacing: 6) {
                    cropIconBtn("rotate.left", help: "반시계 90°") { model.rotateQuarter(-1) }
                    cropIconBtn("rotate.right", help: "시계 90°") { model.rotateQuarter(1) }
                    cropIconBtn("arrow.left.and.right.righttriangle.left.righttriangle.right", help: "좌우 반전") { model.toggleFlipH() }
                    cropIconBtn("arrow.up.and.down.righttriangle.up.righttriangle.down", help: "상하 반전") { model.toggleFlipV() }
                }
                StudioSliderRow(label: "미세 각도 (°)", value: model.rotationDegreesBinding, range: -45...45,
                                onEnd: { model.commitCheckpoint("각도 회전") })
            }
        }
    }

    private func bgSwatch(_ label: String, hex: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(StudioTheme.color(hex: hex))
                    .frame(height: 22)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(0.25), lineWidth: 1))
                Text(label).font(.system(size: 8.5)).foregroundStyle(StudioTheme.textMuted).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .disabled(model.activePhoto == nil)
    }

    private func cropIconBtn(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(StudioTheme.textPrimary)
                .frame(maxWidth: .infinity).frame(height: 28)
                .background(StudioTheme.barBg, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(StudioTheme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(model.activePhoto == nil)
        .help(help)
    }

    private var healSection: some View {
        studioBox("피라미드 스팟 힐링 (PatchMatch)") {
            Toggle("캔버스 클릭 스팟 힐링 활성", isOn: Binding(
                get: { model.canvasTool == .heal },
                set: { model.canvasTool = $0 ? .heal : .hand }
            ))
            .font(.caption)
            StudioSliderRow(label: "브러시 크기", value: Binding(
                get: { model.healRadius * 1000 },
                set: { model.healRadius = $0 / 1000 }
            ), range: 6...45)
            StudioSliderRow(label: "자동 피라미드", value: model.pyramidBlemishBinding, range: 0...100,
                            onEnd: { model.commitCheckpoint("자동 피라미드") })
            HStack {
                Text("적용된 스팟 \(model.activePhoto?.healSpots.count ?? 0)개")
                    .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                Spacer()
                Button("마지막 취소") { model.undoLastSpot() }
                    .controlSize(.small)
                    .disabled(model.activePhoto?.healSpots.isEmpty ?? true)
                Button("전체 삭제") { model.clearSpots() }
                    .controlSize(.small)
                    .disabled(model.activePhoto?.healSpots.isEmpty ?? true)
            }
        }
    }

    // MARK: Reusable Studio Section Containers

    private func collapsiblePortraitSection<Content: View>(
        _ sec: PortraitSection,
        resetAction: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let isOpen = expandedSections.contains(sec)
        let enabled = model.isSectionEnabled(sec)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    if isOpen { expandedSections.remove(sec) } else { expandedSections.insert(sec) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(StudioTheme.textMuted)
                        Text(sec.rawValue)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(enabled ? StudioTheme.textPrimary : StudioTheme.textMuted)
                    }
                }.buttonStyle(.plain)

                Spacer()

                Button { model.toggleSection(sec) } label: {
                    Image(systemName: enabled ? "eye" : "eye.slash")
                        .font(.system(size: 11))
                        .foregroundStyle(enabled ? StudioTheme.textMuted : Color.orange)
                }.buttonStyle(.plain).help("이 섹션 적용 켜기/끄기")

                Button(action: resetAction) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10.5))
                        .foregroundStyle(StudioTheme.textMuted)
                }.buttonStyle(.plain).help("이 섹션 초기화")
            }
            .padding(.horizontal, 10).padding(.vertical, 8)

            if isOpen {
                VStack(spacing: 8) {
                    content()
                }
                .opacity(enabled ? 1.0 : 0.45)
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
        }
        .background(StudioTheme.cardBg, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(StudioTheme.border, lineWidth: 1))
    }

    private func studioBox<Content: View>(_ title: String, onReset: (() -> Void)? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.system(size: 12, weight: .bold)).foregroundStyle(StudioTheme.textPrimary)
                Spacer()
                if let onReset {
                    Button(action: onReset) {
                        Image(systemName: "arrow.counterclockwise").font(.system(size: 10.5)).foregroundStyle(StudioTheme.textMuted)
                    }.buttonStyle(.plain)
                }
            }
            content()
        }
        .padding(10)
        .background(StudioTheme.cardBg, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(StudioTheme.border, lineWidth: 1))
    }

    private func targetChip(_ text: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.caption2.weight(active ? .bold : .medium))
                .foregroundStyle(active ? .black : StudioTheme.textMuted)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(active ? Color.white.opacity(0.9) : StudioTheme.cardBg, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    private func infoRow(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(.caption).foregroundStyle(StudioTheme.textMuted)
            Spacer()
            Text(v).font(.caption.weight(.medium)).foregroundStyle(StudioTheme.textPrimary)
        }
    }

    private func iconFor(_ cat: RightToolCategory) -> String {
        switch cat {
        case .aiLab:    return "sparkles"
        case .color:    return "paintpalette"
        case .portrait: return "face.smiling"
        case .hair:     return "wind"
        case .body:     return "tshirt"
        case .scene:    return "camera.aperture"
        case .crop:     return "crop.rotate"
        case .heal:     return "bandage"
        }
    }
}

// MARK: - Far-Right Vertical Icon Rail

private struct RightIconRail: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 10) {
            ForEach(RightToolCategory.allCases) { cat in
                let active = (model.rightCategory == cat)
                Button {
                    model.rightCategory = cat
                    if cat == .heal { model.canvasTool = .heal }
                } label: {
                    VStack(spacing: 2) {
                        if cat == .aiLab {
                            Text("AI")
                                .font(.system(size: 12, weight: .heavy, design: .rounded))
                                .foregroundStyle(active ? StudioTheme.accentGold : StudioTheme.accentBlue)
                        } else {
                            Image(systemName: railIcon(cat))
                                .font(.system(size: 15))
                                .foregroundStyle(active ? StudioTheme.accentGold : StudioTheme.textMuted)
                        }
                    }
                    .frame(width: 32, height: 32)
                    .background(active ? StudioTheme.accentGold.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help(cat.rawValue)
            }
            Spacer()
        }
        .padding(.top, 10)
        .background(StudioTheme.railBg)
    }

    private func railIcon(_ cat: RightToolCategory) -> String {
        switch cat {
        case .aiLab:    return "sparkles"
        case .color:    return "paintpalette"
        case .portrait: return "face.smiling.fill"
        case .hair:     return "wind"
        case .body:     return "tshirt"
        case .scene:    return "camera.aperture"
        case .crop:     return "crop.rotate"
        case .heal:     return "bandage"
        }
    }
}

// MARK: - Library Grid Mode

private struct LibraryGridView: View {
    @EnvironmentObject var model: AppModel
    private let cols = [GridItem(.adaptive(minimum: 180, maximum: 220), spacing: 14)]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("라이브러리 (\(model.filteredPhotos.count)/\(model.photos.count)장)")
                    .font(.headline).foregroundStyle(StudioTheme.textPrimary)

                Picker("", selection: $model.photoFilter) {
                    ForEach(PhotoFilter.allCases) { f in Text(f.rawValue).tag(f) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 240)

                Picker("", selection: $model.photoSort) {
                    ForEach(PhotoSort.allCases) { s in Text(s.rawValue).tag(s) }
                }.labelsHidden().frame(width: 90)

                Spacer()
                Button("컷 비교…") { model.openCull() }
                    .disabled(model.photos.isEmpty || model.deliveryInProgress)
                Button { model.openImages() } label: {
                    Label("사진 가져오기", systemImage: "plus")
                        .font(.caption.bold())
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(StudioTheme.accentGold, in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain)
            }
            .padding(16)
            .background(StudioTheme.panelBg)

            Divider().background(StudioTheme.border)

            ScrollView {
                let gridPhotos = model.filteredPhotos
                if gridPhotos.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "photo.stack").font(.system(size: 48)).foregroundStyle(StudioTheme.textMuted)
                        Text(model.photos.isEmpty
                             ? "불러온 사진이 없습니다. '사진 가져오기'를 누르거나 파일을 드래그하세요."
                             : "현재 필터(\(model.photoFilter.rawValue))에 해당하는 사진이 없습니다.")
                            .foregroundStyle(StudioTheme.textMuted)
                    }
                    .frame(maxWidth: .infinity).padding(.top, 120)
                } else {
                    LazyVGrid(columns: cols, spacing: 14) {
                        ForEach(gridPhotos) { photo in
                            let selected = (photo.id == model.activePhotoID)
                            VStack(alignment: .leading, spacing: 6) {
                                Image(decorative: photo.renderedPreview ?? photo.thumbnail, scale: 1)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(height: 150)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 7))
                                HStack {
                                    Text(photo.fileName).font(.caption).lineLimit(1).foregroundStyle(StudioTheme.textPrimary)
                                    Spacer()
                                    if photo.isEdited {
                                        Text("보정됨").font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(.black)
                                            .padding(.horizontal, 5).padding(.vertical, 1)
                                            .background(StudioTheme.accentGold, in: Capsule())
                                    }
                                }
                                HStack {
                                    Text("\(photo.sourceImage.width)×\(photo.sourceImage.height) · 얼굴 \(photo.faceCount)")
                                        .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                                    Spacer()
                                    if photo.rating > 0 {
                                        Text(String(repeating: "★", count: photo.rating))
                                            .font(.caption2).foregroundStyle(StudioTheme.accentGold)
                                    }
                                }
                            }
                            .padding(8)
                            .background(StudioTheme.cardBg, in: RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9)
                                .stroke(selected ? StudioTheme.accentGold : StudioTheme.border, lineWidth: selected ? 2 : 1))
                            .onTapGesture(count: 2) {
                                model.selectPhoto(photo.id)
                                model.workspaceMode = .retouch
                            }
                            .onTapGesture(count: 1) {
                                model.selectPhoto(photo.id)
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .background(StudioTheme.canvasBg)
        }
    }
}

// MARK: - Studio Slider, Swatch Row & Save Preset Sheet

struct StudioSliderRow: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...100
    var defaultValue: Double = 0
    var onEnd: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 3) {
            HStack {
                Text(label)
                    .font(.system(size: 11.5))
                    .foregroundStyle(StudioTheme.textPrimary)
                    .lineLimit(1)
                    .onTapGesture(count: 2) {
                        value = defaultValue
                        onEnd?()
                    }
                    .help("더블클릭해 기본값(\(Int(defaultValue)))으로 초기화")
                Spacer()
                Text("\(Int(value.rounded()))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(abs(value - defaultValue) < 0.5 ? StudioTheme.textMuted : StudioTheme.accentGold)
            }
            Slider(value: $value, in: range, onEditingChanged: { editing in
                if !editing { onEnd?() }
            })
            .controlSize(.mini)
            .tint(StudioTheme.accentGold)
        }
    }
}

private struct SwatchRow: View {
    let label: String
    let colors: [String]
    @Binding var selection: Double

    var body: some View {
        HStack {
            Text(label).font(.caption).foregroundStyle(StudioTheme.textMuted)
            Spacer()
            HStack(spacing: 6) {
                ForEach(Array(colors.enumerated()), id: \.offset) { i, hex in
                    let active = Int(selection.rounded()) == i
                    Button { selection = Double(i) } label: {
                        Circle()
                            .fill(StudioTheme.color(hex: hex))
                            .frame(width: 16, height: 16)
                            .overlay(Circle().stroke(active ? StudioTheme.accentGold : Color.white.opacity(0.25), lineWidth: active ? 2 : 1))
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}

private struct SavePresetSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("현재 프리셋 저장").font(.headline)
            TextField("프리셋 이름 (예: 내 스튜디오 톤)", text: $model.newPresetName)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("취소") { dismiss() }
                Button("저장") {
                    model.saveCurrentAsPreset(name: model.newPresetName)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}

// MARK: - Live RGB + Luma Histogram View

private struct LiveHistogramView: View {
    let data: HistogramData

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            // Subtle quarter grid lines
            for frac in [0.25, 0.5, 0.75] {
                var line = Path()
                line.move(to: CGPoint(x: w * frac, y: 0))
                line.addLine(to: CGPoint(x: w * frac, y: h))
                ctx.stroke(line, with: .color(.white.opacity(0.06)), lineWidth: 1)
            }
            drawChannel(ctx: ctx, bins: data.r, w: w, h: h, fill: Color.red.opacity(0.28), stroke: Color.red.opacity(0.65))
            drawChannel(ctx: ctx, bins: data.g, w: w, h: h, fill: Color.green.opacity(0.24), stroke: Color.green.opacity(0.60))
            drawChannel(ctx: ctx, bins: data.b, w: w, h: h, fill: Color.blue.opacity(0.28), stroke: Color.blue.opacity(0.65))
            drawChannel(ctx: ctx, bins: data.luma, w: w, h: h, fill: Color.white.opacity(0.14), stroke: Color.white.opacity(0.75))
        }
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(StudioTheme.border, lineWidth: 1))
    }

    private func drawChannel(ctx: GraphicsContext, bins: [Float], w: CGFloat, h: CGFloat, fill: Color, stroke: Color) {
        guard bins.count > 1 else { return }
        var p = Path()
        p.move(to: CGPoint(x: 0, y: h))
        let step = w / CGFloat(bins.count - 1)
        for (i, val) in bins.enumerated() {
            let x = CGFloat(i) * step
            let y = h - CGFloat(min(1, max(0, val))) * (h - 4)
            p.addLine(to: CGPoint(x: x, y: y))
        }
        p.addLine(to: CGPoint(x: w, y: h))
        p.closeSubpath()
        ctx.fill(p, with: .color(fill))

        var top = Path()
        for (i, val) in bins.enumerated() {
            let x = CGFloat(i) * step
            let y = h - CGFloat(min(1, max(0, val))) * (h - 4)
            if i == 0 { top.move(to: CGPoint(x: x, y: y)) } else { top.addLine(to: CGPoint(x: x, y: y)) }
        }
        ctx.stroke(top, with: .color(stroke), lineWidth: 1)
    }
}

// MARK: - Pro Export Options Sheet (Format, Quality, Resize, Batch)

private struct ExportOptionsSheet: View {
    let finish: () -> Void
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "square.and.arrow.up.on.square")
                    .foregroundStyle(StudioTheme.accentGold)
                Text(model.exportIsBatch
                     ? "필터 내 승인 \(model.deliveryTargetCount)장"
                     : "현재 사진 출고 계획")
                    .font(.headline)
                Spacer()
                Text("승인한 사진만 · 로컬 저장")
                    .font(.caption2)
                    .foregroundStyle(Color.green)
            }

            Divider()

            HStack {
                Text("파일 포맷").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Picker("파일 포맷", selection: $model.exportFormat) {
                    ForEach(ExportFormat.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .labelsHidden().frame(width: 210)
            }

            if model.exportFormat != .png && model.exportFormat != .rawTIFF16 {
                HStack {
                    Text("압축 품질").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $model.exportQuality, in: 0.70...1.00)
                        .tint(StudioTheme.accentGold)
                    Text("\(Int((model.exportQuality * 100).rounded()))%")
                        .font(.caption.monospacedDigit()).frame(width: 38, alignment: .trailing)
                }
            }

            if model.exportFormat == .rawTIFF16 {
                VStack(alignment: .leading, spacing: 6) {
                    Label("RAW 현상과 기본 색·톤 · 16비트 RGB · Display P3", systemImage: "camera.aperture")
                        .font(.callout.weight(.semibold))
                    Text("노출, 대비, 하이라이트, 섀도우, 흰색·검정 계열, 색온도, 틴트, 채도를 원본에서 현상한 이미지에 적용합니다.")
                        .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                    Text("얼굴·수동 보호 영역은 원본 16비트 값을 보존합니다. 자르기·90° 회전·뒤집기만 가능하며 미세 회전이나 인물 효과는 이 포맷에 적용하지 않습니다.")
                        .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                    Text("리사이즈 없음 · 무압축 · 원본 최대 3,200만 픽셀. 원본의 촬영·위치 메타데이터는 복사하지 않습니다. 사진 속 내용과 파일명은 노출됩니다.")
                        .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                    if model.exportIsBatch {
                        Text("승인한 최대 100장을 한 장씩 저장합니다. 중단 후 같은 원본과 편집을 다시 승인해야 아직 저장하지 않은 파일만 이어갈 수 있습니다.")
                            .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                    }
                    if model.exportResize != .original {
                        Button("원본 해상도로 변경") { model.exportResize = .original }
                            .font(.caption)
                    }
                    if let issue = model.rawTIFFSelectionIssue {
                        Text(issue).font(.caption).foregroundStyle(Color.orange)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack {
                    Text("출력 해상도").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $model.exportResize) {
                        ForEach(ExportResize.allCases) { r in Text(r.label).tag(r) }
                    }
                    .labelsHidden().frame(width: 210)
                }

            }

            HStack {
                Text("파일명 접미사").font(.caption).foregroundStyle(.secondary)
                Spacer()
                TextField("_xynxpix", text: $model.exportSuffix)
                    .textFieldStyle(.roundedBorder).frame(width: 210)
            }

            if model.exportFormat != .rawTIFF16 {
                Toggle("원본의 지원되는 메타데이터 함께 저장", isOn: $model.exportKeepOriginalMetadata)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Text(model.exportKeepOriginalMetadata
                     ? "원본의 위치·기기 정보가 포함될 수 있습니다."
                     : "공유용 기본값: 원본 위치·촬영 정보 등을 복사하지 않습니다. 사진 속 내용과 파일명은 그대로 노출됩니다.")
                    .font(.caption2).foregroundStyle(model.exportKeepOriginalMetadata ? Color.orange : StudioTheme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Spacer()
                Button("취소") { dismiss() }
                Button("폴더 선택 및 계획 확인…") {
                    finish()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(StudioTheme.accentGold)
                .keyboardShortcut(.defaultAction)
                .disabled(model.deliveryTargetCount == 0 || model.deliveryInProgress ||
                          (model.exportFormat == .rawTIFF16 && model.rawTIFFSelectionIssue != nil))
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

// MARK: - Review & delivery

private struct ProjectRecoveryBanner: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 9) {
            if model.projectBusy {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: model.projectRestoreBlocked ? "exclamationmark.triangle.fill" : "internaldrive")
                    .foregroundStyle(model.projectRestoreBlocked ? Color.orange : StudioTheme.textMuted)
            }
            Text(model.projectSaveLabel)
                .font(.caption)
                .foregroundStyle(model.projectRestoreBlocked ? Color.orange : StudioTheme.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 8)
            if model.projectRestoreBlocked {
                Button("이전 작업 다시 열기") { model.restoreRecentProject() }
                Button("원본 다시 연결…") { model.reconnectProjectSources() }
            } else if !model.photos.isEmpty {
                Button("지금 저장") { model.saveProjectNow() }
                    .disabled(!model.canSaveProject)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(StudioTheme.panelBg)
    }
}

private enum ReviewBucket: String, CaseIterable, Identifiable {
    case todo = "미검토", approved = "승인", held = "보류"
    var id: Self { self }

    var tint: Color {
        switch self {
        case .todo: return StudioTheme.accentGold
        case .approved: return .green
        case .held: return .orange
        }
    }

    var icon: String {
        switch self {
        case .todo: return "circle.dashed"
        case .approved: return "checkmark.circle.fill"
        case .held: return "pause.circle"
        }
    }
}

private struct DeliveryReviewLane: View {
    @EnvironmentObject var model: AppModel
    @State private var bucket: ReviewBucket = .todo

    private func classify(_ photo: PhotoItem) -> ReviewBucket {
        if model.deliveryApproved(photo) { return .approved }
        return photo.heldForDelivery ? .held : .todo
    }

    var body: some View {
        let shown = model.filteredPhotos
        let current = shown.filter { classify($0) == bucket }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("검토 대기열").font(.headline)
                Spacer()
                Button("컷 비교…") { model.openCull() }
                    .controlSize(.small)
                    .disabled(model.photos.isEmpty || model.deliveryInProgress)
            }
            Text("사진 필터: \(model.photoFilter.rawValue) · \(shown.count)장")
                .font(.caption2).foregroundStyle(StudioTheme.textMuted)
            Picker("검토 상태", selection: $bucket) {
                ForEach(ReviewBucket.allCases) { stage in
                    Text("\(stage.rawValue) \(shown.filter { classify($0) == stage }.count)").tag(stage)
                }
            }
            .labelsHidden().pickerStyle(.segmented)
            if current.isEmpty {
                Spacer()
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: bucket.icon).foregroundStyle(bucket.tint)
                    Text("이 상태의 사진이 없습니다.").font(.caption.weight(.semibold))
                    Text("아래 필름스트립에서 사진 필터를 바꾸거나 다른 상태를 선택하세요.")
                        .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(current) { photo in
                            Button {
                                model.selectPhoto(photo.id)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(decorative: photo.renderedPreview ?? photo.thumbnail, scale: 1)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 43, height: 43)
                                        .clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 5))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(photo.fileName).font(.caption.weight(.semibold))
                                            .foregroundStyle(StudioTheme.textPrimary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(photo.isAnalyzed ? "감지 얼굴 \(photo.faceCount)명" : "분석 대기")
                                            .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                                    }
                                    Spacer(minLength: 1)
                                    Image(systemName: bucket.icon).font(.caption).foregroundStyle(bucket.tint)
                                }
                                .padding(6)
                                .background(model.activePhotoID == photo.id ? StudioTheme.cardBg : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(photo.fileName)
                        }
                    }
                }
            }
            if bucket == .todo {
                Button {
                    model.naturalizeVisibleDrafts()
                } label: {
                    Label("표시된 대기 컷 자연 보정", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!current.contains { $0.sourceImage === $0.originalSourceImage })
                .help("현재 필터의 미검토 원본 사진에 약한 보정을 적용합니다. 자동으로 승인하지 않습니다.")
                Text("보정 후 한 장씩 확인하고 승인하세요.")
                    .font(.caption2).foregroundStyle(StudioTheme.textMuted)
            }
            Button {
                model.openExportSheet(batch: true)
            } label: {
                Label("승인 \(model.approvedVisibleCount)장 출고 계획", systemImage: "tray.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(StudioTheme.accentGold)
            .disabled(model.approvedVisibleCount == 0 || !model.isReady || model.deliveryInProgress)
        }
        .padding(12)
        .background(StudioTheme.panelBg)
    }
}

/// Keep edits in a small draft until Apply. Mouse and keyboard make the same
/// exact change, and one undo step covers both controls.
private struct LocalFaceToneCard: View {
    @EnvironmentObject var model: AppModel
    let photo: PhotoItem
    @State private var expanded = false
    @State private var slot = -1
    @State private var draft = FaceLocalTone.zero
    @State private var feedback: String? = nil
    @State private var confirmReset = false
    @State private var resetPhotoID: UUID? = nil
    @State private var transferSource: FaceToneTransferSource?

    private var current: FaceLocalTone { photo.faceTone.tone(for: slot) }
    private var available: Bool {
        photo.canEditSourceProtection && photo.isAnalyzed && photo.analysisSucceeded && !photo.protectionNeedsReview
    }
    private var isLocked: Bool { photo.protectedFaceIndices.contains(slot) }
    private var placementIssue: String? {
        guard slot >= 0 else { return nil }
        do {
            _ = try FaceToneEdits.area(for: slot, in: photo.roiCache)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    var body: some View {
        let issue = model.faceToneIssue(for: photo)
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("이 사진에서 선택한 얼굴의 밝기만 조정합니다. 얼굴 형태나 다른 사진의 보정값은 바꾸지 않습니다.")
                        .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                    if !photo.canEditSourceProtection {
                        Text("AI Lab 합성 없이 원본에 연결된 사진에서만 사용할 수 있습니다.")
                            .font(.caption2).foregroundStyle(.orange)
                    } else if available && photo.faceCount > 0 {
                        sourceMap
                        Picker("원본 사진 속 얼굴", selection: $slot) {
                            Text("얼굴 선택").tag(-1)
                            ForEach(0..<photo.faceCount, id: \.self) { index in
                                let mark = photo.protectedFaceIndices.contains(index) ? " · 보호" :
                                    (photo.faceTone.tone(for: index).isZero ? "" : " · 보정됨")
                                Text("인물 \(index + 1)\(mark)").tag(index)
                            }
                        }
                        .controlSize(.small)
                        if slot >= 0 {
                            if isLocked {
                                Text("이 얼굴은 자동 보호 중입니다. 저장된 톤이 있어도 적용하지 않습니다.")
                                    .font(.caption2).foregroundStyle(.orange)
                            } else if let placementIssue {
                                Text(placementIssue).font(.caption2).foregroundStyle(.orange)
                            }
                            let needsResolution = (try? photo.faceTone.resolved(in: photo.roiCache)) == nil
                            VStack(alignment: .leading, spacing: 7) {
                                toneSlider("얼굴 밝기", value: $draft.light, range: FaceLocalTone.lightRange)
                                toneSlider("얼굴 그림자", value: $draft.shadow, range: FaceLocalTone.shadowRange)
                            }
                            .disabled(isLocked || placementIssue != nil || needsResolution || model.deliveryInProgress)
                            HStack {
                                Button("이 얼굴에 적용") { apply(draft) }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(draft == current || isLocked || placementIssue != nil ||
                                              needsResolution || model.deliveryInProgress)
                                if !current.isZero {
                                    Button("이 얼굴 톤 지우기") { apply(.zero) }
                                        .disabled(needsResolution || model.deliveryInProgress)
                                }
                            }
                            .controlSize(.small)
                            if !current.isZero {
                                Button("이 얼굴 톤을 여러 사진에…") {
                                    do {
                                        transferSource = try model.openFaceToneTransfer(photoID: photo.id, slot: slot,
                                                                                       detectionID: photo.roiCache.id)
                                    } catch {
                                        feedback = error.localizedDescription
                                    }
                                }
                                .controlSize(.small)
                                .disabled(draft != current || isLocked || needsResolution || issue != nil ||
                                          model.deliveryInProgress)
                                .help("대상 사진마다 얼굴을 직접 고른 뒤 밝기·그림자만 복사합니다.")
                            }
                            if !photo.manualProtectionRegions.isEmpty {
                                Text("직접 보호한 영역에서는 원본 보호가 얼굴 톤보다 우선합니다.")
                                    .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                            }
                        }
                    } else {
                        Text(photo.isAnalyzed ? "안전하게 선택할 수 있는 얼굴이 없습니다." : "얼굴 위치를 확인하는 중입니다.")
                            .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                    }
                    if let feedback {
                        Text(feedback).font(.caption2).foregroundStyle(StudioTheme.textPrimary)
                    }
                }
                .padding(.top, 5)
            } label: {
                Label("얼굴별 톤", systemImage: "person.crop.circle")
                    .font(.caption.weight(.semibold))
                if !photo.faceTone.isEmpty {
                    Text("\(photo.faceTone.count)명 설정")
                        .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                }
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.caption2).foregroundStyle(.orange)
            }
            if !photo.faceTone.isEmpty && (expanded || issue != nil) {
                Button("모든 얼굴 톤 지우기…") {
                    resetPhotoID = photo.id
                    confirmReset = true
                }
                .controlSize(.small)
                .disabled(model.deliveryInProgress)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StudioTheme.cardBg, in: RoundedRectangle(cornerRadius: 7))
        .sheet(item: $transferSource) { source in
            FaceToneTransferSheet(source: source).environmentObject(model)
        }
        .confirmationDialog("이 사진의 얼굴별 톤을 모두 지울까요?", isPresented: $confirmReset) {
            Button("얼굴별 톤 지우기", role: .destructive) {
                if let resetPhotoID { model.resetFaceTone(in: resetPhotoID) }
            }
        } message: {
            Text("이 사진의 얼굴별 톤만 지웁니다. 전체 보정이나 보호 영역은 유지됩니다.")
        }
        .onChange(of: slot) { _, _ in draft = current; feedback = nil }
        .onChange(of: current) { _, tone in draft = tone }
        .onChange(of: photo.roiCache.id) { _, _ in clearSelection() }
        .onChange(of: photo.id) { _, _ in clearSelection() }
    }

    private var sourceMap: some View {
        GeometryReader { g in
            let thumb = photo.thumbnail
            let scale = min(g.size.width / CGFloat(thumb.width), g.size.height / CGFloat(thumb.height))
            let w = CGFloat(thumb.width) * scale, h = CGFloat(thumb.height) * scale
            let x0 = (g.size.width - w) / 2, y0 = (g.size.height - h) / 2
            ZStack {
                Image(decorative: thumb, scale: 1)
                    .resizable()
                    .frame(width: w, height: h)
                    .position(x: x0 + w / 2, y: y0 + h / 2)
                ForEach(Array(photo.roiCache.faceBounds().enumerated()), id: \.offset) { index, rect in
                    let color = slot == index ? StudioTheme.accentGold : Color.white.opacity(0.9)
                    let box = CGRect(x: x0 + rect.minX * w, y: y0 + rect.minY * h,
                                     width: rect.width * w, height: rect.height * h)
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 3).strokeBorder(color, lineWidth: slot == index ? 2 : 1)
                        Text("\(index + 1)")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 3)
                            .foregroundStyle(.white)
                            .background(.black.opacity(0.80), in: RoundedRectangle(cornerRadius: 3))
                    }
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)
                }
            }
        }
        .frame(height: 90)
        .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 5))
        .clipped()
        .accessibilityHidden(true) // the labeled picker is the keyboard/VoiceOver equivalent
    }

    private func toneSlider(_ name: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(name)
                Spacer()
                Text(value.wrappedValue > 0 ? "+\(value.wrappedValue)" : "\(value.wrappedValue)")
                    .monospacedDigit()
            }
            .font(.caption2)
            .accessibilityHidden(true)
            Slider(value: Binding(get: { Double(value.wrappedValue) },
                                  set: { value.wrappedValue = Int($0.rounded()) }),
                   in: Double(range.lowerBound)...Double(range.upperBound), step: 1) {
                Text(name)
            }
            .labelsHidden()
            .controlSize(.small)
            .tint(StudioTheme.accentGold)
            .accessibilityLabel(name)
            .accessibilityValue("\(value.wrappedValue)")
        }
    }

    private func clearSelection() {
        slot = -1
        draft = .zero
        feedback = nil
        confirmReset = false
        resetPhotoID = nil
    }

    private func apply(_ tone: FaceLocalTone) {
        guard model.saveFaceTone(tone, slot: slot, photoID: photo.id, detectionID: photo.roiCache.id) else {
            feedback = model.status
            return
        }
        draft = tone
        feedback = tone.isZero ? "지웠습니다. 변경한 사진은 다시 승인하세요." : "보정 화면에 반영합니다. 변경한 사진은 다시 승인하세요."
    }
}

private struct DeliveryReviewInspector: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmProtectionReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("사진별 확인", systemImage: "checkmark.seal")
                .font(.headline)
                .padding(14)
            Divider()
            if let photo = model.activePhoto {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(photo.fileName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2).truncationMode(.middle)
                        analysisCard(photo)
                        Toggle("자연 보정만 허용", isOn: Binding(
                            get: { model.activePhoto?.identitySafe ?? false },
                            set: { model.setIdentitySafe($0) }
                        ))
                        .toggleStyle(.switch)
                        .font(.caption.weight(.semibold))
                        .disabled(photo.sourceImage !== photo.originalSourceImage)
                        if photo.sourceImage !== photo.originalSourceImage {
                            Text("AI Lab 합성이 적용된 사진에서는 원본 얼굴 보호와 자연 보정을 설정할 수 없습니다.")
                                .font(.caption2).foregroundStyle(.orange)
                        }
                        Text("얼굴 형태나 피부색을 바꾸는 기능을 제외하고 약한 밝기·명암과 제한된 피부 보정만 남깁니다.")
                            .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                        Divider()
                        protectionCard(photo)
                        if !photo.faceTone.isEmpty {
                            LocalFaceToneCard(photo: photo)
                        }
                        Divider()
                        Text("출고 전 확인").font(.caption.weight(.semibold))
                        Text("화면에서 모든 사람을 확인하세요. 감지되지 않은 얼굴은 자동으로 보호되지 않습니다. 수정한 사진은 다시 승인해야 합니다.")
                            .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                        if model.showOriginal || model.compareSplitOn {
                            Button("전체 보정 결과 보기") {
                                model.showOriginal = false
                                model.compareSplitOn = false
                                model.scheduleRender()
                            }
                        }
                    }
                    .controlSize(.small)
                    .padding(14)
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    if model.deliveryApproved(photo) {
                        Label("이 화면의 결과를 승인했습니다", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Color.green).font(.caption.weight(.semibold))
                        Button("현재 승인 사진 출고 계획") { model.openExportSheet(batch: false) }
                            .disabled(!model.canExportCurrent || model.deliveryInProgress)
                    } else {
                        Button {
                            model.approveDelivery(advance: true)
                        } label: {
                            Label("화면 확인 · 승인", systemImage: "checkmark.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(StudioTheme.accentGold)
                        .disabled(!model.canApproveDelivery)
                        if !model.canApproveDelivery {
                            Text("분석과 보정 화면을 확인할 수 있을 때 승인합니다.")
                                .font(.caption2).foregroundStyle(StudioTheme.textMuted)
                        }
                    }
                    HStack {
                        if !photo.heldForDelivery {
                            Button("이번 출고에서 보류") { model.holdDelivery() }
                        }
                        if photo.heldForDelivery || model.deliveryApproved(photo) {
                            Button("미검토로 돌리기") { model.resetDeliveryReview() }
                        }
                    }
                    .controlSize(.small)
                }
                .padding(14)
            } else {
                Spacer()
                Text("대기열에서 사진을 선택하세요.")
                    .font(.caption).foregroundStyle(StudioTheme.textMuted)
                    .frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .background(StudioTheme.panelBg)
        .confirmationDialog("이전 얼굴 보호를 해제하고 다시 검토할까요?", isPresented: $confirmProtectionReset) {
            Button("이전 선택 지우기", role: .destructive) { model.acknowledgeProtectionReview() }
        } message: {
            Text("이전 얼굴 번호를 현재 사진에 그대로 연결할 수 없습니다. 화면을 보고 보호할 얼굴을 다시 선택하세요.")
        }
        .onChange(of: model.activePhotoID) { _, _ in confirmProtectionReset = false }
    }

    @ViewBuilder
    private func analysisCard(_ photo: PhotoItem) -> some View {
        if !photo.isAnalyzed {
            Label("얼굴 분석 중", systemImage: "hourglass")
                .font(.caption).foregroundStyle(StudioTheme.textMuted)
        } else if !photo.analysisSucceeded {
            Label("얼굴 분석 결과를 확인할 수 없습니다", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        } else {
            Label("감지한 얼굴 \(photo.faceCount)명", systemImage: "person.viewfinder")
                .font(.caption).foregroundStyle(StudioTheme.textMuted)
            if photo.faceCount == 0 {
                Text("얼굴을 찾지 못했다고 해서 사진에 얼굴이 없다는 뜻은 아닙니다.")
                    .font(.caption2).foregroundStyle(.orange)
            }
        }
    }

    private func protectionCard(_ photo: PhotoItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("얼굴 보호").font(.caption.weight(.semibold))
                Spacer()
                if photo.crop.isIdentity && (photo.faceCount > 0 || !photo.manualProtectionRegions.isEmpty) {
                    Button(model.showFaceOverlay ? "영역 숨기기" : "보호 영역 표시") {
                        model.canvasTool = .hand
                        model.showFaceOverlay.toggle()
                    }
                    .controlSize(.small)
                }
            }
            Button { model.openProtectionEditor() } label: {
                Label("얼굴 보호 편집…", systemImage: "person.crop.rectangle")
            }
            .disabled(photo.sourceImage !== photo.originalSourceImage)
            .help("원본에서 감지한 얼굴을 선택하거나 타원·브러시·사각형으로 직접 지정합니다.")
            if !photo.manualProtectionRegions.isEmpty {
                Label("직접 지정한 영역 \(photo.manualProtectionRegions.count)개", systemImage: "rectangle.dashed")
                    .font(.caption2).foregroundStyle(.orange)
            }
            Text("선택한 영역의 중심은 원본으로 유지하고, 바깥 경계의 부드러움은 직접 바꿀 수 있습니다. 몸 전체나 다른 사진의 같은 사람까지 보호하지는 않습니다.")
                .font(.caption2).foregroundStyle(StudioTheme.textMuted)
            if photo.protectionNeedsReview {
                Label("이전 얼굴 보호를 다시 지정해야 합니다.", systemImage: "exclamationmark.triangle")
                    .font(.caption2).foregroundStyle(.orange)
                Button("화면 보고 보호 다시 설정…") { confirmProtectionReset = true }
            }
            if !photo.crop.isIdentity && (photo.faceCount > 0 || !photo.manualProtectionRegions.isEmpty) {
                Text("크롭·회전 후에는 편집 창의 원본에서 영역을 표시합니다.")
                    .font(.caption2).foregroundStyle(StudioTheme.textMuted)
            }
            if photo.faceCount > 0 {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 99), spacing: 5)], alignment: .leading, spacing: 5) {
                    ForEach(0..<photo.faceCount, id: \.self) { index in
                        let protected = photo.protectedFaceIndices.contains(index) && !photo.protectionNeedsReview
                        Button {
                            model.protectFace(index)
                        } label: {
                            Label("인물 \(index + 1)", systemImage: protected ? "lock.shield.fill" : "shield")
                                .font(.caption2)
                                .foregroundStyle(protected ? StudioTheme.accentBlue : StudioTheme.textPrimary)
                        }
                        .accessibilityLabel("인물 \(index + 1) \(protected ? "보호 중" : "보호 안 함")")
                        .help(protected ? "얼굴 보호 해제" : "이 얼굴을 보정에서 보호")
                        .disabled(!photo.analysisSucceeded || photo.protectionNeedsReview ||
                                  photo.sourceImage !== photo.originalSourceImage ||
                                  (!photo.crop.isIdentity && !protected) ||
                                  !PeopleProtection.canProtect(index, in: photo.roiCache))
                    }
                }
            }
        }
    }
}

private struct DeliveryResultsSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let rows = model.deliveryResults
        let saved = rows.filter { if case .saved = $0.state { return true }; return false }.count
        let pending = rows.filter { if case .ready = $0.state { return true }; return false }.count
        VStack(alignment: .leading, spacing: 12) {
            Label(model.deliveryInProgress ? "승인 사진 저장 중" : (model.deliveryCanStart ? "출고 계획 확인" : "출고 결과"),
                  systemImage: "tray.and.arrow.up")
                .font(.headline)
            Text(model.deliveryCanStart
                 ? "경로와 파일명을 확인하세요. 저장을 누르기 전에는 파일을 쓰지 않습니다."
                 : (model.deliveryIsRecovery
                    ? "이전 출고 · 해시 일치 \(saved)장. 미공개 사진은 같은 수정본을 다시 승인한 뒤 이어갈 수 있습니다."
                    : "\(rows.count)장 중 \(saved)장 해시 확인. 기존 파일과 원본은 덮어쓰지 않습니다."))
                .font(.caption).foregroundStyle(StudioTheme.textMuted)
            if model.deliveryInProgress || model.deliveryRecoveryBusy { ProgressView().controlSize(.small) }
            Text(model.status).font(.caption2).foregroundStyle(StudioTheme.textMuted)
                .lineLimit(3)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: mark(row.state)).foregroundStyle(tint(row.state))
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.fileName).font(.caption.weight(.semibold))
                                    .lineLimit(1).truncationMode(.middle)
                                Text(row.outputURL.path)
                                    .font(.caption2.monospaced()).foregroundStyle(StudioTheme.textMuted)
                                    .textSelection(.enabled)
                                    .lineLimit(2).truncationMode(.middle)
                                if !row.detail.isEmpty {
                                    Text(row.detail).font(.caption2).foregroundStyle(tint(row.state))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 4)
                            VStack(alignment: .trailing, spacing: 5) {
                                Text(label(row.state)).font(.caption2.weight(.semibold))
                                    .foregroundStyle(tint(row.state))
                                if model.deliveryIsRecovery && row.state == .paused &&
                                    model.photos.contains(where: { $0.id == row.id }) {
                                    Button("이 사진 다시 검토") { model.reviewRecoveryPhoto(row.id) }
                                        .controlSize(.small)
                                }
                            }
                        }
                        .padding(.vertical, 7)
                        Divider()
                    }
                }
            }
            .frame(height: min(320, CGFloat(max(rows.count, 2) * 62)))
            HStack {
                Button(model.deliveryInProgress ? "창 닫기 · 계속 저장" : "닫기") { dismiss() }
                Spacer()
                if model.deliveryInProgress {
                    Button("이 파일 저장 후 중지") { model.stopDelivery() }
                } else if model.deliveryCanStart {
                    Button("\(pending)장 저장 시작") { model.startPreparedDelivery() }
                        .buttonStyle(.borderedProminent)
                        .tint(StudioTheme.accentGold)
                        .disabled(pending == 0)
                } else if model.deliveryIsRecovery && model.deliveryHasWaitingRecovery {
                    Button("재승인한 미공개 계획") { model.prepareFailedDelivery() }
                        .buttonStyle(.borderedProminent)
                        .tint(StudioTheme.accentGold)
                        .disabled(model.eligibleRecoveryCount == 0 || model.deliveryRecoveryBusy)
                } else if !model.deliveryIsRecovery && model.deliveryCanRetry {
                    Button("이전 출고 다시 확인…") { model.openPreviousDelivery() }
                        .buttonStyle(.borderedProminent)
                        .tint(StudioTheme.accentGold)
                }
            }
        }
        .padding(20)
        .frame(width: 580)
    }

    private func mark(_ state: DeliveryFileState) -> String {
        switch state {
        case .ready: return "circle.dashed"
        case .rendering: return "arrow.triangle.2.circlepath"
        case .saved: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .paused: return "pause.circle"
        }
    }

    private func tint(_ state: DeliveryFileState) -> Color {
        switch state {
        case .ready: return StudioTheme.textMuted
        case .rendering: return StudioTheme.accentBlue
        case .saved: return .green
        case .failed: return .orange
        case .paused: return StudioTheme.accentGold
        }
    }

    private func label(_ state: DeliveryFileState) -> String {
        switch state {
        case .ready: return "계획됨"
        case .rendering: return "저장 중"
        case .saved: return "해시 확인"
        case .failed: return "실패"
        case .paused: return "중지됨"
        }
    }
}


#endif
