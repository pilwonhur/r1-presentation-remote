import { test } from 'node:test';
import assert from 'node:assert/strict';
import { GlassesDisplay, withTimeout, type GlassesState } from '../src/glasses.ts';

test('withTimeout gives the fallback when the call hangs or fails, the value otherwise', async () => {
  assert.equal(await withTimeout(new Promise<boolean>(() => {}), 20, false), false);
  assert.equal(await withTimeout(Promise.reject(new Error('no glasses')), 20, false), false);
  assert.equal(await withTimeout(Promise.resolve(true), 20, false), true);
});

/** A stand-in for the Even bridge with only the two calls the display uses. */
function fakeBridge(createResult: () => Promise<number>) {
  const upgrades: string[] = [];
  let creates = 0;
  const bridge = {
    createStartUpPageContainer: () => {
      creates += 1;
      return createResult();
    },
    textContainerUpgrade: (u: { content?: string }) => {
      upgrades.push(u.content ?? '');
      return Promise.resolve(true);
    },
  };
  return { bridge: bridge as never, upgrades, creates: () => creates };
}

test('without glasses the page fails quietly and text updates are skipped', async () => {
  const fake = fakeBridge(() => Promise.reject(new Error('glasses not connected')));
  const display = new GlassesDisplay(fake.bridge);
  const states: GlassesState[] = [];
  display.onState = (s) => states.push(s);
  display.show('Ready - Mac');
  await display.ensure();
  display.show('Connection lost');
  assert.deepEqual(states, ['creating', 'failed']);
  assert.deepEqual(fake.upgrades, [], 'nothing is sent to absent glasses');
});

test('with glasses the page shows the latest text and later updates', async () => {
  const fake = fakeBridge(() => Promise.resolve(0)); // 0 = success
  const display = new GlassesDisplay(fake.bridge);
  display.show('Ready - Mac');
  await display.ensure();
  assert.equal(display.current, 'shown');
  display.show('Ready - Mac'); // unchanged text is not resent
  display.show('Connection lost');
  assert.deepEqual(fake.upgrades, ['Connection lost']);
  await display.ensure(); // already shown: no second page
  assert.equal(fake.creates(), 1);
});

test('glasses put away and taken out again get the page back', async () => {
  const fake = fakeBridge(() => Promise.resolve(0));
  const display = new GlassesDisplay(fake.bridge);
  await display.ensure();
  display.markAbsent();
  assert.equal(display.current, 'absent');
  display.show('Ready - Mac'); // while away: not sent
  assert.deepEqual(fake.upgrades, []);
  await display.ensure();
  assert.equal(display.current, 'shown');
  assert.equal(fake.creates(), 2);
});
