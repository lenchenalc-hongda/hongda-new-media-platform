import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import SupplierOrderPreview from '../../src/components/commercial-documents/SupplierOrderPreview';
import type { SupplierOrderPayload } from '../../src/lib/commercial-supplier-orders/validation';

Object.assign(globalThis, { React });
mkdirSync('output/supplier-order-qa', { recursive: true });
const css = readFileSync('output/supplier-order-qa/styles.css', 'utf8');
const header = 'data:image/png;base64,'
  + readFileSync('public/document-headers/hongda-quotation-header-zh.png').toString('base64');

const lockedSnapshot: SupplierOrderPayload = {
  order: {
    supplierId: '71000000-0000-4000-8000-000000000001',
    supplierMode: 'REGISTERED',
    supplier: 'QA 设备供应商（虚构）',
    supplierNo: 'QA-SUP-EQUIPMENT',
    supplierCategory: '设备供应商',
    contact: 'QA Contact',
    phone: '13800000000',
    address: 'Synthetic equipment supplier address',
    orderDate: '2026-12-03',
    deliveryDate: '2027-01-10',
    buyerName: 'QA Buyer',
    receiver: 'QA Receiver',
    receiverPhone: '13800000001',
    deliveryAddress: 'Synthetic delivery address',
    shipping: '送货到厂',
    freightPayer: '供方承担',
    tax: '含税',
    payment: '月结30天',
    remarks: 'System lock PDF QA only',
    systemLockEnabled: 'true',
    systemLockTime: '2027-01-15T01:30:00.000Z',
    systemLockPassword: '00123456',
  },
  systemLocks: [
    { lockTime: '2027-01-15T01:30:00.000Z', password: '00123456' },
    { lockTime: '2027-01-16T01:30:00.000Z', password: '00234567' },
    { lockTime: '2027-01-17T01:30:00.000Z', password: '00345678' },
  ],
  lines: [
    {
      id: 1,
      category: '机器设备',
      name: 'QA 热转印设备',
      spec: 'QA-MACHINE-A',
      material: '伺服系统',
      unit: '台',
      quantity: '1',
      price: '120000',
      note: 'Synthetic machine line',
    },
    {
      id: 2,
      category: '其他费用',
      name: 'QA 安装调试',
      spec: '',
      material: '',
      unit: '项',
      quantity: '1',
      price: '1000',
      note: 'Synthetic installation line',
    },
  ],
  attachments: [],
};

let html = renderToStaticMarkup(
  <SupplierOrderPreview
    snapshot={lockedSnapshot}
    confirmedNo="HD-BP-QA-SYSTEM-LOCK-001"
    version={2}
    userName="QA Buyer"
    photoUrls={{}}
  />,
);
html = html.replaceAll('/document-headers/hongda-quotation-header-zh.png', header);
writeFileSync(
  'output/supplier-order-qa/system-lock.html',
  `<!doctype html><html lang="zh"><meta charset="utf-8"><style>${css} @page { size: A4; margin: 0; }</style><body><main><div class="commercial-root"><div class="commercial-workspace"><div class="commercial-preview-shell"><div class="commercial-preview-inner"><div class="commercial-preview-scroll">${html}</div></div></div></div></div></main></body></html>`,
);
