// The phone side of the remote: pairing, session, commands and connection state.
//
// Free of the Even SDK and the DOM so it can be tested in plain Node with a fake socket.
// Rules it enforces:
//   CMD-5  a tap is sent only while the link is open; otherwise it is dropped, never queued
//   CMD-3  every tap gets a new sequence number; nothing is ever resent automatically
//   CMD-6  no reply within the time limit → "result unknown", no automatic retry
//   SES-3  after a drop the session resumes with its secret, without a new code

import { ClockSync, PROTOCOL_VERSION, Timing, parseWire, type Wire } from './protocol.ts';
import type { SlideAction } from './input.ts';

/** What the glasses should show (UI-2). */
export type Status =
  | 'connecting'
  | 'unpaired'
  | 'ready'
  | 'no_show'
  | 'ambiguous'
  | 'permission'
  | 'mac_offline'
  | 'disconnected'
  | 'unknown_result'
  | 'session_ended';

export interface SocketLike {
  readyState: number;
  send(data: string): void;
  close(): void;
  onopen: ((ev: unknown) => void) | null;
  onclose: ((ev: unknown) => void) | null;
  onerror: ((ev: unknown) => void) | null;
  onmessage: ((ev: { data: unknown }) => void) | null;
}

export interface Store {
  get(key: string): Promise<string>;
  set(key: string, value: string): Promise<void>;
}

export interface RemoteDeps {
  url: string;
  phoneName: string;
  openSocket: (url: string) => SocketLike;
  store: Store;
  now?: () => number;
  setTimer?: (fn: () => void, ms: number) => unknown;
  clearTimer?: (handle: unknown) => void;
  log?: (line: string) => void;
}

export interface RemoteView {
  status: Status;
  linkOpen: boolean;
  paired: boolean;
  macName: string;
  pairMessage: string;
  lastSeq: number;
}

const OPEN = 1;
const SESSION_KEY = 'r1.session';
const SEQ_KEY = 'r1.lastSeq';

interface SavedSession {
  sid: string;
  secret: string;
  macName: string;
}

export class Remote {
  onChange: (view: RemoteView) => void = () => {};

  private readonly deps: Required<RemoteDeps>;
  private socket: SocketLike | null = null;
  private linkOpen = false;
  private stopped = false;
  private backoff = 500;
  private reconnectTimer: unknown = null;
  private connectTimer: unknown = null;
  private heartbeatTimer: unknown = null;
  private lastHeard = 0;
  private pingId = 0;
  private clock = new ClockSync();

  private session: SavedSession | null = null;
  private seq = 0;
  private pending = new Map<number, unknown>(); // seq → ack timer
  private status: Status = 'connecting';
  private showStatus: Status = 'ready';
  private macOnline = false;
  private pairMessage = '';

  constructor(deps: RemoteDeps) {
    this.deps = {
      now: () => Date.now(),
      setTimer: (fn, ms) => setTimeout(fn, ms),
      clearTimer: (h) => clearTimeout(h as ReturnType<typeof setTimeout>),
      log: () => {},
      ...deps,
    };
  }

  /** Restores a saved session (SES-5) and opens the link. */
  async start(): Promise<void> {
    try {
      const saved = await this.deps.store.get(SESSION_KEY);
      if (saved) {
        const parsed = JSON.parse(saved) as SavedSession;
        if (parsed.sid && parsed.secret) this.session = parsed;
      }
      const lastSeq = Number(await this.deps.store.get(SEQ_KEY));
      if (Number.isFinite(lastSeq) && lastSeq > 0) this.seq = lastSeq;
    } catch {
      this.session = null;
    }
    this.connect();
    this.scheduleHeartbeat();
  }

  stop(): void {
    this.stopped = true;
    this.clearAll();
    this.socket?.close();
    this.socket = null;
  }

  view(): RemoteView {
    return {
      status: this.status,
      linkOpen: this.linkOpen,
      paired: this.session !== null,
      macName: this.session?.macName ?? '',
      pairMessage: this.pairMessage,
      lastSeq: this.seq,
    };
  }

  // MARK: User actions

  /** Sends the code shown on the Mac (SES-2). */
  join(code: string): boolean {
    const digits = code.replace(/\D/g, '');
    if (digits.length !== 6) {
      this.pairMessage = '6자리 코드를 입력하세요';
      this.emit();
      return false;
    }
    if (!this.linkOpen) {
      this.pairMessage = '중계 서버에 연결되지 않았습니다';
      this.emit();
      return false;
    }
    this.pairMessage = '';
    this.send({ t: 'pair.join', code: digits, name: this.deps.phoneName });
    return true;
  }

  /** Ends the session (SES-4). Safe to call when not paired. */
  async endSession(): Promise<void> {
    if (this.session && this.linkOpen) this.send({ t: 'session.end' });
    await this.forgetSession();
    this.setStatus('unpaired');
  }

