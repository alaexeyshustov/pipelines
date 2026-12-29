import { expect } from '@playwright/test';

/**
 * Asserts that `list` is an array with at least one item and returns it. Wrap both sides of a list comparison in
 * it: an empty fixture or an empty step output would otherwise pass as `[]` equal to `[]`.
 */
export const nonEmpty = <T>(list: readonly T[] | undefined, label: string) => {
  expect(list, `${label}: not a list`).toBeInstanceOf(Array);
  expect(list?.length, `${label}: empty`).toBeGreaterThan(0);
  return [...(list ?? [])];
};
