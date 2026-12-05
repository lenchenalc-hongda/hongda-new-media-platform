export type WosSchedulingTab = 'READY_TO_SCHEDULE' | 'SCHEDULED';

type SchedulingSelectionItem = {
  readonly id: string;
  readonly workflowStatus: WosSchedulingTab;
};

export type WosSchedulingSelection = {
  readonly selectedOrderId: string | null;
  readonly tab: WosSchedulingTab;
  readonly appliedFocusedOrderId: string | null;
};

export function resolveWosSchedulingSelection(input: {
  readonly focusedOrderId?: string;
  readonly appliedFocusedOrderId: string | null;
  readonly boardLoaded: boolean;
  readonly items: readonly SchedulingSelectionItem[];
  readonly selectedOrderId: string | null;
  readonly tab: WosSchedulingTab;
}): WosSchedulingSelection {
  const {
    focusedOrderId,
    appliedFocusedOrderId,
    boardLoaded,
    items,
    selectedOrderId,
    tab,
  } = input;

  if (focusedOrderId && appliedFocusedOrderId !== focusedOrderId) {
    if (!boardLoaded) {
      return {
        selectedOrderId: focusedOrderId,
        tab,
        appliedFocusedOrderId,
      };
    }

    const focusedItem = items.find(item => item.id === focusedOrderId);
    if (focusedItem) {
      return {
        selectedOrderId: focusedItem.id,
        tab: focusedItem.workflowStatus,
        appliedFocusedOrderId: focusedOrderId,
      };
    }

    const fallback = items.find(item => item.workflowStatus === tab) ?? items[0];
    return {
      selectedOrderId: fallback?.id ?? null,
      tab: fallback?.workflowStatus ?? tab,
      appliedFocusedOrderId: focusedOrderId,
    };
  }

  const nextAppliedFocusedOrderId = focusedOrderId
    ? appliedFocusedOrderId
    : null;
  if (selectedOrderId || !boardLoaded) {
    return {
      selectedOrderId,
      tab,
      appliedFocusedOrderId: nextAppliedFocusedOrderId,
    };
  }

  const first = items.find(item => item.workflowStatus === tab) ?? items[0];
  return {
    selectedOrderId: first?.id ?? null,
    tab,
    appliedFocusedOrderId: nextAppliedFocusedOrderId,
  };
}
