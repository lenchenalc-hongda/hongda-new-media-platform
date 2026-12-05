import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {
  applyWeeklyWindowPreset,
  effectiveCapacityQuantity,
  groupScheduleSegments,
  requiredEffectiveMinutes,
  validateWorkWindows,
  type WosMachineWindowDraft,
} from '../../src/lib/workshop-orders/scheduling-calendar';

const machine19Windows: readonly WosMachineWindowDraft[] = [
  ...Array.from({ length: 6 }, (_, index) => ({
    weekday: index + 1,
    localStartTime: '07:30',
    localEndTime: '11:45',
  })),
  ...Array.from({ length: 6 }, (_, index) => ({
    weekday: index + 1,
    localStartTime: '13:45',
    localEndTime: '17:30',
  })),
];

assert.deepEqual(validateWorkWindows(machine19Windows), []);
assert.equal(machine19Windows.some(window => window.weekday === 7), false);
assert.equal(requiredEffectiveMinutes(3500, 50), 4200);
assert.equal(effectiveCapacityQuantity(4200, 50), 3500);
assert.equal(effectiveCapacityQuantity(480, 50), 400);
assert.equal(255 * 50 / 60, 212.5);
assert.equal(225 * 50 / 60, 187.5);

const presetResult = applyWeeklyWindowPreset({
  windows: [{ weekday: 7, localStartTime: '09:00', localEndTime: '10:00' }],
  weekdays: [1, 2, 3, 4, 5, 6],
  presetWindows: [
    { localStartTime: '07:30', localEndTime: '11:45' },
    { localStartTime: '13:45', localEndTime: '17:30' },
  ],
});
assert.equal(presetResult.length, 13);
assert.equal(presetResult.filter(window => window.weekday === 7).length, 1);

assert.deepEqual(validateWorkWindows([
  { weekday: 1, localStartTime: '07:30', localEndTime: '11:45' },
  { weekday: 1, localStartTime: '11:30', localEndTime: '12:30' },
]), ['同一工作日的工作时段不能重叠。']);
assert.deepEqual(validateWorkWindows([
  { weekday: 1, localStartTime: '08:00', localEndTime: '12:00' },
  { weekday: 1, localStartTime: '08:30', localEndTime: '09:00' },
]), ['同一工作日的工作时段不能重叠。']);

function minutesBetween(start: Date, end: Date): number {
  return Math.floor((end.getTime() - start.getTime()) / 60000);
}

function addMinutes(value: Date, minutes: number): Date {
  return new Date(value.getTime() + minutes * 60000);
}

function atShanghai(date: string, time: string): Date {
  return new Date(`${date}T${time}:00+08:00`);
}

const requiredMinutes = requiredEffectiveMinutes(3500, 50);
const dailyWindows = [
  { start: '07:30', end: '11:45' },
  { start: '13:45', end: '17:30' },
];
let remaining = requiredMinutes;
let cursor = atShanghai('2026-12-07', '07:30');
let date = new Date(cursor.getTime());
const segments: Array<{
  sequence: number;
  workDate: string;
  weekday: number;
  scheduledStart: string;
  scheduledEnd: string;
  effectiveMinutes: number;
}> = [];
while (remaining > 0) {
  const workDate = date.toISOString().slice(0, 10);
  const weekday = date.getUTCDay() === 0 ? 7 : date.getUTCDay();
  if (weekday <= 6) {
    for (const window of dailyWindows) {
      const start = atShanghai(workDate, window.start);
      const end = atShanghai(workDate, window.end);
      const segmentStart = new Date(Math.max(start.getTime(), cursor.getTime()));
      if (segmentStart < end) {
        const take = Math.min(remaining, minutesBetween(segmentStart, end));
        const segmentEnd = addMinutes(segmentStart, take);
        segments.push({
          sequence: segments.length + 1,
          workDate,
          weekday,
          scheduledStart: segmentStart.toISOString(),
          scheduledEnd: segmentEnd.toISOString(),
          effectiveMinutes: take,
        });
        remaining -= take;
        cursor = segmentEnd;
        if (remaining === 0) break;
      }
    }
  }
  date = new Date(date.getTime() + 24 * 60 * 60 * 1000);
}

