export const WOS_PRODUCTION_STAGE_DEFINITIONS = [
  { number: 1, key: 'PENDING_ACCEPTANCE', label: '待接单' },
  { number: 2, key: 'DOCUMENT_REVIEW', label: '资料核对' },
  { number: 3, key: 'MATERIAL_PREPARATION', label: '待物料' },
  { number: 4, key: 'PENDING_SCHEDULING', label: '待排产' },
  { number: 5, key: 'PENDING_START', label: '待开工' },
  { number: 6, key: 'PRODUCTION', label: '生产中' },
  { number: 7, key: 'PENDING_SHIPMENT', label: '待出货' },
  { number: 8, key: 'COMPLETED', label: '已完成' },
] as const;

export type WosProductionStageDefinition =
  (typeof WOS_PRODUCTION_STAGE_DEFINITIONS)[number];
export type WosProductionStageKey = WosProductionStageDefinition['key'];

export const WOS_PRODUCTION_STAGE_FILTERS = [
  { key: 'ALL', label: '全部' },
  ...WOS_PRODUCTION_STAGE_DEFINITIONS.map(stage => ({
    key: stage.key,
    label: stage.label,
  })),
] as const;

export const WOS_PRODUCTION_STAGE_FILTER_KEYS = [
  'ALL',
  'PENDING_ACCEPTANCE',
  'DOCUMENT_REVIEW',
  'MATERIAL_PREPARATION',
  'PENDING_SCHEDULING',
  'PENDING_START',
  'PRODUCTION',
  'PENDING_SHIPMENT',
  'COMPLETED',
] as const;

export type WosProductionStageFilterKey =
  (typeof WOS_PRODUCTION_STAGE_FILTER_KEYS)[number];

export type WosProductionStageCountKey =
  | WosProductionStageFilterKey
  | 'CANCELLED';

export interface WosProductionStageCounts {
  readonly ALL: number;
  readonly PENDING_ACCEPTANCE: number;
  readonly DOCUMENT_REVIEW: number;
  readonly MATERIAL_PREPARATION: number;
  readonly PENDING_SCHEDULING: number;
  readonly PENDING_START: number;
  readonly PRODUCTION: number;
  readonly PENDING_SHIPMENT: number;
  readonly COMPLETED: number;
  readonly CANCELLED: number;
  readonly UNKNOWN: number;
}

export interface WosProductionStagePresentation {
  readonly workflowStatus: string;
  readonly originStatus: string | null;
  readonly stage: WosProductionStageDefinition | null;
  readonly stageNumber: number | null;
  readonly stageLabel: string;
  readonly positionLabel: string;
  readonly subStatusLabel: string;
  readonly exceptionLabel: string | null;
  readonly nextActionLabel: string;
  readonly activeOrderList: boolean;
  readonly completedOrderList: boolean;
  readonly cancelledHistory: boolean;
  readonly needsStageConfirmation: boolean;
}

const NORMAL_STAGE_BY_STATUS: Readonly<Record<string, WosProductionStageKey>> = {
  SUBMITTED: 'PENDING_ACCEPTANCE',
  WORKSHOP_REVIEW: 'DOCUMENT_REVIEW',
  WAITING_MATERIAL: 'MATERIAL_PREPARATION',
  READINESS_CHECK: 'MATERIAL_PREPARATION',
  READY_TO_SCHEDULE: 'PENDING_SCHEDULING',
  SCHEDULED: 'PENDING_START',
  READY_TO_START: 'PENDING_START',
  IN_PRODUCTION: 'PRODUCTION',
  PRODUCTION_COMPLETED: 'PENDING_SHIPMENT',
  READY_FOR_SHIPMENT: 'PENDING_SHIPMENT',
  CLOSED: 'COMPLETED',
};

const ALLOWED_EXCEPTION_ORIGINS = new Set([
  'SUBMITTED',
  'WORKSHOP_REVIEW',
  'WAITING_MATERIAL',
  'READINESS_CHECK',
  'READY_TO_SCHEDULE',
  'SCHEDULED',
  'READY_TO_START',
  'IN_PRODUCTION',
  'PAUSED',
  'PRODUCTION_COMPLETED',
  'READY_FOR_SHIPMENT',
]);

