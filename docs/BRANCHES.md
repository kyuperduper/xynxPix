# 세 가지 배포 형태

XynxPix는 같은 웹 UI 코어를 공유하는 세 가지 형태로 나뉜다.
작업은 각 브랜치에서 진행하고, 공용 개선은 웹 브랜치에서
형제 브랜치로 가져오는 것을 원칙으로 한다.

| 브랜치 | 이름 | 형태 | 모델 실행 |
|---|---|---|---|
| `web` | XynxPix | 브라우저 PWA (현재 main) | MediaPipe 로컬 번들 (44MB) |
| `hybrid` | XynxPixGo | Electron 데스크톱 셸 + 웹 UI | 로컬 파일 모델 브리지 (onnxruntime 연동 지점) |
| `local` | XynxPixPro | 네이티브 macOS 앱 (Swift) | pixcook 추출본 로컬 복호 + 네이티브 경로 |

## web — XynxPix (유지)

- `main`과 동일한 내용에서 시작한다.
- 브라우저 PWA. 서버 전송 없이 로컬(MediaPipe WASM)에서 처리.
- `docs/EVOTO_ANALYSIS_APPLICATION_PLAN.md`의 P0/P1 수식 이식은
  이 브랜치에서 진행한다.

## hybrid — XynxPixGo

- Electron 셸이 `web/` UI를 로컬 파일 프로토콜로 서빙한다.
- `window.xynxPixNative` 브리지로 로컬 모델 디렉터리 조회와
  모델 세션 생성을 네이티브 쪽에 위임할 수 있다.
- 모델 바이너리는 저장소에 넣지 않는다. 사용자가 로컬에 둔
  추출본 디렉터리를 선택해 사용한다 (라이선스 경계 참조).

## local — XynxPixPro

- 네이티브 macOS 앱. pixcook 아카이브를 직접 읽어
  복호(md5_key, QrcAI 변환)한 뒤 모델을 로컬에서 실행하는
  것이 목표다.
- 현재 단계: CLI 코어(매핑표 조회, 아카이브 멤버 복호 검증).
  GUI와 추론 엔진은 후속 단계다.

## 라이선스 경계

추출된 Evoto 모델/셰이더 바이너리는 어떤 브랜치에도
커밋하지 않는다. 수식·상수·파라미터의 재구현만 허용한다.
자세한 내용은 `docs/EVOTO_ANALYSIS_APPLICATION_PLAN.md` 참조.
