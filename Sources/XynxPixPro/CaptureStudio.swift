import AppKit
import SwiftUI

/// Source controls and incoming originals are separate from edit/approval state.
@MainActor
final class CaptureStudio: ObservableObject {
    @Published private(set) var arrivals: [CaptureArrival] = []
    @Published private(set) var choices: [CaptureCameraChoice] = []
    @Published private(set) var cameraState: CaptureCameraState = .idle
    @Published private(set) var transferActive = false
    @Published private(set) var watchRunning = false
    @Published private(set) var canResume = false
    @Published private(set) var folder: URL?
    @Published private(set) var message = "새 사진을 로컬 수신함에 보관합니다."
    @Published private(set) var cameraIssue: String?
    @Published private(set) var issue: String?
    @Published private(set) var importing = Set<UUID>()
    @Published var automaticallyAdd = true
    @Published var includeExisting = false

    let inbox: CaptureInbox
    let camera: any CaptureCameraSource
    private var watchTask: Task<Void, Never>?
    private var watchGeneration = UUID()
    private var cameraTasks: [UUID: Task<Void, Never>] = [:]
    private var importTasks: [UUID: Task<Void, Never>] = [:]
    private var watchResume: CaptureInbox.WatchResume?
    private var watchIssue: URL?
    private var importAction: ((URL, String) async throws -> Void)?

    init(inbox: CaptureInbox = CaptureInbox(), camera: (any CaptureCameraSource)? = nil) {
        self.inbox = inbox
        self.camera = camera ?? USBCaptureCamera(inbox: inbox)
        self.camera.onChoices = { [weak self] in self?.choices = $0 }
        self.camera.onState = { [weak self] state in
            self?.cameraState = state
            if case .disconnected = state {
                self?.cameraIssue = "USB가 끊겼습니다. 다시 연결한 뒤 카메라를 선택하세요. 연결이 없던 동안 찍은 사진은 카드에서 가져오세요."
            }
        }
        self.camera.onTransfer = { [weak self] in self?.transferActive = $0 }
        self.camera.onFile = { [weak self] file in self?.receiveCameraFile(file) }
        self.camera.onIssue = { [weak self] in self?.cameraIssue = $0 }
    }

    func bindImport(_ action: @escaping (URL, String) async throws -> Void) { importAction = action }

    func refreshInbox() {
        Task {
            do {
                arrivals = try await inbox.list()
                watchResume = try await inbox.savedWatch()
                if folder == nil, let watchResume {
                    folder = URL(fileURLWithPath: watchResume.path, isDirectory: true)
                }
                updateResume()
            } catch { issue = error.localizedDescription }
        }
    }