const EXCEPTION_ORIGIN_STAGE_BY_STATUS: Readonly<
  Record<string, WosProductionStageKey>
> = {
  ...NORMAL_STAGE_BY_STATUS,
  PAUSED: 'PRODUCTION',
};

function exceptionOriginStage(
  originStatus: string | null,
): WosProductionStageKey | undefined {
  return originStatus && ALLOWED_EXCEPTION_ORIGINS.has(originStatus)
    ? EXCEPTION_ORIGIN_STAGE_BY_STATUS[originStatus]
    : undefined;
}

function stageDefinition(
  key: WosProductionStageKey,
): WosProductionStageDefinition {
  const definition = WOS_PRODUCTION_STAGE_DEFINITIONS.find(
    stage => stage.key === key,
  );
  if (!definition) throw new Error('Unknown WOS production stage');
  return definition;
}

function presentation(input: {
  readonly workflowStatus: string;
  readonly originStatus?: string | null;
  readonly stageKey: WosProductionStageKey | null;
  readonly subStatusLabel: string;
  readonly exceptionLabel?: string | null;
  readonly nextActionLabel: string;
  readonly activeOrderList: boolean;
  readonly completedOrderList?: boolean;
  readonly cancelledHistory?: boolean;
  readonly needsStageConfirmation?: boolean;
}): WosProductionStagePresentation {
  const stage = input.stageKey ? stageDefinition(input.stageKey) : null;
  return {
    workflowStatus: input.workflowStatus,
    originStatus: input.originStatus ?? null,
    stage,
    stageNumber: stage?.number ?? null,
    stageLabel: stage?.label ?? '阶段待确认',
    positionLabel: stage
      ? `第 ${stage.number} / 8 阶段`
      : '阶段待确认',
    subStatusLabel: input.subStatusLabel,
    exceptionLabel: input.exceptionLabel ?? null,
    nextActionLabel: input.nextActionLabel,
    activeOrderList: input.activeOrderList,
    completedOrderList: input.completedOrderList === true,
    cancelledHistory: input.cancelledHistory === true,
    needsStageConfirmation: input.needsStageConfirmation === true,
  };
}

function normalPresentation(
  workflowStatus: string,
  stageKey: WosProductionStageKey,
  subStatusLabel: string,
  nextActionLabel: string,
): WosProductionStagePresentation {
  return presentation({
    workflowStatus,
    stageKey,
    subStatusLabel,
    nextActionLabel,
    activeOrderList: workflowStatus !== 'CLOSED',
    completedOrderList: workflowStatus === 'CLOSED',
  });
}

