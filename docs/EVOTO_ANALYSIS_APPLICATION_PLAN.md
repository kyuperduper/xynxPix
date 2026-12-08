# Evoto 분석(pix-fixer) 적용 계획

로컬 설치본 `/Applications/Evoto.app`을 정적 분석한 결과
(`/Volumes/2TB/codes/600_Tools/pix-fixer`) 중 XynxPix에
적용할 가치가 있는 것들을 정리한다. 분석 근거 문서가 있는
항목만 인용한다.

## 주의: 라이선스 경계

- Evoto 모델 바이너리(pixcook 추출물)와 셰이더 원문은
  추출 저작물이다. 이 저장소(MIT)에 그대로 넣지 않는다.
- 적용 방식은 **수식·상수·파이프라인 구조의 재구현**으로 한정한다.
  아래 항목들은 전부 그 원칙으로 구현 가능하다.
- ONNX 모델을 ORT Web으로 실행하는 방안은 기술적으로 가능하지만
  모델 재배포 문제가 있어 기본 계획에서 제외한다 (아래 P2 참조).

## 현황 대조

| 영역 | XynxPix 현재 | Evoto 원본 (분석 확정) |
|---|---|---|
| 스킨 마스크 | 랜드마크 폴리곤 래스터 | HSV 하드 threshold + 적응형 Mahalanobis |
| 주파수 분리 | gauss 1장 + wide 1장, 선형 감쇠 | median+gauss 이중 저주파, LUT 재매핑, 분산 가중(theta=0.1), diff clamp |
| 잡티 제거 | dark/red smoothstep 휴리스틱 | 밝기 방향별 spotless (어두운 잡티↑/밝은 잡티↓), LUT 임계 |
| 합성 | 단일 composite에서 선형 mix 누적 | 레이어 블렌드 5모드 + 알파 마스크 전이 |
| 그레인 | hash21 화이트 노이즈 | YUV 공간 + Catmull-Rom 노이즈 텍스처 샘플링 |
| 파이프라인 구조 | warp → blur → composite 3패스 | inference → spotless → retouch → blend 다단계 |
| 워프 | splat 필드 → 메시 변위 | CPU affine 행렬을 `a_position`으로 공급, UVMapWarp는 최종 UV만 생성 |
| 프리셋 | 자체 6종 | 효과 레지스트리 106종 구성 + 필터 76종 (파라미터 값은 JSON에 없음) |

## P0 — 수식 이식 (즉시 가능)

### 1. 스킨 스코어 (HSV + 적응형)

근거: `pix-fixer/engine/RETOUCH_PIPELINE.md` 2절
(`SkinMask_HSV.frag`, `SkinMask_HSV_Adaptive.frag`).

- 고정 버전: hue 구간 [0.18, 0.89]와 value ≤ 0.2를 비피부로,
  경계는 기울기 50/10으로 부드럽게 처리, saturation은 미사용.
- 적응 버전: 얼굴 영역 통계(std_hsv, 최소 0.02)로
  Mahalanobis 거리 `Δ`를 만들고
  `1 - smoothstep(0.5, 6.5, Δ)`를 고정 점수와 혼합.
  이때 섞는 고정 점수는 위의 `SkinMask_HSV` 점수가 아니라
  같은 셰이더 안의 별도 함수 `fixedThresholdSkin`이다
  (H·S·V 각각 smoothstep 후 곱, 채도 사용). 원문
  `1679_glsl_SkinMask_HSV_Adaptive.frag`로 확인했다.
  `retouch.js`의 `skinScoreThreshold`가 이 함수다.
- 적용 위치: `web/js/face/masks.js`의 폴리곤 마스크를 보정하는
  픽셀 단위 스코어 텍스처로 추가하거나, composite에서
  skin 가중을 이 점수로 곱한다. 순수 함수로는
  `web/js/core/retouch.js`에 구현해 둔다.

### 2. 주파수 분리 고도화

근거: 같은 문서 3절 (`RetouchHLFreqProcessSimple.frag`).

- 저주파를 median과 gauss 두 장으로 분리하고,
  스팟리스는 LUT(슬라이더로 생성하는 1D 텍스처)로
  고주파 진폭을 재매핑한다 (주의: 원본은 R 채널로 샘플링).
- 리터치 가중치는 고주파 분산 기반:
  `var = min((res_high*7.07)^2, 1)`,
  `weight_factor = 1 - mean_var/(mean_var+0.1)`.
- 최종 변화량은 `diff`를 [u_diff_min, u_diff_max]로 클램프한 뒤
  스킨 마스크로 합성한다.
- WebGL2에서는 median을 분리 패스로 추가하거나,
  분산 가중과 diff 클램프만 먼저 composite에 넣을 수 있다
  (현재 입력 텍스처로도 계산 가능).

### 3. 스팟리스 밝기 방향 분기

