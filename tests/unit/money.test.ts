import { describe, expect, it } from 'vitest';
import { MoneyError, add, formatMinor, money, parseMinor, ratioBps, sub, sum, toDecimalString } from '../../src/domain/money.js';

describe('money', () => {
  it('parses and formats exact integers beyond float precision', () => {
    expect(formatMinor(parseMinor('99999999999999'))).toBe('99999999999999');
    expect(parseMinor('100000000000000')).toBe(100_000_000_000_000n); // iOS Money.maxInputPaise
    expect(parseMinor('-5')).toBe(-5n);
    expect(parseMinor('0')).toBe(0n);
  });
  it.each(['', '1.5', '01', '-0x1', '1e3', ' 1', 'NaN', '100000000000001', '10000000000000000', '+1', '--1'])('rejects %j', (v) => {
    expect(() => parseMinor(v)).toThrow(MoneyError);
  });
  it('adds/subtracts same currency exactly (0.1+0.2 analogue in paise)', () => {
    expect(add(money(10n, 'INR'), money(20n, 'INR')).minor).toBe(30n);
    expect(sub(money(10n, 'INR'), money(20n, 'INR')).minor).toBe(-10n);
    expect(sum([money(1n, 'INR'), money(2n, 'INR')], 'INR').minor).toBe(3n);
  });
  it('refuses mixed-currency arithmetic', () => {
    expect(() => add(money(1n, 'INR'), money(1n, 'USD'))).toThrow(MoneyError);
  });
  it('computes ratio in bps with half-up rounding; null for non-positive denominator', () => {
    expect(ratioBps(1n, 3n)).toBe(3333n);
    expect(ratioBps(2n, 3n)).toBe(6667n);
    expect(ratioBps(-1n, 3n)).toBe(-3333n);
    expect(ratioBps(1n, 0n)).toBeNull();
  });
  it('formats decimal strings', () => {
    expect(toDecimalString(28500000n)).toBe('285000.00');
    expect(toDecimalString(-5n)).toBe('-0.05');
  });
});
