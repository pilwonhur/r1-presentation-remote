// R1 Presenter — Even Hub app entry point.
//
// The phone screen is used only to enter the code shown on the Mac and to end the session
// (UI-1). During the talk everything the presenter needs appears on the glasses.

import { waitForEvenAppBridge, type EvenAppBridge } from '@evenrealities/even_hub_sdk';
import { RELAY_URL } from './generated/config.ts';
import { GlassesDisplay, glassesText } from './glasses.ts';
import { classify, SWIPES_ENABLED } from './input.ts';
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
  glassesPage: $('glasses-page'),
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

function render(view: RemoteView, display: GlassesDisplay | null): void {
  ui.link.textContent = view.linkOpen ? '중계 서버 연결됨' : '중계 서버 연결 안 됨 · Tailscale을 확인하세요';
  ui.link.className = view.linkOpen ? 'ok' : 'warn';
  ui.state.textContent = STATUS_TEXT[view.status];
  ui.mac.textContent = view.paired ? view.macName : '-';
  ui.pairBlock.hidden = view.paired;
  ui.session.hidden = !view.paired;
  ui.pairMessage.textContent = view.pairMessage;
  display?.show(glassesText(view));
}

async function main(): Promise<void> {
  ui.gesture.textContent = SWIPES_ENABLED
    ? '다음: 링 탭 또는 아래로 스와이프 · 이전: 두 번 탭 또는 위로 스와이프 (안경테 스와이프도 동작)'
    : '다음: 링 탭 · 이전: 두 번 탭';

  const bridge: EvenAppBridge = await waitForEvenAppBridge();
  const display = new GlassesDisplay(bridge);

  let phoneName = 'iPhone';
  try {
    const user = await bridge.getUserInfo();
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

  const created = await display.create(glassesText(remote.view()));
  ui.glassesPage.textContent = created ? '만들어짐' : '실패 — 입력을 받을 수 없음';
  log(created ? 'ev=glasses_page_ok' : 'ev=glasses_page_failed');

  // IN-1..IN-6: one ring gesture → at most one command. Every event is logged with its raw
  // contents for the R1 input check (PRD §7.1).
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
    if (c.action) {
      const result = remote.tap(c.action);
      if (result === 'dropped') log('ev=tap_dropped');
    }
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

  render(remote.view(), display);
  await remote.start();
}

main().catch((error) => log(`ev=startup_failed ${String(error)}`));
