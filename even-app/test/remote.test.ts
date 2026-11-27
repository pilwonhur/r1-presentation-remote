import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Remote, type SocketLike, type Status } from '../src/remote.ts';
import type { Wire } from '../src/protocol.ts';

class FakeSocket implements SocketLike {
  readyState = 0;
  sent: Wire[] = [];
  onopen: ((ev: unknown) => void) | null = null;
  onclose: ((ev: unknown) => void) | null = null;
  onerror: ((ev: unknown) => void) | null = null;
  onmessage: ((ev: { data: unknown }) => void) | null = null;
  send(data: string) {
    this.sent.push(JSON.parse(data));
  }
  close() {
    this.readyState = 3;
  }
  open() {
    this.readyState = 1;
    this.onopen?.({});
  }
  push(message: Wire) {
    this.onmessage?.({ data: JSON.stringify(message) });
  }
  drop() {
    this.readyState = 3;
    this.onclose?.({});
  }
  sentOf(type: string) {
    return this.sent.filter((m) => m.t === type);
  }
}

/** Manual timers so tests control time. */
class Timers {
  now = 1_000_000;
  private queue: { at: number; fn: () => void; id: number }[] = [];
  private next = 1;
  set = (fn: () => void, ms: number) => {
    const id = this.next++;
    this.queue.push({ at: this.now + ms, fn, id });
    return id;
  };
  clear = (id: unknown) => {
    this.queue = this.queue.filter((t) => t.id !== id);
  };
  advance(ms: number) {
    const end = this.now + ms;
    for (;;) {
      this.queue.sort((a, b) => a.at - b.at);
      const due = this.queue[0];
      if (!due || due.at > end) break;
      this.queue.shift();
      this.now = due.at;
      due.fn();
    }
    this.now = end;
  }
}

function setup(saved: Record<string, string> = {}) {
  const timers = new Timers();
  const sockets: FakeSocket[] = [];
  const store = new Map(Object.entries(saved));
  const statuses: Status[] = [];
  const remote = new Remote({
    url: 'wss://relay.test/ws',
    phoneName: 'Test iPhone',
    openSocket: () => {
      const s = new FakeSocket();
      sockets.push(s);
      return s;
    },
    store: {
      get: async (k) => store.get(k) ?? '',
      set: async (k, v) => {
        store.set(k, v);
      },
    },
    now: () => timers.now,
    setTimer: timers.set,
    clearTimer: timers.clear,
  });
  remote.onChange = (v) => statuses.push(v.status);
  return { remote, timers, sockets, store, statuses, socket: () => sockets[sockets.length - 1] };
}

async function paired() {
  const env = setup();
  await env.remote.start();
  env.socket().open();
  env.socket().push({ t: 'welcome', now: env.timers.now });
  env.remote.join('123 456');
  env.socket().push({ t: 'pair.ok', sid: 's1', secret: 'phone-secret', macName: 'Lab Mac', macOnline: true });
  await Promise.resolve();
  return env;
}

test('hello is sent when the link opens; unpaired until a code is entered', async () => {
  const env = setup();
  await env.remote.start();
  env.socket().open();
  assert.equal(env.socket().sentOf('phone.hello').length, 1);
  assert.equal(env.socket().sentOf('phone.hello')[0].sid, undefined);
  assert.equal(env.remote.view().status, 'unpaired');
});

test('a code must have six digits; spaces are ignored', async () => {
  const env = setup();
  await env.remote.start();
  env.socket().open();
  assert.equal(env.remote.join('12345'), false);
  assert.equal(env.remote.join('123 456'), true);
  assert.equal(env.socket().sentOf('pair.join')[0].code, '123456');
});

test('pairing stores the session and shows ready with the Mac name', async () => {
  const env = await paired();
  const view = env.remote.view();
  assert.equal(view.status, 'ready');
  assert.equal(view.macName, 'Lab Mac');
  assert.match(env.store.get('r1.session') ?? '', /"sid":"s1"/);
});

test('each tap sends one command with a new number and the relay-time stamp', async () => {
  const env = await paired();
  assert.equal(env.remote.tap('next'), 'sent');
  assert.equal(env.remote.tap('prev'), 'sent');
  const cmds = env.socket().sentOf('cmd');
  assert.deepEqual(cmds.map((c) => [c.seq, c.action, c.sid]), [[1, 'next', 's1'], [2, 'prev', 's1']]);
  assert.equal(cmds[0].sentAt, env.timers.now);
});

