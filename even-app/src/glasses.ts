// What the G2 glasses show (PRD §4.2): one full-screen text container, updated in place.
//
// The glasses are optional (PRD UI-5): the remote works without them, so creating the
// glasses page never blocks anything else. It is attempted when the glasses look connected
// and again when they connect later, never in a loop, so the Even app does not keep
// showing its "glasses not connected" notice.

import {
  CreateStartUpPageContainer,
  StartUpPageCreateResult,
  TextContainerProperty,
  TextContainerUpgrade,
  type EvenAppBridge,
} from '@evenrealities/even_hub_sdk';
import type { RemoteView, Status } from './remote.ts';

const CONTAINER_ID = 1;
const CONTAINER_NAME = 'status'; // ≤ 16 characters, unique on the page
const CREATE_TIMEOUT_MS = 3_000;

/**
 * UI-2. English for now: the docs say characters missing from the glasses font are dropped
 * silently, and whether Hangul is in that font is unverified. Switch to Korean once checked.
 */
export function glassesText(view: RemoteView): string {
  const line: Record<Status, string> = {
    connecting: 'Connecting...',
    unpaired: 'Enter the code\non your iPhone',
    ready: `Ready - ${view.macName || 'Mac'}`,
    no_show: 'No slide show',
    ambiguous: 'More than one show',
    permission: 'Mac needs permission',
    mac_offline: 'Mac not connected',
    disconnected: 'Connection lost',
    unknown_result: 'Result unknown',
    session_ended: 'Session ended',
  };
  return `R1 Presenter\n\n${line[view.status]}`;
}

export type GlassesState = 'unknown' | 'absent' | 'creating' | 'shown' | 'failed';

/** Resolves to `fallback` if `promise` has not settled within `ms`. */
export function withTimeout<T>(promise: Promise<T>, ms: number, fallback: T): Promise<T> {
  return new Promise<T>((resolve) => {
    const timer = setTimeout(() => resolve(fallback), ms);
    promise.then(
      (value) => {
        clearTimeout(timer);
        resolve(value);
      },
      () => {
        clearTimeout(timer);
        resolve(fallback);
      },
    );
  });
}

export class GlassesDisplay {
  onState: (state: GlassesState) => void = () => {};
  log: (line: string) => void = () => {};

  private readonly bridge: EvenAppBridge;
  private state: GlassesState = 'unknown';
  private latest = '';
  private shownText = '';

  constructor(bridge: EvenAppBridge) {
    this.bridge = bridge;
  }

  get current(): GlassesState {
    return this.state;
  }

  /** Records that the glasses are not available (in the case or disconnected). The page is
   *  created again when they come back. */
  markAbsent(): void {
    if (this.state !== 'creating' && this.state !== 'absent') this.setState('absent');
  }

  /**
   * Creates the single page if it does not exist yet. Its container captures input, which
   * ring and temple events need (IN-1). Safe to call repeatedly; never throws or blocks.
   */
  async ensure(): Promise<void> {
    if (this.state === 'shown' || this.state === 'creating') return;
    this.setState('creating');
    const page = new CreateStartUpPageContainer({
      containerTotalNum: 1,
      textObject: [
        new TextContainerProperty({
          xPosition: 0,
          yPosition: 0,
          width: 576,
          height: 288,
          borderWidth: 0,
          borderColor: 0,
          paddingLength: 16,
          containerID: CONTAINER_ID,
          containerName: CONTAINER_NAME,
          content: this.latest,
          isEventCapture: 1,
        }),
      ],
    });
    const result = await withTimeout(
      this.bridge.createStartUpPageContainer(page).then((r) => r === StartUpPageCreateResult.success),
      CREATE_TIMEOUT_MS,
      false,
    );
    this.log(result ? 'ev=glasses_page_ok' : 'ev=glasses_page_unavailable');
    if (result) {
      this.shownText = this.latest;
      this.setState('shown');
    } else {
      this.setState('failed');
    }
  }

  /** Never awaited by the tap path, so a slow display update cannot delay a command (UI-3). */
  show(text: string): void {
    this.latest = text;
    if (this.state !== 'shown' || text === this.shownText) return;
    this.shownText = text;
    this.bridge
      .textContainerUpgrade(
        new TextContainerUpgrade({ containerID: CONTAINER_ID, containerName: CONTAINER_NAME, content: text }),
      )
      .catch(() => {});
  }

  private setState(state: GlassesState): void {
    this.state = state;
    this.onState(state);
  }
}
