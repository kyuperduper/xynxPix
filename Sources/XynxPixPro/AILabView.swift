// Dedicated Full-Window AI Lab Workspace (`AI 배경 혼합`):
//   Matches Evoto's real AI Lab workspace ergonomics without any credit,
//   promo, or paid-subscription elements:
//   - Top centered "AI Lab" dark studio header
//   - Center interactive subject cutout canvas (checkerboard or live background)
//     with blue transform bounding box + 8 white pill handles (drag to move/scale/crop)
//     and live interactive Mask Brush editor (`마스크 편집하기`)
//   - Floating cutout toolbar (`피사체만`, flip H/V, subject crop, mask brush, quick select)
//   - Bottom filmstrip bar with zoom (`맞춤`, `1:1`, `%`) and view toggle
//   - Right panel + 2-icon rail:
//       Tab 0: `AI 배경 혼합` (추천 / 커스텀, category pills, 2-col visual scene grid, harmonization sliders)
//       Tab 1: `프리셋` (`+ 프리셋으로 저장` + saved AI Lab scene presets)
//     + clean bottom action bar (`종료` / `적용`).

#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
import SwiftUI

private enum AILabTheme {
    static let canvasBg    = Color.black
    static let barBg       = Color(red: 0.085, green: 0.088, blue: 0.098)
    static let panelBg     = Color(red: 0.110, green: 0.114, blue: 0.126)
    static let cardBg      = Color(red: 0.155, green: 0.160, blue: 0.176)
    static let railBg      = Color(red: 0.075, green: 0.078, blue: 0.086)
    static let border      = Color.white.opacity(0.09)
    static let textPrimary = Color.white.opacity(0.92)
    static let textMuted   = Color.white.opacity(0.55)
    static let accentGold  = Color(red: 0.96, green: 0.83, blue: 0.16)
    static let accentBlue  = Color(red: 0.34, green: 0.65, blue: 0.98)
}

struct AILabWorkspaceView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            // Top centered "AI Lab" studio header
            ZStack {
                Text("AI Lab")
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(.white)
                HStack {
                    Spacer()
                    if model.activePhoto != nil {
                        Button {
                            model.aiLabResetTransform()
                            model.aiLabResetMask()
                        } label: {
                            Label("초기화", systemImage: "arrow.counterclockwise")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(AILabTheme.textMuted)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(AILabTheme.cardBg, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.trailing, 14)
            }
            .frame(height: 42)
            .background(AILabTheme.barBg)

            Divider().background(AILabTheme.border)

            // Main workspace: Center Cutout Canvas + Bottom Filmstrip | Right Panel + 2-Icon Rail
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if model.aiLabIsGrid {
                        AILabPhotoGrid()
                    } else {
                        AILabCutoutCanvas()
                    }
                    Divider().background(AILabTheme.border)
                    AILabFilmstripBar()
                        .frame(height: 118)
                }

                Divider().background(AILabTheme.border)

                AILabRightPanel()
                    .frame(width: 312)

                Divider().background(AILabTheme.border)

                AILabRightRail()
                    .frame(width: 44)
            }
        }
        .background(AILabTheme.canvasBg)
    }
}

// MARK: - Center Interactive Cutout Canvas + Bounding Box + Floating Toolbar

private struct AILabCutoutCanvas: View {
    @EnvironmentObject var model: AppModel
    @State private var dragStartOffset: CGSize = .zero
    @State private var dragStartScale: Double = 1.0
    @State private var dragStartCrop: AILabSubjectTransform = AILabSubjectTransform()
    @State private var brushHoverLoc: CGPoint? = nil

