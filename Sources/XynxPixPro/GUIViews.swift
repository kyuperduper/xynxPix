// SwiftUI views for XynxPixPro macOS studio UI:
//   - Left preview pane with click-to-heal PyramidInpainter spot markers
//   - Right 5-tab studio panel (피부·잡티, 눈·입·형태, 메이크업·윤곽, 헤어·바디, 배경·톤)
//   - Multi-face selector chips (up to 6 detected people)

#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
import SwiftUI

enum ControlTab: String, CaseIterable, Identifiable {
    case skin = "피부"
    case features = "눈·입"
    case makeup = "메이크업"
    case hairBody = "헤어·바디"
    case sceneTone = "배경·톤"
    var id: String { rawValue }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var activeTab: ControlTab = .skin

    var body: some View {
        HSplitView {
            PreviewPane()
                .frame(minWidth: 500)
            ControlsPane(activeTab: $activeTab)
                .frame(width: 350)
        }
        .toolbar { toolbarContent }
        .navigationTitle("XynxPix Pro")
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            Button { model.openImage() } label: { Label("열기", systemImage: "photo.on.rectangle") }
            Button { model.export() } label: { Label("내보내기", systemImage: "square.and.arrow.down") }
                .disabled(model.sourceImage == nil || !model.isReady)
            Divider()
            Button { model.undo() } label: { Label("실행 취소", systemImage: "arrow.uturn.backward") }
                .disabled(!model.canUndo)
            Button { model.redo() } label: { Label("다시 실행", systemImage: "arrow.uturn.forward") }
                .disabled(!model.canRedo)
            Divider()
            Toggle(isOn: $model.healMode) { Label("스팟 힐링", systemImage: "bandage") }
                .disabled(model.sourceImage == nil)
            Toggle(isOn: model.original) { Label("원본", systemImage: "eye") }
                .disabled(model.sourceImage == nil)
            Button { model.reset() } label: { Label("초기화", systemImage: "arrow.counterclockwise") }
                .disabled(model.sourceImage == nil)
        }
    }
}

// MARK: - Preview (with click-to-heal overlay)

struct PreviewPane: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor)
            if let img = model.preview ?? model.sourceImage {
                GeometryReader { geo in
                    let fitted = fitRect(imgW: CGFloat(img.width), imgH: CGFloat(img.height),
                                         in: geo.size, inset: 16)
                    ZStack(alignment: .topLeading) {
                        Image(decorative: img, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: fitted.width, height: fitted.height)
                            .position(x: fitted.midX, y: fitted.midY)

                        if model.healMode {
                            // Draw translucent target rings for placed spots
                            ForEach(Array(model.healSpots.enumerated()), id: \.offset) { _, s in
                                let r = CGFloat(s.radius) * max(fitted.width, fitted.height)
                                Circle()
                                    .stroke(Color.accentColor.opacity(0.85), lineWidth: 1.5)
                                    .background(Circle().fill(Color.accentColor.opacity(0.16)))
                                    .frame(width: max(8, r * 2), height: max(8, r * 2))
                                    .position(x: fitted.minX + CGFloat(s.x) * fitted.width,
                                              y: fitted.minY + CGFloat(s.y) * fitted.height)
                            }
                            Color.clear
                                .contentShape(Rectangle())
                                .frame(width: fitted.width, height: fitted.height)
                                .position(x: fitted.midX, y: fitted.midY)
                                .gesture(DragGesture(minimumDistance: 0).onEnded { val in
                                    let nx = Double((val.location.x - fitted.minX) / max(1, fitted.width))
                                    let ny = Double((val.location.y - fitted.minY) / max(1, fitted.height))
                                    if nx >= 0 && nx <= 1 && ny >= 0 && ny <= 1 {
                                        model.addHealSpot(nx: nx, ny: ny)
                                    }
                                })
                        }
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "photo").font(.system(size: 52)).foregroundStyle(.tertiary)
                    Text("이미지를 열어 시작하세요").foregroundStyle(.secondary)
                }
            }

            VStack {
                HStack {
                    if model.isRendering {
                        ProgressView().controlSize(.small)
                    }
                    if model.healMode {
                        Text("스팟 힐링 모드: 사진의 잡티를 클릭해 피라미드 복원")
                            .font(.caption2.bold())
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.22), in: Capsule())
                    }
                    Spacer()
                }
                Spacer()
                HStack {
                    Text(model.status)
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                    Spacer()
                }
            }
            .padding(14)
        }
    }

    private func fitRect(imgW: CGFloat, imgH: CGFloat, in container: CGSize, inset: CGFloat) -> CGRect {
        let availW = max(1, container.width - inset * 2)
        let availH = max(1, container.height - inset * 2)
        let scale = min(availW / max(1, imgW), availH / max(1, imgH))
        let w = imgW * scale, h = imgH * scale
        return CGRect(x: (container.width - w) * 0.5, y: (container.height - h) * 0.5, width: w, height: h)
    }
}

