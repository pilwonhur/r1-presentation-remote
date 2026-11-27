# R1 발표 리모컨

R1 링 탭 → iPhone의 Even Hub 앱 → Mac mini 중계 서버 → 발표용 Mac의 메뉴 막대 앱 → 화살표 키(→ 다음, ← 이전) → 맨 앞의 앱.
하드웨어 발표 클리커처럼 동작하므로 PowerPoint, Keynote, PDF 보기 등 화살표 키로 넘기는 프로그램이면 된다.
요구사항과 결정 근거는 [`PRD.md`](PRD.md)에 있다.

## 폴더

| 경로 | 내용 |
|---|---|
| `config/relay.json` | 중계 서버 주소. 주소는 이 파일에만 적는다 |
| `mac/` | Swift 패키지: 중계 서버 `r1-relay`, 수신기 앱 `R1Receiver`, 시험 |
| `even-app/` | Even Hub 앱 (TypeScript, Vite) |
| `scripts/` | 수신기 앱 빌드, Mac mini 설치 스크립트 |
| `build/` | 빌드 결과물 (Dropbox 동기화 제외) |

## 0. 설정

```sh
cp config/relay.example.json config/relay.json
```

`config/relay.json`의 `url`을 중계 서버를 둘 기기의 Tailscale 주소로 바꾼다(예: `https://<relay-host>.<tailnet>.ts.net/r1`). 이 파일은 개인 주소를 담으므로 git에 올리지 않는다(`.gitignore`). 자기 Even Hub 계정에 올릴 때는 `even-app/app.base.json`의 `package_id`도 자기 것으로 바꾼다.

## 1. 중계 서버 (예: Mac mini)

이 프로젝트를 Mac mini에 복사한 뒤 **Mac mini에서**:

```sh
scripts/install-relay-macmini.sh --serve
```

- `r1-relay`를 빌드해 로그인 항목(LaunchAgent)으로 실행한다. `127.0.0.1:18787`에서만 듣는다 (흔히 쓰는 8787 대신 덜 쓰이는 포트). 포트가 이미 쓰이고 있으면 설치를 멈춘다.
- `--serve`는 Tailscale Serve로 `https://<relay-host>.<tailnet>.ts.net/r1`(443 포트의 `/r1` 경로)을 중계 서버에 연결한다. 같은 포트의 다른 서비스는 그대로 둔다. tailnet 내부 전용이며 Funnel은 켜지 않는다. `/r1`이 이미 쓰이고 있거나 Tailscale Serve가 아닌 프로그램이 443을 쓰고 있으면 아무것도 바꾸지 않고 멈춘다.
- 로그: `~/Library/Logs/R1Relay/relay.log` (시각과 식별자만 기록)
- Mac mini가 잠들지 않게 설정한다.
- 제거: `scripts/install-relay-macmini.sh --uninstall`

## 2. 발표용 Mac — 메뉴 막대 수신기

```sh
scripts/build-receiver-app.sh      # 빌드 후 /Applications/R1 Receiver.app 으로 설치
```

설치 후에는 Spotlight(⌘ Space)에서 ‘R1 Receiver’로 실행한다. 다시 빌드할 때는 먼저 수신기 메뉴의 ‘종료’로 끈다(실행 중이면 설치하지 않는다). 설치 없이 `build/`에만 두려면 `R1_NO_INSTALL=1`.

1. 메뉴 막대 아이콘을 눌러 ‘중계 서버 연결됨’을 확인한다. Tailscale이 켜져 있어야 한다.
2. ‘권한 설정 열기’를 눌러 시스템 설정 → 개인정보 보호 및 보안 → 손쉬운 사용에서 R1 Receiver를 켠다. 이 권한이 없으면 키 입력이 전달되지 않는다.
3. ‘연결 코드 받기’를 누르고 iPhone에 코드를 입력한다. 수신기 창을 닫고 발표 프로그램을 맨 앞에 둔 채 슬라이드 쇼를 시작한다. 화살표 키는 맨 앞의 앱이 받는다.

빌드에는 Xcode 명령줄 도구가 필요하다. 지금은 임시(ad hoc) 서명이라 다시 빌드하면 손쉬운 사용 목록에서 R1 Receiver를 지우고 다시 추가해야 한다. 고정 인증서가 있으면 `SIGN_IDENTITY="인증서 이름" scripts/build-receiver-app.sh`.
명령 처리 시각은 `~/Library/Logs/R1Receiver/receiver.log`에 남는다(지연 분석용).

## 3. iPhone — Even Hub 앱

```sh
cd even-app
npm install
npm run pack                                   # → build/r1presenter.ehpk
npx evenhub login
npx evenhub create ../build/r1presenter.ehpk --name "R1 Presenter" --tagline "R1 ring slide remote"   # 처음 한 번
npx evenhub upload ../build/r1presenter.ehpk -m "변경 내용"                                          # 이후 갱신
```

`evenhub` 명령은 이 프로젝트의 `even-app/`에 설치되어 있으므로 반드시 `even-app/` 안에서 실행한다. 다른 폴더에서 `npx evenhub`를 실행하면 npm이 `evenhub`라는 없는 패키지를 찾아 404 오류를 낸다.

iPhone의 Even Realities 앱 → Even Hub 탭 → Me → Apps → Private builds → Install.
앱을 열고 Mac에 표시된 6자리 코드를 입력한다. 화면 아래 ‘입력·연결 기록’에 링 입력이 어떤 이벤트로 왔는지 표시된다(PRD §7.1 확인용).

중계 서버 주소를 바꾸려면 `config/relay.json`을 고치고 `npm run pack`과 upload를 다시 한다. 발표용 Mac을 바꿀 때는 아무것도 다시 설치하지 않는다.

## 시험

```sh
cd mac && swift test          # 중계·수신기 44개 (실제 WebSocket 종단 시험 포함)
cd even-app && npm test       # 발표 앱 20개
```

## 남은 확인 (PRD §7)

1. 입력: 탭(다음)·두 번 탭(이전)은 R1에서 온 것만, 아래·위 스와이프(다음·이전)는 출처 구분 없이 동작한다. 안경테 탭이 무시되는지, 스와이프 한 번이 한 단계인지 → 발표 앱의 ‘마지막 입력’과 ‘입력·연결 기록’
2. iPhone 잠금 중 링 입력 전달과 연결 유지
3. 쓰는 발표 프로그램(PowerPoint, Keynote 등)에서 화살표 키 한 번이 애니메이션 한 단계인지, 발표자 보기에서도 같은지
4. Even 앱에서 Tailscale 주소로 `wss://` 연결이 되는지

## 라이선스

MIT — [`LICENSE`](LICENSE) 참고.
