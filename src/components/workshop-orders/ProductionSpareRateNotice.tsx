import React from 'react';
import {
  SPARE_RATE_SHORTFALL_MESSAGE,
  type SpareRateResult,
} from '@/lib/workshop-orders/production-quantity';

export default function ProductionSpareRateNotice({
  result,
}: {
  readonly result: SpareRateResult | null;
}) {
  if (!result) {
    return (
      <div className="rounded-lg border border-gray-200 bg-gray-50 p-3 text-xs text-gray-600">
        填写订单数量和来料数量后，系统自动计算额外备品率。
      </div>
    );
  }

  const className = result.status === 'NORMAL'
    ? 'border-emerald-300 bg-emerald-50 text-emerald-950'
    : result.status === 'WARNING'
      ? 'border-yellow-400 bg-yellow-100 text-yellow-950'
      : 'border-red-400 bg-red-100 text-red-950';
  const label = result.status === 'NORMAL'
    ? '备品率正常'
    : result.status === 'WARNING'
      ? '备品率预警'
      : '严重备品率预警';

  return (
    <div role="status" aria-live="polite"
      className={`rounded-lg border p-3 ${className}`}>
      <div className="flex flex-wrap items-baseline justify-between gap-2">
        <p className="text-sm font-semibold">{label}</p>
        <p className="text-lg font-bold">{result.ratePercent}%</p>
      </div>
      <p className="mt-1 text-xs font-medium">
        额外备品 {result.spareQuantity >= 0 ? '+' : ''}{result.spareQuantity} 件
      </p>
      <p className="mt-1 text-xs font-semibold">{result.message}</p>
      {result.roundedBoundaryAmbiguous && (
        <p className="mt-1 text-xs">
          实际比例仍低于对应阈值，页面显示仅作两位小数近似。
        </p>
      )}
      {result.shortfall && (
        <p className="mt-1 text-xs font-semibold">{SPARE_RATE_SHORTFALL_MESSAGE}</p>
      )}
    </div>
  );
}