// MARK: - Controls (5-tab studio panel)

struct ControlsPane: View {
    @EnvironmentObject var model: AppModel
    @Binding var activeTab: ControlTab

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                DetectionStatus()
                if model.faceCount > 1 {
                    FaceSelectorBar()
                }
                Picker("", selection: $activeTab) {
                    ForEach(ControlTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch activeTab {
                    case .skin:      skinTab
                    case .features:  featuresTab
                    case .makeup:    makeupTab
                    case .hairBody:  hairBodyTab
                    case .sceneTone: sceneToneTab
                    }

                    GroupBox("비교") {
                        SliderRow(label: "비교 분할", value: model.splitBinding, range: 0...100,
                                  onEnd: { model.commitHistoryCheckpoint() })
                            .padding(.vertical, 2)
                    }
                }
                .padding(14)
            }
        }
    }

    // MARK: Tab 1 — 피부 · 잡티 · 피라미드 복원

    private var skinTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: model.faceOn) {
                        Text("얼굴 보정 활성").font(.callout.bold())
                    }
                    if model.faceRetouchOn {
                        if model.faceCount == 0 && model.sourceImage != nil {
                            Text("얼굴이 검출되지 않았습니다.")
                                .font(.caption2).foregroundStyle(.orange)
                        }
                        ForEach(ParamGroups.skin, id: \.key) { d in
                            SliderRow(label: d.label, value: model.retouch(d.key), range: 0...100,
                                      onEnd: { model.commitHistoryCheckpoint() })
                        }
                    }
                }.padding(.vertical, 4)
            }

            GroupBox("피라미드 잡티 복원 (PatchMatch)") {
                VStack(alignment: .leading, spacing: 6) {
                    SliderRow(label: "자동 피라미드", value: model.pyramidBlemishBinding, range: 0...100,
                              onEnd: { model.commitHistoryCheckpoint() })
                    Toggle("수동 스팟 클릭 모드", isOn: $model.healMode)
                        .font(.caption)
                    HStack(spacing: 8) {
                        Text("브러시 크기").frame(width: 84, alignment: .leading).font(.caption)
                        Slider(value: $model.healRadius, in: 0.006...0.045)
                        Text("\(Int((model.healRadius * 1000).rounded()))")
                            .frame(width: 32, alignment: .trailing)
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        Text("스팟 \(model.healSpots.count)개").font(.caption2).foregroundStyle(.secondary)
                        Spacer()
                        Button("마지막 취소") { model.undoLastSpot() }
                            .controlSize(.small).disabled(model.healSpots.isEmpty)
                        Button("전체 삭제") { model.clearSpots() }
                            .controlSize(.small).disabled(model.healSpots.isEmpty)
                    }
                }.padding(.vertical, 4)
            }

            GroupBox("주름 · 다크서클 · 목주름") {
                VStack(spacing: 6) {
                    ForEach(ParamGroups.wrinkles, id: \.key) { d in
                        SliderRow(label: d.label, value: model.retouch(d.key), range: 0...100,
                                  onEnd: { model.commitHistoryCheckpoint() })
                    }
                }.padding(.vertical, 4)
            }
        }
    }

    // MARK: Tab 2 — 눈 · 입 · 치아 · 형태

    private var featuresTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox("눈 · 공막 · 홍채 · 치아") {
                VStack(spacing: 6) {
                    ForEach(ParamGroups.eyesTeeth, id: \.key) { d in
                        SliderRow(label: d.label, value: model.retouch(d.key), range: 0...100,
                                  onEnd: { model.commitHistoryCheckpoint() })
                    }
                }.padding(.vertical, 4)
            }
            GroupBox("얼굴형 워프") {
                VStack(spacing: 6) {
                    ForEach(ParamGroups.warp, id: \.key) { d in
                        SliderRow(label: d.label, value: model.warp(d.key),
                                  range: d.signed ? -100...100 : 0...100,
                                  onEnd: { model.commitHistoryCheckpoint() })
                    }
                }.padding(.vertical, 4)
            }
        }
    }

    // MARK: Tab 3 — 메이크업 · 3D 입체 윤곽 (LayerBlend 5모드)

    private var makeupTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox("메이크업 · 블렌드 모드") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("블렌드").frame(width: 84, alignment: .leading).font(.caption)
                        Picker("", selection: model.retouch("makeupBlendMode")) {
                            Text("자동").tag(0.0)
                            Text("Normal").tag(1.0)
                            Text("Multiply").tag(2.0)
                            Text("Screen").tag(3.0)
                            Text("Darken").tag(4.0)
                            Text("Lighten").tag(5.0)
                        }.labelsHidden()
                    }
                    HStack {
                        Text("립 컬러").frame(width: 84, alignment: .leading).font(.caption)
                        Picker("", selection: model.retouch("lipColor")) {
                            Text("로즈").tag(0.0); Text("코랄").tag(1.0); Text("레드").tag(2.0)
                            Text("베리").tag(3.0); Text("누드").tag(4.0); Text("플럼").tag(5.0)
                        }.labelsHidden()
                    }
                    SliderRow(label: "립 메이크업", value: model.retouch("lipMakeup"), range: 0...100,
                              onEnd: { model.commitHistoryCheckpoint() })
                    HStack {
                        Text("블러셔 톤").frame(width: 84, alignment: .leading).font(.caption)
                        Picker("", selection: model.retouch("blushTone")) {
                            Text("피치").tag(0.0); Text("로즈").tag(1.0)
                            Text("핑크").tag(2.0); Text("애프리콧").tag(3.0)
                        }.labelsHidden()
                    }
                    SliderRow(label: "블러셔", value: model.retouch("blush"), range: 0...100,
                              onEnd: { model.commitHistoryCheckpoint() })
                    SliderRow(label: "아이 섀도우", value: model.retouch("eyeMakeup"), range: 0...100,
                              onEnd: { model.commitHistoryCheckpoint() })
                    SliderRow(label: "속눈썹 라인", value: model.retouch("lashLine"), range: 0...100,
                              onEnd: { model.commitHistoryCheckpoint() })
                }.padding(.vertical, 4)
            }

            GroupBox("3D 입체 윤곽 (FaceStereo)") {
                VStack(spacing: 6) {
                    SliderRow(label: "입체 음영", value: model.retouch("faceStereo"), range: 0...100,
                              onEnd: { model.commitHistoryCheckpoint() })
                }.padding(.vertical, 4)
            }
        }
    }

    // MARK: Tab 4 — 헤어 · 손/바디 피부 · 의상

    private var hairBodyTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox("헤어 (잔머리 · 윤기 · 가르마)") {
                VStack(spacing: 6) {
                    SliderRow(label: "잔머리 정리", value: model.retouch("strayHair"), range: 0...100,
                              onEnd: { model.commitHistoryCheckpoint() })
                    SliderRow(label: "모발 윤기", value: model.retouch("hairGloss"), range: 0...100,
                              onEnd: { model.commitHistoryCheckpoint() })
                    SliderRow(label: "가르마 보정", value: model.retouch("hairSeam"), range: 0...100,
                              onEnd: { model.commitHistoryCheckpoint() })
                }.padding(.vertical, 4)
            }

            GroupBox("손 · 바디 피부 · 의상") {
                VStack(spacing: 6) {
                    if !model.hasBodySkin && model.sourceImage != nil {
                        Text("바디 피부 마스크가 없으면 효과가 제한됩니다.")
                            .font(.caption2).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    SliderRow(label: "손·바디 피부", value: model.grade("bodySkinSmooth"), range: 0...100,
                              onEnd: { model.commitHistoryCheckpoint() })
                    SliderRow(label: "의상 주름", value: model.grade("clothesSmooth"), range: 0...100,
                              onEnd: { model.commitHistoryCheckpoint() })
                }.padding(.vertical, 4)
            }
        }
    }

    // MARK: Tab 5 — 배경 · 렌즈 보케 · 조명 · 글로우 · 색감

    private var sceneToneTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox("배경 · 커널 보케 · 스튜디오광") {
                VStack(spacing: 6) {
                    if !model.hasSegmentation && model.sourceImage != nil {
                        Text("인물 분리가 없어 배경 효과는 전체에 적용됩니다.")
                            .font(.caption2).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(ParamGroups.background, id: \.key) { d in
                        SliderRow(label: d.label, value: model.grade(d.key), range: 0...100,
                                  onEnd: { model.commitHistoryCheckpoint() })
                    }
                    HStack {
                        Text("조명 방향").frame(width: 84, alignment: .leading).font(.caption)
                        Picker("", selection: model.grade("studioDir")) {
                            Text("정면").tag(0.0); Text("좌").tag(1.0); Text("우").tag(2.0)
                        }.labelsHidden().pickerStyle(.segmented)
                    }
                    HStack {
                        Text("조명 블렌드").frame(width: 84, alignment: .leading).font(.caption)
                        Picker("", selection: model.grade("studioBlendMode")) {
                            Text("Screen").tag(0.0); Text("Normal").tag(1.0); Text("Lighten").tag(3.0)
                        }.labelsHidden().pickerStyle(.segmented)
                    }
                }.padding(.vertical, 4)
            }

            GroupBox("톤 · 색감") {
                VStack(spacing: 6) {
                    ForEach(ParamGroups.tone, id: \.key) { d in
                        SliderRow(label: d.label, value: model.grade(d.key), range: -100...100,
                                  onEnd: { model.commitHistoryCheckpoint() })
                    }
                }.padding(.vertical, 4)
            }

            GroupBox("효과 (글로우 · 비네팅 · 그레인)") {
                VStack(spacing: 6) {
                    ForEach(ParamGroups.effect, id: \.key) { d in
                        SliderRow(label: d.label, value: model.grade(d.key), range: 0...100,
                                  onEnd: { model.commitHistoryCheckpoint() })
                    }
                }.padding(.vertical, 4)
            }
        }
    }
}

