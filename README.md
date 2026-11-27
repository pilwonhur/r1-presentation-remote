# R1 발표 리모컨

Even Realities **R1 링**을 **하드웨어 발표 클리커**처럼 쓰게 해 주는 프로젝트입니다. 링을 탭하면 발표용 Mac에 오른쪽·왼쪽 화살표 키가 입력되므로 PowerPoint, Keynote, PDF 보기, 웹 슬라이드 등 화살표 키로 넘기는 프로그램이면 무엇이든 쓸 수 있습니다. G2 안경은 **있으면 상태를 보여 주고, 없어도 됩니다.**

```
R1 링 ─(Even 앱)→ iPhone의 R1 Presenter ─(Tailscale)→ 중계 서버 ─(Tailscale)→ 발표용 Mac의 R1 Receiver ─→ → / ← 키 ─→ 맨 앞의 앱
```

요구사항과 결정 근거는 [`PRD.md`](PRD.md)에 있습니다.

## 기능

| 입력 | 동작 | 비고 |
|---|---|---|
| 링 탭 | 다음 (→ 키) | 링에서 온 탭만 인정. 안경테 탭은 무시 |
| 링 두 번 탭 | 이전 (← 키) | 링에서 온 것만 인정 |
| 아래로 스와이프 | 다음 (→ 키) | 출처를 구분할 수 없어 안경테 스와이프도 동작 |
| 위로 스와이프 | 이전 (← 키) | 위와 같음 |

- **안경 선택 사용:** 안경이 케이스 안에 있거나 연결되어 있지 않아도 링만으로 동작합니다. 안경을 나중에 꺼내 연결하면 그때부터 안경에 상태(준비됨, 연결 끊김 등)가 표시됩니다.
- **발표 프로그램 무관:** 수신기는 어떤 앱도 확인하지 않고 화살표 키만 보냅니다. 키는 그 순간 맨 앞에 있는 앱이 받습니다(하드웨어 클리커와 같음).
- **안전장치:** 일회용 코드로 짝지은 iPhone의 명령만 받습니다. 같은 탭은 두 번 실행하지 않고, 늦게 도착한 탭(1초 초과)은 버리며, 연결이 끊긴 동안의 탭을 나중에 몰아서 실행하지 않습니다.
- **발표용 Mac 교체 자유:** iPhone 앱에는 중계 서버 주소만 들어 있습니다. 발표용 Mac이 바뀌어도 그 Mac에서 수신기를 켜고 코드만 입력하면 됩니다.

## 구성

| 경로 | 내용 |
|---|---|
| `even-app/` | iPhone의 Even Hub 앱 `R1 Presenter` (TypeScript, Vite) |
| `mac/` | Swift 패키지: 중계 서버 `r1-relay`, 메뉴 막대 수신기 `R1Receiver`, 시험 |
| `scripts/` | 수신기 빌드·설치, 중계 서버 설치 스크립트 |
| `config/relay.example.json` | 중계 서버 주소 예시. `config/relay.json`으로 복사해 씀 |
| `build/` | 빌드 결과물 (git 제외) |

## 준비물

