export const WOS_OPERATOR_NOTE_MIN = 10;
export const WOS_OPERATOR_NOTE_MAX = 500;

const edgeWhitespace = /^[\s\u0085]+|[\s\u0085]+$/gu;

export function normalizeWosOperatorNote(value: string): string | null {
  const normalized = value.replace(edgeWhitespace, '');
  return normalized.length > 0 ? normalized : null;
}

export function countWosOperatorNote(value: string): number {
  return Array.from(normalizeWosOperatorNote(value) ?? '').length;
}
