# XynxPixGo (hybrid 브랜치)

웹 UI(`web/`)를 Electron 셸로 감싼 데스크톱 형태다.
브라우저 PWA와 같은 화면·로직을 공유하고, 로컬 모델 조회만
네이티브 브리지로 위임한다.

## 실행

```bash
npm install        # electron 개발 의존성 포함
npm start          # Electron 셸 실행
npm run start:web  # 순수 웹 서버로도 실행 가능
```

## 네이티브 브리지

`window.xynxPixNative` (preload가 노출):

- `lookupModel(hashId)` — 로컬 모델 디렉터리의
  `manifest.tsv`에서 hashId 멤버 경로를 조회해 반환
- `pickModelsDir()` — 모델 디렉터리 선택 다이얼로그
- `listOpenModels()` — 선택된 모델 디렉터리 또는 `Resources/models/`에서
  허용된 오픈소스 ONNX 모델(`face_parsing.onnx`, `portrait_matting.onnx` 등) 목록 조회
- `readOpenModel(fileName)` — 허용 목록 내 오픈소스 ONNX 모델 바이트 로드
- 모델 디렉터리는 환경변수 `XYNXPIX_MODELS_DIR`로도 지정 가능

모델 바이너리는 저장소에 포함하지 않는다.

## 상태

- Electron 셸 + 커스텀 프로토콜(`xynxpix://`, `.onnx` MIME 포함) 서빙 구현 완료
- web 브랜치 v5 다패스 WebGL2 파이프라인(`RetouchFoggy`, `LayerBlend` 5모드,
  피라미드 PatchMatch 인페인터, `bodySkin` 및 Face Parsing 정제 훅, P3 스튜디오 기능) 동기화 완료
- 모델 조회 및 오픈소스 ONNX 자산 브리지 IPC 구현 완료
