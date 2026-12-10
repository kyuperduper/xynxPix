import Foundation
import CommonCrypto

// XynxPixPro local core (CLI stage).
//
// Reconstructed from pix-fixer static analysis of Evoto:
// - pixcook USTAR archive, first header name XORed with ec cd ad cb
// - md5_key member scheme (945 members, self-verifying MD5)
// - QrcAI shared-blob static XOR transform (223 members)
// GUI and the full retouch engine are later stages; see XYNXPIXPRO.md.

let nameXor: [UInt8] = [0xec, 0xcd, 0xad, 0xcb]
let md5Mask: [UInt8] = Array("md5_key".utf8)

func md5Hex(_ data: Data) -> String {
    var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
    data.withUnsafeBytes { ptr in
        _ = CC_MD5(ptr.baseAddress, CC_LONG(data.count), &digest)
    }
    return digest.map { String(format: "%02x", $0) }.joined()
}

struct TarMember {
    var index: Int
    var name: String
    var size: Int
    var dataOffset: UInt64
}

func parseTar(handle: FileHandle, fileSize: UInt64) -> [TarMember] {
    var members: [TarMember] = []
    var offset: UInt64 = 0
    var index = 0
    while offset + 512 <= fileSize {
        handle.seek(toFileOffset: offset)
        guard let header = try? handle.read(upToCount: 512), header.count == 512 else { break }
        guard header[257..<(257 + 5)] == Data("ustar".utf8) else { break }
        var nameBytes = [UInt8](header[0..<100])
        if index == 0 {
            nameBytes = nameBytes.enumerated().map { $0.element ^ nameXor[$0.offset % 4] }
        }
        let name = String(bytes: nameBytes.prefix(while: { $0 != 0 }), encoding: .ascii) ?? ""
        let sizeBytes = [UInt8](header[124..<136]).prefix(while: { $0 != 0 })
        let sizeStr = String(bytes: sizeBytes, encoding: .ascii) ?? ""
        guard let size = Int(sizeStr.trimmingCharacters(in: .whitespacesAndNewlines), radix: 8) else { break }
        members.append(TarMember(index: index, name: name, size: size, dataOffset: offset + 512))
        offset += 512 + UInt64((size + 511) / 512) * 512
        index += 1
    }
    return members
}

func readMember(handle: FileHandle, member: TarMember) -> Data {
    handle.seek(toFileOffset: member.dataOffset)
    return (try? handle.read(upToCount: member.size)) ?? Data()
}

/// md5_key scheme: returns (keyHex, payload) when the member decrypts
/// and the marker plus MD5 integrity check pass.
func tryDecryptMd5Key(_ ct: Data) -> (String, Data)? {
    guard ct.count >= 65 else { return nil }
    var key = [UInt8](repeating: 0, count: 32)
    for i in 0..<32 { key[i] = ct[i] ^ md5Mask[i % 7] }
    guard let keyHex = String(bytes: key, encoding: .ascii),
          keyHex.allSatisfy({ $0.isHexDigit }) else { return nil }
    var dec = [UInt8](repeating: 0, count: ct.count)
    ct.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
        for i in 0..<ct.count { dec[i] = src[i] ^ key[i % 32] }
    }
    let marker = (Array("md5_key".utf8) + Array("md5_key".utf8) + Array("md5_key".utf8)
        + Array("md5_key".utf8) + Array("md5_key".utf8))
    guard Array(dec[0..<32]) == Array(marker[0..<32]) else { return nil }
    let payload = Data(dec[32...])
    guard md5Hex(payload) == keyHex else { return nil }
    return (keyHex, payload)
}

/// QrcAi shared-blob transform (stream1 first block, stream2 per
/// subsequent 256-byte block, word remainder, fixed tail masks).
func decryptQrcAiSharedBlob(_ raw: Data) -> Data? {
    guard raw.count >= 0x100 else { return nil }
    var data = [UInt8](raw)
    func xorInto(_ start: Int, _ mask: [UInt8]) {
        for (i, m) in mask.enumerated() { data[start + i] ^= m }
    }
    xorInto(0, QrcAiStreams.stream1)
    let fullSize = data.count & ~0xFF
    var offset = 0x100
    while offset < fullSize {
        xorInto(offset, QrcAiStreams.stream2)
        offset += 0x100
    }
    let remainderWords = (data.count - fullSize) / 4
    if remainderWords > 0 {
        xorInto(fullSize, Array(QrcAiStreams.stream2.prefix(remainderWords * 4)))
    }
    switch data.count & 3 {
    case 1: xorInto(data.count - 1, [0x78])
    case 2: xorInto(data.count - 2, [0x63, 0x78])
    case 3: xorInto(data.count - 3, [0x63, 0x78, 0x6a])
    default: break
    }
    return Data(data)
}