export function deriveWosProductionStage(input: {
  readonly workflowStatus: string;
  readonly originStatus?: string | null;
}): WosProductionStagePresentation {
  const status = input.workflowStatus;
  const originStatus = input.originStatus?.trim() || null;
  const normalStage = NORMAL_STAGE_BY_STATUS[status];

  if (normalStage) {
    if (status === 'READINESS_CHECK') {
      return presentation({
        workflowStatus: status,
        originStatus,
        stageKey: normalStage,
        subStatusLabel: '齐套已完成，等待受理排产',
        nextActionLabel: '经理或管理员受理排产',
        activeOrderList: true,
      });
    }
    if (status === 'SCHEDULED') {
      return presentation({
        workflowStatus: status,
        originStatus,
        stageKey: normalStage,
        subStatusLabel: '已排产，等待开工放行',
        nextActionLabel: '等待经理或管理员开工放行',
        activeOrderList: true,
      });
    }
    if (status === 'READY_TO_START') {
      return presentation({
        workflowStatus: status,
        originStatus,
        stageKey: normalStage,
        subStatusLabel: '历史已放行，未关联正式排程',
        nextActionLabel: '保留历史回执；等待受控开工功能接入',
        activeOrderList: true,
      });
    }
    if (status === 'PRODUCTION_COMPLETED') {
      return presentation({
        workflowStatus: status,
        originStatus,
        stageKey: normalStage,
        subStatusLabel: '生产已完成',
        nextActionLabel: '等待正式出货流程',
        activeOrderList: true,
      });
    }
    if (status === 'CLOSED') {
      return normalPresentation(
        status,
        normalStage,
        '订单已关闭',
        '订单已完成并关闭',
      );
    }
    if (status === 'IN_PRODUCTION') {
      return normalPresentation(
        status,
        normalStage,
        '生产中',
        '生产执行中',
      );
    }
    if (status === 'READY_FOR_SHIPMENT') {
      return normalPresentation(
        status,
        normalStage,
        '待出货',
        '等待正式出货流程',
      );
    }
    if (status === 'READY_TO_SCHEDULE') {
      return normalPresentation(
        status,
        normalStage,
        '待排产',
        '安排整单机台、生产人员和时间',
      );
    }
    if (status === 'WORKSHOP_REVIEW') {
      return normalPresentation(
        status,
        normalStage,
        '车间资料核对',
        '完成资料核对或按原因退回',
      );
    }
    if (status === 'WAITING_MATERIAL') {
      return normalPresentation(
        status,
        normalStage,
        '等待物料',
        '完成 M2 物料验收',
      );
    }
    return normalPresentation(
      status,
      normalStage,
      '待车间接单',
      '等待车间确认接单',
    );
  }

  if (status === 'NEEDS_INFORMATION') {
    const originStage = exceptionOriginStage(originStatus);
    return presentation({
      workflowStatus: status,
      originStatus,
      stageKey: originStage ?? null,
      subStatusLabel: '等待办公室补资料',
      exceptionLabel: '资料退回 · 待补充',
      nextActionLabel: '等待办公室补充或修订资料',
      activeOrderList: true,
      needsStageConfirmation: !originStage,
    });
  }

  if (status === 'PAUSED') {
    return presentation({
      workflowStatus: status,
      originStatus,
      stageKey: 'PRODUCTION',
      subStatusLabel: '生产中暂停',
      exceptionLabel: '暂停生产',
      nextActionLabel: '处理暂停原因后恢复生产',
      activeOrderList: true,
    });
  }

  if (status === 'BLOCKED') {
    const originStage = exceptionOriginStage(originStatus);
    return presentation({
      workflowStatus: status,
      originStatus,
      stageKey: originStage ?? null,
      subStatusLabel: '已阻断',
      exceptionLabel: '已阻断',
      nextActionLabel: '处理阻断项并重新核对',
      activeOrderList: true,
      needsStageConfirmation: !originStage,
    });
  }

  if (status === 'CANCELLED') {
    return presentation({
      workflowStatus: status,
      originStatus,
      stageKey: null,
      subStatusLabel: '已取消',
      exceptionLabel: '已取消',
      nextActionLabel: '保留历史记录',
      activeOrderList: false,
      cancelledHistory: true,
    });
  }

  if (status === 'DRAFT') {
    return presentation({
      workflowStatus: status,
      originStatus,
      stageKey: null,
      subStatusLabel: '办公室草稿',
      nextActionLabel: '办公室继续编辑并正式提交',
      activeOrderList: false,
    });
  }

  return presentation({
    workflowStatus: status,
    originStatus,
    stageKey: null,
    subStatusLabel: '未知业务状态',
    exceptionLabel: '阶段待确认',
    nextActionLabel: '核对订单状态历史后处理',
    activeOrderList: true,
    needsStageConfirmation: true,
  });
}

export function emptyWosProductionStageCounts(): WosProductionStageCounts {
  return {
    ALL: 0,
    PENDING_ACCEPTANCE: 0,
    DOCUMENT_REVIEW: 0,
    MATERIAL_PREPARATION: 0,
    PENDING_SCHEDULING: 0,
    PENDING_START: 0,
    PRODUCTION: 0,
    PENDING_SHIPMENT: 0,
    COMPLETED: 0,
    CANCELLED: 0,
    UNKNOWN: 0,
  };
}

export function isWosProductionStageCounts(
  value: unknown,
): value is WosProductionStageCounts {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false;
  const row = value as Record<string, unknown>;
  return Object.keys(emptyWosProductionStageCounts()).every(key =>
    Number.isSafeInteger(row[key]) && Number(row[key]) >= 0);
}
