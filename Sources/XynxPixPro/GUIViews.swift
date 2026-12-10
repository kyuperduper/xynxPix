// SwiftUI views for the macOS front-end: preview pane on the left, grouped
// web-UI sliders on the right. Slider labels/ranges mirror MetalUniforms:
// tone channels run -100..100, effect/retouch channels 0..100.

#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HSplitView {
            PreviewPane()
                .frame(minWidth: 460)
            ControlsPane()
                .frame(width: 320)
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
            Toggle(isOn: model.original) { Label("원본", systemImage: "eye") }
                .disabled(model.sourceImage == nil)
            Button { model.reset() } label: { Label("초기화", systemImage: "arrow.counterclockwise") }
                .disabled(model.sourceImage == nil)
        }
    }
}

// MARK: - Preview

struct PreviewPane: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor)
            if let img = model.preview ?? model.sourceImage {
                Image(decorative: img, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(16)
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
}

// MARK: - Controls

struct ControlsPane: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                DetectionStatus()

                GroupBox("톤") {
                    VStack(spacing: 6) {
                        ForEach(ParamGroups.tone, id: \.key) { d in
                            SliderRow(label: d.label, value: model.grade(d.key), range: -100...100)
                        }
                    }.padding(.vertical, 4)
                }
                GroupBox("효과") {
                    VStack(spacing: 6) {
                        ForEach(ParamGroups.effect, id: \.key) { d in
                            SliderRow(label: d.label, value: model.grade(d.key), range: 0...100)
                        }
                    }.padding(.vertical, 4)
                }
                GroupBox("배경 · 조명") {
                    VStack(spacing: 6) {
                        if !model.hasSegmentation && model.sourceImage != nil {
                            Text("인물 분리가 없어 배경 효과는 전체에 적용됩니다.")
                                .font(.caption2).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ForEach(ParamGroups.background, id: \.key) { d in
                            SliderRow(label: d.label, value: model.grade(d.key), range: 0...100)
                        }
                        HStack {
                            Text("조명 방향").frame(width: 84, alignment: .leading).font(.caption)
                            Picker("", selection: model.grade("studioDir")) {
                                Text("정면").tag(0.0); Text("좌").tag(1.0); Text("우").tag(2.0)
                            }.labelsHidden().pickerStyle(.segmented)
                        }
                    }.padding(.vertical, 4)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(isOn: model.faceOn) {
                            Text("얼굴 보정 (자동 검출)").font(.callout.bold())
                        }
                        if model.faceRetouchOn {
                            if model.faceCount == 0 {
                                Text("얼굴이 검출되지 않았습니다.")
                                    .font(.caption2).foregroundStyle(.orange)
                            } else {
                                Text("검출된 \(model.faceCount)개 중 가장 큰 얼굴에 적용됩니다.")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            VStack(spacing: 6) {
                                ForEach(ParamGroups.retouch, id: \.key) { d in
                                    SliderRow(label: d.label, value: model.retouch(d.key), range: 0...100)
                                }
                            }
                            Text("형태").font(.caption.bold()).foregroundStyle(.secondary).padding(.top, 2)
                            VStack(spacing: 6) {
                                ForEach(ParamGroups.warp, id: \.key) { d in
                                    SliderRow(label: d.label, value: model.warp(d.key), range: 0...100)
                                }
                            }
                        }
                    }.padding(.vertical, 4)
                }

                SliderRow(label: "비교 분할", value: model.splitBinding, range: 0...100)
            }
            .padding(16)
        }
    }
}

/// Face / background detection chips for the loaded photo.
private struct DetectionStatus: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if model.sourceImage != nil {
            HStack(spacing: 8) {
                chip("얼굴 \(model.faceCount)", model.faceCount > 0 ? .green : .secondary)
                chip(model.hasSegmentation ? "배경 분리 ✓" : "배경 분리 —",
                     model.hasSegmentation ? .green : .secondary)
                Spacer()
            }
        }
    }
    private func chip(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2.bold()).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
    }
}

// MARK: - Reusable rows

struct SliderRow: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double> = -100...100

    var body: some View {
        HStack(spacing: 8) {
            Text(label).frame(width: 84, alignment: .leading).font(.caption)
            Slider(value: $value, in: range)
            Text("\(Int(value.rounded()))")
                .frame(width: 32, alignment: .trailing)
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Parameter catalog (key → Korean label), ranges applied by the caller.

enum ParamGroups {
    struct Desc { let key: String; let label: String }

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
        .init(key: "vignette", label: "비네팅"),
        .init(key: "grain", label: "그레인"),
    ]
    static let background: [Desc] = [
        .init(key: "bgBlur", label: "배경 흐림"),
        .init(key: "bgDim", label: "배경 어둡게"),
        .init(key: "bgClean", label: "배경 정리"),
        .init(key: "studioLight", label: "스튜디오광"),
        .init(key: "clothesSmooth", label: "의상 보정"),
    ]
    static let retouch: [Desc] = [
        .init(key: "skinSmooth", label: "피부결"),
        .init(key: "blemishRemove", label: "잡티 제거"),
        .init(key: "redness", label: "붉은기"),
        .init(key: "darkCircles", label: "다크서클"),
        .init(key: "eyeBrighten", label: "눈 밝기"),
        .init(key: "teethWhite", label: "치아 미백"),
        .init(key: "nasolabial", label: "팔자주름"),
        .init(key: "lipMakeup", label: "립 메이크업"),
        .init(key: "blush", label: "블러셔"),
        .init(key: "eyeMakeup", label: "아이 메이크업"),
    ]
    static let warp: [Desc] = [
        .init(key: "jawline", label: "턱선"),
        .init(key: "eyeSize", label: "눈 크기"),
        .init(key: "smile", label: "미소"),
    ]
}
#endif
