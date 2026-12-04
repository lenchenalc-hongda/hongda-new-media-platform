import type {
  WosInboxItem,
  WosInboxReadDetail,
} from './api-contract';
import type {
  WosInboxDetail,
  WosInboxOrder,
} from './production-order-presentation';
import {
  countWosOperatorNote,
  normalizeWosOperatorNote,
  WOS_OPERATOR_NOTE_MAX,
  WOS_OPERATOR_NOTE_MIN,
} from './operator-note';

export {
  normalizeWosOperatorNote as normalizeWosOperatorActionNote,
  WOS_OPERATOR_NOTE_MAX as WOS_OPERATOR_ACTION_NOTE_MAX,
  WOS_OPERATOR_NOTE_MIN as WOS_OPERATOR_ACTION_NOTE_MIN,
} from './operator-note';

export const WOS_OPERATOR_WORKFLOW_ACTIONS = [
  'ACCEPT',
  'REVIEW_DOCUMENTS',
  'RETURN_FOR_INFORMATION',
  'REVIEW_CORRECTION',
] as const;

export type WosOperatorWorkflowAction =
  (typeof WOS_OPERATOR_WORKFLOW_ACTIONS)[number];

export interface WosOperatorWorkflowActionOption {
  readonly action: WosOperatorWorkflowAction;
  readonly label: string;
  readonly description: string;
  readonly defaultNote: string;
  readonly buttonLabel: string;
  readonly confirmLabel: string;
  readonly noteLabel: string;
  readonly notePlaceholder: string;
  readonly successTitle: string;
  readonly nextStep: string;
}

const OPTIONS: Readonly<Record<WosOperatorWorkflowAction, WosOperatorWorkflowActionOption>> = {
  ACCEPT: {
    action: 'ACCEPT',
    label: '确认接单',
    description: '接单表示车间已收到并开始审阅当前订单，不代表物料齐套、签样通过或允许开工。',
    defaultNote: '',
    buttonLabel: '接单',
    confirmLabel: '确认接单',
    noteLabel: '添加备注（选填）',
    notePlaceholder: '可填写接单补充说明，也可以直接确认。',
    successTitle: '已成功接单',
    nextStep: '下一步：核对当前版本资料，确认后进入物料验收。',
  },
  REVIEW_DOCUMENTS: {
    action: 'REVIEW_DOCUMENTS',
    label: '资料核对通过，进入物料验收',
    description: '确认当前版本资料可以进入物料验收。该操作不代表物料已到齐、签样已经通过或允许开工。',
    defaultNote: '',
    buttonLabel: '资料核对通过',
    confirmLabel: '确认资料核对通过',
    noteLabel: '核对备注（选填）',
    notePlaceholder: '可填写核对补充说明，也可以直接确认。',
    successTitle: '资料核对已通过',
    nextStep: '下一步：在物料验收工作台完成 M2 实物流转和签样确认。',
  },
  RETURN_FOR_INFORMATION: {
    action: 'RETURN_FOR_INFORMATION',
    label: '退回补资料',
    description: '退回后由办公室按原因补充或更正，原版本和操作历史不会被覆盖。',
    defaultNote: '',
    buttonLabel: '退回资料',
    confirmLabel: '确认退回资料',
    noteLabel: '退回资料原因',
    notePlaceholder: '请写明需要办公室补充或更正的具体资料，不能只写“资料有误”。',
    successTitle: '资料已退回办公室',
    nextStep: '下一步：等待办公室补充资料并重新提交修订。',
  },
  REVIEW_CORRECTION: {
    action: 'REVIEW_CORRECTION',
    label: '复核最新修订',
    description: '核对办公室重新提交的当前版本，并解除对应资料阻塞。',
    defaultNote: '',
    buttonLabel: '复核最新修订',
    confirmLabel: '确认复核修订',
    noteLabel: '修订复核备注（选填）',
    notePlaceholder: '可填写复核补充说明，也可以直接确认。',
    successTitle: '修订复核已通过',
    nextStep: '下一步：在物料验收工作台完成 M2 实物流转和签样确认。',
  },
};

export interface WosOperatorActionNotice {
  readonly orderId: string;
  readonly tone: 'success' | 'warning';
  readonly title: string;
  readonly message: string;
  readonly nextStep?: string;
  readonly action?: WosOperatorWorkflowAction;
  readonly version?: number;
  readonly versionLabel?: string;
  readonly workflowStatus?: string;
}

function metadataInteger(
  metadata: Record<string, unknown> | null | undefined,
  key: string,
): number | null {
  const value = metadata?.[key];
  return typeof value === 'number' && Number.isSafeInteger(value) && value > 0
    ? value
    : null;
}

