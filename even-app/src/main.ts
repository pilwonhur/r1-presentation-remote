// R1 Presenter — Even Hub app entry point.
//
// Works with or without the G2 glasses (PRD UI-5): the R1 ring works on its own. The relay
// link and the ring input start first; the glasses page is created only when the glasses are
// available and never holds anything else up.

import { waitForEvenAppBridge, type EvenAppBridge } from '@evenrealities/even_hub_sdk';
import { RELAY_URL } from './generated/config.ts';
import { GlassesDisplay, glassesText, withTimeout, type GlassesState } from './glasses.ts';
import { classify, SWIPES_ENABLED, type SlideAction } from './input.ts';
import { relayWebSocketURL } from './protocol.ts';
import { Remote, type RemoteView, type SocketLike } from './remote.ts';

const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;

const ui = {
  link: $('link'),
  state: $('state'),
  mac: $('mac'),
  pairForm: $<HTMLFormElement>('pair-form'),
  pairBlock: $('pair-block'),
  code: $<HTMLInputElement>('code'),
  pairMessage: $('pair-message'),
  session: $('session'),
  end: $<HTMLButtonElement>('end'),
  exit: $<HTMLButtonElement>('exit'),
  gesture: $('gesture'),
  log: $('log'),
  lastInput: $('last-input'),
  glasses: $('glasses'),
  glassesRetry: $<HTMLButtonElement>('glasses-retry'),
};

const logLines: string[] = [];
function log(line: string): void {
  const stamp = new Date().toISOString().slice(11, 23);
  logLines.unshift(`${stamp} ${line}`);
  if (logLines.length > 60) logLines.pop();
  ui.log.textContent = logLines.join('\n');
  console.log(`[R1] ${line}`); // also visible in the simulator and Safari Web Inspector
}

const STATUS_TEXT: Record<RemoteView['status'], string> = {
  connecting: '연결 중',
  unpaired: '코드 입력 대기',
  ready: '준비됨',
  no_show: '쇼 없음',
  ambiguous: '대상 불분명',
  permission: 'Mac 권한 필요',
  mac_offline: 'Mac 연결 없음',
  disconnected: '연결 끊김',
  unknown_result: '결과 미확인',
  session_ended: '세션 종료',
};

const GLASSES_TEXT: Record<GlassesState, string> = {
  unknown: '확인 중',
  absent: '연결 안 됨 — 링만으로 사용 중',
  creating: '화면 준비 중',
  shown: '연결됨 · 상태 표시 중',
  failed: '화면을 만들지 못함 — 링만으로 사용 중',
};

function render(view: RemoteView, display: GlassesDisplay): void {
  ui.link.textContent = view.linkOpen ? '중계 서버 연결됨' : '중계 서버 연결 안 됨 · Tailscale을 확인하세요';
  ui.link.className = view.linkOpen ? 'ok' : 'warn';
  ui.state.textContent = STATUS_TEXT[view.status];
  ui.mac.textContent = view.paired ? view.macName : '-';
  ui.pairBlock.hidden = view.paired;
  ui.session.hidden = !view.paired;
  ui.pairMessage.textContent = view.pairMessage;
  display.show(glassesText(view));
}

/** Device status as the SDK reports it; only the fields used here. */
interface StatusLike {
  connectType?: string;
  isInCase?: boolean;
}

function glassesUsable(status: StatusLike | null | undefined): boolean {
  return !!status && status.connectType === 'connected' && status.isInCase !== true;
}

async function main(): Promise<void> {
  ui.gesture.textContent = SWIPES_ENABLED
    ? '링: 탭 = 다음, 두 번 탭 = 이전 · 스와이프: 아래 = 다음, 위 = 이전 (안경테 스와이프도 동작)'
    : '링: 탭 = 다음, 두 번 탭 = 이전';

  const bridge: EvenAppBridge = await waitForEvenAppBridge();
  const display = new GlassesDisplay(bridge);
  display.log = log;
  display.onState = (state) => {
    ui.glasses.textContent = GLASSES_TEXT[state];
    ui.glassesRetry.hidden = state === 'shown' || state === 'creating';
  };

  let phoneName = 'iPhone';
  try {
    const user = await withTimeout(bridge.getUserInfo(), 2_000, null);
    const name = (user as { name?: string } | null)?.name;
    if (name) phoneName = `${name}'s iPhone`;
  } catch {
    // keep the default name
  }

  const remote = new Remote({
    url: relayWebSocketURL(RELAY_URL),
    phoneName,
    openSocket: (url) => new WebSocket(url) as unknown as SocketLike,
    store: {
      get: (key) => bridge.getLocalStorage(key).then((v) => v ?? ''),
      set: (key, value) => bridge.setLocalStorage(key, value).then(() => undefined),
    },
    log,
  });
  remote.onChange = (view) => render(view, display);

  const send = (action: SlideAction, from: string) => {
    const result = remote.tap(action);
    log(`ev=${from} action=${action} ${result}`);
  };

  // IN-1..IN-6: one gesture → at most one command. Every event is logged with its raw
  // contents for the input check (PRD §7.1).
  let inputCount = 0;
  bridge.onEvenHubEvent((event) => {
    const c = classify(event); // taps: ring only; swipes: any source (IN-3, IN-4)
    let raw = '';
    try {
      raw = JSON.stringify(event.jsonData ?? event).slice(0, 240);
    } catch {
      raw = '(unreadable)';
    }
    inputCount += 1;
    const summary = `#${inputCount} ${c.kind} type=${c.eventType ?? '-'} src=${c.source ?? '-'} → ${c.action ?? c.note}`;
    ui.lastInput.textContent = `${summary}\n${raw}`;
    log(`in ${summary} raw=${raw}`);
    if (c.action) send(c.action, 'ring');
  });

  ui.pairForm.addEventListener('submit', (e) => {
    e.preventDefault();
    if (remote.join(ui.code.value)) ui.code.value = '';
  });
  ui.end.addEventListener('click', () => void remote.endSession());
  ui.exit.addEventListener('click', async () => {
    await remote.endSession(); // leaving the app must stop the ring from moving slides
    remote.stop();
    await bridge.shutDownPageContainer(1); // root page: system asks to confirm
  });

  // The remote starts regardless of the glasses (UI-5).
  render(remote.view(), display);
  await remote.start();

  // Glasses: create their page only when they are available, and again when they connect.
  ui.glassesRetry.addEventListener('click', () => void display.ensure());
  bridge.onDeviceStatusChanged((status) => {
    const s = status as StatusLike;
    log(`ev=device conn=${s.connectType ?? '-'} inCase=${s.isInCase ?? '-'}`);
    if (glassesUsable(s)) void display.ensure();
    else display.markAbsent();
  });
  const info = await withTimeout(bridge.getDeviceInfo(), 2_000, null);
  const status = info?.status as StatusLike | undefined;
  log(`ev=device_info model=${info?.model ?? '-'} conn=${status?.connectType ?? '-'} inCase=${status?.isInCase ?? '-'}`);
  if (!info || glassesUsable(status)) {
    void display.ensure(); // unknown or usable: try once
  } else {
    display.markAbsent();
  }
}

main().catch((error) => log(`ev=startup_failed ${String(error)}`));