test('a tap while the link is down is dropped, shown, and never sent later', async () => {
  const env = await paired();
  env.socket().drop();
  assert.equal(env.remote.view().status, 'disconnected');
  assert.equal(env.remote.tap('next'), 'dropped');

  env.timers.advance(600); // reconnect
  const second = env.socket();
  second.open();
  assert.equal(second.sentOf('phone.hello')[0].sid, 's1', 'resumes with the saved session');
  assert.equal(second.sentOf('phone.hello')[0].secret, 'phone-secret');
  assert.equal(second.sentOf('cmd').length, 0, 'the dropped tap is not replayed');
});

test('no reply in time shows "result unknown" and nothing is resent', async () => {
  const env = await paired();
  env.remote.tap('next');
  env.timers.advance(1_600);
  assert.equal(env.remote.view().status, 'unknown_result');
  assert.equal(env.socket().sentOf('cmd').length, 1);

  // A late reply clears the warning but still causes no resend.
  env.socket().push({ t: 'ack', sid: 's1', seq: 1, status: 'executed' });
  assert.equal(env.remote.view().status, 'ready');
  assert.equal(env.socket().sentOf('cmd').length, 1);
});

test('rejections are shown with their reason', async () => {
  const env = await paired();
  const cases: [string, Status][] = [
    ['no_show', 'no_show'],
    ['ambiguous', 'ambiguous'],
    ['permission', 'permission'],
    ['mac_offline', 'mac_offline'],
    ['expired', 'disconnected'],
  ];
  for (const [reason, expected] of cases) {
    env.remote.tap('next');
    const seq = env.remote.view().lastSeq;
    env.socket().push({ t: 'ack', sid: 's1', seq, status: 'rejected', reason });
    assert.equal(env.remote.view().status, expected, reason);
  }
});

test('a successful tap after a problem returns to ready', async () => {
  const env = await paired();
  env.remote.tap('next');
  env.socket().push({ t: 'ack', sid: 's1', seq: 1, status: 'rejected', reason: 'no_show' });
  env.remote.tap('next');
  env.socket().push({ t: 'ack', sid: 's1', seq: 2, status: 'executed' });
  assert.equal(env.remote.view().status, 'ready');
});

test('the Mac going away and coming back is reflected', async () => {
  const env = await paired();
  env.socket().push({ t: 'peer', sid: 's1', macOnline: false });
  assert.equal(env.remote.view().status, 'mac_offline');
  env.socket().push({ t: 'peer', sid: 's1', macOnline: true });
  assert.equal(env.remote.view().status, 'ready');
  env.socket().push({ t: 'mac.status', sid: 's1', show: 'no_show' });
  assert.equal(env.remote.view().status, 'no_show');
});

test('when the session ends, taps stop being sent and the session is forgotten', async () => {
  const env = await paired();
  env.socket().push({ t: 'session.ended', sid: 's1', reason: 'peer' });
  await Promise.resolve();
  assert.equal(env.remote.view().status, 'session_ended');
  assert.equal(env.remote.tap('next'), 'dropped');
  assert.equal(env.socket().sentOf('cmd').length, 0);
  assert.equal(env.store.get('r1.session'), '');
});

test('ending the session from the phone tells the relay', async () => {
  const env = await paired();
  await env.remote.endSession();
  assert.equal(env.socket().sentOf('session.end').length, 1);
  assert.equal(env.remote.tap('next'), 'dropped');
});

test('a saved session is resumed after the app restarts, continuing the numbering', async () => {
  const env = setup({ 'r1.session': JSON.stringify({ sid: 's9', secret: 'x', macName: 'Old Mac' }), 'r1.lastSeq': '41' });
  await env.remote.start();
  env.socket().open();
  assert.equal(env.socket().sentOf('phone.hello')[0].sid, 's9');
  env.socket().push({ t: 'session.resumed', sid: 's9', macOnline: true, macName: 'Old Mac' });
  env.remote.tap('next');
  assert.equal(env.socket().sentOf('cmd')[0].seq, 42, 'numbers keep rising so the Mac does not see a repeat');
});

test('a silent link is treated as lost', async () => {
  const env = await paired();
  env.timers.advance(5_000 * 3 + 2_500);
  assert.equal(env.remote.view().status, 'disconnected');
});
