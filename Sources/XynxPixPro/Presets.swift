// Studio Presets (6 built-in Evoto-style looks + One-Click Auto image analysis
// + persistent user custom presets in ~/Library/Application Support/XynxPixPro/presets.json).
// Mirrors web/js/core/presets.js so native and web presets produce consistent looks.

import Foundation
import CoreGraphics
import ImageIO

enum SubjectProfile: String, CaseIterable, Identifiable {
    case female = "여성"
    case male   = "남성"
    case child  = "어린이"
    case senior = "시니어"
    var id: String { rawValue }
}

struct HistogramData: Equatable {
    var r: [Float]
    var g: [Float]
    var b: [Float]
    var luma: [Float]
    static let empty = HistogramData(
        r: Array(repeating: 0, count: 64),
        g: Array(repeating: 0, count: 64),
        b: Array(repeating: 0, count: 64),
        luma: Array(repeating: 0, count: 64)
    )
}

enum PresetCategory: String, CaseIterable, Codable, Identifiable {
    case all     = "모든 프리셋"
    case studio  = "스튜디오"
    case wedding = "웨딩"
    case profile = "증명·프로필"
    case beauty  = "뷰티·화보"
    case fashion = "패션·룩북"
    case film    = "야외·필름"
    var id: String { rawValue }
}

struct StudioPreset: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var desc: String
    var category: PresetCategory = .studio
    var swatchHexA: String
    var swatchHexB: String
    var isAuto: Bool = false
    var isCustom: Bool = false
    var globals: [String: Double] = [:]
    var faceRetouch: [String: Double] = [:]
    var faceWarp: [String: Double] = [:]
    var pyramidBlemish: Double = 0

    init(id: String, name: String, desc: String, category: PresetCategory = .studio,
         swatchHexA: String, swatchHexB: String, isAuto: Bool = false, isCustom: Bool = false,
         globals: [String: Double] = [:], faceRetouch: [String: Double] = [:],
         faceWarp: [String: Double] = [:], pyramidBlemish: Double = 0) {
        self.id = id; self.name = name; self.desc = desc; self.category = category
        self.swatchHexA = swatchHexA; self.swatchHexB = swatchHexB
        self.isAuto = isAuto; self.isCustom = isCustom
        self.globals = globals; self.faceRetouch = faceRetouch
        self.faceWarp = faceWarp; self.pyramidBlemish = pyramidBlemish
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        desc = try c.decodeIfPresent(String.self, forKey: .desc) ?? ""
        category = try c.decodeIfPresent(PresetCategory.self, forKey: .category) ?? .studio
        swatchHexA = try c.decodeIfPresent(String.self, forKey: .swatchHexA) ?? "#e8c9b4"
        swatchHexB = try c.decodeIfPresent(String.self, forKey: .swatchHexB) ?? "#3a3f4a"
        isAuto = try c.decodeIfPresent(Bool.self, forKey: .isAuto) ?? false
        isCustom = try c.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
        globals = try c.decodeIfPresent([String: Double].self, forKey: .globals) ?? [:]
        faceRetouch = try c.decodeIfPresent([String: Double].self, forKey: .faceRetouch) ?? [:]
        faceWarp = try c.decodeIfPresent([String: Double].self, forKey: .faceWarp) ?? [:]
        pyramidBlemish = try c.decodeIfPresent(Double.self, forKey: .pyramidBlemish) ?? 0
    }
}

struct ImageToneStats {
    var meanLuma: Double = 0.5
    var p05: Double = 0.05
    var p95: Double = 0.95
    var clipHigh: Double = 0
    var clipLow: Double = 0
    var saturation: Double = 0.16
}

enum Presets {
    static let portraitBaseRetouch: [String: Double] = [
        "skinSmooth": 30,
        "skinTexture": 62,
        "foggySmooth": 20,
        "skinTone": 24,
        "skinDB": 18,
        "greaseRemove": 22,
        "redness": 16,
        "darkCircles": 14,
        "blemishRemove": 18,
        "eyeBrighten": 12,
        "eyeClarity": 16,
        "eyeWhiten": 18,
        "irisEnhance": 16,
        "teethWhite": 16,
    ]
    static let portraitBaseWarp: [String: Double] = [
        "jawline": 7,
        "faceWidth": 5,
        "eyeSize": 4,
        "noseWidth": 3,
        "smile": 3,
    ]

