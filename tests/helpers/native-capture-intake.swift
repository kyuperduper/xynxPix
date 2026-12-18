import Foundation
import ImageIO
import UniformTypeIdentifiers

private enum FixtureError: Error { case assertion(String) }

private func check(_ condition: @autoclosure () -> Bool, _ label: String) throws {
    guard condition() else { throw FixtureError.assertion(label) }
}

private func png(_ r: CGFloat) throws -> Data {
    let bitmap = CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8,
                           bytesPerRow: 320, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    bitmap.setFillColor(red: r, green: 0.52, blue: 0.68, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, bitmap.makeImage()!, nil)
    try check(CGImageDestinationFinalize(destination), "PNG fixture")
    return data as Data
}

@MainActor private final class FixtureCamera: CaptureCameraSource {
    var onChoices: (([CaptureCameraChoice]) -> Void)?
    var onState: ((CaptureCameraState) -> Void)?
    var onTransfer: ((Bool) -> Void)?
    var onFile: ((CaptureCameraFile) -> Void)?
    var onIssue: ((String) -> Void)?
    var remote = false
    var connected = false
    var shutterCalls = 0
    func browse() { onChoices?([.init(id: "fixture", name: "Synthetic USB")]) }
    func connect(_ id: String) {
        guard id == "fixture" else { return }
        connected = true
        onState?(.connecting)
        onState?(.receiving(remoteShutter: remote))
    }
    func disconnect() { connected = false; onTransfer?(false); onState?(.disconnected) }
    func shutter() { if connected && remote { shutterCalls += 1 } }

    func deliver(_ data: Data, in inbox: CaptureInbox, declaredBytes: Int64? = nil) async throws {
        let dir = try await inbox.cameraStagingDirectory()
        let url = dir.appendingPathComponent("download.png")
        try data.write(to: url)
        onTransfer?(true)
        onFile?(.init(url: url, originalName: "IMG_0001.PNG", bytes: declaredBytes ?? Int64(data.count),
                      capturedAt: Date(timeIntervalSince1970: 123), stagingDirectory: dir))
        onTransfer?(false)
    }
}

@main struct CaptureAcceptance {
    @MainActor static func main() async throws {
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let app = fixture.appendingPathComponent("intake", isDirectory: true)
        let dropped = fixture.appendingPathComponent("watch", isDirectory: true)
        try FileManager.default.createDirectory(at: dropped, withIntermediateDirectories: true)
        let inbox = CaptureInbox(root: app)
        let d1 = try png(0.23), d2 = try png(0.47), d3 = try png(0.61), d4 = try png(0.78)
        let one = dropped.appendingPathComponent("old.png")
        try d1.write(to: one)

        let camera = FixtureCamera()
        let studio = CaptureStudio(inbox: inbox, camera: camera)
        var acceptedEdits: [String] = []
        studio.bindImport { _, sha in acceptedEdits.append(sha) }
        studio.browseUSB()
        try check(studio.choices.count == 1 && !camera.connected, "enumeration never opens")
        studio.connect("fixture")
        try check(studio.cameraState == .receiving(remoteShutter: false), "manual-only capability")
        studio.shutter()
        try check(camera.shutterCalls == 0, "no unsupported shutter")
        try await camera.deliver(d2, in: inbox, declaredBytes: 3)
        try await Task.sleep(for: .milliseconds(200))
        try check(studio.arrivals.isEmpty && studio.cameraIssue != nil, "short transfer rejected")
        try await camera.deliver(d2, in: inbox)
        try await eventually("first USB") { studio.arrivals.count == 1 && acceptedEdits.count == 1 || studio.cameraIssue?.contains("완전한") == true }
        try check(studio.arrivals.count == 1 && acceptedEdits.count == 1, studio.cameraIssue ?? "initial USB")
        let first = studio.arrivals[0]
        try check(first.ingress == .usb && first.sequence == 1 && first.capturedAt == Date(timeIntervalSince1970: 123), "USB receipt metadata")
        camera.disconnect()
        try await camera.deliver(d3, in: inbox)
        try await Task.sleep(for: .milliseconds(150))
        try check(studio.arrivals.count == 1, "late stopped device transfer ignored")
        camera.remote = true
        studio.connect("fixture")
        studio.shutter()
        try check(camera.shutterCalls == 1 && studio.cameraState == .receiving(remoteShutter: true), "explicit capable shutter")
        try await camera.deliver(d3, in: inbox)
        try await eventually("second USB") { studio.arrivals.count == 2 && acceptedEdits.count == 2 }
        try check(studio.arrivals[0].originalName == first.originalName &&
                  studio.arrivals[0].storedName != first.storedName, "repeat camera name does not overwrite")
        studio.stopUSB()

        studio.selectFolder(dropped)
        studio.startWatch(resume: false)
        try await eventually("watch starts") { studio.canResume }
        let chunk = dropped.appendingPathComponent("new.png")
        let portion = Data(d4.prefix(12))
        try portion.write(to: chunk)
        try await Task.sleep(for: .milliseconds(2200))
        try check(studio.arrivals.count == 2, "old file and malformed paused write do not enter")
        let symlink = dropped.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: one)
        try d4.write(to: chunk, options: .atomic)
        try await eventually("valid watched image") { studio.arrivals.count == 3 && acceptedEdits.count == 3 }
        try check(studio.issue == nil, "resolved partial-write warning clears")
        let paste = dropped.appendingPathComponent("same-bytes-another-name.png")
        try d4.write(to: paste)
        try await eventually("dedup") { studio.message.contains("동일 파일") }
        try check(studio.arrivals.count == 3 && acceptedEdits.count == 3, "same bytes no duplicate import")
        let unchangedSource = try Data(contentsOf: one)
        try check(unchangedSource == d1, "watched source not changed")
        studio.stopWatch()

        let restarted = CaptureStudio(inbox: CaptureInbox(root: app), camera: FixtureCamera())
        restarted.automaticallyAdd = false
        restarted.refreshInbox()
        try await eventually("restart loads receipts") { restarted.arrivals.count == 3 && restarted.canResume }
        try check(!restarted.watchRunning, "no silent access on relaunch")
        let missed = dropped.appendingPathComponent("wrote-while-closed.png")
        try d1.write(to: missed)
        restarted.startWatch(resume: true)
        try await eventually("restart admits missed file") { restarted.arrivals.count == 4 }
        let last = restarted.arrivals[0]
        try check(last.sequence == 4 && last.ingress == .folder, "restart resumes exact sequence")
        restarted.stopWatch()
        let checked = try await inbox.original(for: last)
        let verified = try Data(contentsOf: checked)
        try check(verified == d1, "durable file unchanged")
        try Data("changed".utf8).write(to: checked)
        do {
            _ = try await inbox.original(for: last)
            throw FixtureError.assertion("changed pinned bytes must fail")
        } catch CaptureIntakeError.missing { }
        let rows = try await inbox.list()
        try check(rows.count == 4, "all completed records persisted")
        print("PASS · explicit device open; capability-gated shutter; cancellation/disconnect/reconnect; partial download; same-name collision; watch incomplete/exclusion/symlink; SHA dedup; stop/restart/resume; original pin")
    }

    @MainActor private static func eventually(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<90 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        try check(false, "condition did not resolve: " + label)
    }
}
