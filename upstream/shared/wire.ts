export * from "../packages/phone-protocol/src/effort-levels.ts";
export * from "../packages/phone-protocol/src/wire.ts";

import type { WireTask as ProtocolWireTask } from "../packages/phone-protocol/src/wire.ts";

export interface ThreadIncognito {
  ttlMs?: number;
  expiresAt?: number;
  localOnly?: boolean;
  startedAt?: number;
}

export interface WireTask extends ProtocolWireTask {
  incognito?: ThreadIncognito;
}
