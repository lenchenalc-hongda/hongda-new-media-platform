export const SPARE_RATE_NORMAL_MESSAGE = '备品率达到 3% 常规参考值。';
export const SPARE_RATE_WARNING_MESSAGE = '低于正常备品值，请谨慎开工。';
export const SPARE_RATE_CRITICAL_MESSAGE =
  '严重低于常规备品值，请与客户&主管确认项目实际情况。';
export const SPARE_RATE_SHORTFALL_MESSAGE =
  '来料数量少于订单需求，存在数量缺口。';

export type SpareRateStatus = 'NORMAL' | 'WARNING' | 'CRITICAL';

export interface SpareRateResult {
  readonly orderQuantity: number;
  readonly incomingMaterialQuantity: number;
  readonly spareQuantity: number;
  readonly ratePercent: string;
  readonly status: SpareRateStatus;
  readonly shortfall: boolean;
  readonly roundedBoundaryAmbiguous: boolean;
  readonly message: string;
}

function isSafeNonNegativeInteger(value: unknown): value is number {
  return Number.isSafeInteger(value) && Number(value) >= 0;
}

export function calculateProductionSpareRate(
  orderQuantity: number | null | undefined,
  incomingMaterialQuantity: number | null | undefined,
): SpareRateResult | null {
  if (!Number.isSafeInteger(orderQuantity) || Number(orderQuantity) <= 0
    || !isSafeNonNegativeInteger(incomingMaterialQuantity)) {
    return null;
  }

  const order = Number(orderQuantity);
  const incoming = Number(incomingMaterialQuantity);
  const status: SpareRateStatus =
    incoming * 100 >= order * 103
      ? 'NORMAL'
      : incoming * 200 >= order * 203
        ? 'WARNING'
        : 'CRITICAL';
  const spareQuantity = incoming - order;
  const rawRate = (spareQuantity / order) * 100;
  const ratePercent = rawRate.toFixed(2);
  const roundedBoundaryAmbiguous =
    (status === 'WARNING' && ratePercent === '3.00')
    || (status === 'CRITICAL' && ratePercent === '1.50');
  const shortfall = incoming < order;

  return {
    orderQuantity: order,
    incomingMaterialQuantity: incoming,
    spareQuantity,
    ratePercent,
    status,
    shortfall,
    roundedBoundaryAmbiguous,
    message: status === 'NORMAL'
      ? SPARE_RATE_NORMAL_MESSAGE
      : status === 'WARNING'
        ? SPARE_RATE_WARNING_MESSAGE
        : SPARE_RATE_CRITICAL_MESSAGE,
  };
}
