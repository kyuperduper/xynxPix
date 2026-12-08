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
- 모델 디렉터리는 환경변수 `XYNXPIX_MODELS_DIR`로도 지정 가능

모델 바이너리는 저장소에 포함하지 않는다.
사용자가 로컬에 둔 추출본 디렉터리(예: pix-fixer 저장소)를
선택해 사용하는 것을 전제로 한다.

## 상태

- Electron 셸 + 커스텀 프로토콜(`xynxpix://`) 서빙 구현 완료
- 모델 조회 IPC 구현 완료 (manifest 파싱·경로 반환)
- ORT 세션 생성은 후속 단계: 조회한 파일을
  onnxruntime-node로 로드하는 경로를 같은 브리지에 추가한다
