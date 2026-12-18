// Build as a separate executable with the production native sources (see QA doc).
import CoreGraphics
import Darwin
import Foundation

struct Failure: LocalizedError {
    var errorDescription: String? { text }
    let text: String
}
func check(_ assertion: @autoclosure () throws -> Bool, _ label: String) throws {
    if try !assertion() { throw Failure(text: label) }
}
func rejects(_ label: String, _ run: () throws -> Void) throws {
    do { try run() } catch { return }
    throw Failure(text: "unexpected success: " + label)
}
struct Corpus {
    let templates: [URL]
    var synthetic: Bool { templates.count == 1 && templates[0].pathExtension.lowercased() == "dng" }
    func input(_ index: Int, root: URL) -> URL {
        let ext = templates[index % templates.count].pathExtension.lowercased()
        return root.appendingPathComponent("in/\(String(format: "%03d", index)).\(ext)")
    }
}
func prepare(_ root: URL, corpus: Corpus) throws {
    for name in ["in", "out"] {
        try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: false)
    }
    let base = corpus.synthetic ? try Data(contentsOf: corpus.templates[0]) : nil
    // Each independent RAW original has its own identity. The fixture's
    // terminal image plane remains valid as a sensor word varies.
    for i in 0..<100 {
        let dest = corpus.input(i, root: root)
        if var copy = base {
            copy[copy.count - 2] = UInt8(i)
            try copy.write(to: dest, options: .withoutOverwriting)
        } else {
            try FileManager.default.copyItem(at: corpus.templates[i % corpus.templates.count], to: dest)
        }
    }
}
func buildJob(_ index: Int, _ entry: SafeDelivery.Entry, root: URL, pipeline: Pipeline,
              corpus: Corpus, override: Double? = nil) throws -> RAWDeliveryPublication.Job {
    try autoreleasepool {
        let url = corpus.input(index, root: root)
        let captured = try LocalProjectStore.captureSourceWithData(url)
        var source = captured.reference
        guard let decoded = try RAWPhotoDevelopment.developIfRAW(captured.data, named: url)
        else { throw Failure(text: "fixture must really decode as a RAW") }
        let recipe: RAWPhotoDevelopment.Recipe = decoded.recipe
        source.rawDevelopment = recipe
        let raster = Pipeline.scaled(decoded.image, maxDim: 1600)
        var params = PipelineParams()
        params.globals = ["exposure": override ?? 3 + Double(index % 10), "contrast": -8, "tint": -4]
        // Mixed corpus: 50 unprotected, 25 protected, and 25 protected then
        // cropped/rotated. IDs are synthetic and stable across processes.
        if index % 4 >= 2 {
            let id = UUID(uuidString: String(format: "00000000-0000-4000-8000-%012x", index))!
            guard let mask = ManualProtectionRegion(id: id, unitRect: CGRect(x: 0.31, y: 0.32, width: 0.17, height: 0.22),
                                                    shape: index % 4 == 2 ? .rectangle : .ellipse)
            else { throw Failure(text: "synthetic mask") }
            params.manualProtectionRegions = [mask]
        }
        if index % 4 == 3 {
            params.crop.quarterTurns = 1
            params.crop.flipH = true
            params.crop.cropX = 0.10
            params.crop.cropY = 0.16
            params.crop.cropW = 0.75
            params.crop.cropH = 0.70
        }
        // Re-render the same real source/grade after restart. This supplies a
        // synthetic operator approval to the journal; it never approves UI data.
        let edited = try pipeline.process(raster, cache: FaceROICache(), params: params, faceEnabled: false)
        let preview = try DeliveryRevision.preview(edited)
        let nativeProtection = try params.manualProtectionRegions.map {
            guard let region = SourceProtectionGeometry.region($0) else { throw Failure(text: "resolved synthetic mask") }
            return region
        }
        let plan = try NativeRawTIFF.plan(approvedCount: 1, batch: false, recipe: recipe,
                                          globals: params.globals, carriesOtherEdits: false,
                                          crop: params.crop, protection: nativeProtection)
        guard let revision = DeliveryRevision.raw(plan: plan, source: source, portraitOn: false, preview: preview)
        else { throw Failure(text: "bad approval plan") }
        return RAWDeliveryPublication.Job(entry: entry, source: source, plan: plan, previewDigest: preview, portraitOn: false, revision: revision)
    }
}

