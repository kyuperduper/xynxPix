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
   (진행: `MetalShaders.swift` MSL 5패스 + `MetalRenderer.swift` 패스 그래프)
4. **GUI (SwiftUI)**: 사진 열기, 인물 선택, 효과 슬라이더, 내보내기.

### Metal 렌더러 (web gl 이식)

- `MetalShaders.swift`는 web `gl/shaders.js`의 5개 셰이더(mesh-warp, blur,
  median, composite)를 MSL로 1:1 이식한 소스 문자열이다. `EVOTO_CONSTS`는
  `Retouch.EvotoConsts`에서 보간해 삽입하므로 WebGL2와 수식·상수가 어긋나지
  않는다.
- `MetalRenderer.swift`는 `gl/renderer.js`의 패스 그래프를 그대로 옮긴다:
  mesh 워프 → 마스크 워프(1b) → 1/4 해상도 median+가우시안(+wide) → composite,
  13개 텍스처·per-face 유니폼(A~F×6)·팔레트 바인딩, 결정적 mulberry32 노이즈,
  RGBA 리드백. `MetalUniforms.buildFaceUniforms/buildGlobals`는 web
  `buildFaceUniforms/buildUniforms`를 미러한다.
- MSL은 런타임 `makeLibrary(source:)`에서 컴파일·검증된다(디바이스 필요).
  빌드타임 `xcrun metal` AOT 검증은 Metal Toolchain 컴포넌트가 있어야 한다
  (`xcodebuild -downloadComponent MetalToolchain`).
- 남은 것: 랜드마크→마스크 텍스처 생성(web `face/masks.js`·`mask_shapes.js`
  이식)과 GUI 연결. 렌더러는 완성된 마스크 텍스처를 입력으로 받는다.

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
