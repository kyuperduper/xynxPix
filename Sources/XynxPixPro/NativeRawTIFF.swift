#if os(macOS)
import CoreGraphics
import Darwin
import Foundation

enum NativeRawTIFF {
    enum Issue: LocalizedError {
        case single, noRAW, edits, dimensions, fixedOptions, precision, grade, protection, crop

        var errorDescription: String? {
            switch self {
            case .single: return "RAW 16비트 TIFF를 저장하려면 승인된 사진이 필요합니다."
            case .noRAW: return "현상 정보가 저장된 RAW 원본이 아닙니다. 다시 불러오거나 보정본 형식을 선택하세요."
            case .edits: return "지원 범위를 벗어난 편집이 있습니다. 인물 보정·합성 및 다른 효과를 유지하려면 JPEG/PNG/HEIC로 출고하세요."
            case .dimensions: return "RAW 16비트 TIFF는 원본 크기 최대 3,200만 픽셀까지 저장합니다."
            case .fixedOptions: return "RAW 16비트 TIFF는 원본 해상도, Display P3, 원본 메타데이터 미포함으로만 저장합니다."
            case .precision: return "16비트 RGB 또는 Display P3 프로파일을 확인하지 못해 저장하지 않았습니다. 8비트로 대체하지 않습니다."
            case .grade: return "RAW 원본에 승인한 색·톤 보정을 적용하지 못해 저장하지 않았습니다. 무보정본으로 대체하지 않습니다."
            case .protection: return "승인한 보호 영역을 원본에 정확히 적용할 수 없어 저장하지 않았습니다. 보호 영역과 승인을 다시 확인하세요."
            case .crop: return "RAW 16비트 TIFF는 원본 픽셀 그대로 자르기·90° 회전·뒤집기를 지원합니다. 미세 회전이나 유효하지 않은 자르기는 저장하지 않습니다."
            }
        }
    }

    struct Plan: Codable, Equatable, Sendable {
        let recipe: RAWPhotoDevelopment.Recipe
        let grade: StudioPointGrade.Sliders
        let crop: CropTransform
        let protection: [SourceProtectionGeometry.Region]

        func validate() throws {
            guard RAWPhotoDevelopment.supportsTIFFDimensions(recipe) else { throw Issue.dimensions }
            guard grade.isValid else { throw Issue.edits }
            guard crop.rawPixelRect(width: recipe.width, height: recipe.height) != nil else { throw Issue.crop }
            guard SourceProtectionGeometry.valid(protection) else { throw Issue.protection }
        }
    }

    static func plan(approvedCount: Int, batch: Bool, recipe: RAWPhotoDevelopment.Recipe?,
                     globals: [String: Double], carriesOtherEdits: Bool, resolution: Int = 0,
                     crop: CropTransform = CropTransform(), protection: [SourceProtectionGeometry.Region] = []) throws -> Plan {
        guard approvedCount == 1, !batch else { throw Issue.single }
        guard let recipe else { throw Issue.noRAW }
        guard resolution == 0 else { throw Issue.fixedOptions }
        guard !carriesOtherEdits, let grade = StudioPointGrade.Sliders(globals) else { throw Issue.edits }
        let plan = Plan(recipe: recipe, grade: grade, crop: crop, protection: protection)
        try plan.validate()
        return plan
    }

    static var displayP3ICC: Data? {
        guard let value = CGColorSpace(name: CGColorSpace.displayP3)?.copyICCData() else { return nil }
        return value as Data
    }

    // Inspect only the small classic TIFF directory of our staged file, via its
    // existing pinned descriptor. Never claim success on a downgraded output.
    // Reading tags does not allocate another full-resolution raster.
    static func verifyStaged(_ fd: Int32, width: Int, height: Int, profile: Data) throws {
        func read(_ offset: UInt32, _ length: Int) throws -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: length)
            var got = 0
            while got < length {
                let n = bytes.withUnsafeMutableBytes { raw in
                    pread(fd, raw.baseAddress?.advanced(by: got), length - got, off_t(offset) + off_t(got))
                }
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Issue.precision }
                got += n
            }
            return bytes
        }
        let header = try read(0, 8)
        let little = header[0] == 73 && header[1] == 73
        guard little || (header[0] == 77 && header[1] == 77) else { throw Issue.precision }
        func int(_ bytes: [UInt8], _ start: Int, _ count: Int) -> UInt32 {
            (0..<count).reduce(UInt32(0)) { out, index in
                let i = little ? start + count - 1 - index : start + index
                return (out << 8) | UInt32(bytes[i])
            }
        }
        let offset = int(header, 4, 4)
        guard int(header, 2, 2) == 42, offset >= 8, offset <= UInt32.max - 4096 else { throw Issue.precision }
        let entries = Int(int(try read(offset, 2), 0, 2))
        guard (1...256).contains(entries) else { throw Issue.precision }
        let table = try read(offset + 2, entries * 12 + 4)
        guard int(table, entries * 12, 4) == 0 else { throw Issue.precision }
        var tags: [UInt32: Int] = [:]
        for i in 0..<entries {
            let index = i * 12
            guard tags.updateValue(index, forKey: int(table, index, 2)) == nil else { throw Issue.precision }
        }
        func inlineNumber(_ tag: UInt32) -> UInt32? {
            guard let i = tags[tag], int(table, i + 4, 4) == 1 else { return nil }
            let type = int(table, i + 2, 2)
            guard type == 3 || type == 4 else { return nil }
            return int(table, i + 8, type == 3 ? 2 : 4)
        }
        func repeatedShort(_ tag: UInt32, value: UInt32) throws -> Bool {
            guard let i = tags[tag], int(table, i + 2, 2) == 3, int(table, i + 4, 4) == 3 else { return false }
            let values = try read(int(table, i + 8, 4), 6)
            return (0..<3).allSatisfy { int(values, $0 * 2, 2) == value }
        }
        let unsignedSamples = tags[339] == nil ? true : try repeatedShort(339, value: 1)
        guard inlineNumber(256) == UInt32(exactly: width), inlineNumber(257) == UInt32(exactly: height),
              inlineNumber(262) == 2, (inlineNumber(274) ?? 1) == 1, inlineNumber(277) == 3,
              try repeatedShort(258, value: 16),
              unsignedSamples,
              [UInt32(34853), 34665, 271, 272, 306, 315].allSatisfy({ tags[$0] == nil }),
              let icc = tags[34675], int(table, icc + 2, 2) == 7, int(table, icc + 4, 4) == UInt32(profile.count),
              Data(try read(int(table, icc + 8, 4), profile.count)) == profile else { throw Issue.precision }
    }
}
#endif
