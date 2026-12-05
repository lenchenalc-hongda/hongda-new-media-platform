export const WOS_WEEKDAYS = [
  { value: 1, label: '周一' },
  { value: 2, label: '周二' },
  { value: 3, label: '周三' },
  { value: 4, label: '周四' },
  { value: 5, label: '周五' },
  { value: 6, label: '周六' },
  { value: 7, label: '周日' },
] as const;

export interface WosMachineWindowDraft {
  readonly weekday: number;
  readonly localStartTime: string;
  readonly localEndTime: string;
}

export interface WosScheduleSegmentLike {
  readonly sequence: number;
  readonly workDate: string;
  readonly weekday: number;
  readonly scheduledStart: string;
  readonly scheduledEnd: string;
  readonly effectiveMinutes: number;
}

export type WosDailyScheduleSegments<T extends WosScheduleSegmentLike> = {
  readonly workDate: string;
  readonly weekday: number;
  readonly segments: readonly T[];
};

function compareWindows(
  left: WosMachineWindowDraft,
  right: WosMachineWindowDraft,
): number {
  return left.weekday - right.weekday
    || left.localStartTime.localeCompare(right.localStartTime)
    || left.localEndTime.localeCompare(right.localEndTime);
}

export function sortWorkWindows(
  windows: readonly WosMachineWindowDraft[],
): readonly WosMachineWindowDraft[] {
  return [...windows].sort(compareWindows);
}

export function validateWorkWindows(
  windows: readonly WosMachineWindowDraft[],
): readonly string[] {
  const issues: string[] = [];
  const seen = new Set<string>();
  const sorted = sortWorkWindows(windows);
  const latestEndByDay = new Map<number, string>();
  if (sorted.length === 0) issues.push('请至少配置一个工作时段。');
  for (const window of sorted) {
    if (window.weekday < 1 || window.weekday > 7) {
      issues.push('工作日必须在周一至周日之间。');
    }
    if (!/^([01]\d|2[0-3]):[0-5]\d$/.test(window.localStartTime)
      || !/^([01]\d|2[0-3]):[0-5]\d$/.test(window.localEndTime)) {
      issues.push('工作时段必须使用有效的 24 小时时间。');
    }
    if (window.localStartTime >= window.localEndTime) {
      issues.push('工作结束时间必须晚于开始时间。');
    }
    const key = `${window.weekday}:${window.localStartTime}:${window.localEndTime}`;
    if (seen.has(key)) issues.push('不能重复配置同一工作时段。');
    seen.add(key);
    const latestEnd = latestEndByDay.get(window.weekday);
    if (latestEnd && latestEnd > window.localStartTime) {
      issues.push('同一工作日的工作时段不能重叠。');
    }
    const currentLatest = latestEndByDay.get(window.weekday);
    if (!currentLatest || window.localEndTime > currentLatest) {
      latestEndByDay.set(window.weekday, window.localEndTime);
    }
  }
  return [...new Set(issues)];
}

export function applyWeeklyWindowPreset(input: {
  readonly windows: readonly WosMachineWindowDraft[];
  readonly weekdays: readonly number[];
  readonly presetWindows: readonly Omit<WosMachineWindowDraft, 'weekday'>[];
}): readonly WosMachineWindowDraft[] {
  const selectedDays = new Set(input.weekdays);
  return sortWorkWindows([
    ...input.windows.filter(window => !selectedDays.has(window.weekday)),
    ...input.weekdays.flatMap(weekday =>
      input.presetWindows.map(window => ({
        weekday,
        localStartTime: window.localStartTime,
        localEndTime: window.localEndTime,
      }))),
  ]);
}

export function groupScheduleSegments<T extends WosScheduleSegmentLike>(
  segments: readonly T[],
): readonly WosDailyScheduleSegments<T>[] {
  const groups = new Map<string, T[]>();
  for (const segment of segments) {
    const rows = groups.get(segment.workDate) ?? [];
    rows.push(segment);
    groups.set(segment.workDate, rows);
  }
  return [...groups.entries()]
    .sort(([left], [right]) => left.localeCompare(right))
    .map(([workDate, rows]) => ({
      workDate,
      weekday: rows[0]?.weekday ?? 1,
      segments: [...rows].sort((left, right) =>
        left.sequence - right.sequence),
    }));
}

export function requiredEffectiveMinutes(
  plannedQuantity: number,
  capacityPerHour: number,
): number {
  return Math.ceil(plannedQuantity * 60 / capacityPerHour);
}

export function effectiveCapacityQuantity(
  effectiveMinutes: number,
  capacityPerHour: number,
): number {
  return Math.floor(effectiveMinutes * capacityPerHour / 60);
}
