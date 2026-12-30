export interface Flow {
  date: string; // ISO date
  amountMinor: bigint; // negative = money invested, positive = money received
}

export interface HoldingReturn {
  investedMinor: bigint;
  receivedMinor: bigint;
  valueMinor: bigint;
  /** Simple absolute return in bps: (value + received – invested) / invested. Null if nothing invested. */
  absoluteReturnBps: bigint | null;
  /** Annualised XIRR in bps; only when flows are declared complete and the solution exists. */
  xirrBps: bigint | null;
}

const DAY_MS = 86_400_000;

function dayNumber(iso: string): number {
  return Math.floor(Date.parse(`${iso}T00:00:00Z`) / DAY_MS);
}

/**
 * XIRR by bisection. The rate is a dimensionless ratio, so Number is acceptable here;
 * amounts are scaled from bigint minor units and never fed back into money arithmetic.
 */
export function xirr(flows: readonly Flow[], terminalValueMinor: bigint, asOf: string): number | null {
  const all = [...flows.map((f) => ({ d: dayNumber(f.date), a: Number(f.amountMinor) })), { d: dayNumber(asOf), a: Number(terminalValueMinor) }];
  const hasNeg = all.some((f) => f.a < 0);
  const hasPos = all.some((f) => f.a > 0);
  if (!hasNeg || !hasPos) return null;
  const t0 = Math.min(...all.map((f) => f.d));
  const npv = (r: number): number => all.reduce((acc, f) => acc + f.a / Math.pow(1 + r, (f.d - t0) / 365), 0);
  let lo = -0.9999;
  let hi = 100;
  let fLo = npv(lo);
  const fHi = npv(hi);
  if (!Number.isFinite(fLo) || !Number.isFinite(fHi) || fLo * fHi > 0) return null;
  for (let i = 0; i < 200; i++) {
    const mid = (lo + hi) / 2;
    const fMid = npv(mid);
    if (fLo * fMid <= 0) hi = mid;
    else {
      lo = mid;
      fLo = fMid;
    }
  }
  return (lo + hi) / 2;
}

export function holdingReturn(
  flows: readonly Flow[],
  valueMinor: bigint,
  asOf: string,
  flowsComplete: boolean,
): HoldingReturn {
  let invested = 0n;
  let received = 0n;
  for (const f of flows) {
    if (f.amountMinor < 0n) invested += -f.amountMinor;
    else received += f.amountMinor;
  }
  const absolute =
    invested > 0n
      ? (() => {
          const gain = (valueMinor + received - invested) * 10_000n;
          const half = invested / 2n;
          return gain >= 0n ? (gain + half) / invested : -((-gain + half) / invested);
        })()
      : null;
  let xirrBps: bigint | null = null;
  if (flowsComplete && invested > 0n) {
    const r = xirr(flows, valueMinor, asOf);
    if (r !== null) xirrBps = BigInt(Math.round(r * 10_000));
  }
  return { investedMinor: invested, receivedMinor: received, valueMinor, absoluteReturnBps: absolute, xirrBps };
}
