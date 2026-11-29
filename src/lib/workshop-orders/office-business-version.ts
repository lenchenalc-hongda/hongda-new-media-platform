import {
  WOS_V1_IMAGE_CATEGORIES,
} from './production-app-contract';

type WosV1ImageCategory = (typeof WOS_V1_IMAGE_CATEGORIES)[number];

export function normalizeWosBusinessText(value: unknown): string {
  return typeof value === 'string' ? value.trim() : '';
}

export function normalizeWosNullableBusinessText(value: unknown): string | null {
  const normalized = normalizeWosBusinessText(value);
  return normalized || null;
}

export function didWosVerifiedImageHashesChange(input: {
  readonly currentHashes: ReadonlyMap<string, string>;
  readonly replacementHashes: ReadonlyMap<WosV1ImageCategory, string>;
}): boolean {
  if (input.currentHashes.size !== WOS_V1_IMAGE_CATEGORIES.length
    || input.replacementHashes.size !== WOS_V1_IMAGE_CATEGORIES.length) {
    throw new Error('FOUR_VERIFIED_IMAGE_HASHES_REQUIRED');
  }
  return WOS_V1_IMAGE_CATEGORIES.some(category =>
    input.currentHashes.get(category) !== input.replacementHashes.get(category));
}
