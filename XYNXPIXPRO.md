# XynxPixPro (local 브랜치)

네이티브 macOS 앱의 코어 단계. 목표는 Evoto와 같은 방식으로
로컬 pixcook 아카이브를 읽고 복호한 뒤 모델을 실행하는 것이다.

## 현재 (CLI 코어)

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

## 다음 단계

1. GUI (SwiftUI): 사진 열기, 모델 목록, 효과 적용
2. 추론 엔진: ORT 세션 생성(CreateSessionFromArray)과
   디스크립터/프로듀서 프레임워크 이식
   (설계는 pix-fixer reconstruction/asset_loader 참조)
3. REGISTER 경로 해시와 absent 2개의 파일 확보

## 라이선스 경계

pixcook 아카이브와 모델 바이너리는 저장소에 포함하지 않는다.
앱은 사용자가 로컬에 둔 Evoto 설치본의 아카이브를 읽는다.
