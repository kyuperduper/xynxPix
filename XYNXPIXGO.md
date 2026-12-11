# XynxPixGo (hybrid 브랜치 — Windows & 크로스플랫폼 데스크톱)

웹 스튜디오 엔진(`web/`)을 Electron 데스크톱 셸로 감싸고, Windows DirectML, CUDA, CoreML 네이티브 C++ ONNX Runtime 32인 얼굴 감지 브릿지와 `.exe` 설치 패키지(NSIS 및 Portable)를 제공하는 배포 브랜치입니다.

## 실행 및 빌드

```bash
npm install          # Electron 및 optionalDependencies(onnxruntime-node DirectML) 설치
npm start            # XynxPixGo 데스크톱 앱 실행
npm run start:web    # 순수 웹 서버로 실행
npm test             # 전체 단위 테스트 실행
```

### Windows `.exe` 설치 파일 빌드

Windows PC 또는 GitHub Actions(`.github/workflows/build-windows.yml`)에서 아래 명령을 실행하면 `dist-electron/` 아래에 NSIS 설치 파일과 포터블 `.exe`가 함께 생성됩니다.

```bash
npm run dist:win
# 출력:
#   dist-electron/XynxPixGo-Setup-1.2.0-x64.exe
#   dist-electron/XynxPixGo-Portable-1.2.0-x64.exe
```

GitHub 저장소에 `hybrid` 브랜치를 푸시하거나 Actions 탭에서 `Build Windows Installer (XynxPixGo)` 워크플로우를 수동 실행하면 Mac에서도 자동으로 Windows `.exe` 아티팩트를 받을 수 있습니다.

## 네이티브 브리지 (`window.xynxPixNative`)

- `detectFaces({ rgba, width, height, maxFaces })` — C++ `onnxruntime-node` 네이티브 32인 얼굴 및 478점 랜드마크 감지. Windows에서는 **DirectML(`dml`)**, CUDA(`cuda`), CPU 순으로 가속하며, 모델이나 런타임이 없을 경우 내장 MediaPipe로 자동 폴백합니다.
- `onnxStatus()` — 네이티브 ONNX 런타임 및 오픈 모델 준비 상태와 활성 실행 프로바이더 조회
- `lookupModel(hashId)` — 로컬 모델 디렉터리의 `manifest.tsv` 멤버 경로 조회
- `pickModelsDir()` — 로컬 모델 폴더 선택 다이얼로그
- `listOpenModels()` / `readOpenModel(fileName)` — `XYNXPIX_MODELS_DIR`, 사용자 선택 폴더, `Resources/models/` 내 오픈소스 ONNX 모델(`face_detector.onnx`, `face_mesh.onnx`, `face_parsing.onnx`, `portrait_matting.onnx`, `selfie_multiclass.onnx`) 로드

모델 바이너리는 저장소에 포함하지 않습니다.

## 주요 기능 패리티 (`local` XynxPixPro 동등)

- 최대 **32인 동시 인식** 및 인물별 개별 보정(WebGL2 `MAX_FACES = 32` 다패스 파이프라인 + 네이티브 DirectML ONNX 브릿지)
- **Pro Dark Studio** 인터페이스, 24종 카테고리 스튜디오 프리셋, 8밴드 HSL 컬러 믹서, 배경 단색 및 그라데이션 교체
- **CropTransform**(8종 화면 비율, 자동 눈 수평 보정, 포트레이트 자동 프레이밍) 및 **AI 컬러 룩 전송**
- 풀스크린 **AI Lab(`AI 배경 혼합`)** 워크스페이스(20종 프로시저럴 씬, 사용자 배경 불러오기, 연결 요소 미세 노이즈 제거, 실시간 마스크 브러시 복원 및 지우개, 조명 및 가장자리 조화)
- 프로 광학 조리개 멀티 해상도 Windows `.ico`(16~256px) 및 `.png` 앱 아이콘 적용
