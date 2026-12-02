import React from 'react';
import { createRequire } from 'node:module';
import { renderToStaticMarkup } from 'react-dom/server';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import DeliveryNotePreview from '../../src/components/commercial-delivery-notes/DeliveryNotePreview';
import {
  initialDeliveryNote,
  newDeliveryItem,
  type DeliveryLanguage,
  type DeliveryNoteSnapshot,
} from '../../src/lib/commercial-delivery-notes/contract';

Object.assign(globalThis, { React });
mkdirSync('output/delivery-qa', { recursive: true });
const css = readFileSync('output/delivery-qa/styles.css', 'utf8');

function fixtureSnapshot(
  language: DeliveryLanguage,
  showAmounts: boolean,
): DeliveryNoteSnapshot {
  const snapshot = initialDeliveryNote(language === 'zh' ? '验收业务员（虚构）' : 'QA Salesperson');
  snapshot.language = language;
  snapshot.documentNo = language === 'zh' ? 'HD-DN-QA-000001' : 'HD-DN-QA-000002';
  snapshot.date = '2026-12-02';
  snapshot.customerName = language === 'zh' ? '排版验收客户（虚构）' : 'Layout QA Customer (fictional)';
  snapshot.customerOrderNo = 'QA-CUSTOMER-ORDER-001';
  snapshot.quotationNo = 'QA-QUOTATION-SHOULD-NOT-PRINT';
  snapshot.projectName = language === 'zh' ? '送货单精简验收' : 'Delivery note simplification QA';
  snapshot.shipToCompany = language === 'zh' ? '宏达排版验收收货单位（虚构）' : 'Sample Receiving Unit (fictional)';
  snapshot.contactName = 'SHOULD-NOT-PRINT-CONTACT';
  snapshot.phone = '+86 138 0000 0000';
  snapshot.deliveryAddress = language === 'zh'
    ? '广东省东莞市排版验收地址（虚构）'
    : 'Synthetic delivery address, Dongguan, Guangdong';
  snapshot.notes = 'SHOULD-NOT-PRINT-ORDER-REMARKS';
  snapshot.showAmounts = showAmounts;
  snapshot.items = Array.from({ length: 3 }, (_, index) => ({
    ...newDeliveryItem(`qa-item-${language}-${index + 1}`),
    name: language === 'zh' ? `验收产品 ${index + 1}` : `QA Product ${index + 1}`,
    specification: language === 'zh' ? '排版验收规格' : 'Print QA specification',
    material: language === 'zh' ? '铜版纸 / 覆膜' : 'Art paper / lamination',
    customerPartNo: `PART-${index + 1}`,
    batch: `B-${index + 1}`,
    quantity: String((index + 1) * 100),
    unit: language === 'zh' ? '件' : 'pcs',
    unitPrice: showAmounts ? '1.25' : '',
    note: language === 'zh' ? '验收备注' : 'QA remark',
  }));
  snapshot.logistics = {
    method: 'logistics',
    carrier: 'SHOULD-NOT-PRINT-CARRIER',
    trackingNo: 'SHOULD-NOT-PRINT-TRACKING',
    plateNo: 'SHOULD-NOT-PRINT-PLATE',
    driver: 'SHOULD-NOT-PRINT-DRIVER',
    packaging: language === 'zh' ? '纸箱 + 防潮袋' : 'Carton + moisture bag',
    packageCount: language === 'zh' ? '3箱 / 600件' : '3 cartons / 600 pcs',
    expectedArrivalDate: '2026-12-05',
    specialRequirements: 'SHOULD-NOT-PRINT-SPECIAL-REQUIREMENTS',
    notes: 'SHOULD-NOT-PRINT-LOGISTICS-NOTES',
  };
  return snapshot;
}

const fixtures = [
  { name: 'delivery-zh', language: 'zh' as const, showAmounts: false, version: undefined },
  { name: 'delivery-en', language: 'en' as const, showAmounts: false, version: undefined },
  { name: 'delivery-zh-amounts', language: 'zh' as const, showAmounts: true, version: undefined },
  { name: 'delivery-zh-history', language: 'zh' as const, showAmounts: false, version: 2 },
  { name: 'delivery-zh-no-logistics', language: 'zh' as const, showAmounts: false, version: undefined, noLogistics: true },
  { name: 'delivery-zh-legacy', language: 'zh' as const, showAmounts: false, version: 1, legacy: true },
];

for (const fixture of fixtures) {
  const snapshot = fixtureSnapshot(fixture.language, fixture.showAmounts);
  if (fixture.noLogistics) {
    snapshot.deliveryAddress = '';
    snapshot.logistics.packaging = '';
    snapshot.logistics.packageCount = '';
  }
  if (fixture.legacy) delete snapshot.templateVersion;
  let html = renderToStaticMarkup(
    <DeliveryNotePreview
      snapshot={snapshot}
      version={fixture.version}
    />,
  );
  for (const path of [
    '/document-headers/hongda-quotation-header-zh.png',
    '/document-headers/hongda-quotation-header-en.jpg',
  ]) {
    html = html.replaceAll(
      path,
      (path.endsWith('.jpg') ? 'data:image/jpeg;base64,' : 'data:image/png;base64,')
        + readFileSync('public' + path).toString('base64'),
    );
  }
  writeFileSync(
    `output/delivery-qa/${fixture.name}.html`,
    `<!doctype html><html lang="${fixture.language}"><meta charset="utf-8"><style>${css}</style><body><main><div class="commercial-root"><div class="commercial-workspace"><div class="commercial-preview-shell"><div class="commercial-preview-inner"><div class="commercial-preview-scroll">${html}</div></div></div></div></div></main></body></html>`,
  );
}

// The static PDF fixtures above only cover initial render. Bundle the actual
// React component into a browser fixture to test 5-column <-> 7-column mode
// transitions without relying on production credentials or private APIs.
const localRequire = createRequire(import.meta.url);
const { build } = createRequire(localRequire.resolve('tsx'))('esbuild');
await build({
  entryPoints: ['scripts/commercial-documents/delivery-amount-toggle-client.tsx'],
  outfile: 'output/delivery-qa/delivery-amount-toggle-client.js',
  bundle: true,
  platform: 'browser',
  format: 'iife',
  jsx: 'automatic',
  define: { 'process.env.NODE_ENV': '"production"' },
  logLevel: 'error',
});
writeFileSync(
  'output/delivery-qa/delivery-amount-toggle.html',
  `<!doctype html><html lang="zh"><head><meta charset="utf-8"><style>${css}</style></head><body><div id="qa-delivery-root"></div><script src="./delivery-amount-toggle-client.js"></script></body></html>`,
);