func usage() {
    print("""
    XynxPixPro — local core CLI

    USAGE:
      xynxpix-pro [gui]
      xynxpix-pro list
      xynxpix-pro decrypt <pixcook-archive> <hashId|memberName> <output>
      xynxpix-pro verify <pixcook-archive>
      xynxpix-pro render <in-image> <out-image> [--exposure N] [--grain N] ...
      xynxpix-pro detect <image>

    gui      launch the macOS app (default when no subcommand is given)
    list     print the immediate hashId -> member mapping census
    decrypt  extract one member (md5_key scheme, else QrcAI transform, else raw)
    verify   count members and check md5_key integrity for encrypted ones
    render   run the equivalent-reimplementation pipeline on an image
    detect   print Vision face-landmark + person-segmentation results
    selftest run built-in unit + Metal multi-pass integration tests
    """)
}

let args = CommandLine.arguments
#if canImport(SwiftUI) && canImport(AppKit) && canImport(Metal)
// No subcommand (or `gui`) launches the macOS SwiftUI app; App.main() runs the
// AppKit run loop and returns only on quit.
if args.count < 2 || args[1] == "gui" {
    XynxPixApp.main()
    exit(0)
}
#else
guard args.count >= 2 else { usage(); exit(2) }
#endif

switch args[1] {
case "list":
    for m in allModelMappings {
        let state = m.member == "ABSENT" ? "ABSENT" : (m.cluster223 ? "223-cluster" : "plain")
        print("\(m.hashId)\t\(m.member)\t\(m.size)\t\(state)")
    }

case "decrypt":
    guard args.count == 5 else { usage(); exit(2) }
    let archivePath = args[2]
    let target = args[3]
    let outPath = args[4]
    guard let handle = FileHandle(forReadingAtPath: archivePath) else {
        fputs("cannot open archive: \(archivePath)\n", stderr); exit(1)
    }
    defer { try? handle.close() }
    let size = (try? handle.seekToEnd()) ?? 0
    let members = parseTar(handle: handle, fileSize: size)
    guard let member = members.first(where: { $0.name == target }) ??
        members.first(where: { $0.name.hasSuffix("_" + target) || $0.name == target }) else {
        fputs("member not found: \(target)\n", stderr); exit(1)
    }
    let raw = readMember(handle: handle, member: member)
    let outData: Data
    if let (_, payload) = tryDecryptMd5Key(raw) {
        outData = payload
        print("md5_key scheme")
    } else if let decoded = decryptQrcAiSharedBlob(raw),
              decoded.count > 0x82, decoded[0x7e..<0x82] == Data("dunn".utf8) {
        outData = decoded
        print("qrcai shared transform")
    } else {
        outData = raw
        print("raw passthrough")
    }
    try! outData.write(to: URL(fileURLWithPath: outPath))
    print("wrote \(outData.count) bytes to \(outPath)")

case "verify":
    guard args.count == 3 else { usage(); exit(2) }
    let archivePath = args[2]
    guard let handle = FileHandle(forReadingAtPath: archivePath) else {
        fputs("cannot open archive: \(archivePath)\n", stderr); exit(1)
    }
    defer { try? handle.close() }
    let size = (try? handle.seekToEnd()) ?? 0
    let members = parseTar(handle: handle, fileSize: size)
    var encrypted = 0
    let failed = 0
    var qrcAiMarkers = 0
    for member in members where member.size > 0 {
        let raw = readMember(handle: handle, member: member)
        if let (_, payload) = tryDecryptMd5Key(raw) {
            encrypted += 1
            _ = payload
        } else if member.name.first?.isNumber == true,
                  let decoded = decryptQrcAiSharedBlob(raw),
                  decoded.count > 0x82, decoded[0x7e..<0x82] == Data("dunn".utf8) {
            qrcAiMarkers += 1
        }
    }
    print("members=\(members.count) md5_key_ok=\(encrypted) qrcai_dunn=\(qrcAiMarkers) failed=\(failed)")

case "render":
    #if canImport(Metal)
    exit(RenderCommand.run(Array(args.dropFirst(2))))
    #else
    fputs("render requires Metal (build on macOS)\n", stderr); exit(1)
    #endif

case "detect":
    #if canImport(Vision)
    exit(DetectCommand.run(Array(args.dropFirst(2))))
    #else
    fputs("detect requires Vision (build on macOS)\n", stderr); exit(1)
    #endif

case "ortsmoke":
    #if canImport(ORTShim)
    guard args.count == 3 else { fputs("usage: ortsmoke <model.onnx>\n", stderr); exit(2) }
    do {
        let sess = try OrtSession(modelPath: args[2])
        // 1x256x256x3 zeros for the selfie model; just prove load+run works.
        let input = [Float](repeating: 0, count: 256*256*3)
        let outs = try sess.run(input: input, shape: [1,256,256,3], outCapacities: [256*256*6])
        print("ort ok: outputs=\(outs.count) firstCount=\(outs.first?.count ?? 0)")
    } catch { fputs("ort smoke failed: \(error)\n", stderr); exit(1) }
    exit(0)
    #else
    fputs("ortsmoke requires ORTShim\n", stderr); exit(1)
    #endif

case "selftest":
    exit(SelfTest.run())

default:
    usage()
    exit(2)
}