    var body: some View {
        ZStack {
            AILabTheme.canvasBg

            if let photo = model.activePhoto,
               let img = model.aiLabCompositePreview ?? Optional(photo.previewSource) {
                VStack(spacing: 12) {
                    // Canvas frame with interactive blue bounding box or mask brush
                    GeometryReader { geo in
                        let baseRect = fitRect(imgW: CGFloat(img.width), imgH: CGFloat(img.height),
                                               in: geo.size, inset: 18)
                        let scaledW = baseRect.width * model.aiLabZoomScale
                        let scaledH = baseRect.height * model.aiLabZoomScale
                        let activeRect = CGRect(
                            x: (geo.size.width - scaledW) * 0.5,
                            y: (geo.size.height - scaledH) * 0.5,
                            width: scaledW, height: scaledH)

                        let boxRect = transformedSubjectRect(in: activeRect)

                        ZStack(alignment: .topLeading) {
                            Image(decorative: img, scale: 1)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: activeRect.width, height: activeRect.height)
                                .position(x: activeRect.midX, y: activeRect.midY)
                                .contextMenu {
                                    Button("현재 장면을 프리셋으로 저장") { model.aiLabSaveCurrentAsPreset() }
                                        .disabled(model.aiLabSelectedScene == nil)
                                    Divider()
                                    Button("피사체 위치·크기 초기화") { model.aiLabResetTransform() }
                                    Button("마스크 초기화") { model.aiLabResetMask() }
                                }

                            if model.aiLabMaskBrushOn {
                                // Interactive Mask Brush Painting Overlay
                                if let hover = brushHoverLoc, activeRect.contains(hover) {
                                    let r = CGFloat(model.aiLabMaskBrushRadius) * max(activeRect.width, activeRect.height)
                                    Circle()
                                        .stroke(model.aiLabMaskErase ? Color.red.opacity(0.95) : Color.green.opacity(0.95), lineWidth: 1.8)
                                        .background(Circle().fill((model.aiLabMaskErase ? Color.red : Color.green).opacity(0.18)))
                                        .frame(width: max(10, r * 2), height: max(10, r * 2))
                                        .position(hover)
                                        .allowsHitTesting(false)
                                }
                                Color.clear
                                    .contentShape(Rectangle())
                                    .frame(width: activeRect.width, height: activeRect.height)
                                    .position(x: activeRect.midX, y: activeRect.midY)
                                    .onContinuousHover { phase in
                                        switch phase {
                                        case .active(let pt):
                                            brushHoverLoc = CGPoint(x: activeRect.minX + pt.x, y: activeRect.minY + pt.y)
                                        case .ended:
                                            brushHoverLoc = nil
                                        }
                                    }
                                    .gesture(
                                        DragGesture(minimumDistance: 0)
                                            .onChanged { val in
                                                let u = Double(val.location.x / max(1, activeRect.width))
                                                let v = Double(val.location.y / max(1, activeRect.height))
                                                brushHoverLoc = CGPoint(x: activeRect.minX + val.location.x,
                                                                        y: activeRect.minY + val.location.y)
                                                model.aiLabPaintMask(canvasU: u, canvasV: v)
                                            }
                                    )
                            } else {
                                // Interactive Blue Subject Transform Bounding Box + 8 White Handles
                                ZStack {
                                    Rectangle()
                                        .stroke(model.aiLabCropSubjectOn ? AILabTheme.accentGold : AILabTheme.accentBlue,
                                                lineWidth: 1.6)
                                        .background(Color.white.opacity(0.001))
                                        .contentShape(Rectangle())
                                        .gesture(
                                            DragGesture(coordinateSpace: .named("ailabCanvas"))
                                                .onChanged { val in
                                                    if dragStartOffset == .zero &&
                                                       abs(model.aiLabTransform.offsetX) > 1e-4 || abs(model.aiLabTransform.offsetY) > 1e-4 {
                                                        // Keep captured start below
                                                    }
                                                    let dx = Double(val.translation.width / max(1, activeRect.width))
                                                    let dy = Double(val.translation.height / max(1, activeRect.height))
                                                    model.aiLabTransform.offsetX = max(-0.6, min(0.6, Double(dragStartOffset.width) + dx))
                                                    model.aiLabTransform.offsetY = max(-0.6, min(0.6, Double(dragStartOffset.height) + dy))
                                                    model.refreshAILabPreview()
                                                }
                                                .onEnded { _ in
                                                    dragStartOffset = CGSize(width: model.aiLabTransform.offsetX,
                                                                             height: model.aiLabTransform.offsetY)
                                                }
                                        )
                                }
                                .frame(width: max(36, boxRect.width), height: max(36, boxRect.height))
                                .position(x: boxRect.midX, y: boxRect.midY)

                                // 4 Corner Scale Handles
                                ForEach(0..<4, id: \.self) { corner in
                                    let cx = (corner == 0 || corner == 2) ? boxRect.minX : boxRect.maxX
                                    let cy = (corner == 0 || corner == 1) ? boxRect.minY : boxRect.maxY
                                    Circle()
                                        .fill(Color.white)
                                        .frame(width: 10, height: 10)
                                        .overlay(Circle().stroke(AILabTheme.accentBlue, lineWidth: 1.5))
                                        .position(x: cx, y: cy)
                                        .gesture(
                                            DragGesture(coordinateSpace: .named("ailabCanvas"))
                                                .onChanged { val in
                                                    let signX: CGFloat = (corner == 0 || corner == 2) ? -1 : 1
                                                    let signY: CGFloat = (corner == 0 || corner == 1) ? -1 : 1
                                                    let delta = (val.translation.width * signX + val.translation.height * signY)
                                                        / max(120, min(activeRect.width, activeRect.height))
                                                    model.aiLabTransform.scale = max(0.35, min(1.85, dragStartScale + Double(delta) * 1.15))
                                                    model.refreshAILabPreview()
                                                }
                                                .onEnded { _ in
                                                    dragStartScale = model.aiLabTransform.scale
                                                }
                                        )
                                }

                                // 4 Mid-Edge Pill Handles (Scale in normal mode, Subject Crop when 피사체 자르기 is ON)
                                edgeHandle(x: boxRect.midX, y: boxRect.minY, horizontal: true, edge: 0, activeRect: activeRect)
                                edgeHandle(x: boxRect.midX, y: boxRect.maxY, horizontal: true, edge: 1, activeRect: activeRect)
                                edgeHandle(x: boxRect.minX, y: boxRect.midY, horizontal: false, edge: 2, activeRect: activeRect)
                                edgeHandle(x: boxRect.maxX, y: boxRect.midY, horizontal: false, edge: 3, activeRect: activeRect)
                            }
                        }
                        .coordinateSpace(name: "ailabCanvas")
                        .onAppear {
                            dragStartOffset = CGSize(width: model.aiLabTransform.offsetX, height: model.aiLabTransform.offsetY)
                            dragStartScale = model.aiLabTransform.scale
                            dragStartCrop = model.aiLabTransform
                        }
                        .onChange(of: model.aiLabTransform) { _, newVal in
                            if newVal.isIdentity {
                                dragStartOffset = .zero
                                dragStartScale = 1.0
                                dragStartCrop = newVal
                            }
                        }
                    }

                    // Optional Mask Brush controls bar (visible when 마스크 편집하기 is toggled ON)
                    if model.aiLabMaskBrushOn {
                        HStack(spacing: 12) {
                            HStack(spacing: 4) {
                                brushModePill("피사체 복원 (+)", active: !model.aiLabMaskErase, color: .green) {
                                    model.aiLabMaskErase = false
                                }
                                brushModePill("영역 지우기 (-)", active: model.aiLabMaskErase, color: .red) {
                                    model.aiLabMaskErase = true
                                }
                            }
                            HStack(spacing: 6) {
                                Text("브러시 크기").font(.caption2).foregroundStyle(AILabTheme.textMuted)
                                Slider(value: $model.aiLabMaskBrushRadius, in: 0.015...0.12)
                                    .tint(AILabTheme.accentBlue)
                                    .frame(width: 100)
                            }
                            Button("마스크 초기화") { model.aiLabResetMask() }
                                .font(.caption2.weight(.medium))
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            Button("완료") { model.aiLabMaskBrushOn = false }
                                .font(.caption2.bold())
                                .buttonStyle(.borderedProminent)
                                .tint(AILabTheme.accentGold)
                                .controlSize(.small)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(AILabTheme.panelBg, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(AILabTheme.accentBlue.opacity(0.45), lineWidth: 1))
                    }

                    // Floating Cutout Toolbar (mirrors Evoto AI Lab floating pill exactly)
                    HStack(spacing: 10) {
                        // Cutout mode dropdown ("피사체만 ▾")
                        Menu {
                            ForEach(AILabCutoutMode.allCases) { mode in
                                Button {
                                    model.aiLabSetCutoutMode(mode)
                                } label: {
                                    HStack {
                                        Text(mode.rawValue)
                                        if model.aiLabCutoutMode == mode { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        } label: {
                            Text(model.aiLabCutoutMode.rawValue)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(AILabTheme.textPrimary)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(AILabTheme.cardBg, in: RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(AILabTheme.border, lineWidth: 1))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()

                        Divider().frame(height: 18).background(AILabTheme.border)

                        // Flip H / Flip V / Crop Subject
                        floatingIconBtn("arrow.left.and.right.righttriangle.left.righttriangle.right",
                                        help: "수평 뒤집기", active: model.aiLabTransform.flipH) {
                            model.aiLabFlipH()
                        }
                        floatingIconBtn("arrow.up.and.down.righttriangle.up.righttriangle.down",
                                        help: "수직 뒤집기", active: model.aiLabTransform.flipV) {
                            model.aiLabFlipV()
                        }
                        floatingIconBtn("crop", help: "피사체 자르기", active: model.aiLabCropSubjectOn) {
                            model.aiLabCropSubjectOn.toggle()
                            if model.aiLabCropSubjectOn { model.aiLabMaskBrushOn = false }
                        }

                        // 마스크 편집하기
                        Button {
                            model.aiLabMaskBrushOn.toggle()
                            if model.aiLabMaskBrushOn { model.aiLabCropSubjectOn = false }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "paintbrush.pointed")
                                    .font(.system(size: 11.5))
                                Text("마스크 편집하기")
                                    .font(.caption.weight(.medium))
                            }
                            .foregroundStyle(model.aiLabMaskBrushOn ? .black : AILabTheme.textPrimary)
                            .padding(.horizontal, 10).padding(.vertical, 5.5)
                            .background(model.aiLabMaskBrushOn ? AILabTheme.accentGold : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .help("컷아웃 범위 브러시 편집 지원")

                        // 빠른 선택
                        Button {
                            model.aiLabQuickSelect()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "viewfinder")
                                    .font(.system(size: 11.5))
                                Text("빠른 선택")
                                    .font(.caption.weight(.medium))
                            }
                            .foregroundStyle(AILabTheme.textPrimary)
                            .padding(.horizontal, 10).padding(.vertical, 5.5)
                        }
                        .buttonStyle(.plain)
                        .help("전경 잔여물을 정리하고 피사체 경계 정밀 선택")
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(AILabTheme.panelBg.opacity(0.95), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(AILabTheme.border, lineWidth: 1))
                    .padding(.bottom, 14)
                }
            } else {
                // Empty state inside AI Lab if opened before loading any photo
                VStack(spacing: 14) {
                    Image(systemName: "person.and.background.dotted")
                        .font(.system(size: 48))
                        .foregroundStyle(AILabTheme.textMuted)
                    Text("AI Lab에서 배경을 혼합할 사진을 선택하세요")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(AILabTheme.textPrimary)
                    HStack(spacing: 10) {
                        Button { model.openImages() } label: {
                            Label("사진 열기", systemImage: "folder.badge.plus")
                                .font(.caption.bold()).foregroundStyle(.black)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(AILabTheme.accentGold, in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)

                        Button { model.loadBundledSample(named: "portrait_female.jpg") } label: {
                            Text("여성 샘플 불러오기")
                                .font(.caption.weight(.semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(AILabTheme.cardBg, in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)

                        Button { model.loadBundledSample(named: "portrait_male.jpg") } label: {
                            Text("남성 샘플 불러오기")
                                .font(.caption.weight(.semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(AILabTheme.cardBg, in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                    }
                }
            }

            // Subtle rendering indicator
            if model.aiLabRendering {
                VStack {
                    HStack {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("배경 혼합 중…").font(.caption2).foregroundStyle(.white)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(.black.opacity(0.72), in: Capsule())
                        Spacer()
                    }
                    Spacer()
                }
                .padding(14)
            }
        }
    }

    private func transformedSubjectRect(in activeRect: CGRect) -> CGRect {
        let base = model.aiLabSubjectBox
        let t = model.aiLabTransform
        let minU = max(base.minX, t.cropLeft)
        let maxU = min(base.maxX, 1.0 - t.cropRight)
        let minV = max(base.minY, t.cropTop)
        let maxV = min(base.maxY, 1.0 - t.cropBottom)
        let mapX: (Double) -> CGFloat = { u in
            let su = t.flipH ? (1.0 - u) : u
            let cu = (su - 0.5) * t.scale + 0.5 + t.offsetX
            return activeRect.minX + CGFloat(cu) * activeRect.width
        }
        let mapY: (Double) -> CGFloat = { v in
            let sv = t.flipV ? (1.0 - v) : v
            let cv = (sv - 0.5) * t.scale + 0.5 + t.offsetY
            return activeRect.minY + CGFloat(cv) * activeRect.height
        }
        let x0 = min(mapX(minU), mapX(maxU))
        let x1 = max(mapX(minU), mapX(maxU))
        let y0 = min(mapY(minV), mapY(maxV))
        let y1 = max(mapY(minV), mapY(maxV))
        return CGRect(x: x0, y: y0, width: max(30, x1 - x0), height: max(30, y1 - y0))
    }

    @ViewBuilder
    private func edgeHandle(x: CGFloat, y: CGFloat, horizontal: Bool, edge: Int, activeRect: CGRect) -> some View {
        Capsule()
            .fill(Color.white)
            .frame(width: horizontal ? 18 : 6, height: horizontal ? 6 : 18)
            .overlay(Capsule().stroke(model.aiLabCropSubjectOn ? AILabTheme.accentGold : AILabTheme.accentBlue, lineWidth: 1.2))
            .position(x: x, y: y)
            .gesture(
                DragGesture(coordinateSpace: .named("ailabCanvas"))
                    .onChanged { val in
                        if model.aiLabCropSubjectOn {
                            let dx = Double(val.translation.width / max(1, activeRect.width))
                            let dy = Double(val.translation.height / max(1, activeRect.height))
                            switch edge {
                            case 0: model.aiLabTransform.cropTop    = max(0, min(0.45, dragStartCrop.cropTop + dy))
                            case 1: model.aiLabTransform.cropBottom = max(0, min(0.45, dragStartCrop.cropBottom - dy))
                            case 2: model.aiLabTransform.cropLeft   = max(0, min(0.45, dragStartCrop.cropLeft + dx))
                            default: model.aiLabTransform.cropRight = max(0, min(0.45, dragStartCrop.cropRight - dx))
                            }
                        } else {
                            let sign: CGFloat = (edge == 0 || edge == 2) ? -1 : 1
                            let d = (horizontal ? val.translation.height : val.translation.width) * sign
                            model.aiLabTransform.scale = max(0.35, min(1.85, dragStartScale + Double(d / max(140, activeRect.height)) * 1.4))
                        }
                        model.refreshAILabPreview()
                    }
                    .onEnded { _ in
                        dragStartScale = model.aiLabTransform.scale
                        dragStartCrop = model.aiLabTransform
                    }
            )
    }

    private func brushModePill(_ title: String, active: Bool, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(active ? .bold : .medium))
                .foregroundStyle(active ? .white : AILabTheme.textMuted)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(active ? color.opacity(0.75) : AILabTheme.cardBg, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    private func floatingIconBtn(_ sys: String, help: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: sys)
                .font(.system(size: 13))
                .foregroundStyle(active ? AILabTheme.accentGold : AILabTheme.textPrimary)
                .frame(width: 28, height: 26)
                .background(active ? AILabTheme.accentGold.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func fitRect(imgW: CGFloat, imgH: CGFloat, in container: CGSize, inset: CGFloat) -> CGRect {
        let availW = max(1, container.width - inset * 2)
        let availH = max(1, container.height - inset * 2)
        let scale = min(availW / max(1, imgW), availH / max(1, imgH))
        let w = imgW * scale, h = imgH * scale
        return CGRect(x: (container.width - w) * 0.5, y: (container.height - h) * 0.5, width: w, height: h)
    }
}

// MARK: - AI Lab Photo Grid View (when 그리드 보기 is active)

private struct AILabPhotoGrid: View {
    @EnvironmentObject var model: AppModel
    private let cols = [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 14)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: cols, spacing: 14) {
                ForEach(model.photos) { photo in
                    let selected = (photo.id == model.activePhotoID)
                    Button {
                        model.selectPhoto(photo.id)
                        model.aiLabIsGrid = false
                    } label: {
                        VStack(spacing: 6) {
                            Image(decorative: photo.thumbnail, scale: 1)
                                .resizable().scaledToFill()
                                .frame(height: 150).clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8)
                                    .stroke(selected ? AILabTheme.accentGold : AILabTheme.border, lineWidth: selected ? 2 : 1))
                            Text(photo.fileName)
                                .font(.caption2).foregroundStyle(AILabTheme.textPrimary).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)
        }
        .background(AILabTheme.canvasBg)
    }
}

// MARK: - AI Lab Bottom Filmstrip Bar

private struct AILabFilmstripBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(model.activePhoto?.fileName ?? "사진 없음")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AILabTheme.textPrimary)
                    .lineLimit(1)

                Spacer()

                if let p = model.activePhoto {
                    Button { model.toggleFlag() } label: {
                        Image(systemName: p.flagged ? "flag.fill" : "flag")
                            .font(.caption2)
                            .foregroundStyle(p.flagged ? AILabTheme.accentGold : AILabTheme.textMuted)
                    }.buttonStyle(.plain)

                    HStack(spacing: 2) {
                        ForEach(1...5, id: \.self) { s in
                            Button { model.setRating(s) } label: {
                                Image(systemName: s <= p.rating ? "star.fill" : "star")
                                    .font(.system(size: 10))
                                    .foregroundStyle(s <= p.rating ? AILabTheme.accentGold : AILabTheme.textMuted)
                            }.buttonStyle(.plain)
                        }
                    }

                    Divider().frame(height: 12).background(AILabTheme.border)
                }

                // Zoom controls (맞춤 / 1:1 / %)
                HStack(spacing: 3) {
                    zoomBtn("맞춤", active: model.aiLabZoomLabel == "맞춤") {
                        model.aiLabZoomScale = 1.0; model.aiLabZoomLabel = "맞춤"
                    }
                    zoomBtn("1:1", active: model.aiLabZoomLabel == "1:1") {
                        model.aiLabZoomScale = 1.65; model.aiLabZoomLabel = "1:1"
                    }
                    Menu {
                        ForEach([50, 75, 100, 125, 150, 200], id: \.self) { pct in
                            Button("\(pct)%") {
                                model.aiLabZoomScale = Double(pct) / 100.0
                                model.aiLabZoomLabel = "\(pct)%"
                            }
                        }
                    } label: {
                        Text(model.aiLabZoomLabel)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(AILabTheme.textPrimary)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(AILabTheme.cardBg, in: RoundedRectangle(cornerRadius: 4))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                Divider().frame(height: 12).background(AILabTheme.border)

                // Single / Grid view toggles
                Button { model.aiLabIsGrid = false } label: {
                    Image(systemName: "square.fill")
                        .font(.caption)
                        .foregroundStyle(!model.aiLabIsGrid ? .white : AILabTheme.textMuted)
                }.buttonStyle(.plain).help("크게 보기")

                Button { model.aiLabIsGrid = true } label: {
                    Image(systemName: "square.grid.2x2")
                        .font(.caption)
                        .foregroundStyle(model.aiLabIsGrid ? .white : AILabTheme.textMuted)
                }.buttonStyle(.plain).help("그리드 보기")
            }
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(AILabTheme.barBg)

            Divider().background(AILabTheme.border)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.photos) { photo in
                        let selected = (photo.id == model.activePhotoID)
                        let thumbImg = (selected ? model.aiLabCompositePreview : nil) ?? photo.thumbnail
                        Button { model.selectPhoto(photo.id) } label: {
                            Image(decorative: thumbImg, scale: 1)
                                .resizable().scaledToFill()
                                .frame(width: 66, height: 66)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6)
                                    .stroke(selected ? AILabTheme.accentGold : AILabTheme.border, lineWidth: selected ? 2 : 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
            .background(AILabTheme.panelBg)
        }
    }

    private func zoomBtn(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(active ? .bold : .medium))
                .foregroundStyle(active ? .white : AILabTheme.textMuted)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(active ? AILabTheme.cardBg : .clear, in: RoundedRectangle(cornerRadius: 4))
        }.buttonStyle(.plain)
    }
}

// MARK: - Right Panel (`AI 배경 혼합` / `프리셋`) + Clean Bottom Action Bar

private struct AILabRightPanel: View {
    @EnvironmentObject var model: AppModel
    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        VStack(spacing: 0) {
            if model.aiLabRightTab == 0 {
                backgroundBlendTab
            } else {
                presetsTab
            }

            Divider().background(AILabTheme.border)

            // Bottom Action Bar: 종료 | 적용 (zero credits, zero paid promos)
            HStack(spacing: 10) {
                Button {
                    model.closeAILabWorkspace()
                } label: {
                    Text("종료")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(AILabTheme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(AILabTheme.cardBg, in: Capsule())
                        .overlay(Capsule().stroke(AILabTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    model.aiLabApplyToPhoto()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11.5, weight: .bold))
                        Text("적용")
                            .font(.system(size: 12.5, weight: .bold))
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        LinearGradient(
                            colors: [AILabTheme.accentGold, Color(red: 0.45, green: 0.80, blue: 1.0)],
                            startPoint: .leading, endPoint: .trailing),
                        in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(model.activePhoto == nil || model.aiLabRendering)
            }
            .padding(12)
            .background(AILabTheme.barBg)
        }
        .background(AILabTheme.panelBg)
    }

    // MARK: Tab 0 — AI 배경 혼합

    private var backgroundBlendTab: some View {
        VStack(spacing: 0) {
            // Header + "+" custom background import button
            HStack(spacing: 6) {
                Image(systemName: "checkerboard.rectangle")
                    .font(.system(size: 13))
                    .foregroundStyle(AILabTheme.accentBlue)
                Text("AI 배경 혼합")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Button { model.aiLabImportCustomBackground() } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 15))
                        .foregroundStyle(AILabTheme.textMuted)
                }
                .buttonStyle(.plain)
                .help("내 배경 이미지 불러오기")
            }
            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 10)

            // Segmented: 추천 / 커스텀
            HStack(spacing: 4) {
                segPill("추천", active: model.aiLabBgSourceTab == 0) { model.aiLabBgSourceTab = 0 }
                segPill("커스텀 (\(model.aiLabCustomScenes.count))", active: model.aiLabBgSourceTab == 1) {
                    model.aiLabBgSourceTab = 1
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            // Category filter pills (when in 추천 tab)
            if model.aiLabBgSourceTab == 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(AILabCategory.allCases) { cat in
                            let active = (model.aiLabCategory == cat)
                            Button { model.aiLabCategory = cat } label: {
                                Text(cat.rawValue)
                                    .font(.caption2.weight(active ? .bold : .medium))
                                    .foregroundStyle(active ? .black : AILabTheme.textMuted)
                                    .padding(.horizontal, 9).padding(.vertical, 4.5)
                                    .background(active ? Color.white : AILabTheme.cardBg,
                                                in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .padding(.bottom, 10)
            }

            // 2-col visual scene grid
            ScrollView {
                let scenes: [AILabScene] = {
                    if model.aiLabBgSourceTab == 1 { return model.aiLabCustomScenes }
                    if model.aiLabCategory == .all { return AILabCompositor.builtInScenes }
                    return AILabCompositor.builtInScenes.filter { $0.categories.contains(model.aiLabCategory) }
                }()

                if model.aiLabBgSourceTab == 1 && scenes.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "photo.badge.plus")
                            .font(.title2).foregroundStyle(AILabTheme.textMuted)
                        Text("아직 커스텀 배경이 없습니다.\n원하는 스튜디오나 풍경 이미지를 추가해 혼합하세요.")
                            .font(.caption2).multilineTextAlignment(.center)
                            .foregroundStyle(AILabTheme.textMuted)
                        Button { model.aiLabImportCustomBackground() } label: {
                            Label("배경 이미지 불러오기…", systemImage: "plus")
                                .font(.caption.bold()).foregroundStyle(.black)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(AILabTheme.accentGold, in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 44).padding(.horizontal, 16)
                } else {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(scenes) { scene in
                            let selected = (model.aiLabSelectedSceneID == scene.id)
                            let thumb = AILabCompositor.sceneThumbnail(for: scene)
                            Button {
                                model.aiLabSelectScene(scene.id)
                            } label: {
                                ZStack(alignment: .bottomLeading) {
                                    GeometryReader { geo in
                                        if let thumb {
                                            Image(decorative: thumb, scale: 1)
                                                .resizable().scaledToFill()
                                                .frame(width: geo.size.width, height: geo.size.height)
                                                .clipped()
                                        } else {
                                            Color(red: scene.ambientR, green: scene.ambientG, blue: scene.ambientB)
                                        }
                                    }
                                    LinearGradient(colors: [.clear, .black.opacity(0.18), .black.opacity(0.82)],
                                                   startPoint: .top, endPoint: .bottom)
                                    Text(scene.name)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                        .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
                                        .padding(.horizontal, 7).padding(.bottom, 6)
                                }
                                .frame(height: 118)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(selected ? AILabTheme.accentGold : AILabTheme.border,
                                                lineWidth: selected ? 2.2 : 1))
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                if scene.isCustom {
                                    Button("커스텀 배경 삭제", role: .destructive) {
                                        model.aiLabDeleteCustomScene(scene.id)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
            }

            // Compact local lighting/edge/shadow harmonization sliders when a background is active
            if model.aiLabSelectedScene != nil {
                Divider().background(AILabTheme.border)
                VStack(spacing: 6) {
                    HStack {
                        Text("로컬 조명 · 경계 혼합")
                            .font(.caption2.bold())
                            .foregroundStyle(AILabTheme.textPrimary)
                        Spacer()
                        Button("배경 해제") { model.aiLabSelectScene(nil) }
                            .font(.caption2).foregroundStyle(AILabTheme.textMuted)
                            .buttonStyle(.plain)
                    }
                    miniSlider("조명·색감 조화", value: $model.aiLabHarmonize)
                    miniSlider("경계 부드럽게", value: $model.aiLabEdgeFeather)
                    miniSlider("배경 그림자", value: $model.aiLabShadow)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(AILabTheme.barBg.opacity(0.7))
            }
        }
    }

    // MARK: Tab 1 — 프리셋

    private var presetsTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "photo.on.rectangle")
                    .font(.system(size: 13))
                    .foregroundStyle(AILabTheme.accentGold)
                Text("프리셋")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
            }
            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 10)

            // "+ 프리셋으로 저장" card button (mirrors Evoto AI Lab preset tab)
            Button {
                model.aiLabSaveCurrentAsPreset()
            } label: {
                VStack(spacing: 3) {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.circle")
                            .font(.caption)
                        Text("프리셋으로 저장")
                            .font(.caption.weight(.semibold))
                    }
                    Text("현재 장면을 프리셋으로 저장")
                        .font(.caption2)
                        .foregroundStyle(AILabTheme.textMuted)
                }
                .foregroundStyle(model.aiLabSelectedScene != nil ? AILabTheme.textPrimary : AILabTheme.textMuted)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(AILabTheme.cardBg, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(AILabTheme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(model.aiLabSelectedScene == nil)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)

            if model.aiLabScenePresets.isEmpty {
                Spacer()
                Text("아직 프리셋이 없습니다.\n배경을 적용한 후 상단 버튼을 누르거나\n캔버스를 마우스 오른쪽 버튼으로 클릭해\n첫 번째 프리셋을 저장하세요.")
                    .font(.caption2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(AILabTheme.textMuted)
                    .padding(.horizontal, 20)
                Spacer()
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(model.aiLabScenePresets) { preset in
                            let scene = model.aiLabAllScenes.first(where: { $0.id == preset.sceneID })
                            let thumb = scene.flatMap { AILabCompositor.sceneThumbnail(for: $0) }
                            Button {
                                model.aiLabApplyScenePreset(preset)
                            } label: {
                                ZStack(alignment: .bottomLeading) {
                                    GeometryReader { geo in
                                        if let thumb {
                                            Image(decorative: thumb, scale: 1)
                                                .resizable().scaledToFill()
                                                .frame(width: geo.size.width, height: geo.size.height)
                                                .clipped()
                                        } else {
                                            AILabTheme.cardBg
                                        }
                                    }
                                    LinearGradient(colors: [.clear, .black.opacity(0.84)], startPoint: .center, endPoint: .bottom)
                                    Text(preset.name)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                        .padding(.horizontal, 6).padding(.bottom, 5)
                                }
                                .frame(height: 98)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(AILabTheme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("프리셋 삭제", role: .destructive) {
                                    model.aiLabDeleteScenePreset(preset.id)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }
        }
    }

    private func segPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(active ? .semibold : .medium))
                .foregroundStyle(active ? .white : AILabTheme.textMuted)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(active ? AILabTheme.cardBg : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    private func miniSlider(_ label: String, value: Binding<Double>) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.caption2).foregroundStyle(AILabTheme.textMuted).frame(width: 74, alignment: .leading)
            Slider(value: value, in: 0...100)
                .tint(AILabTheme.accentBlue)
                .onChange(of: value.wrappedValue) { _, _ in model.refreshAILabPreview() }
            Text("\(Int(value.wrappedValue.rounded()))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(AILabTheme.textPrimary)
                .frame(width: 24, alignment: .trailing)
        }
    }
}

// MARK: - Far-Right 2-Icon Rail (AI 배경 혼합 / 프리셋)

private struct AILabRightRail: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 10) {
            railBtn(icon: "checkerboard.rectangle", active: model.aiLabRightTab == 0, help: "AI 배경 혼합") {
                model.aiLabRightTab = 0
            }
            railBtn(icon: "photo.on.rectangle", active: model.aiLabRightTab == 1, help: "프리셋") {
                model.aiLabRightTab = 1
            }
            Spacer()
        }
        .padding(.top, 12)
        .frame(maxHeight: .infinity)
        .background(AILabTheme.railBg)
    }

    private func railBtn(icon: String, active: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(active ? .white : AILabTheme.textMuted)
                .frame(width: 32, height: 32)
                .background(active ? AILabTheme.cardBg : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
#endif
