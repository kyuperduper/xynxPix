import Foundation
@preconcurrency import ImageCaptureCore

struct CaptureCameraChoice: Identifiable, Equatable {
    let id: String
    let name: String
}

struct CaptureCameraFile {
    let url: URL
    let originalName: String
    let bytes: Int64
    let capturedAt: Date?
    let stagingDirectory: URL
}

enum CaptureCameraState: Equatable {
    case idle, connecting, receiving(remoteShutter: Bool), disconnected, error(String)
}

@MainActor protocol CaptureCameraSource: AnyObject {
    var onChoices: (([CaptureCameraChoice]) -> Void)? { get set }
    var onState: ((CaptureCameraState) -> Void)? { get set }
    var onTransfer: ((Bool) -> Void)? { get set }
    var onFile: ((CaptureCameraFile) -> Void)? { get set }
    var onIssue: ((String) -> Void)? { get set }
    func browse()
    func connect(_ id: String)
    func disconnect()
    func shutter()
}

@MainActor
final class USBCaptureCamera: NSObject, CaptureCameraSource,
                             @preconcurrency ICDeviceBrowserDelegate, @preconcurrency ICCameraDeviceDelegate {
    var onChoices: (([CaptureCameraChoice]) -> Void)?
    var onState: ((CaptureCameraState) -> Void)?
    var onTransfer: ((Bool) -> Void)?
    var onFile: ((CaptureCameraFile) -> Void)?
    var onIssue: ((String) -> Void)?

    private let browser = ICDeviceBrowser()
    private let inbox: CaptureInbox
    private var devices: [String: ICCameraDevice] = [:]
    private var current: ICCameraDevice?
    private var closing = Set<ObjectIdentifier>()
    private var activeStaging: URL?
    private var connection = UUID()
    private var ready = false
    private var legalToReleaseShutter = false
    private var seen = Set<String>()
    private var backlog: [ICCameraFile] = []
    private var currentTransfer: UUID?
    private var download: Progress?
    private var connectTimeout: Task<Void, Never>?
    private var captureTimeout: Task<Void, Never>?
    private var transferTimeout: Task<Void, Never>?
    private var waitingForShutter = false

    init(inbox: CaptureInbox) {
        self.inbox = inbox
        super.init()
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: ICDeviceTypeMask.camera.rawValue
                                                          | ICDeviceLocationTypeMask.local.rawValue) ?? .camera
    }

    func browse() {
        if !browser.isBrowsing { browser.start() }
        publishChoices()
    }

    func connect(_ id: String) {
        guard let selected = devices[id] else { onState?(.disconnected); return }
        guard current !== selected else { return }
        guard !closing.contains(ObjectIdentifier(selected)) else {
            onState?(.error("이전 USB 세션을 닫는 중입니다. 잠시 뒤 다시 연결하세요."))
            return
        }
        disconnect()
        current = selected
        selected.delegate = self
        onState?(.connecting)
        let token = connection
        // Open only after explicit selection. The initial card catalog is a
        // baseline, never a request to download pre-existing files.
        selected.requestOpenSession()
        connectTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled, let self, self.connection == token, !self.ready else { return }
            self.disconnect()
            self.onState?(.error("카메라 준비가 끝나지 않았습니다. USB/PTP 모드와 다른 앱 연결을 확인하세요."))
        }
    }

    func disconnect() {
        let previous = current
        current = nil
        connection = UUID()
        ready = false
        legalToReleaseShutter = false
        seen.removeAll()
        backlog.removeAll()
        currentTransfer = nil
        waitingForShutter = false
        connectTimeout?.cancel()
        captureTimeout?.cancel()
        transferTimeout?.cancel()
        download?.cancel()
        download = nil
        // Asking to close even during opening also terminates a pending open.
        if let previous {
            closing.insert(ObjectIdentifier(previous))
            previous.requestCloseSession()
        }
        if let activeStaging {
            try? FileManager.default.removeItem(at: activeStaging)
            self.activeStaging = nil
        }
        onTransfer?(false)
        onState?(.idle)
    }

    func shutter() {
        guard let current, ready, legalToReleaseShutter, !waitingForShutter, currentTransfer == nil else { return }
        waitingForShutter = true
        onTransfer?(true)
        // Apple's current headers say standard-command capable cameras have
        // tethered capture enabled; do not issue custom vendor PTP commands.
        current.requestTakePicture()
        let token = connection
        captureTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(18))
            guard !Task.isCancelled, let self, self.connection == token, self.waitingForShutter else { return }
            self.waitingForShutter = false
            self.onTransfer?(self.currentTransfer != nil)
            self.onIssue?("촬영 응답을 확인하지 못했습니다. 자동으로 다시 누르지 않았습니다. 카메라를 먼저 확인하세요.")
        }
    }

    private func deviceID(_ device: ICCameraDevice) -> String {
        device.uuidString ?? String(device.usbLocationID)
    }

    private func publishChoices() {
        onChoices?(devices.map { CaptureCameraChoice(id: $0.key, name: $0.value.name ?? "USB 카메라") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard let camera = device as? ICCameraDevice, camera.transportType == ICDeviceTransport.transportTypeUSB.rawValue else { return }
        devices[deviceID(camera)] = camera
        publishChoices()
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        didRemove(device)
    }

    func didRemove(_ device: ICDevice) {
        guard let camera = device as? ICCameraDevice else { return }
        closing.remove(ObjectIdentifier(camera))
        let id = deviceID(camera)
        if devices[id] === camera { devices.removeValue(forKey: id) }
        if current === camera {
            disconnect()
            onState?(.disconnected)
        }
        closing.remove(ObjectIdentifier(camera))
        publishChoices()
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        guard error != nil else { return }
        closing.remove(ObjectIdentifier(device))
        guard device === current else { return }
        disconnect()
        closing.remove(ObjectIdentifier(device))
        onState?(.error("카메라를 열지 못했습니다. 사진 보관함 권한, USB/PTP 모드와 다른 앱 연결을 확인하세요."))
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
        closing.remove(ObjectIdentifier(device))
        guard device === current else { return }
        current = nil // the transport has already closed; don't close twice
        disconnect()
        onState?(.disconnected)
    }

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        guard device === current, !ready else { return }
        seen = Set((device.mediaFiles ?? []).compactMap { ($0 as? ICCameraFile).map(fileKey) })
        ready = true
        connectTimeout?.cancel()
        cameraDeviceDidChangeCapability(device)
    }

    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {
        guard camera === current, ready else { return }
        legalToReleaseShutter = camera.capabilities.contains(ICDeviceCapability.cameraDeviceCanTakePicture.rawValue)
        onState?(.receiving(remoteShutter: legalToReleaseShutter))
    }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        guard camera === current, ready else { return }
        for item in items {
            guard let file = item as? ICCameraFile,
                  let name = file.name, CaptureInbox.supports(name) else { continue }
            let key = fileKey(file)
            guard !seen.contains(key) else { continue }
            guard backlog.count < 128 else {
                onIssue?("카메라 대기열이 가득 찼습니다. 카드에 남은 사진은 직접 가져오세요.")
                break
            }
            seen.insert(key)
            backlog.append(file)
        }
        if !backlog.isEmpty {
            waitingForShutter = false
            captureTimeout?.cancel()
            startNext()
        }
    }

    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {
        guard current === camera else { return }
        let removed = Set(items.compactMap { ($0 as? ICCameraFile).map(fileKey) })
        seen.subtract(removed)
        backlog.removeAll { removed.contains(fileKey($0)) }
    }

    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?,
                      for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?,
                      for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}

    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        guard device === current else { return }
        disconnect()
        onState?(.error("카메라 접근이 잠겼습니다. 기기의 잠금을 풀고 다시 연결하세요."))
    }

    private func fileKey(_ file: ICCameraFile) -> String {
        var folders: [String] = []
        var parent = file.parentFolder
        while let node = parent, folders.count < 16 {
            folders.append(node.name ?? "")
            parent = node.parentFolder
        }
        return folders.joined(separator: "/") + "/" + (file.name ?? "") + "|" + String(file.fileSize)
            + "|" + String(file.fileCreationDate?.timeIntervalSince1970 ?? -1)
    }

    private func startNext() {
        guard let camera = current, ready, currentTransfer == nil, !backlog.isEmpty else { return }
        let file = backlog.removeFirst()
        guard let name = file.name else { startNext(); return }
        let id = UUID(), token = connection
        currentTransfer = id
        onTransfer?(true)
        Task { [self] in
            do {
                let stage = try await inbox.cameraStagingDirectory()
                guard camera === current, connection == token, currentTransfer == id else {
                    try? FileManager.default.removeItem(at: stage)
                    return
                }
                let destinationName = "download." + (name as NSString).pathExtension.lowercased()
                activeStaging = stage
                let bytes = file.fileSize
                let capturedAt = file.fileCreationDate
                download = file.requestDownload(options: [
                    .downloadsDirectoryURL: stage, .saveAsFilename: destinationName,
                    .overwrite: false, .deleteAfterSuccessfulDownload: false,
                ]) { [weak self] savedName, error in
                    Task { @MainActor in
                        guard let self, self.connection == token, self.currentTransfer == id else {
                            try? FileManager.default.removeItem(at: stage)
                            return
                        }
                        // Allow only the exact private, designated destination.
                        if error == nil, savedName == destinationName {
                            self.onFile?(CaptureCameraFile(url: stage.appendingPathComponent(destinationName),
                                                           originalName: name, bytes: bytes,
                                                           capturedAt: capturedAt, stagingDirectory: stage))
                        } else {
                            try? FileManager.default.removeItem(at: stage)
                            self.onIssue?("카메라에서 사진을 받지 못했습니다: \(name). 카드 원본은 삭제하지 않았습니다.")
                        }
                        self.activeStaging = nil
                        self.finishTransfer()
                    }
                }
                // A transport can disappear without closing its callback.
                transferTimeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(90))
                    guard !Task.isCancelled, let self, self.connection == token, self.currentTransfer == id else { return }
                    self.disconnect()
                    try? FileManager.default.removeItem(at: stage)
                    self.onState?(.error("전송 시간이 초과됐습니다. 연결을 다시 선택하고 카드에서 누락 사진을 확인하세요."))
                }
            } catch {
                guard connection == token, currentTransfer == id else { return }
                onIssue?(error.localizedDescription)
                finishTransfer()
            }
        }
    }

    private func finishTransfer() {
        transferTimeout?.cancel()
        currentTransfer = nil
        download = nil
        onTransfer?(false)
        startNext()
    }
}