function metadataRequestId(
  metadata: Record<string, unknown> | null | undefined,
): string | null {
  const value = metadata?.requestId ?? metadata?.idempotencyKey;
  return typeof value === 'string'
    && /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value)
    ? value
    : null;
}

export function hasCurrentWosResubmission(
  item: Pick<
    WosInboxItem,
    'entityType' | 'id' | 'version' | 'versionLabel' | 'workflowStatus'
  >,
  detail: Pick<WosInboxReadDetail, 'item' | 'history'>,
): boolean {
  if (item.entityType !== 'PRODUCTION_ORDER'
    || detail.item.entityType !== item.entityType
    || detail.item.id !== item.id
    || detail.item.version !== item.version
    || detail.item.versionLabel !== item.versionLabel
    || detail.item.workflowStatus !== item.workflowStatus
    || item.workflowStatus !== 'WORKSHOP_REVIEW') {
    return false;
  }
  const currentResubmissions = detail.history.filter(event =>
    metadataInteger(event.metadata, 'expectedVersion') === item.version - 1
    && metadataInteger(event.metadata, 'newVersion') === item.version);
  if (currentResubmissions.length !== 1) return false;
  const event = currentResubmissions[0];
  return event.previous_status === 'NEEDS_INFORMATION'
    && event.next_status === 'WORKSHOP_REVIEW'
    && event.reason_code === 'QA_P2_OFFICE_RESUBMIT_CORRECTION'
    && event.metadata?.newVersionLabel === item.versionLabel
    && metadataRequestId(event.metadata) !== null;
}

export function getWosOperatorWorkflowActions(
  item: Pick<
    WosInboxItem,
    'entityType' | 'id' | 'version' | 'versionLabel' | 'workflowStatus'
  >,
  detail: Pick<WosInboxReadDetail, 'item' | 'history'> | null,
): readonly WosOperatorWorkflowActionOption[] {
  if (item.entityType !== 'PRODUCTION_ORDER') return [];
  return getWosOperatorActionsForStatus(
    item.workflowStatus,
    Boolean(detail && hasCurrentWosResubmission(item, detail)),
  );
}

export function wosOperatorActionNote(
  action: WosOperatorWorkflowAction,
): string {
  return OPTIONS[action].defaultNote;
}

export function getWosOperatorActionsForStatus(
  workflowStatus: string,
  currentResubmission = false,
): readonly WosOperatorWorkflowActionOption[] {
  if (workflowStatus === 'SUBMITTED') {
    return [OPTIONS.ACCEPT, OPTIONS.RETURN_FOR_INFORMATION];
  }
  if (workflowStatus === 'WORKSHOP_REVIEW') {
    return currentResubmission
      ? [OPTIONS.REVIEW_CORRECTION, OPTIONS.RETURN_FOR_INFORMATION]
      : [OPTIONS.REVIEW_DOCUMENTS, OPTIONS.RETURN_FOR_INFORMATION];
  }
  return [];
}

export function wosOperatorActionOption(
  action: WosOperatorWorkflowAction,
): WosOperatorWorkflowActionOption {
  return OPTIONS[action];
}

export function wosOperatorActionRequiresNote(
  action: WosOperatorWorkflowAction,
): boolean {
  return action === 'RETURN_FOR_INFORMATION';
}

export function toggleWosOperatorAction(
  current: WosOperatorWorkflowAction | null,
  next: WosOperatorWorkflowAction,
): WosOperatorWorkflowAction | null {
  return current === next ? null : next;
}

function productionInboxCurrentResubmission(
  order: Pick<
    WosInboxOrder,
    'id' | 'version' | 'version_label' | 'workflow_status'
  >,
  detail: Pick<WosInboxDetail, 'order' | 'history'>,
): boolean {
  if (order.workflow_status !== 'WORKSHOP_REVIEW'
    || detail.order.id !== order.id
    || detail.order.version !== order.version
    || detail.order.version_label !== order.version_label
    || detail.order.workflow_status !== order.workflow_status) {
    return false;
  }
  const currentResubmissions = detail.history.filter(event =>
    event.previous_status === 'NEEDS_INFORMATION'
    && event.next_status === 'WORKSHOP_REVIEW'
    && ['P2_OFFICE_RESUBMIT_CORRECTION',
      'QA_P2_OFFICE_RESUBMIT_CORRECTION'].includes(event.reason_code)
    && metadataInteger(event.metadata, 'expectedVersion') === order.version - 1
    && metadataInteger(event.metadata, 'newVersion') === order.version
    && event.metadata?.newVersionLabel === order.version_label
    && metadataRequestId(event.metadata) !== null);
  return currentResubmissions.length === 1;
}

export function getWosProductionInboxActions(
  order: WosInboxOrder,
  detail: WosInboxDetail,
): readonly WosOperatorWorkflowActionOption[] {
  return getWosOperatorActionsForStatus(
    order.workflow_status,
    productionInboxCurrentResubmission(order, detail),
  );
}

