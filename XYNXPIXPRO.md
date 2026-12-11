# XynxPixPro (local 브랜치)

네이티브 macOS 앱의 코어 단계. **동등 재구현** 노선을 따른다:
web 브랜치가 확립한 Evoto 셰이더 **수식 재구현**(모델이 아니라 수식·상수)과
오픈 검출 모델(MediaPipe Tasks, 네이티브)로 web과 동일한 보정 파이프라인을
네이티브에서 구동한다.

## 노선 전환 (dunnite 추론 폐기)

초기 계획은 pixcook 아카이브를 복호해 Evoto의 dunnite 모델을 그대로
실행하는 것이었으나, 정적·동적·오프라인 세 경로 모두 단일 난독 로더
(`0x100a4f368` / 가중치 커스텀 코덱 + 안티탬퍼 워치독)에서 막히는 것이
확정됐다(pix-fixer `analysis/DUNNITE_OFFLINE_RECONSTRUCTION_VERDICT_20261209.md`,
`EVOTO_LIVE_CAPTURE_ANTITAMPER_VERDICT_20261209.md`). 따라서 정확한 Evoto
모델 재사용은 포기하고, web과 같은 **동등 기능 재구현**으로 간다.

## 현재 (CLI 코어 — 분석 도구로 유지)

```bash
swift build
.build/debug/XynxPixPro list
.build/debug/XynxPixPro verify /Applications/Evoto.app/Contents/Resources/pixcook
.build/debug/XynxPixPro decrypt <archive> <hashId> <output>
bash scripts/package-app.sh   # release build + dist/XynxPixPro.app (ad-hoc signed)
```

- `list`: 즉시값 hashId→멤버 매핑 센서스 32개 출력
- `decrypt`: md5_key 멤버는 복호+무결성 검증, 223 클러스터는
  정적 XOR 변환(`dunn` 마커 확인), 나머지는 원본 통과
- `verify`: 전체 멤버 순회 — 실측 `members=2555 md5_key_ok=945 qrcai_dunn=223`

이 복호 CLI는 분석/검증용으로만 남긴다(추론 엔진 입력 아님).

## 다음 단계 (동등 재구현)

1. **수식 코어 이식**: web `web/js/core/`의 순수 함수(retouch/warp)를
   Swift로 1:1 이식. 라이선스 경계 안의 수식 재구현. (진행: `Retouch.swift`)
2. **검출 모델**: MediaPipe Tasks — Face Landmarker, Image Segmenter
   (selfie_multiclass), Pose Landmarker. web의 MediaPipe 번들과 동일 모델군.
   (진행: `Detection.swift` 추상화 + `MediaPipeDetector.swift` 실제 구현)
3. **렌더러**: Metal 셰이더로 web의 WebGL2 합성 패스를 이식
   (warp → spotless → 주파수 리터치 → 블렌드), 상수는 `EVOTO_CONSTS` 공유.
   (완료: `MetalShaders.swift` MSL 5패스 + `MetalRenderer.swift` 패스 그래프)
4. **마스크 생성**: 랜드마크 → 얼굴 파트 마스크 텍스처.
   (완료: `MaskShapes.swift` 지오메트리 + `MaskRasterizer.swift` 래스터라이저)
5. **오케스트레이터 + CLI**: CGImage→검출→워프→마스크→렌더→CGImage.
   (완료: `Pipeline.swift`, `Palette.swift`, `render` 서브커맨드)
6. **GUI/앱 (진행 중)**: macOS SwiftUI 프런트엔드 착수. 단일 SwiftPM 실행
   파일에 앱 진입점 추가(`GUIApp.swift`·`GUIViews.swift`), `main.swift`가
   서브커맨드 없이 실행되면 `XynxPixApp.main()`으로 창을 띄운다. 아래 참조.

### 파이프라인 상태 (SwiftPM CLI — 런타임 검증 완료)

`Retouch`·`Warp`·`Detection`(추상화)·`MetalShaders`·`MetalRenderer`·
`MaskShapes`·`MaskRasterizer`·`Pipeline`·`Palette`가 모두 빌드되고,
`render` 서브커맨드로 엔드투엔드 동작을 확인했다:

```bash
swift build
.build/debug/XynxPixPro render <in.png> <out.png> --exposure 8 --grain 25 ...
XYNX_SYNTH_FACE=1 .build/debug/XynxPixPro render <in.png> <out.png>   # 합성 얼굴로 마스크·얼굴 리터치 경로 검증
```

- 무파라미터 렌더는 입력과 픽셀 평균 동일(충실한 패스스루), 파라미터 적용 시 변화.
- 합성 얼굴(`XYNX_SYNTH_FACE`)로 마스크 빌드→6마스크 워프→얼굴 인식 합성까지
  크래시 없이 동작 확인. MSL은 런타임 `makeLibrary(source:)`로 유효성 확인.