// MARK: - Status chips & Multi-face bar

private struct DetectionStatus: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if model.sourceImage != nil {
            HStack(spacing: 6) {
                chip("얼굴 \(model.faceCount)", model.faceCount > 0 ? .green : .secondary)
                chip(model.hasSegmentation ? "매트 ✓" : "매트 —", model.hasSegmentation ? .green : .secondary)
                if model.hasFaceParsing {
                    chip("Parsing ✓", .blue)
                }
                if model.hasBodySkin {
                    chip("BodySkin", .teal)
                }
                Spacer()
            }
        }
    }
    private func chip(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2.bold()).foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
    }
}

private struct FaceSelectorBar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(0..<min(model.faceCount, 6), id: \.self) { i in
                    Button("인물 \(i + 1)") { model.selectedFaceIndex = i }
                        .buttonStyle(.borderedProminent)
                        .tint(model.selectedFaceIndex == i ? .accentColor : .secondary.opacity(0.3))
                        .controlSize(.small)
                }
            }
        }
    }
}

// MARK: - Reusable SliderRow

struct SliderRow: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double> = -100...100
    var onEnd: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Text(label).frame(width: 84, alignment: .leading).font(.caption)
            Slider(value: $value, in: range, onEditingChanged: { editing in
                if !editing { onEnd?() }
            })
            Text("\(Int(value.rounded()))")
                .frame(width: 32, alignment: .trailing)
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Parameter catalog

