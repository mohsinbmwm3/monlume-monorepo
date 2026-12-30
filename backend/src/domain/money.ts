/**
 * Exact money arithmetic. Amounts are integer minor units (paise for INR) held as bigint
 * and serialized as decimal strings. Floating point is never used for money.
 */
export const SUPPORTED_CURRENCIES = ['INR', 'USD', 'EUR', 'GBP'] as const;
export type Currency = (typeof SUPPORTED_CURRENCIES)[number];

/**
 * Bound: 10^14 minor units, identical to the iOS `Money.maxInputPaise`. Keeps any sum of 5,000
 * records (<= 5x10^17) far below the int64 range used by iOS (9.2x10^18) and Android (Long).
 */
export const MINOR_MAX = 100_000_000_000_000n;
export const MINOR_PATTERN = /^-?(0|[1-9][0-9]{0,13}|100000000000000)$/;

export class MoneyError extends Error {}

export function parseMinor(value: string): bigint {
  if (!MINOR_PATTERN.test(value)) throw new MoneyError('Invalid minor-unit amount');
  const n = BigInt(value);
  if (n > MINOR_MAX || n < -MINOR_MAX) throw new MoneyError('Amount out of range');
  return n;
}

export function formatMinor(value: bigint): string {
  return value.toString(10);
}

export interface Money {
  readonly minor: bigint;
  readonly currency: Currency;
}

export function money(minor: bigint, currency: Currency): Money {
  return { minor, currency };
}

export function assertSameCurrency(a: Money, b: Money): void {
  if (a.currency !== b.currency) {
    throw new MoneyError('Mixed-currency arithmetic requires an explicit FX rate and date');
  }
}

export function add(a: Money, b: Money): Money {
  assertSameCurrency(a, b);
  return money(a.minor + b.minor, a.currency);
}

export function sub(a: Money, b: Money): Money {
  assertSameCurrency(a, b);
  return money(a.minor - b.minor, a.currency);
}

export function sum(values: readonly Money[], currency: Currency): Money {
  return values.reduce((acc, v) => add(acc, v), money(0n, currency));
}

/**
 * Ratio in basis points (1 bp = 0.01%), rounded half away from zero.
 * For presentation only; returns null when the denominator is not positive.
 */
export function ratioBps(numerator: bigint, denominator: bigint): bigint | null {
  if (denominator <= 0n) return null;
  const scaled = numerator * 10_000n;
  const half = denominator / 2n;
  return scaled >= 0n ? (scaled + half) / denominator : -((-scaled + half) / denominator);
}

/** Display helper: "285000.00" from 28500000n (2 decimal places for all supported currencies). */
export function toDecimalString(minor: bigint): string {
  const negative = minor < 0n;
  const abs = negative ? -minor : minor;
  const whole = abs / 100n;
  const frac = (abs % 100n).toString().padStart(2, '0');
  return `${negative ? '-' : ''}${whole.toString()}.${frac}`;
}
