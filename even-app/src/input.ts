// Turns Even Hub input events into slide actions (PRD §4.1).
//
// Kept free of SDK imports so it can be tested in plain Node. The numbers mirror the SDK's
// enums (checked against @evenrealities/even_hub_sdk 0.0.16, dist/index.d.ts):
//   OsEventTypeList: CLICK_EVENT=0, SCROLL_TOP_EVENT=1 (swipe up), SCROLL_BOTTOM_EVENT=2 (swipe down),
//                    DOUBLE_CLICK_EVENT=3, LONG_PRESS_EVENT=9, LONG_PRESS_RELEASE_EVENT=10
//   EventSourceType: GLASSES_R=1, RING=2, GLASSES_L=3
//
// Gestures (decided 2026-11-26/27):
//   tap         → next      only when the event says it came from the R1 ring
//   double tap  → previous  only when the event says it came from the R1 ring
//   swipe down  → next      source unknown: swipes arrive without a source (seen in the
//   swipe up    → previous  simulator and on the device), so a temple swipe also counts
// Long presses and everything else never move slides.

export const EventType = {
  CLICK: 0,
  SCROLL_TOP: 1,
  SCROLL_BOTTOM: 2,
  DOUBLE_CLICK: 3,
} as const;

export const Source = {
  GLASSES_R: 1,
  RING: 2,
  GLASSES_L: 3,
} as const;

export type SlideAction = 'next' | 'prev';

/** Swipes cannot be traced to the ring; set to false to make the app ring-only again. */
export const SWIPES_ENABLED = true;

/** Minimal shape of the SDK's event object; only the fields this app reads. */
export interface HubEventLike {
  textEvent?: { eventType?: unknown } | null;
  listEvent?: { eventType?: unknown } | null;
  sysEvent?: { eventType?: unknown; eventSource?: unknown } | null;
}

/** Accepts the forms the host may send (number, numeric string, enum name) like the SDK does. */
export function normalizeEventType(raw: unknown): number | undefined {
  if (typeof raw === 'number' && Number.isInteger(raw)) return raw;
  if (typeof raw === 'string') {
    if (/^\d+$/.test(raw)) return Number(raw);
    const name = raw.toUpperCase().replace(/_EVENT$/, '');
    const byName: Record<string, number> = { CLICK: 0, SCROLL_TOP: 1, SCROLL_BOTTOM: 2, DOUBLE_CLICK: 3 };
    return byName[name];
  }
  return undefined;
}

export function normalizeSource(raw: unknown): number | undefined {
  if (typeof raw === 'number' && Number.isInteger(raw)) return raw;
  if (typeof raw === 'string') {
    if (/^\d+$/.test(raw)) return Number(raw);
    const upper = raw.toUpperCase();
    if (upper.endsWith('RING')) return Source.RING;
    if (upper.endsWith('GLASSES_R')) return Source.GLASSES_R;
    if (upper.endsWith('GLASSES_L')) return Source.GLASSES_L;
  }
  return undefined;
}

export interface Classified {
  action: SlideAction | null;
  /** Why something does or does not happen, for the input log on the phone. */
  note: string;
  kind: 'sys' | 'text' | 'list' | 'none';
  eventType: number | undefined;
  source: number | undefined;
}

function tapAction(eventType: number | undefined): SlideAction | null {
  if (eventType === EventType.CLICK) return 'next';
  if (eventType === EventType.DOUBLE_CLICK) return 'prev';
  return null;
}

function swipeAction(eventType: number | undefined, swipes: boolean): SlideAction | null {
  if (!swipes) return null;
  if (eventType === EventType.SCROLL_BOTTOM) return 'next';
  if (eventType === EventType.SCROLL_TOP) return 'prev';
  return null;
}

/**
 * Decides what one Even Hub event means.
 *
 * Taps carry a source on `sysEvent.eventSource`; only ring taps count (IN-4). A click's type
 * is 0, which the SDK may normalise to `undefined`; on a `sysEvent` that carries a source, a
 * missing type is therefore read as a click. Swipes arrive as `textEvent` without a source.
 * If a swipe ever does arrive with a source, a temple source is still refused.
 */
export function classify(event: HubEventLike, swipes: boolean = SWIPES_ENABLED): Classified {
  const sys = event.sysEvent;
  if (sys) {
    const source = normalizeSource(sys.eventSource);
    const rawType = normalizeEventType(sys.eventType);
    const eventType = rawType === undefined && source !== undefined ? EventType.CLICK : rawType;
    const base = { kind: 'sys' as const, eventType, source };

    if (source !== Source.RING) {
      return { ...base, action: null, note: source === undefined ? 'no source' : 'not from ring' };
    }
    const action = tapAction(eventType) ?? swipeAction(eventType, swipes);
    return { ...base, action, note: action ? `ring ${action}` : 'unassigned ring gesture' };
  }

  if (event.textEvent) {
    const eventType = normalizeEventType(event.textEvent.eventType);
    const base = { kind: 'text' as const, eventType, source: undefined };
    const action = swipeAction(eventType, swipes);
    if (action) return { ...base, action, note: `swipe ${action} (source unknown)` };
    return { ...base, action: null, note: 'text event without a source' };
  }

  if (event.listEvent) {
    return {
      kind: 'list',
      eventType: normalizeEventType(event.listEvent.eventType),
      source: undefined,
      action: null,
      note: 'list event',
    };
  }
  return { kind: 'none', eventType: undefined, source: undefined, action: null, note: 'other event' };
}
