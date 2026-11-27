// What the G2 glasses show (PRD §4.2): one full-screen text container, updated in place.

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

export class GlassesDisplay {
  private lastText = '';
  private readonly bridge: EvenAppBridge;

  constructor(bridge: EvenAppBridge) {
    this.bridge = bridge;
  }

  /** Creates the single page. Its container captures input so ring events reach the app (IN-1). */
  async create(initial: string): Promise<boolean> {
    const result = await this.bridge.createStartUpPageContainer(
      new CreateStartUpPageContainer({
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
            content: initial,
            isEventCapture: 1,
          }),
        ],
      }),
    );
    this.lastText = initial;
    return result === StartUpPageCreateResult.success;
  }

  /** Never awaited by the tap path, so a slow display update cannot delay a command (UI-3). */
  show(text: string): void {
    if (text === this.lastText) return;
    this.lastText = text;
    void this.bridge.textContainerUpgrade(
      new TextContainerUpgrade({ containerID: CONTAINER_ID, containerName: CONTAINER_NAME, content: text }),
    );
  }
}