    func browseUSB() {
        if (Bundle.main.object(forInfoDictionaryKey: "XynxPixUSBPackage") as? Bool) == false {
            cameraIssue = "이 로컬 빌드는 폴더 감시만 지원합니다. USB 테더는 Hardened Runtime으로 서명된 앱에서 사용할 수 있습니다."
            return
        }
        camera.browse()
    }
    func connect(_ id: String) {
        cameraIssue = nil
        camera.connect(id)
    }
    func stopUSB() {
        camera.disconnect()
        for task in cameraTasks.values { task.cancel() }
        message = "USB 수신을 중지했습니다. 이미 보관된 사진은 유지됩니다."
    }
    func shutter() { camera.shutter() }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.message = "촬영 프로그램이 완성한 사진을 저장할 로컬 폴더를 선택하세요."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "선택"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.selectFolder(url)
        }
    }

    func selectFolder(_ url: URL) {
        guard !watchRunning else { return }
        folder = url.standardizedFileURL.resolvingSymlinksInPath()
        issue = nil
        updateResume()
    }

    private func updateResume() { canResume = folder?.path == watchResume?.path && watchResume != nil }

    func startWatch(resume: Bool) {
        guard let folder, !watchRunning else { return }
        guard !resume || (canResume && watchResume != nil) else { return }
        let include = includeExisting
        let previous = watchResume
        let token = UUID()
        watchGeneration = token
        watchRunning = true
        watchIssue = nil
        issue = nil
        message = "폴더를 확인하는 중"
        watchTask = Task { [weak self] in
            guard let self else { return }
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() } }
            do {
                let initial = try await inbox.scan(folder)
                let exclusions: [String: CaptureFileStamp]
                if resume, let previous, previous.path == folder.path {
                    exclusions = previous.initialExclusions
                } else {
                    exclusions = include ? [:] : Dictionary(uniqueKeysWithValues: initial.map {
                        ($0.url.lastPathComponent, $0.stamp)
                    })
                }
                try Task.checkCancellation()
                let state = CaptureInbox.WatchResume(path: folder.path, initialExclusions: exclusions)
                try await inbox.saveWatch(state)
                try Task.checkCancellation()
                guard watchGeneration == token else { return }
                watchResume = state
                updateResume()
                message = "폴더 감시 중 · 완료된 사진만 수신"
                var gate = CaptureWatchGate()
                while !Task.isCancelled {
                    let available = try await inbox.scan(folder).filter { exclusions[$0.url.lastPathComponent] != $0.stamp }
                    let candidates = gate.settled(available, now: ProcessInfo.processInfo.systemUptime)
                    for entry in candidates.prefix(32) {
                        try Task.checkCancellation()
                        do {
                            let receipt = try await inbox.receive(entry.url, originalName: entry.url.lastPathComponent,
                                                                  ingress: .folder, expected: entry.stamp)
                            gate.finish(entry)
                            try Task.checkCancellation()
                            if watchIssue == entry.url { watchIssue = nil; issue = nil }
                            handle(receipt)
                        } catch CaptureIntakeError.unstable {
                            // A writer was still active. A new stamp must settle first.
                            continue
                        } catch CaptureIntakeError.busy {
                            // Another instance is committing. Retry without discarding this file.
                            break
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            gate.finish(entry)
                            watchIssue = entry.url
                            issue = "\(entry.url.lastPathComponent): \(error.localizedDescription)"
                        }
                    }
                    try await Task.sleep(for: .milliseconds(550))
                }
            } catch is CancellationError {
                // If cancellation occurred after an atomic commit, the file
                // remains visible and can still be added from the inbox.
            } catch {
                if self.watchGeneration == token {
                    self.issue = "폴더 감시 중지 · \(error.localizedDescription)"
                }
            }
            if self.watchGeneration == token { self.watchRunning = false }
        }
    }

    func stopWatch() {
        watchTask?.cancel()
        watchGeneration = UUID()
        watchRunning = false
        message = "폴더 감시를 멈췄습니다. ‘이어서 감시’로 새 사진을 다시 확인할 수 있습니다."
        refreshInbox()
    }

    func addToEdit(_ arrival: CaptureArrival) {
        guard let importAction, importing.insert(arrival.id).inserted else { return }
        let id = arrival.id
        importTasks[id] = Task { [weak self] in
            guard let self else { return }
            defer { importing.remove(id); importTasks[id] = nil }
            do {
                let source = try await inbox.original(for: arrival)
                try Task.checkCancellation()
                try await importAction(source, arrival.sha256)
                message = "편집 목록에 있음 · \(arrival.originalName)"
            } catch {
                issue = "수신 원본은 보관됨 · 편집 목록 추가 실패: \(error.localizedDescription)"
            }
        }
    }

    private func receiveCameraFile(_ file: CaptureCameraFile) {
        guard case .receiving = cameraState else {
            try? FileManager.default.removeItem(at: file.stagingDirectory)
            return
        }
        let taskID = UUID()
        cameraTasks[taskID] = Task { [weak self] in
            defer {
                self?.cameraTasks[taskID] = nil
                try? FileManager.default.removeItem(at: file.stagingDirectory)
            }
            guard let self else { return }
            do {
                let receipt = try await inbox.receive(file.url, originalName: file.originalName, ingress: .usb,
                                                      expectedBytes: file.bytes, capturedAt: file.capturedAt)
                try Task.checkCancellation()
                handle(receipt)
            } catch is CancellationError {
                refreshInbox()
            } catch {
                cameraIssue = "USB 원본 수신 실패 · \(error.localizedDescription)"
            }
        }
    }

    private func handle(_ receipt: CaptureInbox.Receipt) {
        switch receipt {
        case .added(let arrival):
            if !arrivals.contains(where: { $0.id == arrival.id }) { arrivals.insert(arrival, at: 0) }
            message = "원본 보관 · \(arrival.originalName)"
            if automaticallyAdd { addToEdit(arrival) }
        case .duplicate(let arrival):
            if !arrivals.contains(where: { $0.id == arrival.id }) { arrivals.insert(arrival, at: 0) }
            message = "동일 파일은 한 번만 보관 · \(arrival.originalName)"
        }
    }
}