### 앱 타깃 (macOS SwiftUI) — 진행 중

플랫폼은 **macOS**로 결정. Xcode 프로젝트를 새로 만드는 대신, 코어를 그대로
둔 채 같은 SwiftPM 실행 타깃에 SwiftUI 진입점을 추가해 `swift build`가
컴파일 체크로 계속 동작하도록 했다. 분리 라이브러리/퍼블릭화 리팩터 없이
같은 타깃(internal 접근)에서 코어를 직접 쓴다.

```bash
swift build && swift run XynxPixPro        # 또는 서브커맨드 없이 실행 → GUI
```

- **진입**: `main.swift`가 서브커맨드가 없거나 `gui`면 `XynxPixApp.main()` 호출.
  `AppDelegate`가 `setActivationPolicy(.regular)`로 Dock 표시·포그라운드 활성화.
- **모델**(`GUIApp.swift` `AppModel`): 사진 열기(`NSOpenPanel`), 프리뷰는
  1600px 다운스케일 소스로 라이브 렌더(serial 큐 + generation 드롭), 내보내기는
  풀해상도 재렌더(`NSSavePanel`→PNG/JPEG). 슬라이더는 dict 바인딩으로 즉시 렌더.
- **UI**(`GUIViews.swift`): 좌측 프리뷰 + 우측 슬라이더(톤/효과/배경·조명/
  얼굴 리터치·형태/비교 분할). 슬라이더 키·범위는 `MetalUniforms`와 일치
  (톤 -100~100, 효과·리터치 0~100).
- **검출(실제, 기본)**: `OnnxDetector.swift` — web과 **동일한 MediaPipe 오픈
  모델**(BlazeFace short-range 검출기 + 478 Face Mesh + selfie_multiclass
  세그)을 ONNX Runtime으로 돌린다. iOS/web 런타임이 내부에서 하던 MediaPipe
  그래프(레터박스 → 896 SSD 앵커 디코딩 → weighted NMS → 회전 ROI 크롭 →
  478 메시 → 좌표 역매핑)를 Swift로 재구현했다. `Warp.LM`/`MaskShapes`가 읽는
  478 인덱스를 그대로 채우므로 재매핑이 필요 없다. 세그는 person(=1−bg)·hair·
  clothes 평면을 배경·조명 효과에 공급한다. `AppModel`이 모델을 1회 로드해
  모든 사진에 재사용하고, 로드 실패 시 Vision으로 폴백한다.
  런타임: `Sources/ORTShim`(ORT C++ API에 순수 C 표면을 씌운 셰임) +
  `OrtRuntime.swift`(Swift 래퍼). dylib는 `Vendor/onnxruntime`(공식 macOS
  arm64 1.32.0, MIT)에서 가져오며 `scripts/fetch-onnxruntime.sh`로 내려받는다.
  모델은 `Resources/models/*.onnx`(web의 `.task`/`.tflite`를 tf2onnx로 변환).
  검증: `DYLD_LIBRARY_PATH=Vendor/onnxruntime/lib XYNX_ONNX=1 … detect/render …`.
- **검출(대체)**: `VisionDetector.swift` — Apple Vision(외부 의존성 0). Vision
  76점을 478 인덱스 그룹에 재매핑하는 폴백 경로. ONNX 모델이 없을 때 쓴다.
  좌우는 이미지 기준(subject-left=image-right) 스왑, 오벌은 턱선+이마 반타원
  으로 합성.
- **번들**: `scripts/make-macos-app.sh`가 `XynxPixPro.app`(Info.plist +
  NSPrincipalClass=NSApplication)을 만든다. 맨 실행 파일을 터미널에서 띄우면
  AppKit 런루프가 유지되지 않아 창이 안 뜨므로, `open ./XynxPixPro.app`로 띄운다.
  **남은 것(미세)**: 앱 아이콘(.icns)·서명 배포, 다중 얼굴 개별 파라미터 UI.

### Metal 다패스 렌더러 (P0-5 / P1-6 / P3 확장 완료)