    static let builtIn: [StudioPreset] = [
        // 1. Auto
        StudioPreset(
            id: "auto",
            name: "원클릭 자동",
            desc: "사진 밝기·대비·채도를 분석해 자동으로 균형 보정",
            category: .all,
            swatchHexA: "#63e6be", swatchHexB: "#0b3b33",
            isAuto: true
        ),
        // 2-6. 스튜디오 (5)
        StudioPreset(
            id: "fine_art",
            name: "Fine Art Skin",
            desc: "보송한 Foggy 피부 질감, 3D 입체 음영, 부드러운 글로우",
            category: .studio,
            swatchHexA: "#f5d7c4", swatchHexB: "#6e4e42",
            globals: ["exposure": 6, "contrast": 6, "highlights": -16, "shadows": 18,
                      "temperature": 6, "vibrance": 8, "glow": 22, "vignette": 14],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 52, "skinTexture": 50, "foggySmooth": 55, "skinDB": 45, "greaseRemove": 48,
                "skinTone": 42, "skinGlow": 22, "redness": 26, "darkCircles": 28, "faceStereo": 35,
                "eyeWhiten": 26, "irisEnhance": 24, "lipMakeup": 22, "lipColor": 0, "blush": 16,
            ]) { _, new in new },
            faceWarp: ["jawline": 10, "faceWidth": 6, "eyeSize": 5, "smile": 5, "faceSymmetry": 18],
            pyramidBlemish: 30
        ),
        StudioPreset(
            id: "pba_white_studio",
            name: "PBA White Studio",
            desc: "깨끗한 화이트 스튜디오 톤, 유분기 억제, 투명한 피부",
            category: .studio,
            swatchHexA: "#f8fafc", swatchHexB: "#9aa5b4",
            globals: ["exposure": 12, "contrast": 8, "highlights": -10, "shadows": 22, "whites": 18,
                      "temperature": -3, "tint": 2, "saturation": -4, "clarity": 10, "studioLight": 24],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 46, "skinTexture": 54, "foggySmooth": 38, "skinDB": 34, "greaseRemove": 50,
                "skinTone": 44, "skinGlow": 18, "redness": 28, "darkCircles": 30,
                "eyeBrighten": 20, "eyeClarity": 28, "eyeWhiten": 34, "irisEnhance": 26, "teethWhite": 32,
            ]) { _, new in new },
            faceWarp: ["jawline": 10, "faceWidth": 6, "eyeSize": 5, "faceSymmetry": 20],
            pyramidBlemish: 32
        ),
        StudioPreset(
            id: "studio_clean",
            name: "스튜디오 클린",
            desc: "화보용 깨끗한 피부, 유분기 억제, 또렷한 눈매와 보케",
            category: .studio,
            swatchHexA: "#e6ecf5", swatchHexB: "#3e4654",
            globals: ["contrast": 14, "highlights": -14, "shadows": 14, "temperature": 2,
                      "saturation": -4, "clarity": 14, "studioLight": 20, "lensBlur": 22],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 48, "skinTexture": 48, "foggySmooth": 38, "skinDB": 36, "greaseRemove": 42,
                "skinTone": 46, "redness": 28, "darkCircles": 28, "blemishRemove": 30,
                "nasolabial": 14, "eyeWrinkles": 12, "neckWrinkles": 12, "neckRefine": 18,
                "eyeBrighten": 18, "eyeClarity": 28, "eyeWhiten": 30, "irisEnhance": 28,
                "teethWhite": 30, "faceStereo": 24, "hairGloss": 22,
            ]) { _, new in new },
            faceWarp: ["jawline": 12, "faceWidth": 8, "eyeSize": 7, "noseWidth": 4, "smile": 4],
            pyramidBlemish: 35
        ),
        StudioPreset(
            id: "studio_90",
            name: "Studio 90",
            desc: "90년대 클래식 스튜디오 대비감, 깊은 섀도우와 선명한 윤곽",
            category: .studio,
            swatchHexA: "#c8b7a6", swatchHexB: "#25201c",
            globals: ["exposure": -4, "contrast": 24, "highlights": -8, "shadows": -10, "blacks": -12,
                      "temperature": 4, "saturation": -14, "clarity": 18, "vignette": 24, "grain": 16],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 36, "skinTexture": 62, "skinDB": 38, "greaseRemove": 46,
                "faceStereo": 42, "eyebrowEnhance": 24, "eyeClarity": 30, "irisEnhance": 26,
            ]) { _, new in new },
            faceWarp: ["jawline": 10, "cheekbone": 12, "faceSymmetry": 16],
            pyramidBlemish: 28
        ),
        StudioPreset(
            id: "studio_full",
            name: "스튜디오 풀",
            desc: "피부·주름·치아·헤어·의상 전체 풀 패키지 스튜디오 보정",
            category: .studio,
            swatchHexA: "#f0d4c2", swatchHexB: "#2d3548",
            globals: ["exposure": 5, "contrast": 12, "highlights": -12, "shadows": 16, "vibrance": 10,
                      "clarity": 12, "studioLight": 18, "clothesSmooth": 42, "clothesLint": 30],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 48, "skinTexture": 54, "foggySmooth": 40, "skinDB": 40, "greaseRemove": 46,
                "skinTone": 42, "skinGlow": 18, "redness": 26, "darkCircles": 34, "eyeBags": 24,
                "foreheadWrinkles": 20, "nasolabial": 22, "eyeWrinkles": 16, "neckRefine": 24,
                "eyeBrighten": 20, "eyeClarity": 26, "eyeWhiten": 30, "irisEnhance": 28,
                "teethWhite": 32, "teethRefine": 22, "faceStereo": 28, "hairGloss": 26, "strayHair": 35,
            ]) { _, new in new },
            faceWarp: ["jawline": 12, "faceWidth": 7, "eyeSize": 5, "smile": 6, "faceSymmetry": 22, "hairTopVolume": 18],
            pyramidBlemish: 40
        ),
        StudioPreset(
            id: "natural",
            name: "내추럴 인물",
            desc: "피부결을 그대로 살린 가장 자연스러운 인물 보정",
            category: .studio,
            swatchHexA: "#e8c9b4", swatchHexB: "#8d6b58",
            globals: ["exposure": 4, "contrast": 6, "highlights": -8, "shadows": 10, "saturation": 4, "clarity": 6],
            faceRetouch: portraitBaseRetouch,
            faceWarp: portraitBaseWarp
        ),

        // 7-10. 웨딩 (4)
        StudioPreset(
            id: "wedding_soft",
            name: "웨딩 소프트",
            desc: "화사한 하이라이트 글로우와 맑은 웨딩 피부 톤",
            category: .wedding,
            swatchHexA: "#ffe9dd", swatchHexB: "#c9a08a",
            globals: ["exposure": 8, "contrast": -6, "highlights": -18, "shadows": 24,
                      "temperature": 9, "tint": 4, "saturation": -6, "clarity": -4,
                      "vignette": 12, "grain": 8, "glow": 32, "lensBlur": 28],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 54, "skinTexture": 42, "foggySmooth": 44, "skinTone": 50, "skinGlow": 24,
                "redness": 32, "darkCircles": 32, "blemishRemove": 26, "nasolabial": 16,
                "eyeWrinkles": 14, "eyeBrighten": 16, "eyeClarity": 18, "teethWhite": 28,
            ]) { _, new in new },
            faceWarp: ["jawline": 8, "faceWidth": 5, "eyeSize": 5, "smile": 10, "faceSymmetry": 16]
        ),
        StudioPreset(
            id: "maternity_backlight",
            name: "Maternity Backlight",
            desc: "따뜻한 역광 감성 글로우와 부드러운 파스텔 피부",
            category: .wedding,
            swatchHexA: "#ffe4b5", swatchHexB: "#8c5c3e",
            globals: ["exposure": 10, "contrast": -10, "highlights": -22, "shadows": 28, "whites": 12,
                      "temperature": 18, "tint": 5, "vibrance": 12, "glow": 42, "vignette": 16],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 48, "skinTexture": 48, "foggySmooth": 46, "skinTemp": 8, "skinGlow": 30,
                "darkCircles": 26, "redness": 24, "hairGloss": 24,
            ]) { _, new in new },
            faceWarp: ["smile": 6]
        ),
        StudioPreset(
            id: "newborn_clean",
            name: "Newborn Clean",
            desc: "윤곽 변형 없이 홍조·황달만 부드럽게 정돈하는 베이비 톤",
            category: .wedding,
            swatchHexA: "#fff3eb", swatchHexB: "#d4b4a2",
            globals: ["exposure": 8, "contrast": -8, "highlights": -12, "shadows": 20,
                      "temperature": 4, "tint": 3, "saturation": -8, "glow": 18],
            faceRetouch: [
                "skinSmooth": 22, "skinTexture": 72, "foggySmooth": 22, "skinTone": 36,
                "redness": 42, "skinDB": 24, "blemishRemove": 18,
            ],
            faceWarp: [:]
        ),
        StudioPreset(
            id: "outdoor_bridal",
            name: "야외 브라이덜",
            desc: "청량한 야외 웨딩 햇살, 디헤이즈와 생기 있는 보케",
            category: .wedding,
            swatchHexA: "#d8f0e4", swatchHexB: "#6e8c78",
            globals: ["exposure": 6, "contrast": 6, "highlights": -20, "shadows": 22, "dehaze": 10,
                      "temperature": 6, "vibrance": 16, "hsl_3_s": -18, "hsl_3_l": 10, "glow": 20, "lensBlur": 26],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 44, "skinTexture": 54, "foggySmooth": 36, "greaseRemove": 38,
                "darkCircles": 28, "eyeWhiten": 26, "teethWhite": 28,
            ]) { _, new in new },
            faceWarp: ["jawline": 8, "smile": 8, "faceSymmetry": 16]
        ),

        // 11-13. 증명·프로필 (3)
        StudioPreset(
            id: "business_profile",
            name: "취업·비즈니스 프로필",
            desc: "신뢰감 있는 대칭 균형, 정장 주름 정리, 깔끔한 피부",
            category: .profile,
            swatchHexA: "#d4e1f4", swatchHexB: "#263854",
            globals: ["exposure": 5, "contrast": 10, "highlights": -10, "shadows": 16,
                      "temperature": -2, "clarity": 12, "clothesSmooth": 48, "clothesLint": 35, "studioLight": 16],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 38, "skinTexture": 60, "foggySmooth": 26, "skinDB": 30, "greaseRemove": 50,
                "darkCircles": 36, "eyeBags": 24, "nasolabial": 16, "neckRefine": 22,
                "eyeClarity": 28, "eyeWhiten": 30, "irisEnhance": 22, "teethWhite": 28,
                "eyebrowEnhance": 22, "glassesGlare": 45, "strayHair": 40,
            ]) { _, new in new },
            faceWarp: ["jawline": 8, "doubleChin": 18, "faceSymmetry": 28, "eyeSymmetry": 25, "smile": 6, "hairTopVolume": 14],
            pyramidBlemish: 32
        ),
        StudioPreset(
            id: "id_passport_clean",
            name: "증명·여권 클린",
            desc: "과한 왜곡 없이 대칭·피부톤·유분기·안경반사만 정밀 정리",
            category: .profile,
            swatchHexA: "#e9eff7", swatchHexB: "#5a769c",
            globals: ["exposure": 7, "contrast": 8, "highlights": -12, "shadows": 18, "whites": 10,
                      "temperature": 0, "tint": 0, "clarity": 10, "clothesSmooth": 35],
            faceRetouch: [
                "skinSmooth": 32, "skinTexture": 66, "skinDB": 28, "greaseRemove": 52, "skinTone": 32,
                "redness": 24, "darkCircles": 34, "blemishRemove": 32, "eyeClarity": 24,
                "eyeWhiten": 26, "glassesGlare": 60, "strayHair": 45, "neckRefine": 18,
            ],
            faceWarp: ["faceSymmetry": 24, "eyeSymmetry": 22],
            pyramidBlemish: 28
        ),
        StudioPreset(
            id: "ceo_headshot",
            name: "강사·CEO 헤드샷",
            desc: "3D 입체 윤곽, 스튜디오 키라이트, 카리스마 있는 대비감",
            category: .profile,
            swatchHexA: "#cfd6e0", swatchHexB: "#1e2430",
            globals: ["exposure": 2, "contrast": 16, "highlights": -12, "shadows": 14, "texture": 14,
                      "clarity": 16, "studioLight": 24, "studioDir": 1, "vignette": 16, "clothesSmooth": 45],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 34, "skinTexture": 64, "skinDB": 36, "greaseRemove": 54,
                "darkCircles": 32, "faceStereo": 36, "eyebrowEnhance": 26, "eyeClarity": 32,
                "eyeWhiten": 28, "irisEnhance": 28, "teethWhite": 28,
            ]) { _, new in new },
            faceWarp: ["jawline": 10, "doubleChin": 16, "faceSymmetry": 22],
            pyramidBlemish: 30
        ),

        // 14-17. 뷰티·화보 (4)
        StudioPreset(
            id: "coral_glow_beauty",
            name: "코랄 글로우 뷰티",
            desc: "복숭아 블러셔, 코랄 립, 촉촉한 물광 피부 광채",
            category: .beauty,
            swatchHexA: "#ffb8a6", swatchHexB: "#b84e44",
            globals: ["exposure": 6, "contrast": 4, "highlights": -12, "shadows": 16,
                      "temperature": 7, "vibrance": 14, "glow": 22],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 52, "skinTexture": 48, "foggySmooth": 38, "skinGlow": 34, "greaseRemove": 32,
                "darkCircles": 32, "faceStereo": 26, "lipColor": 1, "lipMakeup": 42,
                "blushTone": 1, "blush": 32, "eyeMakeup": 22, "lashLine": 28, "eyebrowEnhance": 18,
                "eyeWhiten": 30, "irisEnhance": 32, "teethWhite": 28,
            ]) { _, new in new },
            faceWarp: ["jawline": 14, "faceWidth": 8, "eyeSize": 8, "smile": 8, "faceSymmetry": 20],
            pyramidBlemish: 32
        ),
        StudioPreset(
            id: "rose_velvet_makeup",
            name: "로즈 벨벳 메이크업",
            desc: "보송한 벨벳 매트 피부, 로즈 립, 아이섀도우와 속눈썹 강조",
            category: .beauty,
            swatchHexA: "#e8a2b2", swatchHexB: "#6e2c44",
            globals: ["exposure": 2, "contrast": 12, "highlights": -14, "shadows": 10,
                      "temperature": -2, "tint": 6, "clarity": 8, "vignette": 14],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 56, "skinTexture": 44, "foggySmooth": 62, "skinDB": 44, "greaseRemove": 56,
                "darkCircles": 34, "faceStereo": 36, "lipColor": 0, "lipMakeup": 48,
                "blushTone": 0, "blush": 28, "eyeMakeup": 36, "lashLine": 38, "eyebrowEnhance": 28,
                "eyeWhiten": 30, "irisEnhance": 34, "hairGloss": 28,
            ]) { _, new in new },
            faceWarp: ["jawline": 14, "cheekbone": 12, "eyeSize": 8, "noseWidth": 6, "faceSymmetry": 20],
            pyramidBlemish: 36
        ),
        StudioPreset(
            id: "glass_skin",
            name: "글래스 스킨",
            desc: "맑고 투명한 도자기 피부 광채와 또렷한 홍채 캐치라이트",
            category: .beauty,
            swatchHexA: "#fbe8e0", swatchHexB: "#9e7c84",
            globals: ["exposure": 9, "contrast": 4, "highlights": -8, "shadows": 20, "whites": 14,
                      "temperature": -4, "tint": 4, "vibrance": 10, "glow": 26],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 58, "skinTexture": 42, "foggySmooth": 48, "skinDB": 46, "skinGlow": 42,
                "skinTemp": -6, "redness": 36, "darkCircles": 36, "eyeBrighten": 24,
                "eyeClarity": 30, "eyeWhiten": 36, "irisEnhance": 38, "lipMakeup": 24, "lipColor": 2,
            ]) { _, new in new },
            faceWarp: ["jawline": 12, "faceWidth": 6, "eyeSize": 7, "faceSymmetry": 20],
            pyramidBlemish: 38
        ),
        StudioPreset(
            id: "editorial_clean",
            name: "에디토리얼 클린",
            desc: "모공 질감을 살린 고해상도 잡지 화보와 닷지 앤 번 음영",
            category: .beauty,
            swatchHexA: "#e2cfc0", swatchHexB: "#42332a",
            globals: ["contrast": 16, "highlights": -16, "shadows": 12, "texture": 18,
                      "clarity": 16, "saturation": -6, "studioLight": 18],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 36, "skinTexture": 76, "skinDB": 52, "greaseRemove": 48,
                "darkCircles": 30, "faceStereo": 46, "eyebrowEnhance": 30, "irisEnhance": 34, "hairGloss": 30,
            ]) { _, new in new },
            faceWarp: ["jawline": 10, "cheekbone": 10, "faceSymmetry": 18],
            pyramidBlemish: 40
        ),

        // 18-21. 패션·룩북 (4)
        StudioPreset(
            id: "the_modernist",
            name: "The Modernist",
            desc: "차분한 저채도 모던 매거진 톤과 정제된 명암 대비",
            category: .fashion,
            swatchHexA: "#b8c0c8", swatchHexB: "#1f252e",
            globals: ["exposure": -2, "contrast": 18, "highlights": -14, "shadows": 8, "blacks": -10,
                      "temperature": -6, "saturation": -24, "vibrance": 10, "clarity": 16, "grain": 14, "vignette": 18],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 38, "skinTexture": 60, "skinDB": 36, "greaseRemove": 44,
                "faceStereo": 36, "eyeClarity": 26, "eyebrowEnhance": 22,
            ]) { _, new in new },
            faceWarp: ["jawline": 10, "faceWidth": 6],
            pyramidBlemish: 28
        ),
        StudioPreset(
            id: "lookbook_ecom",
            name: "Lookbook | E-com",
            desc: "의상 주름·보풀 정리, 정확한 원단 색감, 깨끗한 배경 톤",
            category: .fashion,
            swatchHexA: "#ece9e2", swatchHexB: "#5a564f",
            globals: ["exposure": 6, "contrast": 10, "highlights": -10, "shadows": 16, "whites": 12,
                      "saturation": 4, "clarity": 12, "texture": 10, "bgClean": 32,
                      "clothesSmooth": 62, "clothesLint": 45, "clothesMoire": 35, "bodySkinSmooth": 36],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 40, "skinTexture": 58, "greaseRemove": 44, "darkCircles": 28,
                "eyeClarity": 24, "hairGloss": 24, "strayHair": 36,
            ]) { _, new in new },
            faceWarp: ["jawline": 8, "shoulderSlim": 12, "waistSlim": 14],
            pyramidBlemish: 30
        ),
        StudioPreset(
            id: "urban_street_cool",
            name: "어반 스트릿 쿨",
            desc: "쿨 블루 섀도우, 디헤이즈와 또렷한 스트릿 패션 콘트라스트",
            category: .fashion,
            swatchHexA: "#7ea8c9", swatchHexB: "#182436",
            globals: ["contrast": 18, "highlights": -12, "shadows": 12, "blacks": -8, "dehaze": 16,
                      "temperature": -14, "tint": -4, "vibrance": 14, "saturation": -8, "clarity": 18,
                      "hsl_5_s": 18, "hsl_5_l": -8, "vignette": 20],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 30, "skinTexture": 66, "greaseRemove": 40, "faceStereo": 30, "eyeClarity": 26,
            ]) { _, new in new },
            faceWarp: ["jawline": 8]
        ),
        StudioPreset(
            id: "bw_portrait",
            name: "흑백 포트레이트",
            desc: "대비 강한 모노크롬 인물 화보와 필름 RealGrain",
            category: .fashion,
            swatchHexA: "#d9d9d9", swatchHexB: "#1a1a1a",
            globals: ["contrast": 22, "highlights": -6, "shadows": 8, "blacks": -10, "saturation": -100,
                      "clarity": 18, "vignette": 24, "grain": 28],
            faceRetouch: ["skinSmooth": 42, "skinTexture": 54, "skinDB": 36, "skinTone": 40,
                          "darkCircles": 28, "eyeBrighten": 10, "eyeClarity": 28, "faceStereo": 34],
            faceWarp: ["jawline": 8, "faceWidth": 6]
        ),

        // 22-24. 야외·필름 (3)
        StudioPreset(
            id: "film_mood",
            name: "코닥 골드 필름",
            desc: "따뜻한 빈티지 골드 색감과 아날로그 RealGrain",
            category: .film,
            swatchHexA: "#e2be82", swatchHexB: "#5a4228",
            globals: ["contrast": -6, "highlights": -14, "shadows": 18, "blacks": 8, "temperature": 16,
                      "tint": -4, "saturation": -12, "vibrance": 10, "clarity": 6, "vignette": 24, "grain": 34],
            faceRetouch: ["skinSmooth": 24, "skinTexture": 68, "skinTone": 20, "redness": 16, "darkCircles": 18],
            faceWarp: [:]
        ),
        StudioPreset(
            id: "fuji_pastel_snap",
            name: "후지 파스텔 스냅",
            desc: "청량한 시안·그린 파스텔 톤과 맑은 자연광 피부",
            category: .film,
            swatchHexA: "#bce3dc", swatchHexB: "#4b6d6e",
            globals: ["exposure": 6, "contrast": -4, "highlights": -16, "shadows": 20, "temperature": -6,
                      "tint": -6, "vibrance": 14, "saturation": -6, "hsl_3_h": 14, "hsl_4_s": 16, "grain": 16],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 36, "skinTexture": 58, "foggySmooth": 28, "skinTemp": 4, "darkCircles": 24,
            ]) { _, new in new },
            faceWarp: ["jawline": 6, "smile": 5]
        ),
        StudioPreset(
            id: "golden_hour_glow",
            name: "골든아워 백라이트",
            desc: "노을빛 따뜻한 색온도, 몽환적 글로우와 감성 보케",
            category: .film,
            swatchHexA: "#f7b267", swatchHexB: "#6e3226",
            globals: ["exposure": 4, "contrast": 4, "highlights": -18, "shadows": 22, "temperature": 22,
                      "tint": 6, "vibrance": 16, "glow": 36, "lensBlur": 26, "vignette": 18, "grain": 12],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 38, "skinTexture": 56, "foggySmooth": 32, "skinGlow": 24,
                "darkCircles": 24, "hairGloss": 26,
            ]) { _, new in new },
            faceWarp: ["smile": 6]
        ),
    ]

    /// Compute luminance / contrast / clipping / saturation stats on a downsampled CGImage.
    static func analyzeStats(_ image: CGImage) -> ImageToneStats {
        let w = min(128, max(1, image.width))
        let h = min(128, max(1, image.height))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return ImageToneStats()
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let n = w * h
        var hist = [Int](repeating: 0, count: 256)
        var sumLum = 0.0, sumSat = 0.0
        var clipHi = 0, clipLo = 0
        for i in 0..<n {
            let o = i * 4
            let r = Double(rgba[o]) / 255
            let g = Double(rgba[o + 1]) / 255
            let b = Double(rgba[o + 2]) / 255
            let l = Retouch.luma(r, g, b)
            sumLum += l
            let mx = max(r, max(g, b)), mn = min(r, min(g, b))
            sumSat += mx > 1e-4 ? (mx - mn) / mx : 0
            let bin = min(255, max(0, Int((l * 255).rounded())))
            hist[bin] += 1
            if l > 0.96 { clipHi += 1 }
            if l < 0.04 { clipLo += 1 }
        }
        func percentile(_ p: Double) -> Double {
            let target = Int(Double(n) * p)
            var acc = 0
            for b in 0..<256 {
                acc += hist[b]
                if acc >= target { return Double(b) / 255 }
            }
            return 1.0
        }
        return ImageToneStats(
            meanLuma: sumLum / Double(n),
            p05: percentile(0.05),
            p95: percentile(0.95),
            clipHigh: Double(clipHi) / Double(n),
            clipLow: Double(clipLo) / Double(n),
            saturation: sumSat / Double(n)
        )
    }

    /// Resolve a preset (or one-click auto) into concrete global/retouch/warp dicts.
    static func resolve(_ preset: StudioPreset, stats: ImageToneStats, hasFace: Bool)
        -> (globals: [String: Double], retouch: [String: Double], warp: [String: Double], pyramid: Double)
    {
        if preset.isAuto {
            let range = max(0.05, stats.p95 - stats.p05)
            func cl(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, v)).rounded() }
            let globals: [String: Double] = [
                "exposure": cl((0.52 - stats.meanLuma) * 120, -30, 34),
                "contrast": cl((0.62 - range) * 55, -14, 24),
                "highlights": cl(-stats.clipHigh * 260, -32, 8),
                "shadows": cl((0.06 - stats.clipLow) * 160 + 8, -10, 32),
                "temperature": 3,
                "saturation": cl((0.16 - stats.saturation) * 120, -12, 14),
                "clarity": 8,
                "vignette": 6,
            ]
            if hasFace {
                var r = portraitBaseRetouch
                r["skinSmooth"] = 34; r["skinTone"] = 30
                return (globals, r, portraitBaseWarp, 25)
            }
            return (globals, [:], [:], 0)
        }
        if hasFace {
            return (preset.globals, preset.faceRetouch, preset.faceWarp, preset.pyramidBlemish)
        }
        return (preset.globals, [:], [:], 0)
    }

    // MARK: - Persistent Custom Presets

    private static var storeURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("XynxPixPro", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("presets.json")
    }

    static func loadCustomPresets() -> [StudioPreset] {
        guard let data = try? Data(contentsOf: storeURL),
              let list = try? JSONDecoder().decode([StudioPreset].self, from: data) else { return [] }
        return list
    }

    static func saveCustomPresets(_ list: [StudioPreset]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }

    static func exportCustomPresetsJSON(_ list: [StudioPreset]) -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? enc.encode(list)
    }

    static func importCustomPresetsJSON(_ data: Data) -> [StudioPreset] {
        guard let decoded = try? JSONDecoder().decode([StudioPreset].self, from: data) else { return [] }
        return decoded.map { p in
            var copy = p
            copy.isCustom = true
            copy.isAuto = false
            return copy
        }
    }

    // MARK: - Subject-Specific Portrait Recipes (여성 / 남성 / 어린이 / 시니어)

    static func subjectProfileRecipe(_ profile: SubjectProfile)
        -> (retouch: [String: Double], warp: [String: Double], pyramid: Double)
    {
        switch profile {
        case .female:
            return (
                retouch: [
                    "skinSmooth": 42, "skinTexture": 50, "foggySmooth": 38, "skinDB": 32,
                    "greaseRemove": 35, "skinTone": 36, "redness": 24, "darkCircles": 26,
                    "blemishRemove": 28, "nasolabial": 16, "eyeWrinkles": 14, "neckRefine": 18,
                    "faceStereo": 26, "eyeBrighten": 18, "eyeClarity": 26, "eyeWhiten": 26,
                    "irisEnhance": 24, "teethWhite": 24, "hairGloss": 26,
                ],
                warp: ["jawline": 12, "faceWidth": 8, "eyeSize": 7, "noseWidth": 4, "smile": 5],
                pyramid: 30
            )
        case .male:
            return (
                retouch: [
                    "skinSmooth": 24, "skinTexture": 70, "foggySmooth": 16, "skinDB": 24,
                    "greaseRemove": 52, "skinTone": 22, "redness": 20, "darkCircles": 24,
                    "blemishRemove": 32, "nasolabial": 10, "eyeWrinkles": 8, "neckRefine": 12,
                    "faceStereo": 22, "eyeBrighten": 12, "eyeClarity": 24, "eyeWhiten": 22,
                    "irisEnhance": 18, "teethWhite": 20, "hairGloss": 16,
                ],
                warp: ["jawline": 8, "faceWidth": 4, "doubleChin": 14],
                pyramid: 32
            )
        case .child:
            return (
                retouch: [
                    "skinSmooth": 10, "skinTexture": 75, "foggySmooth": 8, "skinDB": 10,
                    "greaseRemove": 12, "skinTone": 14, "redness": 12, "darkCircles": 6,
                    "blemishRemove": 14, "eyeBrighten": 10, "eyeClarity": 14, "irisEnhance": 12,
                ],
                warp: [:],
                pyramid: 10
            )
        case .senior:
            return (
                retouch: [
                    "skinSmooth": 22, "skinTexture": 72, "foggySmooth": 14, "skinDB": 28,
                    "greaseRemove": 28, "skinTone": 28, "redness": 20, "darkCircles": 22,
                    "blemishRemove": 26, "nasolabial": 24, "eyeWrinkles": 20, "neckWrinkles": 18,
                    "neckRefine": 28, "eyeBrighten": 14, "eyeClarity": 20, "eyeWhiten": 24,
                    "teethWhite": 18,
                ],
                warp: ["doubleChin": 12],
                pyramid: 24
            )
        }
    }

    // MARK: - Live RGB + Luma 64-bin Histogram

    static func computeHistogram(_ image: CGImage) -> HistogramData {
        let w = min(160, max(1, image.width))
        let h = min(160, max(1, image.height))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return .empty
        }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var rBins = [Int](repeating: 0, count: 64)
        var gBins = [Int](repeating: 0, count: 64)
        var bBins = [Int](repeating: 0, count: 64)
        var lBins = [Int](repeating: 0, count: 64)
        let n = w * h
        for i in 0..<n {
            let o = i * 4
            let r = Int(rgba[o])
            let g = Int(rgba[o + 1])
            let b = Int(rgba[o + 2])
            let l = min(255, (54 * r + 183 * g + 19 * b) >> 8)
            rBins[r >> 2] += 1
            gBins[g >> 2] += 1
            bBins[b >> 2] += 1
            lBins[l >> 2] += 1
        }
        // Normalize against 96th-percentile peak so clipped white/black backgrounds don't squash midtones
        var allCounts = rBins + gBins + bBins + lBins
        allCounts.sort()
        let refPeak = max(1, allCounts[min(allCounts.count - 1, Int(Double(allCounts.count) * 0.96))])
        let inv = 1.0 / Float(refPeak)
        func norm(_ arr: [Int]) -> [Float] { arr.map { min(1.0, Float($0) * inv) } }
        return HistogramData(r: norm(rBins), g: norm(gBins), b: norm(bBins), luma: norm(lBins))
    }

    // MARK: - EXIF Orientation Normalization (1..8)

    /// Load an image URL and bake any EXIF orientation metadata (1..8) into upright pixels.
    static func loadOrientedImage(url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return loadOrientedImage(source: src)
    }

    /// Decode the exact bytes that were hashed when pinning a local project source.
    static func loadOrientedImage(data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return loadOrientedImage(source: src)
    }

    private static func loadOrientedImage(source src: CGImageSource) -> CGImage? {
        guard let raw = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let orientation = (props?[kCGImagePropertyOrientation] as? Int)
            ?? ((props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFOrientation] as? Int)
            ?? 1
        return orientImage(raw, orientation: orientation)
    }

    /// Bake EXIF orientation (1 = upright .. 8 = 90° CCW) into an upright CGImage.
    static func orientImage(_ img: CGImage, orientation: Int) -> CGImage {
        guard orientation >= 2 && orientation <= 8 else { return img }
        let w = img.width, h = img.height
        let swapAxes = (orientation >= 5 && orientation <= 8)
        let outW = swapAxes ? h : w
        let outH = swapAxes ? w : h
        let cs = ColorManagement.workingSpace(for: img)
        guard let ctx = CGContext(
            data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return img }

        let fw = CGFloat(w), fh = CGFloat(h)
        // Explicit CoreGraphics (y-up) affine matrices: x' = a*x + c*y + tx, y' = b*x + d*y + ty
        let t: CGAffineTransform
        switch orientation {
        case 2: // flip horizontal: (x, y) -> (fw - x, y)
            t = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: fw, ty: 0)
        case 3: // rotate 180: (x, y) -> (fw - x, fh - y)
            t = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: fw, ty: fh)
        case 4: // flip vertical: (x, y) -> (x, fh - y)
            t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: fh)
        case 5: // transpose: (x, y) -> (fh - y, fw - x)
            t = CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: fh, ty: fw)
        case 6: // rotate 90 CW (iPhone portrait): (x, y) -> (y, fw - x)
            t = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: fw)
        case 7: // transverse: (x, y) -> (y, x)
            t = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 8: // rotate 90 CCW: (x, y) -> (fh - y, x)
            t = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: fh, ty: 0)
        default:
            t = .identity
        }
        ctx.concatenate(t)
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: fw, height: fh))
        return ctx.makeImage() ?? img
    }

    // MARK: - Bundled Sample Portraits (for Preset Preview Cards & Quick Demo)

    static func bundledSampleURL(named fileName: String) -> URL? {
        var candidates: [URL] = []
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("samples").appendingPathComponent(fileName))
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("Resources/samples").appendingPathComponent(fileName))
        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(execDir.appendingPathComponent("../Resources/samples/\(fileName)").standardizedFileURL)
        }
        return candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) })
    }

    static func loadBundledSample(named fileName: String) -> CGImage? {
        guard let url = bundledSampleURL(named: fileName) else { return nil }
        return loadOrientedImage(url: url)
    }

    // MARK: - AI Color Look Transfer (Reference Photo → Non-Destructive Sliders)

    private struct ColorLookProfile {
        var meanLuma: Double
        var stdLuma: Double
        var meanR: Double, meanG: Double, meanB: Double
        var meanSat: Double
        var p05: Double, p95: Double
        var bandSat: [Double]   // 8 HSL bands
    }

    private static func extractColorProfile(_ image: CGImage) -> ColorLookProfile {
        let w = min(128, max(1, image.width))
        let h = min(128, max(1, image.height))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return ColorLookProfile(meanLuma: 0.5, stdLuma: 0.2, meanR: 0.5, meanG: 0.5, meanB: 0.5,
                                    meanSat: 0.16, p05: 0.05, p95: 0.95, bandSat: Array(repeating: 0, count: 8))
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let n = w * h
        var sumL = 0.0, sumL2 = 0.0, sumR = 0.0, sumG = 0.0, sumB = 0.0, sumSat = 0.0
        var hist = [Int](repeating: 0, count: 256)
        var bandSum = [Double](repeating: 0, count: 8)
        var bandCnt = [Double](repeating: 0, count: 8)
        let centers: [Double] = [0.0, 0.0833, 0.1667, 0.3333, 0.5000, 0.6667, 0.7778, 0.8889]

        for i in 0..<n {
            let o = i * 4
            let r = Double(rgba[o]) / 255
            let g = Double(rgba[o + 1]) / 255
            let b = Double(rgba[o + 2]) / 255
            let l = Retouch.luma(r, g, b)
            sumL += l; sumL2 += l * l
            sumR += r; sumG += g; sumB += b
            let mx = max(r, max(g, b)), mn = min(r, min(g, b))
            let d = mx - mn
            let sat = mx > 1e-4 ? d / mx : 0
            sumSat += sat
            hist[min(255, max(0, Int((l * 255).rounded())))] += 1
            if d > 0.03 {
                var hue = 0.0
                if mx == r { hue = ((g - b) / d).truncatingRemainder(dividingBy: 6) }
                else if mx == g { hue = (b - r) / d + 2 }
                else { hue = (r - g) / d + 4 }
                hue /= 6
                if hue < 0 { hue += 1 }
                var bestBand = 0, bestDist = 1.0
                for k in 0..<8 {
                    let dd = min(abs(hue - centers[k]), 1.0 - abs(hue - centers[k]))
                    if dd < bestDist { bestDist = dd; bestBand = k }
                }
                bandSum[bestBand] += sat
                bandCnt[bestBand] += 1
            }
        }
        let invN = 1.0 / Double(max(1, n))
        let meanL = sumL * invN
        let varL = max(0, sumL2 * invN - meanL * meanL)
        func pct(_ p: Double) -> Double {
            let t = Int(Double(n) * p); var acc = 0
            for i in 0..<256 { acc += hist[i]; if acc >= t { return Double(i) / 255 } }
            return 1.0
        }
        let bSat = (0..<8).map { bandCnt[$0] > 8 ? (bandSum[$0] / bandCnt[$0]) : 0.0 }
        return ColorLookProfile(
            meanLuma: meanL, stdLuma: sqrt(varL),
            meanR: sumR * invN, meanG: sumG * invN, meanB: sumB * invN,
            meanSat: sumSat * invN, p05: pct(0.05), p95: pct(0.95), bandSat: bSat
        )
    }

    /// Match the color look (exposure, contrast, shadow/highlight endpoints, WB, saturation,
    /// and 8-band HSL saturation balance) of `reference` onto `source`, returning editable global sliders.
    static func matchColorLook(source: CGImage, reference: CGImage, strength: Double = 1.0) -> [String: Double] {
        let s = extractColorProfile(source)
        let r = extractColorProfile(reference)
        let k = max(0, min(1, strength))
        func cl(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, v * k)).rounded() }

        let dLuma = r.meanLuma - s.meanLuma
        let dStd  = r.stdLuma - s.stdLuma
        let sWarm = (s.meanR - s.meanB)
        let rWarm = (r.meanR - r.meanB)
        let sTint = s.meanG - 0.5 * (s.meanR + s.meanB)
        let rTint = r.meanG - 0.5 * (r.meanR + r.meanB)
        let dSat  = r.meanSat - s.meanSat

        var out: [String: Double] = [
            "exposure":    cl(dLuma * 95, -45, 45),
            "contrast":    cl(dStd * 180, -40, 45),
            "highlights":  cl((r.p95 - s.p95) * 90, -45, 35),
            "shadows":     cl((r.p05 - s.p05) * 140, -30, 45),
            "whites":      cl((r.p95 - s.p95) * 60, -30, 30),
            "blacks":      cl((r.p05 - s.p05) * 90, -35, 35),
            "temperature": cl((rWarm - sWarm) * 240, -45, 45),
            "tint":        cl((rTint - sTint) * 260, -35, 35),
            "saturation":  cl(dSat * 220, -100, 45),
            "vibrance":    cl(dSat * 140, -35, 40),
        ]
        // Detect monochrome reference cleanly
        if r.meanSat < 0.035 && k > 0.5 {
            out["saturation"] = (-100 * k).rounded()
            out["vibrance"] = 0
        } else {
            // Subtle per-band HSL saturation transfer for dominant color bands
            for b in 0..<8 {
                if r.bandSat[b] > 0.05 && s.bandSat[b] > 0.05 {
                    let delta = cl((r.bandSat[b] - s.bandSat[b]) * 160, -40, 40)
                    if abs(delta) >= 4 { out["hsl_\(b)_s"] = delta }
                }
            }
        }
        return out
    }
}
