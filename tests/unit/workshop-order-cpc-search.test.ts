import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import ProductionOrderForm from '../../src/components/workshop-orders/ProductionOrderForm';
import {
  cpcProjectOptionsForCustomer,
  isWosCpcSelectionConsistent,
  loadWosV1CpcProjects,
  sanitizeWosCpcSearchQuery,
  searchWosV1CpcCustomers,
} from '../../src/lib/workshop-orders/production-cpc-options';

const customerId = '11111111-1111-4111-8111-111111111111';
const otherCustomerId = '22222222-2222-4222-8222-222222222222';
const projectId = '33333333-3333-4333-8333-333333333333';
const ownerId = '44444444-4444-4444-8444-444444444444';

assert.equal(sanitizeWosCpcSearchQuery('  东莞_客户%  '), '东莞客户');
assert.equal(sanitizeWosCpcSearchQuery('a'.repeat(100)).length, 80);

const projects = [
  {
    id: projectId,
    customerId,
    name: '客户 A 项目',
    ownerProfileId: ownerId,
  },
  {
    id: '55555555-5555-4555-8555-555555555555',
    customerId: otherCustomerId,
    name: '客户 B 项目',
    ownerProfileId: ownerId,
  },
] as const;
assert.deepEqual(
  cpcProjectOptionsForCustomer(projects, customerId).map(project => project.id),
  [projectId],
);
assert.equal(isWosCpcSelectionConsistent({
  customerId,
  customerName: '客户 A',
  projectId,
  projectName: '客户 A 项目',
  projectOwnerProfileId: ownerId,
}), true);
assert.equal(isWosCpcSelectionConsistent({
  customerId,
  customerName: '',
  projectId,
  projectName: '客户 A 项目',
  projectOwnerProfileId: ownerId,
}), false);

const originalFetch = globalThis.fetch;
try {
  const requestedUrls: string[] = [];
  globalThis.fetch = (async (input: RequestInfo | URL) => {
    requestedUrls.push(String(input));
    const url = String(input);
    return Response.json(url.includes('customerId=')
      ? {
          ok: true,
          code: 'OK',
          data: [{
            id: projectId,
            customerId,
            name: '客户 A 项目',
            ownerProfileId: ownerId,
          }],
        }
      : {
          ok: true,
          code: 'OK',
          data: [{
            id: customerId,
            name: '客户 A',
            status: 'active',
          }],
        });
  }) as typeof fetch;
  const customerResult = await searchWosV1CpcCustomers('客户 A');
  assert.equal(customerResult.ok, true);
  assert.equal(customerResult.data?.[0]?.id, customerId);
  const projectResult = await loadWosV1CpcProjects(customerId);
  assert.equal(projectResult.ok, true);
  assert.equal(projectResult.data?.[0]?.customerId, customerId);
  assert.equal(requestedUrls.length, 2);
  assert(requestedUrls[0].includes('q='));
  assert(requestedUrls[1].includes('customerId='));
} finally {
  globalThis.fetch = originalFetch;
}
assert.equal(isWosCpcSelectionConsistent({
  customerId,
  customerName: '客户 A',
  projectId: 'not-a-uuid',
  projectName: '客户 A 项目',
  projectOwnerProfileId: ownerId,
}), false);

const form = readFileSync(
  'src/components/workshop-orders/ProductionOrderForm.tsx',
  'utf8',
);
const selector = readFileSync(
  'src/components/workshop-orders/ProductionManufacturingSelector.tsx',
  'utf8',
);
const workflow = readFileSync(
  'src/components/workshop-orders/ProductionOfficeWorkflow.tsx',
  'utf8',
);
const route = readFileSync(
  'src/app/api/workshop-orders/v1/cpc-options/route.ts',
  'utf8',
);
const client = readFileSync(
  'src/lib/workshop-orders/production-cpc-options.ts',
  'utf8',
);

assert.equal(
  (form.match(/<ProductionManufacturingSelector/g) ?? []).length,
  1,
  'production form must have one authoritative manufacturing selector',
);
assert(form.includes('field.key === \'customerName\''));
assert(form.includes('field.key === \'projectName\''));
assert(form.includes('handleManufacturingBindingChange'));
assert(!form.includes('CPC 客户与项目'));
for (const marker of [
  'setTimeout',
  '280',
  'AbortController',
  'customerSequence',
  'projectSequence',
  'ArrowDown',
  'ArrowUp',
  'Escape',
  'onPointerDown',
  'role="combobox"',
  'aria-expanded',
  'max-h-64',
  '已关联 CPC 客户池',
  '没有匹配客户',
  '前往 CPC 客户管理',
  '+ 新建项目',
  '+ 新建款式',
  '当前引用：',
  '更新产品标准规格',
  '重新载入标准规格',
  '无需先建立 CPC 销售项目',
]) {
  assert(selector.includes(marker), 'manufacturing selector missing ' + marker);
}
assert(client.includes("'/api/workshop-orders/v1/cpc-options'"));
assert(client.includes('searchWosV1CpcCustomers'));
assert(client.includes('loadWosV1CpcProjects'));
assert(!client.includes('limit(201)'));
for (const marker of [
  "from('cpc_customer_references')",
  "from('cpc_projects')",
  ".eq('org_id', organizationId)",
  ".ilike('display_name_snapshot'",
  '.limit(25)',
  ".eq('customer_reference_id', customerId)",
  ".eq('status', 'active')",
  ".is('archived_at', null)",
  'WOS_V1_APP_OFFICE_ROLES',
]) {
  assert(route.includes(marker), 'CPC options route missing ' + marker);
}
assert(!route.includes('.insert('));
assert(!route.includes('.update('));
assert(!route.includes('.delete('));
assert(!route.includes('SUPABASE_SERVICE_ROLE_KEY'));
assert(!route.includes('service_role'));
assert(workflow.includes('isWosManufacturingSelectionConsistent'));
assert(workflow.includes('draft.customerName !== manufacturingSelection.customerName'));
assert(workflow.includes('draft.projectName !== manufacturingSelection.projectName'));
assert(workflow.includes('draft.productName !== manufacturingSelection.variantName'));

const productionMarkup = renderToStaticMarkup(
  React.createElement(ProductionOrderForm, {
    productionLive: true,
    productionWritesEnabled: false,
  }),
);
assert(productionMarkup.includes('输入客户名称搜索现有 CPC 客户'));
assert(productionMarkup.includes('请先选择客户'));
assert(!productionMarkup.includes('CPC 客户与项目</h2>'));

console.log('workshop-order-cpc-search.test.ts: PASS');