  /** One ring gesture → one command, or nothing (IN-6, CMD-5). */
  tap(action: SlideAction): 'sent' | 'dropped' {
    if (!this.session) return 'dropped';
    if (!this.linkOpen) {
      this.setStatus('disconnected');
      return 'dropped';
    }
    this.seq += 1;
    const seq = this.seq;
    const sentAt = this.clock.relayNow(this.deps.now());
    this.send({ t: 'cmd', sid: this.session.sid, seq, action, sentAt });
    void this.deps.store.set(SEQ_KEY, String(seq));
    this.deps.log(`ev=tap seq=${seq} action=${action} sentAt=${sentAt}`);

    const timer = this.deps.setTimer(() => {
      if (!this.pending.delete(seq)) return;
      this.deps.log(`ev=ack_timeout seq=${seq}`);
      this.setStatus('unknown_result');
    }, Timing.ackTimeoutMs);
    this.pending.set(seq, timer);
    return 'sent';
  }

  // MARK: Link

  private connect(): void {
    if (this.stopped) return;
    let socket: SocketLike;
    try {
      socket = this.deps.openSocket(this.deps.url);
    } catch {
      this.scheduleReconnect();
      return;
    }
    this.socket = socket;
    // While a session exists, a retry keeps showing "connection lost" until it resumes (§3.5).
    if (!this.session && this.status !== 'session_ended') this.setStatus('connecting');

    this.connectTimer = this.deps.setTimer(() => {
      if (this.socket === socket && !this.linkOpen) this.dropLink(socket);
    }, Timing.connectTimeoutMs);

    socket.onopen = () => {
      if (this.socket !== socket) return;
      this.deps.clearTimer(this.connectTimer);
      this.linkOpen = true;
      this.backoff = 500;
      this.lastHeard = this.deps.now();
      this.send({
        t: 'phone.hello',
        v: PROTOCOL_VERSION,
        name: this.deps.phoneName,
        sid: this.session?.sid,
        secret: this.session?.secret,
      });
      if (!this.session) this.setStatus('unpaired');
      this.deps.log('ev=link_open');
    };
    socket.onmessage = (ev) => {
      if (this.socket !== socket || typeof ev.data !== 'string') return;
      const message = parseWire(ev.data);
      if (message) this.received(message);
    };
    socket.onclose = () => this.dropLink(socket);
    socket.onerror = () => this.dropLink(socket);
  }

  private dropLink(socket: SocketLike): void {
    if (this.socket !== socket) return;
    this.socket = null;
    try {
      socket.close();
    } catch {
      // already closed
    }
    const wasOpen = this.linkOpen;
    this.linkOpen = false;
    this.macOnline = false;
    this.clearPending();
    if (wasOpen) this.deps.log('ev=link_close');
    this.setStatus(this.session ? 'disconnected' : 'connecting');
    this.scheduleReconnect();
  }

  private scheduleReconnect(): void {
    if (this.stopped) return;
    const delay = this.backoff;
    this.backoff = Math.min(this.backoff * 2, Timing.reconnectMaxMs);
    this.reconnectTimer = this.deps.setTimer(() => this.connect(), delay);
  }

  private scheduleHeartbeat(): void {
    if (this.stopped) return;
    this.heartbeatTimer = this.deps.setTimer(() => {
      this.heartbeat();
      this.scheduleHeartbeat();
    }, Timing.heartbeatIntervalMs);
  }

  /** CMD-7: ping the relay and treat a silent link as lost. */
  heartbeat(): void {
    if (!this.linkOpen || !this.socket) return;
    const silentFor = this.deps.now() - this.lastHeard;
    if (silentFor > Timing.heartbeatIntervalMs * Timing.heartbeatMissLimit + 2_000) {
      this.deps.log(`ev=link_silent ms=${silentFor}`);
      this.dropLink(this.socket);
      return;
    }
    this.pingId += 1;
    this.send({ t: 'ping', id: this.pingId, at: this.deps.now() });
  }

  private send(message: Wire): void {
    if (this.socket && this.socket.readyState === OPEN) this.socket.send(JSON.stringify(message));
  }

  // MARK: Messages from the relay