근거: 같은 문서 5절 (`SpotlessProcessWithSkinMask.frag`).
어두운 잡티는 밝게, 밝은 잡티는 `blur + (src-blur)*factor`로
내리는 방향별 처리를 현재 휴리스틱에 반영한다.

### 4. 그레인 교체

근거: 같은 문서 7절 (`RealGrain_NoiseBlend.frag`).
YUV(BT.601) 공간에서 Catmull-Rom 보간된 노이즈를
축별 strength와 luma 가중(`hsm_weight`)으로 합성한다.
현재 hash21 화이트 노이즈를 이 방식으로 교체한다.

### 5. 블렌드 모드

근거: 같은 문서 6절 (`LayerBlend.frag`).
Normal/Multiply/Screen/Darken/Lighten 5모드를
메이크업·스튜디오 라이트 합성에 선택 적용한다.

## P1 — 구조 개선

### 6. 패스 순서 재구성

현재 warp→blur→composite 단일 구조를
전처리(정규화) → 잡티/스팟리스 → 주파수 리터치 → 블렌드
순서의 다패스 구조로 나누면 위 P0 수식들을
원본과 같은 순서로 적용할 수 있다. `renderer.js`의
패스 구성 변경이 필요하다.

### 7. 입력 크기 축소 규칙 (모델 사용 시)

근거: `pix-fixer/analysis/TENSOR_IO_SPEC_INVENTORY_20261209.md`.
긴 변 128 초과 시 비율 유지 축소와 좌표 쌍 스케일링.
자체 MediaPipe 모델에는 불필요하고, Evoto 모델을
ORT Web으로 돌릴 때만 의미가 있다.

## P2 — 모델 실행 (라이선스 판단 필요)

Evoto 모델 바이트는 복호 후 그대로 ORT 세션 입력이 되는
형식이며(`CreateSessionFromArray`), 기술적으로는
ORT Web(WASM)으로 브라우저 실행이 가능하다.
매핑표(즉시값 hashId 32개)는 pix-fixer에 있다.

그러나 추출 모델 바이너리의 배포는 라이선스 문제가 있으므로
기본 계획에서는 제외한다. 로컬 전용 실험으로 한정할 경우에만
검토하고, 배포본에는 넣지 않는다.

## P3 — 기능 패리티 체크리스트

Evoto 파이프라인 클래스 68종의 기능 목록과 대조한 미구현/부분구현:

- 헤어 계열 상세 (HairEven/Gloss/Seam/Smooth/White) —
  현재는 잔머리 정리만 있음
- PetHair, GlassReflectionRemoval (반사 제거는 안경 한정으로 구현됨)
- HandSkinRetouching, NeckLineV3 (목주름은 부분 구현)
- Teeth 계열 (Arrange/Filling — 기하 변형이라 별도 설계 필요)
- 필터 프리셋 76종: JSON에 파라미터 값이 없어 이름/타입만 참조 가능

## 적용하지 않는 것

- PackageModelMap/디스크립터 내부 프레임워크: 웹앱과 무관
- REGISTER 경로 해시 출처, eb8 생성자 등 바이너리 내부 세부:
  동작에 영향 없음
- MNN 광학 프로파일 874개: 렌즈 보정 데이터로, 웹 사진 맥락에서
  우선순위가 낮고 배포 라이선스 문제도 있음

## 실행 순서 제안

진행 상황 (web): 1~4 적용, 5의 median 패스 적용. 수식은 원본 셰이더 원문
(1570/1679 SkinMask, 1606 RetouchHLFreq, 1729 Spotless,
1576 RealGrain, 1668 MedianBlur3x3)을 따르고, 원본 uniform 값은 복원되지 않아
`retouch.js`의 `EVOTO_CONSTS`에 XynxPix가 정한 값을 둔다
(셰이더는 이 값을 그대로 삽입). 셰이더 수식은 원문 그대로이며,
변형은 넣지 않았다. 레퍼런스에 값이 없어 부득이하게 중립값을
쓰는 입력만 남는다: adjust LUT은 항등(이 경우 ref_weight는
원문과 동일), `s_hsm_weight_tex`는 중립인 전백(1,1,1),
`u_retouch_high_freq_factor`는 텍스처 유지 슬라이더(A.y) 그대로,
median은 1/4 해상도 1텍셀 간격(원본 해상도·간격 값 미확인),
노이즈 텍스처는 시드 고정 균일 노이즈.

1. 스킨 스코어 순수 함수 (이번 변경에 포함) → 마스크 보정에 연결
2. 분산 가중 + diff 클램프를 composite에 반영, retouch.js 미러 동기화
3. 스팟리스 방향 분기와 LUT 단계 추가
4. 그레인 교체 (YUV + Catmull-Rom)
5. 패스 구조 재구성 (median/gauss 분리)
6. (선택) ORT Web 모델 실험 — 로컬 전용, 배포 제외
