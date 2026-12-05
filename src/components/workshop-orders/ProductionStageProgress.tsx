'use client';

import {
  deriveWosProductionStage,
  WOS_PRODUCTION_STAGE_DEFINITIONS,
} from '@/lib/workshop-orders/production-stage-presentation';

interface ProductionStageProgressProps {
  readonly workflowStatus: string;
  readonly originStatus?: string | null;
  readonly compact?: boolean;
}

export default function ProductionStageProgress({
  workflowStatus,
  originStatus,
  compact = false,
}: ProductionStageProgressProps) {
  const presentation = deriveWosProductionStage({
    workflowStatus,
    originStatus,
  });
  const currentNumber = presentation.stageNumber;

  return (
    <section
      aria-label={`订单流程阶段：${presentation.stageLabel}，${presentation.positionLabel}`}
      data-workflow-status={workflowStatus}
      data-stage-key={presentation.stage?.key ?? 'UNKNOWN'}
      className={compact ? 'mt-3' : 'mt-4'}
    >
      <div className="flex flex-wrap items-center gap-2">
        <p className="text-xs font-semibold text-slate-950">
          当前阶段：{presentation.stageLabel}
        </p>
        <span className="rounded-full border border-slate-200 bg-slate-50 px-2 py-0.5 text-[11px] font-medium text-slate-700">
          {presentation.positionLabel}
        </span>
        <span className="text-[11px] text-slate-600">
          子状态：{presentation.subStatusLabel}
        </span>
        {presentation.exceptionLabel && (
          <span className={`rounded-full border px-2 py-0.5 text-[11px] font-semibold ${
            presentation.cancelledHistory
              ? 'border-slate-300 bg-slate-100 text-slate-700'
              : 'border-amber-300 bg-amber-50 text-amber-950'
          }`}>
            {presentation.exceptionLabel}
          </span>
        )}
      </div>

      <div
        role="progressbar"
        aria-label="订单业务流程阶段"
        aria-valuemin={1}
        aria-valuemax={8}
        aria-valuenow={currentNumber ?? undefined}
        aria-valuetext={currentNumber
          ? `${presentation.stageLabel}，第 ${currentNumber} / 8 阶段`
          : '阶段待确认'}
        className="mt-2 grid grid-cols-8 gap-1"
      >
        {WOS_PRODUCTION_STAGE_DEFINITIONS.map(stage => {
          const completed = currentNumber !== null && stage.number < currentNumber;
          const current = currentNumber === stage.number;
          return (
            <div key={stage.key} className="min-w-0">
              <div
                className={`h-2 rounded-sm ${
                  current
                    ? 'bg-blue-700'
                    : completed
                      ? 'bg-emerald-500'
                      : 'bg-slate-200'
                }`}
              />
              <span className="sr-only">
                {stage.label}
                {current ? '，当前阶段' : completed ? '，已走过' : '，未到'}
              </span>
            </div>
          );
        })}
      </div>

      {compact ? (
        <details className="mt-2">
          <summary className="cursor-pointer text-[11px] font-medium text-slate-600">
            查看完整 8 阶段
          </summary>
          <p className="mt-2 text-[11px] leading-5 text-slate-600">
            {WOS_PRODUCTION_STAGE_DEFINITIONS.map(stage => stage.label).join(' → ')}
          </p>
        </details>
      ) : (
        <div className="mt-2 grid grid-cols-4 gap-x-2 gap-y-1 text-[10px] text-slate-500 sm:grid-cols-8">
          {WOS_PRODUCTION_STAGE_DEFINITIONS.map(stage => (
            <span
              key={stage.key}
              className={
                stage.number === currentNumber
                  ? 'font-semibold text-blue-800'
                  : stage.number < (currentNumber ?? 0)
                    ? 'text-emerald-700'
                    : ''
              }
            >
              {stage.label}
            </span>
          ))}
        </div>
      )}

      <p className="mt-2 text-[11px] leading-5 text-slate-600">
        {presentation.needsStageConfirmation
          ? '历史来源不足，阶段待确认；订单仍保留在「全部」。'
          : presentation.nextActionLabel}
      </p>
    </section>
  );
}