export interface WosOperatorActionNoteValidation {
  readonly length: number;
  readonly remaining: number;
  readonly valid: boolean;
  readonly message: string;
}

export function validateWosOperatorActionNote(
  value: string,
  action: WosOperatorWorkflowAction,
): WosOperatorActionNoteValidation {
  const required = wosOperatorActionRequiresNote(action);
  const length = countWosOperatorNote(value);
  if (length > WOS_OPERATOR_NOTE_MAX) {
    return {
      length,
      remaining: 0,
      valid: false,
      message: `最多填写 ${WOS_OPERATOR_NOTE_MAX} 字，请删减后再提交。`,
    };
  }
  if (!required) {
    return {
      length,
      remaining: 0,
      valid: true,
      message: length === 0
        ? '备注选填，可直接确认。'
        : `已输入 ${length} 字；确认后会写入审计记录。`,
    };
  }
  if (length === 0) {
    return {
      length,
      remaining: WOS_OPERATOR_NOTE_MIN,
      valid: false,
      message: `请填写至少 ${WOS_OPERATOR_NOTE_MIN} 字的退回资料原因。`,
    };
  }
  if (length < WOS_OPERATOR_NOTE_MIN) {
    const remaining = WOS_OPERATOR_NOTE_MIN - length;
    return {
      length,
      remaining,
      valid: false,
      message: `已输入 ${length} 字，还需至少 ${remaining} 字。`,
    };
  }
  return {
    length,
    remaining: 0,
    valid: true,
    message: `已输入 ${length} 字，可以确认。`,
  };
}

export function wosOperatorActionErrorMessage(
  code: string,
  action?: WosOperatorWorkflowAction,
): string {
  switch (code) {
    case 'UNAUTHENTICATED':
      return '登录已失效，请重新登录后再操作。';
    case 'FORBIDDEN':
      return '当前账号无权执行该操作。';
    case 'WOS_V1_WRITES_DISABLED':
      return '系统当前禁止提交，请联系管理员开启正式写入 Gate。';
    case 'INVALID_INPUT':
      return action && !wosOperatorActionRequiresNote(action)
        ? '提交内容未通过校验，请检查可选备注是否不超过 500 字。'
        : '提交内容未通过校验，请检查退回资料原因是否为 10 至 500 字。';
    case 'VERSION_CONFLICT':
    case 'IDEMPOTENCY_CONFLICT':
    case 'VERSION_OR_IDEMPOTENCY_CONFLICT':
      return '订单版本可能已更新，或请求编号与内容不一致。请刷新确认后再操作。';
    case 'SOURCE_RECEIPT_MISMATCH':
      return '订单来源回执与当前版本不一致，请刷新并联系办公室核对提交回执。';
    case 'ORIGIN_OR_HEADER_DENIED':
      return '当前页面请求安全校验失败，请刷新后从 HongdaOS 页面重试。';
    case 'WOS_V1_RPC_NOT_INSTALLED':
      return '数据库操作未正确安装，请联系管理员。';
    case 'WOS_V1_UNVERIFIED_TRANSACTION_RESULT':
    case 'INVALID_JSON_RESPONSE':
      return '服务器返回结果未通过验证，无法确认操作是否成功。请先刷新核对回执，避免重复操作。';
    case 'INVALID_TRANSITION':
      return '订单状态已变化，当前操作不再可用。请刷新查看最新状态。';
    case 'DOCUMENT_BLOCKER_OPEN':
      return '当前仍有资料阻塞项，请先处理退回资料，再确认进入物料验收。';
    case 'CURRENT_VERSION_IMAGE_SET_MISMATCH':
      return '当前业务版本的四张必需图片不完整或已失效，不能进入物料验收。';
    case 'CURRENT_VERSION_BASELINE_REQUIRED':
      return '当前业务版本尚未建立有效 Baseline，不能完成修订复核。';
    case 'RESUBMISSION_NOT_VERIFIED':
      return '办公室重新提交的当前版本未通过来源回执验证，不能完成修订复核。';
    case 'ORIGINAL_RECEIPT_MISSING':
      return '原始提交回执缺失，不能证明当前修订来源，请办公室核对后重新提交。';
    case 'DOCUMENT_BLOCKER_NOT_FOUND':
      return '退回资料对应的阻塞项不存在或已关闭，当前修订复核不能继续。';
    case 'WOS_V1_TRANSACTION_UNAVAILABLE':
      return '数据库事务暂不可用，结果尚未确认。请先刷新核对，必要时保持原说明重试。';
    default:
      return `操作未通过，系统返回代码 ${code || 'UNKNOWN'}。请刷新后重试或联系管理员。`;
  }
}