- `MetalShaders.swift`와 `MetalRenderer.swift`는 단일 `composite` 구조를 6단계 다패스 그래프로 분리해 구동한다:
  1. **Pass 1 (`fs_mesh`)**: 랜드마크 워프 메시로 소스와 8종 마스크 텍스처(RGBA 알파 채널 보존) 정렬.
  2. **Pass 2 (`fs_median` + `fs_blur`)**: 1/4 해상도 3×3 median, narrow/wide separable gaussian.
  3. **Pass 3 (`fs_pass_spotless`)**: 방향별 Spotless + 8방향 이방성 가드 + 유분기(`Grease`) 억제 + 닷지 앤 번 음영 균일화(`SkinDB`).
  4. **Pass 4 (`fs_pass_retouch`)**: `RetouchHLFreq` + `RetouchFoggy`(분산 기반 스무딩 + G채널 고역 샤프닝) + 홍조 + 주름(팔자, 눈가, 수평 방향성 `NeckLineV3` 목주름) + 다크서클/이중턱.
  5. **Pass 5 (`fs_pass_blend`)**: `LayerBlend` 5모드(Normal, Multiply, Screen, Darken, Lighten) 기반 메이크업(립·블러셔·아이섀도우·속눈썹), `FaceStereo`(3D 입체 윤곽), `EyeWhiten`(공막 미백), `IrisEditing`(홍채 강조), 치아 미백 및 치간 틈 보정(`teethRefine`), `HairGloss`(모발 윤기), `HairSeam`(가르마 보정), 손·바디 피부(`bodySkin`), 의상 주름.
  6. **Pass 6 (`fs_pass_final`)**: 16탭 보겔 디스크 커널 `LensBlur` 보케(전경 블리드 억제), 스튜디오 조명(Screen/Normal/Lighten), `Glow` 하이라이트 블룸, 색감 그레이딩, 비네팅, `RealGrain`(BT.601 YUV + Catmull-Rom), Before/After Split.
- `MetalUniforms`는 인물별 10개 vec4 블록(`A~J × 32 = 1280 floats`, 5120B `MTLBuffer`)과 전역 46 floats + 8밴드 HSL(32 floats)을 공급한다.

### 멀티스케일 피라미드 잡티 인페인팅 (`PyramidInpainter.swift`)

- Coarse-to-Fine 피라미드 PatchMatch 인페인터(`calCutSize` → `pyramidInit` → `pyramidFillFirstLayer` → `pyramidPyrUp` → 7×7 패치 `propagation`/`randomFill`/`calDist`/`pyramidInpaint7_7` → `lastLayerRescale`)를 순수 Swift로 구현했다.
- `Pipeline` Pass 0에서 수동 스팟 힐링 클릭(`[HealSpot]`)과 자동 대형 잡티 검출(`pyramidBlemish`)을 모두 처리한다. 릴리스 빌드 기준 96×96 ROI 인페인팅 **0.9 ms**.

### Face ROI 캐시 · ONNX 확장 · 마스크 생성 (`Detection.swift`, `OnnxDetector.swift`, `MaskRasterizer.swift`)

- `FaceROICache`: 사진 로드 시 1회 검출·파싱·마스크 래스터라이즈를 수행해 캐시하고, 이후 라이브 슬라이더 조작과 원본 해상도 내보내기에서 재사용한다.
- `OnnxDetector`: `selfie_multiclass.onnx`에서 `bodySkin`/`faceSkin` 평면을 추가 노출하고, 선택적 오픈소스 모델 `face_parsing.onnx`(BiSeNet 19-class) 및 `portrait_matting.onnx`(MODNet 512×512)가 `Resources/models/`에 있으면 자동 활성화, 없으면 기존 MediaPipe 경로로 폴백한다(`scripts/fetch-open-models.sh` 제공).
- `MaskShapes.swift` / `MaskRasterizer.swift`: O(1) 3패스 슬라이딩 윈도우 가우시안 블러로 최적화(릴리스 128×128 전 채널 **10.2 ms**), 공막(`mask.a`), 홍채(`under.b`), 가르마(`under.a`), 치간 틈(`wrinkle.a`), T존(`detail.a`), 바디 피부(`scene.a`), 3D 입체 가이드(`stereo.rg`) 채널과 `FaceParsingMask` 픽셀 정제를 지원한다.

### macOS SwiftUI 프로 다크 스튜디오 GUI 및 자가 검증 (`Presets.swift`, `GUIApp.swift`, `GUIViews.swift`, `SelfTest.swift`)

