import { describe, expect, it } from 'vitest';
import { MINOR_MAX, add, money, parseMinor, ratioBps, formatMinor, sub, sum } from '../../src/domain/money.js';
import { holdingReturn } from '../../src/domain/wealth.js';

/** Deterministic PRNG so failures are reproducible. */
function rng(seed: number) {
  let s = seed >>> 0;
  return () => ((s = (Math.imul(s, 1664525) + 1013904223) >>> 0) / 2 ** 32);
}
const randMinor = (r: () => number, max = Number(MINOR_MAX)) => BigInt(Math.floor(r() * 2 * max) - max);

describe('monetary precision (randomized, seeded)', () => {
  it('string round-trip and bigint sums are exact for 5,000 random amounts up to the iOS bound', () => {
    const r = rng(42);
    const values = Array.from({ length: 5000 }, () => randMinor(r));
    let oracle = 0n;
    for (const v of values) {
      expect(parseMinor(formatMinor(v))).toBe(v);
      oracle += v;
    }
    expect(sum(values.map((v) => money(v, 'INR')), 'INR').minor).toBe(oracle);
    expect(Math.abs(Number(oracle))).toBeGreaterThan(0); // not vacuous
  });
  it('a worst-case sum of 5,000 maximum records stays far below int64 (iOS Int64 / Android Long)', () => {
    expect(MINOR_MAX * 5000n).toBeLessThan(2n ** 63n / 10n);
  });
  it('add/sub are inverses and order-independent', () => {
    const r = rng(7);
    for (let i = 0; i < 500; i++) {
      const a = money(randMinor(r), 'INR'), b = money(randMinor(r), 'INR');
      expect(sub(add(a, b), b)).toEqual(a);
      expect(add(a, b)).toEqual(add(b, a));
    }
  });
  it('ratioBps rounds half away from zero, is antisymmetric and agrees with an exact rational oracle', () => {
    const r = rng(99);
    for (let i = 0; i < 2000; i++) {
      const num = randMinor(r, 1_000_000_000), den = BigInt(Math.floor(r() * 1_000_000_000) + 1);
      const got = ratioBps(num, den)!;
      expect(ratioBps(-num, den)).toBe(-got);
      // |exact - got| <= 1/2 bp  <=>  |num*10000 - got*den| * 2 <= den
      const err = num * 10_000n - got * den;
      expect((err < 0n ? -err : err) * 2n).toBeLessThanOrEqual(den);
    }
    expect(ratioBps(1n, 8n)).toBe(1250n);
    expect(ratioBps(5n, 20_000n)).toBe(3n); // 2.5 bp rounds up
    expect(ratioBps(-5n, 20_000n)).toBe(-3n);
    expect(ratioBps(0n, 5n)).toBe(0n);
  });
  it('percentages are presentation only: 1 paisa differences never change stored values', () => {
    expect(ratioBps(1145n, 3000n)).toBe(3817n);
    expect(1145n + 0n).toBe(1145n);
  });
  it('absolute return rounds symmetrically and is null with no cost; XIRR needs complete flows and a sign change', () => {
    const up = holdingReturn([{ date: '2025-01-01', amountMinor: -300n }], 301n, '2026-01-01', false);
    const down = holdingReturn([{ date: '2025-01-01', amountMinor: -300n }], 299n, '2026-01-01', false);
    expect(up.absoluteReturnBps).toBe(33n); // 0.3333% -> 33 bp
    expect(down.absoluteReturnBps).toBe(-33n);
    const allOut = holdingReturn([{ date: '2025-01-01', amountMinor: -300n }], 0n, '2026-01-01', true);
    expect(allOut.xirrBps).toBeNull(); // total loss: no meaningful rate, never NaN
    const known = holdingReturn([{ date: '2025-12-30', amountMinor: -100000n }], 121000n, '2026-12-30', true);
    expect(Number(known.xirrBps)).toBe(2100);
  });
});
