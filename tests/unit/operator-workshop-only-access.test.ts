import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { getVisiblePortalGroups } from '../../src/lib/constants/navigation';
import {
  isWorkshopOperatorOnlyPath,
  OPERATOR_WORKSPACE_HOME,
} from '../../src/lib/auth/workshop-operator-access';

const originalSupplierOrdersFlag = process.env.NEXT_PUBLIC_FEATURE_SUPPLIER_ORDERS;
delete process.env.NEXT_PUBLIC_FEATURE_SUPPLIER_ORDERS;
const operatorGroups = getVisiblePortalGroups({
  projectReviewCenterEnabled: true,
  customerProjectCenterEnabled: true,
  canAccessCustomerProjectCenter: true,
  workshopOrdersEnabled: true,
  currentRole: 'operator',
});

assert.deepEqual(operatorGroups.map(group => group.id), ['workshop']);
assert.equal(getVisiblePortalGroups({
  projectReviewCenterEnabled: true,
  customerProjectCenterEnabled: true,
  canAccessCustomerProjectCenter: true,
  workshopOrdersEnabled: false,
  currentRole: 'operator',
}).length, 0);

process.env.NEXT_PUBLIC_FEATURE_SUPPLIER_ORDERS = 'true';
const operatorGroupsWithSupplierOrders = getVisiblePortalGroups({
  projectReviewCenterEnabled: true,
  customerProjectCenterEnabled: true,
  canAccessCustomerProjectCenter: true,
  workshopOrdersEnabled: true,
  currentRole: 'operator',
});
assert.deepEqual(
  operatorGroupsWithSupplierOrders.map(group => group.id),
  ['workshop', 'commercial'],
);
assert.deepEqual(
  operatorGroupsWithSupplierOrders.find(group => group.id === 'commercial')?.items
    .map(item => item.path),
  ['/commercial-documents/production-orders'],
);

for (const path of [
  '/workshop-orders',
  '/workshop-orders/inbox',
  '/workshop-orders/workers',
  '/api/workshop-orders/v1',
  '/api/workshop-orders/v1/assignment',
  '/commercial-documents/production-orders',
  '/api/commercial-documents/production-orders',
  '/api/commercial-documents/production-orders/drafts',
  '/api/commercial-documents/suppliers',
  '/api/commercial-documents/suppliers/a5634c50-2f18-4cf9-ab68-93e69ee1fa23',
  '/api/commercial-documents/suppliers/a5634c50-2f18-4cf9-ab68-93e69ee1fa23/products',
]) {
  assert.equal(isWorkshopOperatorOnlyPath(path), true, `${path} must be allowed`);
}

for (const path of [
  '/workspace-home',
  '/dashboard',
  '/oa',
  '/knowledge',
  '/commercial-documents',
  '/settings',
  '/review-center',
  '/api/review-center/cases',
  '/api/commercial-documents/drafts',
  '/commercial-documents/suppliers',
  '/commercial-documents/delivery-notes',
  '/api/commercial-documents/suppliers/cpc-options',
  '/api/commercial-documents/suppliers/a5634c50-2f18-4cf9-ab68-93e69ee1fa23/products/a5634c50-2f18-4cf9-ab68-93e69ee1fa23',
]) {
  assert.equal(isWorkshopOperatorOnlyPath(path), false, `${path} must be denied`);
}

assert.equal(OPERATOR_WORKSPACE_HOME, '/workshop-orders');

const middleware = readFileSync('src/middleware.ts', 'utf8');
const sidebar = readFileSync('src/components/layout/Sidebar.tsx', 'utf8');
assert(middleware.includes("user.role === 'operator'"));
assert(middleware.includes('isWorkshopOperatorOnlyPath(pathname)'));
assert(middleware.includes("code: 'FORBIDDEN'"));
assert(middleware.includes('OPERATOR_WORKSPACE_HOME'));
assert(sidebar.includes("currentUserRole === 'operator'"));
assert(sidebar.includes("workshopOnly ? '/workshop-orders' : '/workspace-home'"));

if (originalSupplierOrdersFlag === undefined) {
  delete process.env.NEXT_PUBLIC_FEATURE_SUPPLIER_ORDERS;
} else {
  process.env.NEXT_PUBLIC_FEATURE_SUPPLIER_ORDERS = originalSupplierOrdersFlag;
}

console.log('operator-workshop-only-access.test.ts: PASS');
console.log('OPERATOR_WORKSHOP_ONLY_PORTALS=PASS');
console.log('OPERATOR_WORKSHOP_ONLY_ROUTE_GUARD=PASS');