enum ParamGroups {
    struct Desc { let key: String; let label: String; var signed: Bool = false }

    static let skin: [Desc] = [
        .init(key: "skinSmooth", label: "피부결 (주파수)"),
        .init(key: "skinTexture", label: "질감 유지"),
        .init(key: "foggySmooth", label: "보송 질감"),
        .init(key: "skinTone", label: "톤 균일화"),
        .init(key: "skinDB", label: "음영 균일(DB)"),
        .init(key: "greaseRemove", label: "유분기 억제"),
        .init(key: "blemishRemove", label: "잡티 완화"),
        .init(key: "redness", label: "홍조 완화"),
    ]
    static let wrinkles: [Desc] = [
        .init(key: "nasolabial", label: "팔자주름"),
        .init(key: "eyeWrinkles", label: "눈가 주름"),
        .init(key: "neckWrinkles", label: "목주름"),
        .init(key: "neckRefine", label: "목주름 정밀"),
        .init(key: "darkCircles", label: "다크서클"),
        .init(key: "doubleChin", label: "이중턱 음영"),
    ]
    static let eyesTeeth: [Desc] = [
        .init(key: "eyeBrighten", label: "눈 밝기"),
        .init(key: "eyeClarity", label: "눈 선명도"),
        .init(key: "eyeWhiten", label: "공막 미백"),
        .init(key: "irisEnhance", label: "홍채 강조"),
        .init(key: "teethWhite", label: "치아 미백"),
        .init(key: "teethRefine", label: "치간 틈 보정"),
        .init(key: "glassesGlare", label: "안경 반사"),
    ]
    static let warp: [Desc] = [
        .init(key: "jawline", label: "턱선 V라인"),
        .init(key: "faceWidth", label: "얼굴 폭", signed: true),
        .init(key: "eyeSize", label: "눈 크기", signed: true),
        .init(key: "noseWidth", label: "코 폭", signed: true),
        .init(key: "smile", label: "미소"),
        .init(key: "forehead", label: "이마 비율", signed: true),
    ]
    static let background: [Desc] = [
        .init(key: "lensBlur", label: "렌즈 보케"),
        .init(key: "bgBlur", label: "배경 흐림"),
        .init(key: "bgDim", label: "배경 어둡게"),
        .init(key: "bgClean", label: "배경 정리"),
        .init(key: "studioLight", label: "스튜디오광"),
    ]
    static let tone: [Desc] = [
        .init(key: "exposure", label: "노출"),
        .init(key: "contrast", label: "대비"),
        .init(key: "highlights", label: "하이라이트"),
        .init(key: "shadows", label: "섀도우"),
        .init(key: "temperature", label: "색온도"),
        .init(key: "tint", label: "틴트"),
        .init(key: "saturation", label: "채도"),
        .init(key: "clarity", label: "선명도"),
    ]
    static let effect: [Desc] = [
        .init(key: "glow", label: "하이라이트 글로우"),
        .init(key: "vignette", label: "비네팅"),
        .init(key: "grain", label: "필름 그레인"),
    ]
}
#endif