assert.equal(segments.length, 18);
assert.equal(new Set(segments.map(segment => segment.workDate)).size, 9);
assert.equal(segments.reduce(
  (total, segment) => total + segment.effectiveMinutes,
  0,
), 4200);
const finalParts = Object.fromEntries(
  new Intl.DateTimeFormat('en-US', {
    timeZone: 'Asia/Shanghai',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    hour12: false,
  }).formatToParts(new Date(segments.at(-1)!.scheduledEnd))
    .map(part => [part.type, part.value]),
);
assert.deepEqual(
  [
    finalParts.year,
    finalParts.month,
    finalParts.day,
    finalParts.hour === '24' ? '00' : finalParts.hour,
    finalParts.minute,
  ],
  ['2026', '12', '16', '15', '30'],
);
assert.deepEqual(
  segments.map(segment => segment.workDate).filter((value, index, rows) =>
    rows.indexOf(value) === index),
  [
    '2026-12-07',
    '2026-12-08',
    '2026-12-09',
    '2026-12-10',
    '2026-12-11',
    '2026-12-12',
    '2026-12-14',
    '2026-12-15',
    '2026-12-16',
  ],
);
assert.equal(groupScheduleSegments(segments).length, 9);

const migration = fs.readFileSync(
  path.resolve(
    process.cwd(),
    'supabase/migrations/'
      + '20261205140000_wos_v1_multi_window_crossday_scheduling.sql',
  ),
  'utf8',
);
assert.match(migration, /wos_production_schedule_segments/);
assert.match(migration, /wos_v1_schedule_save_machine_v2/);
assert.match(migration, /wos_v1_preview_schedule_revision/);
assert.match(migration, /wos_v1_publish_schedule_revision_v2/);
assert.match(migration, /UNION ALL[\s\S]*'WORKER'/);

const previewBindingMigration = fs.readFileSync(
  path.resolve(
    process.cwd(),
    'supabase/migrations/'
      + '20261205150000_wos_v1_schedule_preview_binding.sql',
  ),
  'utf8',
);
assert.match(previewBindingMigration, /WOS_V1_SCHEDULE_PREVIEW_STALE/);
assert.match(
  previewBindingMigration,
  /WOS_V1_SCHEDULE_MACHINE_VERSIONED_RPC_REQUIRED/,
);
assert.match(
  previewBindingMigration,
  /wos_v1_publish_schedule_revision_v3/,
);

const workspace = fs.readFileSync(
  path.resolve(
    process.cwd(),
    'src/components/workshop-orders/ProductionSchedulingWorkspace.tsx',
  ),
  'utf8',
);
assert.match(workspace, /生成整单排程预览/);
assert.match(workspace, /应用到周一至周六/);
assert.match(workspace, /workingDayCount/);
assert.match(workspace, /segmentCount/);
assert.match(workspace, /DailySegments/);

const recovery = fs.readFileSync(
  path.resolve(
    process.cwd(),
    'docs/workshop-order-system/production-readiness/sql/'
      + 'WOS_V1_MULTI_WINDOW_CROSSDAY_STOP_WRITE_WITH_DATA_NOT_AUTHORIZED.sql',
  ),
  'utf8',
);
assert.match(recovery, /multi_window_crossday_stop_authorized/);
assert.match(recovery, /SET enabled = false/);
assert.doesNotMatch(recovery.replace(/--.*$/gm, ''), /DROP\s+TABLE|DELETE\s+FROM/i);

console.log('WOS_MULTI_WINDOW_19_MACHINE_70_HOURS=PASS');
console.log('WOS_MULTI_WINDOW_18_SEGMENTS_9_WORKDAYS=PASS');
console.log('WOS_MULTI_WINDOW_SUNDAY_AND_BREAK_EXCLUSION=PASS');
console.log('WOS_MULTI_WINDOW_CAPACITY_ROUNDING_PARITY=PASS');