  private received(m: Wire): void {
    this.lastHeard = this.deps.now();
    switch (m.t) {
      case 'welcome':
        if (typeof m.now === 'number') this.clock.seed(m.now, this.deps.now());
        break;
      case 'ping':
        this.send({ t: 'pong', id: m.id });
        break;
      case 'pong':
        if (typeof m.at === 'number' && typeof m.now === 'number') {
          this.clock.sample(m.at, m.now, this.deps.now());
        }
        break;
      case 'pair.ok':
        if (!m.sid || !m.secret) return;
        this.session = { sid: m.sid, secret: m.secret, macName: m.macName ?? 'Mac' };
        this.seq = 0;
        void this.deps.store.set(SESSION_KEY, JSON.stringify(this.session));
        void this.deps.store.set(SEQ_KEY, '0');
        this.macOnline = m.macOnline ?? true;
        this.showStatus = 'ready';
        this.pairMessage = '';
        this.setStatus(this.macOnline ? 'ready' : 'mac_offline');
        this.deps.log(`ev=paired sid=${m.sid}`);
        break;
      case 'pair.fail':
        this.pairMessage =
          m.reason === 'locked' ? '잘못된 코드를 여러 번 입력했습니다. Mac에서 새 코드를 받으세요'
          : `코드가 맞지 않거나 만료되었습니다 (남은 시도 ${m.left ?? 0}회)`;
        this.emit();
        break;
      case 'session.resumed':
        if (m.sid !== this.session?.sid) return;
        if (m.macName && this.session) this.session.macName = m.macName;
        this.macOnline = m.macOnline ?? false;
        this.setStatus(this.macOnline ? this.showStatus : 'mac_offline');
        this.deps.log('ev=resumed');
        break;
      case 'session.ended':
        if (m.sid && this.session && m.sid !== this.session.sid) return;
        this.deps.log(`ev=session_ended why=${m.reason ?? '-'}`);
        void this.forgetSession();
        this.setStatus('session_ended');
        break;
      case 'peer':
        if (m.sid !== this.session?.sid || m.macOnline === undefined) return;
        this.macOnline = m.macOnline;
        this.setStatus(this.macOnline ? this.showStatus : 'mac_offline');
        break;
      case 'mac.status':
        if (m.sid !== this.session?.sid) return;
        this.showStatus = toShowStatus(m.show);
        if (this.macOnline) this.setStatus(this.showStatus);
        break;
      case 'ack':
        this.ack(m);
        break;
      case 'last':
        // Answer to a query after an unknown result; display only, never re-run (CMD-6).
        if (m.sid === this.session?.sid && m.status === 'executed') this.setStatus(this.showStatus);
        break;
    }
  }

  private ack(m: Wire): void {
    if (typeof m.seq === 'number') {
      const timer = this.pending.get(m.seq);
      if (timer === undefined) {
        // A reply after the time limit: the result is now known, but nothing is resent.
        if (this.status === 'unknown_result' && m.status === 'executed') this.setStatus(this.showStatus);
        return;
      }
      this.deps.clearTimer(timer);
      this.pending.delete(m.seq);
    }
    const now = this.clock.relayNow(this.deps.now());
    this.deps.log(
      `ev=ack seq=${m.seq} status=${m.status} reason=${m.reason ?? '-'} ` +
        `sentToRelay=${(m.relayAt ?? 0) - (m.sentAt ?? m.relayAt ?? 0)} relayAt=${m.relayAt} ` +
        `macAt=${m.macAt} doneAt=${m.doneAt} backAt=${now}`,
    );
    if (m.status === 'executed') {
      this.showStatus = 'ready';
      this.setStatus('ready'); // UI-3: success does not change the text unless recovering
      return;
    }
    switch (m.reason) {
      case 'no_show':
      case 'ambiguous':
      case 'permission':
        this.showStatus = m.reason;
        this.setStatus(m.reason);
        break;
      case 'mac_offline':
        this.macOnline = false;
        this.setStatus('mac_offline');
        break;
      case 'session_ended':
        void this.forgetSession();
        this.setStatus('session_ended');
        break;
      case 'expired':
        this.setStatus('disconnected');
        break;
      default:
        break; // duplicate / bad_request: nothing to show
    }
  }

  // MARK: Helpers

  private async forgetSession(): Promise<void> {
    this.session = null;
    this.seq = 0;
    this.clearPending();
    await this.deps.store.set(SESSION_KEY, '');
    await this.deps.store.set(SEQ_KEY, '0');
  }

  private clearPending(): void {
    for (const timer of this.pending.values()) this.deps.clearTimer(timer);
    this.pending.clear();
  }

  private clearAll(): void {
    this.clearPending();
    this.deps.clearTimer(this.reconnectTimer);
    this.deps.clearTimer(this.connectTimer);
    this.deps.clearTimer(this.heartbeatTimer);
  }

  private setStatus(status: Status): void {
    this.status = status;
    this.emit();
  }

  private emit(): void {
    this.onChange(this.view());
  }
}

function toShowStatus(show: string | undefined): Status {
  switch (show) {
    case 'no_show':
    case 'not_running':
      return 'no_show';
    case 'ambiguous':
      return 'ambiguous';
    case 'permission':
      return 'permission';
    default:
      return 'ready';
  }
}
