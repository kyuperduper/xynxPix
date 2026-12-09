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
2. **검출 모델**: MediaPipe Tasks(네이티브 macOS/iOS) — Face Landmarker,
   Image Segmenter(selfie_multiclass), Pose Landmarker. web의 MediaPipe
   번들과 동일 모델군.
3. **렌더러**: Metal 셰이더로 web의 WebGL2 합성 패스를 이식
   (warp → spotless → 주파수 리터치 → 블렌드), 상수는 `EVOTO_CONSTS` 공유.
4. **GUI (SwiftUI)**: 사진 열기, 인물 선택, 효과 슬라이더, 내보내기.

## 라이선스 경계

추출된 Evoto 모델/셰이더 바이너리는 저장소에 포함하지 않는다.
수식·상수·파이프라인 구조의 재구현만 허용한다. 복호 CLI가 읽는 pixcook
아카이브는 사용자의 로컬 Evoto 설치본이며 저장소에 넣지 않는다.