func snapshot(_ receipt: DeliveryReceipt, out: URL) throws -> [RAWDeliveryPublication.State] {
    try receipt.rows.map { row in
        try RAWDeliveryPublication.classify(entry: receipt.entry(for: row, in: out), row: row)
    }
}
func proveCorruptJournalPolicy(_ receipt: DeliveryReceipt, out: URL) throws {
    let old = receipt.rows[0]
    var v1 = DeliveryReceipt(version: 1, id: UUID(), folder: out, identity: receipt.identity,
                             format: receipt.format, fileExtension: receipt.fileExtension, quality: 1, resolution: 0,
                             metadata: .shareSafe, selectedOnly: nil,
                             rows: [.init(id: old.id, fileName: old.fileName, outputName: old.outputName,
                                          sourceHash: old.sourceHash, sourceBytes: old.sourceBytes, revision: nil)])
    try v1.validate()
    var ghost = v1.rows[0]
    let absent = receipt.rows[99]
    ghost = .init(id: absent.id, fileName: absent.fileName, outputName: absent.outputName,
                  sourceHash: absent.sourceHash, sourceBytes: absent.sourceBytes, revision: nil,
                  bytesBeforePublish: receipt.rows[0].bytesBeforePublish)
    v1.rows = [ghost]
    try check(try RAWDeliveryPublication.classify(entry: receipt.entry(for: ghost, in: out), row: ghost) == .blocked,
              "incomplete rename proof must not be redriven")
    var invalid = receipt
    invalid.rows[0] = v1.rows[0]
    try rejects("v3 must reject missing proof") { try invalid.validate() }
}
func run() throws {
    let args = CommandLine.arguments
    try check(args.count >= 4, "mode, isolated scratch, synthetic DNG or distinct camera originals")
    let mode = args[1]
    let root = URL(fileURLWithPath: args[2], isDirectory: true)
    let corpus = Corpus(templates: args.dropFirst(3).map { URL(fileURLWithPath: $0) })
    let out = root.appendingPathComponent("out", isDirectory: true)
    let t = Date()
    if mode == "start" { try prepare(root, corpus: corpus) }
    let worker = try LocalProjectStore(directory: root.appendingPathComponent("store", isDirectory: true))
    let store = try DeliveryReceiptStore(projectStore: worker)
    try rejects("parallel writers") { _ = try DeliveryReceiptStore(projectStore: worker) }
    let pipeline = try Pipeline()

    if mode == "start" {
        let sources = (0..<100).map { i in
            SafeDelivery.Source(id: UUID(), fileName: corpus.input(i, root: root).lastPathComponent, originalURL: corpus.input(i, root: root))
        }
        let entries = try SafeDelivery.plan(sources: sources, destination: out, suffix: "-proof", fileExtension: "tiff")
        let jobs = try (0..<100).map { i in
            try buildJob(i, entries[i], root: root, pipeline: pipeline, corpus: corpus)
        }
        let identities = Set(jobs.map { $0.source.sha256 }).count
        try check(identities == (corpus.synthetic ? 100 : corpus.templates.count), "expected original RAW identities")
        try rejects("over 100 jobs") { _ = try RAWDeliveryPublication.receipt(for: jobs + [jobs[0]], folder: out, selectedOnly: true) }
        var receipt = try RAWDeliveryPublication.receipt(for: jobs, folder: out, selectedOnly: true)
        try store.write(receipt)
        for job in jobs.prefix(37) { _ = try RAWDeliveryPublication.publish(job, receipt: &receipt, store: store) }
        let states = try snapshot(receipt, out: out)
        try check(states.filter { $0 == .published }.count == 37 && states.filter { $0 == .waiting }.count == 63, "initial durable split")
        try proveCorruptJournalPolicy(receipt, out: out)
        print("START committed 37, untouched 63; input dimensions \(Set(jobs.map { "\($0.plan.recipe.width)x\($0.plan.recipe.height)" }).sorted()); \(identities) distinct originals; \(Date().timeIntervalSince(t))s; exiting process")
        return
    }
    guard var receipt = try store.latest() else { throw Failure(text: "no receipt found after restart") }
    let states = try snapshot(receipt, out: out)
    if mode == "resume" {
        let previouslyPublished = Array(receipt.rows.prefix(37))
        try check(receipt.version == 3 && receipt.selectedOnly == true &&
                  states.filter { $0 == .published }.count == 37 && states.filter { $0 == .waiting }.count == 63,
                  "same receipt on actual process restart")
        let row = receipt.rows[37]
        let entry = try receipt.entry(for: row, in: out, original: corpus.input(37, root: root))
        let changed = try buildJob(37, entry, root: root, pipeline: pipeline, corpus: corpus, override: 77)
        try rejects("stale approval grade") { _ = try RAWDeliveryPublication.publish(changed, receipt: &receipt, store: store) }
        let original = try buildJob(37, entry, root: root, pipeline: pipeline, corpus: corpus)
        var forgedCrop = original.plan.crop
        forgedCrop.flipV.toggle()
        let forgedPlan = NativeRawTIFF.Plan(recipe: original.plan.recipe, grade: original.plan.grade,
                                           crop: forgedCrop, protection: [])
        let forged = RAWDeliveryPublication.Job(entry: entry, source: original.source, plan: forgedPlan,
                                                previewDigest: original.previewDigest, portraitOn: original.portraitOn,
                                                revision: original.revision)
        try rejects("changed crop with forged previous revision") {
            _ = try RAWDeliveryPublication.publish(forged, receipt: &receipt, store: store)
        }
        try rejects("new receipt with forged approval") {
            _ = try RAWDeliveryPublication.receipt(for: [forged], folder: out, selectedOnly: true)
        }
        let sentinel = Data("simulated occupied output name".utf8)
        try sentinel.write(to: entry.outputURL, options: .withoutOverwriting)
        try rejects("occupied destination") { _ = try RAWDeliveryPublication.publish(original, receipt: &receipt, store: store) }
        try check(try Data(contentsOf: entry.outputURL) == sentinel, "sentinel remains untouched")
        try FileManager.default.removeItem(at: entry.outputURL) // remove only fixture sentinel just written
        for i in 0..<receipt.rows.count where states[i] == .waiting {
            let row = receipt.rows[i]
            let entry = try receipt.entry(for: row, in: out, original: corpus.input(i, root: root))
            let job = try buildJob(i, entry, root: root, pipeline: pipeline, corpus: corpus)
            _ = try RAWDeliveryPublication.publish(job, receipt: &receipt, store: store)
        }
        try check(Array(receipt.rows.prefix(37)) == previouslyPublished, "published hashes unchanged after resume")
        print("RESUME wrote the remaining 63 after restoring matching synthetic approval revisions; \(Date().timeIntervalSince(t))s")
    } else {
        try check(mode == "verify", "mode")
        try check(states.allSatisfy { $0 == .published }, "read-only verified restart")
        let row = receipt.rows[0]
        let entry = try receipt.entry(for: row, in: out, original: corpus.input(0, root: root))
        let job = try buildJob(0, entry, root: root, pipeline: pipeline, corpus: corpus)
        try rejects("duplicate publication") { _ = try RAWDeliveryPublication.publish(job, receipt: &receipt, store: store) }
        print("VERIFY all 100 existing receipts match, duplicate rejected; \(Date().timeIntervalSince(t))s")
    }
    let files = try FileManager.default.contentsOfDirectory(atPath: out.path)
    try check(files.count == 100 && Set(files) == Set(receipt.rows.map(\.outputName)), "100 output paths exactly; no duplicate or staging files")
}
try run()
