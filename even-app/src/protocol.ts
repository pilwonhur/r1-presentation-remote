// Message format shared with the relay and the Mac receiver (PRD §4.5).
// Mirrors mac/Sources/R1Protocol/Wire.swift; keep the two in step.

export const PROTOCOL_VERSION = 1;

/** [제안] values from the PRD; same numbers as R1Config in Wire.swift. */
export const Timing = {
  ackTimeoutMs: 1_500, // CMD-6
  heartbeatIntervalMs: 5_000, // CMD-7
  heartbeatMissLimit: 2,
  connectTimeoutMs: 8_000,
  reconnectMaxMs: 5_000,
} as const;

export interface Wire {
  t: string;
  v?: number;
  name?: string;
  code?: string;
  ttlMs?: number;
  sid?: string;
  secret?: string;
  seq?: number;
  action?: string;
  sentAt?: number;
  relayAt?: number;
  macAt?: number;
  doneAt?: number;
  status?: string;
  reason?: string;
  id?: number;
  at?: number;
  now?: number;
  macName?: string;
  macOnline?: boolean;
  phoneOnline?: boolean;
  show?: string;
  left?: number;
}

export function parseWire(text: string): Wire | null {
  try {
    const value = JSON.parse(text);
    return value && typeof value === 'object' && typeof value.t === 'string' ? (value as Wire) : null;
  } catch {
    return null;
  }
}

/** Same estimate as ClockSync in Wire.swift: relay time = local time + offset. */
export class ClockSync {
  private samples: { rtt: number; offset: number }[] = [];
  private seedOffset = 0;

  seed(relayNow: number, local: number): void {
    this.seedOffset = relayNow - local;
  }

  sample(sentLocal: number, relayNow: number, receivedLocal: number): void {
    const rtt = Math.max(0, receivedLocal - sentLocal);
    this.samples.push({ rtt, offset: relayNow - (sentLocal + Math.floor(rtt / 2)) });
    if (this.samples.length > 8) this.samples.shift();
  }

  get offset(): number {
    if (this.samples.length === 0) return this.seedOffset;
    return this.samples.reduce((best, s) => (s.rtt < best.rtt ? s : best)).offset;
  }

  relayNow(local: number): number {
    return local + this.offset;
  }
}

/** `https://host` → `wss://host/ws`, `https://host/r1` → `wss://host/r1/ws` (same rule as Swift). */
export function relayWebSocketURL(base: string): string {
  const url = new URL(base);
  url.protocol = url.protocol === 'http:' ? 'ws:' : 'wss:';
  url.pathname = url.pathname.replace(/\/+$/, '') + '/ws';
  url.search = '';
  url.hash = '';
  return url.toString();
}