- **4영역 다크 스튜디오 워크스페이스**:
  - **상단 바**: 좌측 패널 토글, 다중 사진 불러오기(`⌘O`), 선형 실행 취소·다시 실행(`⌘Z`/`⇧⌘Z`), 이동·수동 스팟 힐링·전/후 분할 비교(`⌘B`) 도구, `AI 자동` 원클릭 버튼, 중앙 `라이브러리`/`보정` 모드 전환, 우측 보정값 복사·붙여넣기(`⇧⌘C`/`⇧⌘V`), 초기화 및 골드 `내보내기` 설정 시트(JPEG/PNG/HEIC, 품질, 리사이즈, 접미사, 단일 `⌘E`·일괄 `⇧⌘E`).
  - **좌측 사이드바**: `프리셋`(내장 7종 + 원클릭 자동 톤 분석 + 검색 + 사용자 커스텀 프리셋 영구 저장 및 JSON 가져오기/내보내기 + 하단 `인물 보정 강도` 슬라이더)과 클릭 점프 가능한 선형 `히스토리` 탭.
  - **중앙 뷰포트 및 하단 필름스트립**: 순수 블랙 배경, 트랙패드 핀치 줌(`MagnifyGesture`) 및 버튼 줌(`맞춤`/`1:1`/`50%~300%`, `⌘0`/`⌘1`/`⌘=`/`⌘-`, 더블클릭 토글), 패닝, 전체 세로선 드래그 가능한 전/후 분할 비교(`원본`/`보정` 배지), 클릭 선택 가능한 얼굴 영역 오버레이(`⇧⌘F`), 스팟 힐링 실시간 브러시 호버 링, EXIF 1~8 자동 회전 정규화, 실시간 Metal GPU 렌더 시간 배지, 하단 필름스트립(필터·정렬·플래그·5성급 평점·수정 배지·우클릭 제거).
  - **우측 인스펙터 및 수직 아이콘 레일**: `AI`, `색감`(실시간 RGB·휘도 64구간 히스토그램, AI 화이트밸런스·AI 노출, 흰색·검정 계열, 질감·디헤이즈·생동감, 8색 HSL 컬러 믹서), `인물 보정`(대상 프로파일 `여성`/`남성`/`어린이`/`시니어`, 최대 32명 `모두`/`개별`, `마스터 슬라이더`, 이마·미간 주름, 눈밑 지방 제거·애교살 보존, 입술 각질 완화, 수염 보호 포함 6개 접이식 섹션), `헤어`, `바디·의상`(보풀·잡티 제거, 의류 크로마 모아레 제거 포함), `배경·조명`(단색·스튜디오 그라데이션·커스텀 이미지 배경 교체 및 경계 정제 포함), `크롭·회전`(`CropTransform.swift` — 비율 프리셋·증명/여권 규격, AI 눈 수평 자동 회전, AI 인물/증명 프레이밍, 90° 회전·반전·미세 각도), `스팟 힐링` 8종 카테고리.
- **성능 최적화**: `MetalRenderer` 중간 렌더 타깃·메시 버퍼 풀링 + 무워프(`isIdentityWarp`) 시 9패스 스킵 + `Pipeline` 사진별 GPU 소스·마스크·인페인트 세션 LRU 캐싱으로 슬라이더 드래그 시 CPU 재디코드 및 GPU 재업로드 제거.
- 내장 테스트: `XynxPixPro.app/Contents/MacOS/XynxPixPro selftest` (`passed=47 failed=0`).

### 검출 연동 (MediaPipe Tasks Vision)

- `Detection.swift`는 MediaPipe import 없는 **순수 추상화**다: `PortraitDetecting`
  프로토콜, 결과 타입(`DetectedFace`/`SegmentationMask`/`PoseResult`/
  `DetectionResult`), 좌표·bbox·다운스케일 헬퍼(`Detection.*`), 테스트용
  `NullDetector`. 계약은 web `web/js/face/{detector,pose,segmenter}.js`와 일치
  (얼굴 최대 6·랜드마크 ≥400·면적순 정렬, 포즈 33점 conf 0.4, 세그
  selfie_multiclass 클래스 0~5, person=1−bg). SPM CLI 패키지에서 그대로 빌드된다.
- `MediaPipeDetector.swift`는 `#if canImport(MediaPipeTasksVision) &&
  canImport(UIKit)`로 감싼 **실제 구현**이라, MediaPipeTasksVision이 링크된
  앱 타깃에서만 컴파일되고 CLI `swift build`는 건너뛴다.
- 앱 타깃(Xcode) 의존성 추가: SPM은 `github.com/google-ai-edge/mediapipe`에서
  `MediaPipeTasksVision` 프로덕트를 추가하거나, CocoaPods
  `pod 'MediaPipeTasksVision'`. 바이너리 프레임워크는 iOS 중심이라
  네이티브 macOS CLI 코어 패키지에는 넣지 않고 앱 타깃에만 링크한다.
- 모델 파일: web의 오픈 번들(`web/vendor/models/face_landmarker.task`,
  `pose_landmarker_lite.task`, `selfie_multiclass_256x256.tflite`)을 앱 번들에
  그대로 넣고 경로를 `MediaPipeDetector(faceModelPath:poseModelPath:segModelPath:)`에
  전달한다. 이들은 MediaPipe 오픈 모델이며 Evoto 바이너리가 아니다(경계 밖).

## 라이선스 경계

추출된 Evoto 모델/셰이더 바이너리는 저장소에 포함하지 않는다.
수식·상수·파이프라인 구조의 재구현만 허용한다. 복호 CLI가 읽는 pixcook
아카이브는 사용자의 로컬 Evoto 설치본이며 저장소에 넣지 않는다.