- Even Realities R1 링, Even Realities 앱이 설치된 iPhone (G2 안경은 선택)
- 항상 켜 둘 Mac 한 대 (중계 서버용, 예: Mac mini)와 발표용 Mac (macOS 13 이상)
- 세 기기 모두 같은 [Tailscale](https://tailscale.com) 네트워크에 로그인. tailnet에서 MagicDNS와 HTTPS 인증서 기능을 켭니다
- 빌드용: Xcode 명령줄 도구(Swift), Node.js 20.17 이상, Even Hub 개발자 계정

## 설치

### 0. 주소 설정

```sh
cp config/relay.example.json config/relay.json
```

`config/relay.json`의 `url`을 중계 서버를 둘 기기의 Tailscale 주소로 바꿉니다(예: `https://<relay-host>.<tailnet>.ts.net/r1`). 이 파일은 개인 주소를 담으므로 git에 올리지 않습니다. 자기 Even Hub 계정에 올릴 때는 `even-app/app.base.json`의 `package_id`도 자기 것으로 바꿉니다.

### 1. 중계 서버 (항상 켜 둘 Mac)

이 프로젝트를 그 Mac에 복사한 뒤 **그 Mac에서**:

```sh
scripts/install-relay-macmini.sh --serve
```

- `r1-relay`를 빌드해 로그인 항목(LaunchAgent)으로 실행합니다. `127.0.0.1:18787`에서만 듣고, 그 포트가 이미 쓰이고 있으면 설치를 멈춥니다(다른 포트: `R1_RELAY_PORT=<포트>`).
- `--serve`는 Tailscale Serve로 `https://<relay-host>.<tailnet>.ts.net/r1`(443 포트의 `/r1` 경로)을 중계 서버에 연결합니다. 같은 포트의 다른 서비스는 건드리지 않습니다. tailnet 내부 전용이며 Funnel(공개)은 켜지 않습니다.
- 계정이 로그인된 상태여야 하고, 잠자기에 들지 않게 설정합니다.
- 로그: `~/Library/Logs/R1Relay/relay.log` (시각과 식별자만 기록) · 제거: `scripts/install-relay-macmini.sh --uninstall`

### 2. 발표용 Mac — R1 Receiver

```sh
scripts/build-receiver-app.sh      # 빌드 후 /Applications/R1 Receiver.app 으로 설치
```

이후 Spotlight(⌘ Space)에서 **R1 Receiver**로 실행합니다. 메뉴 막대에 아이콘이 생기고 Dock에는 나타나지 않습니다.

1. 메뉴 막대 아이콘을 눌러 ‘중계 서버 연결됨’을 확인합니다.
2. ‘권한 설정 열기’를 눌러 시스템 설정 → 개인정보 보호 및 보안 → **손쉬운 사용**에서 R1 Receiver를 켭니다. 이 권한이 없으면 키 입력이 전달되지 않습니다.

- 다시 빌드할 때는 먼저 수신기 메뉴의 ‘종료’로 끕니다(실행 중이면 설치하지 않습니다). 설치 없이 `build/`에만 두려면 `R1_NO_INSTALL=1`.
- 임시(ad hoc) 서명이라, 다시 빌드하면 손쉬운 사용 목록에서 R1 Receiver를 **지우고 다시 추가**해야 합니다. 고정 인증서가 있으면 `SIGN_IDENTITY="인증서 이름" scripts/build-receiver-app.sh`.
- 명령 처리 시각은 `~/Library/Logs/R1Receiver/receiver.log`에 남습니다(지연 분석용).

### 3. iPhone — R1 Presenter

```sh
cd even-app        # evenhub 명령은 반드시 이 폴더에서 실행
npm install
npm run pack       # → build/r1presenter.ehpk
npx evenhub login  # 터미널 창에서 직접 (대화형)
npx evenhub create ../build/r1presenter.ehpk --name "R1 Presenter" --tagline "R1 ring slide remote"   # 처음 한 번
npx evenhub upload ../build/r1presenter.ehpk -m "변경 내용"                                          # 이후 갱신
```

갱신해서 올릴 때는 `even-app/app.base.json`의 `version`을 올립니다. iPhone에서는 Even Realities 앱 → Even Hub 탭 → Me → Apps → Private builds → Install.

## 사용

1. 발표용 Mac에서 R1 Receiver를 켜고 ‘연결 코드 받기’를 누릅니다.
2. iPhone에서 R1 Presenter를 열고 6자리 코드를 입력합니다. ‘준비됨’이 보이면 iPhone을 주머니에 넣습니다. 짝지은 상태는 기억되어, 앱을 다시 열어도 코드를 다시 넣지 않아도 됩니다.
3. 수신기 메뉴 창을 닫고 발표 프로그램을 맨 앞에 둔 채 슬라이드 쇼를 시작합니다. 메뉴 창이 열려 있으면 그 창이 화살표 키를 받습니다.
4. 링으로 넘깁니다. 안경을 쓰고 있으면 안경에 상태가 보이고, 안경이 없으면 iPhone 화면 맨 위 ‘안경’ 줄에 ‘연결 안 됨 — 링만으로 사용 중’이 표시됩니다. 안경을 나중에 연결했는데 화면이 안 뜨면 ‘안경 화면 다시 시도’를 누릅니다.
5. 끝나면 수신기나 iPhone에서 ‘세션 종료’를 누릅니다. 이후 링 입력은 Mac에 전달되지 않습니다.

iPhone 앱의 ‘마지막 입력’과 ‘입력·연결 기록’에는 링·안경테 입력이 어떤 이벤트로 왔고 어떻게 처리됐는지가 표시됩니다.

## 문제 해결

| 증상 | 해결 |
|---|---|
| iPhone 앱이 ‘중계 서버 연결 안 됨’ | iPhone에서 Tailscale이 켜져 있는지, 중계 서버 Mac이 켜져 있는지 확인 |
| 탭해도 슬라이드가 안 넘어감, 안경에 ‘Mac needs permission’ | 발표용 Mac의 손쉬운 사용에서 R1 Receiver를 켬. 다시 빌드했다면 지우고 다시 추가 |
| 넘어가긴 하는데 엉뚱한 앱이 반응 | 발표 프로그램을 맨 앞에 두고, 수신기 메뉴 창을 닫음 |
| Even 앱에 ‘Failed to load: Bad state: Host shutdown did not complete’ | Even Realities 앱을 완전히 종료(앱 전환기에서 위로 밀기)한 뒤 다시 실행 |
| `npx evenhub ...`가 404 오류 | `even-app/` 폴더 안에서 실행 |
| `npx evenhub login`이 ‘interactive terminal’ 오류 | 일반 터미널 창에서 직접 실행 |

## 시험

```sh
cd mac && swift test          # 중계·수신기 44개 (실제 WebSocket 종단 시험 포함)
cd even-app && npm test       # 발표 앱 27개 (입력 해석, 연결·세션, 안경 유무)
```

## 실기기에서 확인된 것과 남은 것

확인됨: 페어링, R1 탭·두 번 탭으로 슬라이드 진행, 안경 없이 R1만으로 동작, Tailscale 주소로 `wss://` 연결.

남은 확인 (PRD §7):
1. 스와이프 한 번이 한 단계인지, 안경테 탭이 무시되는지
2. 안경을 케이스에 둔 채 앱을 시작해도 링으로 넘어가는지 (0.1.6)
3. iPhone 잠금 중 링 입력 전달과 연결 유지 (1·5·30분)
4. 쓰는 발표 프로그램에서 화살표 키 한 번이 애니메이션 한 단계인지, 발표자 보기에서도 같은지
5. 탭부터 화면 변화까지 지연 (100회, 목표: 95회 이상 300ms 이내)

## 라이선스

MIT — [`LICENSE`](LICENSE) 참고.
