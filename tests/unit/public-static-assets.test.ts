import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { isPublicStaticAssetPath } from '../../src/lib/http/public-static-assets';

for (const path of [
  '/hongda-os-original-emblem.png',
  '/document-headers/hongda-quotation-header-zh.png',
  '/oa/header.png',
  '/favicon.ico',
  '/assets/app.css',
  '/assets/app.js',
]) {
  assert.equal(isPublicStaticAssetPath(path), true, `${path} must bypass auth middleware`);
}

for (const path of [
  '/workshop-orders',
  '/workshop-orders/inbox',
  '/api/workshop-orders/v1',
  '/login',
]) {
  assert.equal(isPublicStaticAssetPath(path), false, `${path} must remain protected`);
}

const middleware = readFileSync('src/middleware.ts', 'utf8');
assert(middleware.includes('isPublicStaticAssetPath(pathname)'));

console.log('public-static-assets.test.ts: PASS');
console.log('PUBLIC_STATIC_ASSETS_BYPASS_AUTH=PASS');
