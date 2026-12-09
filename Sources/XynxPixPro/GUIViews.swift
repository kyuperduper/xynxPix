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
            Toggle(isOn: Binding(
                get: { model.showOriginal },
                set: { model.showOriginal = $0; model.scheduleRender() })
            ) { Label("원본", systemImage: "eye") }
            Button { model.reset() } label: { Label("초기화", systemImage: "arrow.counterclockwise") }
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
            VStack(alignment: .leading, spacing: 18) {
                Section_(title: "톤") {
                    ForEach(ParamGroups.tone, id: \.key) { d in
                        SliderRow(label: d.label, value: model.grade(d.key), range: -100...100)
                    }
                }
                Section_(title: "효과") {
                    ForEach(ParamGroups.effect, id: \.key) { d in
                        SliderRow(label: d.label, value: model.grade(d.key), range: 0...100)
                    }
                }
                Section_(title: "배경 · 조명") {
                    ForEach(ParamGroups.background, id: \.key) { d in
                        SliderRow(label: d.label, value: model.grade(d.key), range: 0...100)
                    }
                    HStack {
                        Text("조명 방향").frame(width: 84, alignment: .leading).font(.caption)
                        Picker("", selection: model.grade("studioDir")) {
                            Text("정면").tag(0.0); Text("좌").tag(1.0); Text("우").tag(2.0)
                        }.labelsHidden().pickerStyle(.segmented)
                    }
                }
                Divider()
                Toggle(isOn: Binding(
                    get: { model.useFace },
                    set: { model.useFace = $0; model.scheduleRender() })
                ) {
                    Text("얼굴 리터치 (데모 얼굴)").font(.callout.bold())
                }
                if model.useFace {
                    Text("합성 얼굴로 마스크·리터치 경로를 적용합니다. 실제 검출(MediaPipe/Vision)은 다음 단계입니다.")
                        .font(.caption2).foregroundStyle(.secondary)
                    Section_(title: "피부 · 눈 · 입") {
                        ForEach(ParamGroups.retouch, id: \.key) { d in
                            SliderRow(label: d.label, value: model.retouch(d.key), range: 0...100)
                        }
                    }
                    Section_(title: "형태") {
                        ForEach(ParamGroups.warp, id: \.key) { d in
                            SliderRow(label: d.label, value: model.warp(d.key), range: 0...100)
                        }
                    }
                }
                Divider()
                SliderRow(label: "비교 분할", value: Binding(
                    get: { model.split },
                    set: { model.split = $0; model.scheduleRender() }), range: 0...100)
            }
            .padding(16)
        }
    }
}

// MARK: - Reusable rows

private struct Section_<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.bold()).foregroundStyle(.secondary)
            content
        }
    }
}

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
