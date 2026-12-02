import React, { useState } from 'react';
import { createRoot } from 'react-dom/client';
import DeliveryNotePreview from '../../src/components/commercial-delivery-notes/DeliveryNotePreview';
import {
  createDeliveryDocumentNo,
  initialDeliveryNote,
  newDeliveryItem,
  type DeliveryNoteSnapshot,
} from '../../src/lib/commercial-delivery-notes/contract';

// Real client-side React mount, not static SSR: exercises the actual 5->7->5
// colgroup reconciliation that caused the preview to collapse after toggling.
function qaSnapshot(): DeliveryNoteSnapshot {
  const note = initialDeliveryNote('QA Sales');
  note.documentNo = createDeliveryDocumentNo(
    '33333333-3333-4333-8333-333333333333',
  );
  note.date = '2026-12-02';
  note.customerName = 'QA Customer';
  note.shipToCompany = 'QA Receiving Unit';
  note.deliveryAddress = 'Synthetic delivery address';
  note.items = [{
    ...newDeliveryItem('qa-product-1'),
    name: '热转印花膜',
    specification: 'QA Specification',
    quantity: '100',
    unit: 'pcs',
    unitPrice: '0.5000',
  }];
  return note;
}

function AmountToggleHarness() {
  const [snapshot, setSnapshot] = useState<DeliveryNoteSnapshot>(qaSnapshot);
  return (
    <div className="commercial-root">
      <button
        type="button"
        id="qa-toggle-amounts"
        onClick={() => setSnapshot(previous => ({
          ...previous,
          showAmounts: !previous.showAmounts,
        }))}
      >
        Toggle Amounts
      </button>
      <div className="commercial-workspace">
        <div className="commercial-preview-shell">
          <div className="commercial-preview-inner">
            <div className="commercial-preview-scroll">
              <DeliveryNotePreview snapshot={snapshot} />
            </div>
          </div>
        </div>
      </div>
    </div>
  );
}

const root = document.getElementById('qa-delivery-root');
if (!root) throw new Error('Missing QA fixture mount');
createRoot(root).render(<AmountToggleHarness />);
