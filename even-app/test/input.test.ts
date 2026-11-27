import { test } from 'node:test';
import assert from 'node:assert/strict';
import { classify, EventType, Source } from '../src/input.ts';
import { relayWebSocketURL } from '../src/protocol.ts';

const ring = (eventType: unknown) => ({ sysEvent: { eventType, eventSource: Source.RING } });
const text = (eventType: unknown) => ({ textEvent: { eventType } });

test('ring tap means next, ring double tap means previous', () => {
  assert.equal(classify(ring(EventType.CLICK)).action, 'next');
  assert.equal(classify(ring(EventType.DOUBLE_CLICK)).action, 'prev');
});

test('a ring tap whose type was normalised away (0 → undefined) still means next', () => {
  assert.equal(classify(ring(undefined)).action, 'next');
});

test('swipe down means next, swipe up means previous', () => {
  assert.equal(classify(text(EventType.SCROLL_BOTTOM)).action, 'next');
  assert.equal(classify(text(EventType.SCROLL_TOP)).action, 'prev');
  // Should a swipe ever arrive with the ring as source, it maps the same way.
  assert.equal(classify(ring(EventType.SCROLL_BOTTOM)).action, 'next');
  assert.equal(classify(ring(EventType.SCROLL_TOP)).action, 'prev');
});

test('with swipes switched off, swipes do nothing', () => {
  assert.equal(classify(text(EventType.SCROLL_BOTTOM), false).action, null);
  assert.equal(classify(text(EventType.SCROLL_TOP), false).action, null);
  assert.equal(classify(ring(EventType.CLICK), false).action, 'next');
});

test('taps and double taps from the temples never move slides', () => {
  for (const source of [Source.GLASSES_L, Source.GLASSES_R]) {
    assert.equal(classify({ sysEvent: { eventType: EventType.CLICK, eventSource: source } }).action, null);
    assert.equal(classify({ sysEvent: { eventType: EventType.DOUBLE_CLICK, eventSource: source } }).action, null);
    // A swipe that does carry a temple source is refused too.
    assert.equal(classify({ sysEvent: { eventType: EventType.SCROLL_BOTTOM, eventSource: source } }).action, null);
  }
});

test('source-less taps never move slides', () => {
  assert.equal(classify(text(EventType.CLICK)).action, null);
  assert.equal(classify(text(undefined)).action, null);
  assert.equal(classify(text(EventType.DOUBLE_CLICK)).action, null);
  assert.equal(classify({ sysEvent: { eventType: EventType.CLICK } }).action, null);
  assert.equal(classify({ listEvent: { eventType: EventType.CLICK } }).action, null);
  assert.equal(classify({}).action, null);
});

test('long presses never move slides', () => {
  assert.equal(classify(ring(9)).action, null);
  assert.equal(classify(ring(10)).action, null);
  assert.equal(classify(text(9)).action, null);
});

test('the source and type may arrive as names or numeric strings', () => {
  assert.equal(classify({ sysEvent: { eventType: 'CLICK_EVENT', eventSource: 'TOUCH_EVENT_FROM_RING' } }).action, 'next');
  assert.equal(classify({ sysEvent: { eventType: '3', eventSource: '2' } }).action, 'prev');
  assert.equal(classify(text('SCROLL_BOTTOM_EVENT')).action, 'next');
  assert.equal(classify(text('1')).action, 'prev');
  assert.equal(classify({ sysEvent: { eventType: 'CLICK', eventSource: 'TOUCH_EVENT_FROM_GLASSES_R' } }).action, null);
});

test('payloads seen in the Even simulator 0.9.5', () => {
  assert.equal(classify({ sysEvent: { eventSource: 2 } }).action, 'next');
  assert.equal(classify({ sysEvent: { eventType: 3, eventSource: 2 } }).action, 'prev');
  assert.equal(classify({ sysEvent: { eventSource: 1 } }).action, null);
  assert.equal(classify({ textEvent: { containerID: 1, containerName: 'status', eventType: 2 } } as never).action, 'next');
  assert.equal(classify({ textEvent: { containerID: 1, containerName: 'status', eventType: 1 } } as never).action, 'prev');
});

test('the relay address may carry a path; the socket goes to <path>/ws', () => {
  assert.equal(relayWebSocketURL('https://relay.example.ts.net'), 'wss://relay.example.ts.net/ws');
  assert.equal(relayWebSocketURL('https://relay.example.ts.net/r1'), 'wss://relay.example.ts.net/r1/ws');
  assert.equal(relayWebSocketURL('https://relay.example.ts.net/r1/'), 'wss://relay.example.ts.net/r1/ws');
  assert.equal(relayWebSocketURL('http://127.0.0.1:8787'), 'ws://127.0.0.1:8787/ws');
});
