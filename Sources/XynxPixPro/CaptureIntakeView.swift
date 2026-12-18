import SwiftUI

struct CaptureIntakeButton: View {
    @ObservedObject var studio: CaptureStudio
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Image(systemName: "camera.on.rectangle")
                .font(.system(size: 13, weight: .semibold))
                .overlay(alignment: .topTrailing) {
                    if studio.watchRunning || studio.isReceivingCamera {
                        Circle().fill(.green).frame(width: 6, height: 6).offset(x: 4, y: -3)
                    }
                }
                .frame(width: 28, height: 27)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("촬영 수신 (⇧⌘T)")
        .accessibilityLabel("촬영 수신")
        .accessibilityValue(studio.watchRunning || studio.isReceivingCamera ? "수신 중" : "대기")
    }
}

struct CaptureIntakeView: View {
    @ObservedObject var studio: CaptureStudio
    let projectHashes: Set<String>
    @Environment(\.dismiss) private var dismiss
    @State private var input: CaptureIngress = .usb
    @State private var selectedCamera: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            Picker("수신 방식", selection: $input) {
                Text("USB 테더").tag(CaptureIngress.usb)
                Text("폴더 감시").tag(CaptureIngress.folder)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Group {
                if input == .usb { cameraControls }
                else { folderControls }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 11))
            status
            Divider()
            inbox
        }
        .padding(22)
        .frame(minWidth: 530, idealWidth: 660, maxWidth: 760, minHeight: 510, idealHeight: 580)
        .onAppear { studio.refreshInbox() }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("촬영 수신").font(.title2.weight(.semibold))
                Text("새 원본을 이 Mac에 보관합니다. 출고는 직접 검토하고 승인하세요.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
        }
    }

    private var cameraControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(cameraTitle, systemImage: studio.isReceivingCamera ? "cable.connector" : "camera")
                    .font(.headline)
                Spacer()
                if studio.transferActive {
                    ProgressView().controlSize(.small).accessibilityLabel("카메라 전송 중")
                }
            }
            HStack(spacing: 8) {
                Picker("카메라", selection: $selectedCamera) {
                    Text("선택 안 함").tag(String?.none)
                    ForEach(studio.choices) { Text($0.name).tag(Optional($0.id)) }
                }
                .labelsHidden()
                .disabled(studio.isReceivingCamera || studio.cameraState == .connecting)
                Button("카메라 찾기") { studio.browseUSB() }
                if studio.isReceivingCamera || studio.cameraState == .connecting {
                    Button("연결 끊기") { studio.stopUSB() }
                } else {
                    Button("연결") {
                        if let selectedCamera { studio.connect(selectedCamera) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!studio.choices.contains { $0.id == selectedCamera })
                }
            }
            if case .receiving(let canTakePicture) = studio.cameraState {
                if canTakePicture {
                    Button {
                        studio.shutter()
                    } label: {
                        Label("한 장 촬영", systemImage: "camera.shutter.button")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(studio.transferActive)
                    .accessibilityHint("연결된 카메라의 셔터를 한 번 누릅니다.")
                } else {
                    Text("Mac 셔터 미지원 · 카메라에서 직접 촬영하세요.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text("USB/PTP 연결만 표시합니다. 연결 전 카드 사진은 자동으로 가져오지 않습니다.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var cameraTitle: String {
        switch studio.cameraState {
        case .idle: return studio.choices.isEmpty ? "USB 카메라 없음" : "카메라 연결 대기"
        case .connecting: return "카메라 준비 중"
        case .receiving: return "연결됨 · 새 촬영 수신"
        case .disconnected: return "USB 연결 끊김"
        case .error: return "카메라에 연결하지 못함"
        }
    }

    private var folderControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(studio.folder?.lastPathComponent ?? "선택한 폴더 없음", systemImage: "folder")
                    .font(.headline)
                    .lineLimit(1)
                    .help(studio.folder?.path ?? "")
                Spacer()
                Button("폴더 선택…") { studio.chooseFolder() }.disabled(studio.watchRunning)
            }
            Text("별도 촬영 앱이 저장을 끝낸 파일을 읽습니다. USB 셔터를 제어하지 않습니다.")
                .font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 9) {
                if studio.watchRunning {
                    Button("감시 중지") { studio.stopWatch() }.buttonStyle(.borderedProminent)
                } else {
                    Toggle("기존 사진 포함", isOn: $studio.includeExisting)
                    Spacer()
                    if studio.canResume {
                        Button("새로 감시") { studio.startWatch(resume: false) }
                        Button("이어서 감시") { studio.startWatch(resume: true) }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button("감시 시작") { studio.startWatch(resume: false) }
                            .buttonStyle(.borderedProminent)
                            .disabled(studio.folder == nil)
                    }
                }
            }
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("받은 새 사진을 편집 목록에 추가", isOn: $studio.automaticallyAdd)
                .toggleStyle(.checkbox)
                .accessibilityHint("출고 승인은 별도로 해야 합니다.")
            Text(studio.message)
                .font(.footnote).foregroundStyle(.secondary)
                .textSelection(.enabled)
            if let issue = studio.issue ?? (input == .usb ? studio.cameraIssue ?? cameraIssue : nil) {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.orange)
                    .accessibilityLabel("확인 필요: " + issue)
            }
        }
    }

    private var cameraIssue: String? {
        if case .error(let message) = studio.cameraState { return message }
        return nil
    }

    private var inbox: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("수신함").font(.headline)
                Text("\(studio.arrivals.count)장").foregroundStyle(.secondary)
                    .font(.subheadline.monospacedDigit())
                Spacer()
                Button("새로 고침") { studio.refreshInbox() }
            }
            if studio.arrivals.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("수신한 사진이 없습니다", systemImage: "tray")
                        .font(.subheadline.weight(.medium))
                    Text("촬영하거나 감시 폴더에 새 사진을 저장하면 여기에 표시됩니다.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 106, alignment: .leading)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(studio.arrivals) { arrival in
                            HStack(spacing: 10) {
                                Text(String(format: "%04d", arrival.sequence))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(arrival.originalName).lineLimit(1)
                                        .help(arrival.originalName)
                                    Text("\(arrival.ingress.title) · \(arrival.receivedAt.formatted(date: .omitted, time: .shortened)) · \(ByteCountFormatter.string(fromByteCount: arrival.bytes, countStyle: .file))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if projectHashes.contains(arrival.sha256) {
                                    Label("편집 목록에 있음", systemImage: "checkmark.circle")
                                        .font(.caption).foregroundStyle(.secondary)
                                } else if studio.importing.contains(arrival.id) {
                                    ProgressView().controlSize(.small).accessibilityLabel("편집 목록에 추가 중")
                                } else {
                                    Button("편집 목록에 추가") { studio.addToEdit(arrival) }
                                }
                            }
                            .padding(.vertical, 8)
                            Divider()
                        }
                    }
                }
                .frame(minHeight: 116, idealHeight: 208, maxHeight: 258)
            }
        }
    }
}

private extension CaptureStudio {
    var isReceivingCamera: Bool {
        if case .receiving = cameraState { return true }
        return false
    }
}
