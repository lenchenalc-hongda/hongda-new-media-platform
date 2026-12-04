'use strict';

const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const { existsSync } = require('node:fs');

const playwrightModule = [
  process.env.PLAYWRIGHT_MODULE_PATH,
  '/tmp/hongda-qa-browser/node_modules/playwright',
  '/Users/lenchen/.npm/_npx/31e32ef8478fbf80/node_modules/playwright',
].filter(Boolean).find(candidate => existsSync(candidate));
assert(playwrightModule, 'PLAYWRIGHT_MODULE_MISSING');
const { chromium } = require(playwrightModule);

const baseUrl = process.env.BASE_URL || 'http://localhost:3010';
const identityService = process.env.WOS_STAGE_E2E_IDENTITY
  || 'WOS_V1_QA_IDENTITY_OFFICE_ADMIN';

function identity(service) {
  const encoded = execFileSync(
    'security',
    ['find-generic-password', '-s', service, '-w'],
    { encoding: 'utf8' },
  ).trim();
  return JSON.parse(Buffer.from(encoded, 'hex').toString('utf8'));
}

async function login(page, account) {
  await page.goto(
    baseUrl + '/login?redirect=' + encodeURIComponent('/workshop-orders/inbox'),
    { waitUntil: 'domcontentloaded' },
  );
  await page.waitForLoadState('networkidle');
  await page.locator('input[type=email]').fill(account.email);
  await page.locator('input[type=password]').fill(account.password);
  const loginResponse = page.waitForResponse(response =>
    new URL(response.url()).pathname === '/api/auth/login'
    && response.request().method() === 'POST',
  { timeout: 60000 });
  await page.getByRole('button', { name: '登录', exact: true }).click();
  const response = await loginResponse;
  assert.equal(response.status(), 200, 'QA login must succeed');
  await page.waitForURL(url => !url.pathname.startsWith('/login'), {
    timeout: 60000,
  });
}

function stageResponse(page, stage, queryValue) {
  return page.waitForResponse(response => {
    const url = new URL(response.url());
    return url.pathname === '/api/workshop-orders/v1-qa'
      && url.searchParams.get('view') === 'inbox'
      && url.searchParams.get('stage') === stage
      && (queryValue === undefined
        || url.searchParams.get('query') === queryValue)
      && response.request().method() === 'GET';
  }, { timeout: 30000 });
}

async function stagePayload(response) {
  const payload = await response.json();
  assert.equal(
    response.status(),
    200,
    'stage response must be HTTP 200: ' + String(payload.code || 'UNKNOWN'),
  );
  assert.equal(payload.ok, true);
  assert.equal(payload.code, 'OK');
  return payload.data;
}

async function waitForStage(page, stage, action) {
  const responsePromise = stageResponse(page, stage);
  await action();
  const response = await responsePromise;
  return stagePayload(response);
}

async function assertNoPageOverflow(page, label) {
  const overflow = await page.evaluate(() => ({
    width: window.innerWidth,
    scrollWidth: document.documentElement.scrollWidth,
  }));
  assert(
    overflow.scrollWidth <= overflow.width + 1,
    label + ' page overflow: ' + JSON.stringify(overflow),
  );
}

async function run() {
  const account = identity(identityService);
  const browser = await chromium.launch({ headless: true });
  try {
    const context = await browser.newContext({
      viewport: { width: 1280, height: 900 },
      acceptDownloads: false,
    });
    const page = await context.newPage();
    await login(page, account);

    const initialInboxResponse = stageResponse(page, 'ALL');
    await page.goto(baseUrl + '/workshop-orders/inbox', {
      waitUntil: 'domcontentloaded',
    });
    const firstData = await stagePayload(await initialInboxResponse);
    await page.locator('[data-stage-filter="ALL"]').waitFor({
      state: 'visible',
      timeout: 30000,
    });

    const tabs = page.locator('[data-stage-filter]');
    assert.equal(await tabs.count(), 9);
    assert.equal(
      await page.locator('[data-stage-filter="ALL"]').getAttribute('aria-pressed'),
      'true',
    );
    for (const stage of [
      'ALL',
      'PENDING_ACCEPTANCE',
      'DOCUMENT_REVIEW',
      'MATERIAL_PREPARATION',
      'PENDING_SCHEDULING',
      'PENDING_START',
      'PRODUCTION',
      'PENDING_SHIPMENT',
      'COMPLETED',
    ]) {
      assert.equal(await page.locator(`[data-stage-filter="${stage}"]`).count(), 1);
    }

    const counts = firstData.counts;
    assert.equal(Number.isInteger(counts.ALL), true);
    assert.equal(Number.isInteger(counts.UNKNOWN), true);
    assert.equal(
      counts.ALL,
      counts.PENDING_ACCEPTANCE
        + counts.DOCUMENT_REVIEW
        + counts.MATERIAL_PREPARATION
        + counts.PENDING_SCHEDULING
        + counts.PENDING_START
        + counts.PRODUCTION
        + counts.PENDING_SHIPMENT
        + counts.UNKNOWN,
    );

    const sampleOrder = firstData.items[0];
    if (sampleOrder) {
      const searchValue = String(sampleOrder.order_number);
      const searchResponse = stageResponse(page, 'ALL', searchValue);
      await page.getByPlaceholder('输入关键字').fill(searchValue);
      const searchData = await stagePayload(await searchResponse);
      assert(searchData.total >= 1);
      for (const item of searchData.items) {
        assert(
          [
            item.order_number,
            item.customer_name_snapshot,
            item.project_name_snapshot,
            item.product_name,
          ].some(value => String(value || '').includes(searchValue)),
        );
      }
      const clearResponse = stageResponse(page, 'ALL');
      await page.getByPlaceholder('输入关键字').fill('');
      await stagePayload(await clearResponse);
    }

    const cards = page.locator('[data-order-id]');
    const cardCount = await cards.count();
    assert.equal(
      await page.getByRole('progressbar', { name: '订单业务流程阶段' }).count(),
      cardCount,
    );
    if (cardCount > 0) {
      const firstProgress = page.getByRole('progressbar', {
        name: '订单业务流程阶段',
      }).first();
      assert.match(
        (await firstProgress.getAttribute('aria-valuetext')) || '',
        /第 \d \/ 8 阶段|阶段待确认/,
      );
      const firstCardText = await cards.first().innerText();
      for (const label of [
        '待接单',
        '资料核对',
        '待物料',
        '待排产',
        '待开工',
        '生产中',
        '待出货',
        '已完成',
      ]) {
        assert(firstCardText.includes(label), 'missing stage label ' + label);
      }
      assert(!firstCardText.includes('生产完成率'));
    }

    await assertNoPageOverflow(page, '1280');
    await page.screenshot({
      path: 'output/playwright/wos-production-stage-v1-1280.png',
      fullPage: false,
    });

    const materialData = await waitForStage(
      page,
      'MATERIAL_PREPARATION',
      async () => {
        await page.locator(
          '[data-stage-filter="MATERIAL_PREPARATION"]',
        ).click();
      },
    );
    for (const item of materialData.items) {
      assert.equal(item.stage_key, 'MATERIAL_PREPARATION');
    }
    assert.equal(
      await page.locator(
        '[data-stage-filter="MATERIAL_PREPARATION"]',
      ).getAttribute('aria-pressed'),
      'true',
    );

    await waitForStage(page, 'PRODUCTION', async () => {
      await page.locator('[data-stage-filter="PRODUCTION"]').click();
    });
    await waitForStage(page, 'ALL', async () => {
      await page.locator('[data-stage-filter="ALL"]').click();
    });

    for (const viewport of [
      { width: 390, height: 844, suffix: '390' },
      { width: 360, height: 800, suffix: '360' },
    ]) {
      await page.setViewportSize({
        width: viewport.width,
        height: viewport.height,
      });
      const reloadResponse = stageResponse(page, 'ALL');
      await page.reload({ waitUntil: 'domcontentloaded' });
      await stagePayload(await reloadResponse);
      await page.locator('[data-stage-filter="ALL"]').waitFor({
        state: 'visible',
        timeout: 30000,
      });
      await page.getByRole('button', { name: '刷新正式 Inbox', exact: true })
        .waitFor({ state: 'visible', timeout: 30000 });
      await assertNoPageOverflow(page, viewport.suffix);
      await page.screenshot({
        path:
          'output/playwright/wos-production-stage-v1-' + viewport.suffix + '.png',
        fullPage: false,
      });
    }

    await page.setViewportSize({ width: 1280, height: 900 });
    await page.goto(baseUrl + '/workshop-orders/production/projects', {
      waitUntil: 'domcontentloaded',
    });
    await page.waitForLoadState('networkidle');
    const manufacturingResponse = page.waitForResponse(response => {
      const url = new URL(response.url());
      return url.pathname === '/api/workshop-orders/v1/manufacturing-projects'
        && url.searchParams.get('view') === 'orders'
        && response.request().method() === 'GET';
    }, { timeout: 30000 });
    await page.getByRole('button', { name: '加工订单总览', exact: true }).click();
    const manufacturingResult = await manufacturingResponse;
    assert.equal(manufacturingResult.status(), 200);
    const manufacturingPayload = await manufacturingResult.json();
    assert.equal(manufacturingPayload.ok, true);
    const stageableManufacturingOrders =
      manufacturingPayload.data.orders.filter(order =>
        order.workflowStatus !== 'DRAFT').length;
    await page.locator('text=加工订单总览').last().waitFor({
      state: 'visible',
      timeout: 30000,
    });
    const manufacturingProgress = page.getByRole('progressbar', {
      name: '订单业务流程阶段',
    });
    assert(await manufacturingProgress.count() > 0);
    assert(stageableManufacturingOrders > 0);
    assert.match(
      (await manufacturingProgress.first().getAttribute('aria-valuetext'))
        || '',
      /第 \d \/ 8 阶段|阶段待确认/,
    );

    const officeResponse = page.waitForResponse(response => {
      const url = new URL(response.url());
      return url.pathname === '/api/workshop-orders/v1-qa'
        && url.searchParams.get('view') === 'office'
        && response.request().method() === 'GET';
    }, { timeout: 30000 });
    await page.goto(baseUrl + '/workshop-orders/production/new', {
      waitUntil: 'domcontentloaded',
    });
    const officeResult = await officeResponse;
    assert.equal(officeResult.status(), 200);
    const officePayload = await officeResult.json();
    assert.equal(officePayload.ok, true);
    assert(
      officePayload.data.items.some(order => order.workflow_status !== 'DRAFT'),
    );
    const officeProgress = page.getByRole('progressbar', {
      name: '订单业务流程阶段',
    });
    assert(await officeProgress.count() > 0);
    assert.match(
      (await officeProgress.first().getAttribute('aria-valuetext')) || '',
      /第 \d \/ 8 阶段|阶段待确认/,
    );

    await context.close();
  } finally {
    await browser.close();
  }
}

run().then(() => {
  console.log('WOS_PRODUCTION_STAGE_BROWSER_1280=PASS');
  console.log('WOS_PRODUCTION_STAGE_BROWSER_390=PASS');
  console.log('WOS_PRODUCTION_STAGE_BROWSER_360=PASS');
  console.log('WOS_PRODUCTION_STAGE_BROWSER_E2E=PASS');
}).catch(error => {
  console.error('WOS_PRODUCTION_STAGE_BROWSER_E2E=FAIL');
  console.error(error instanceof Error ? error.message : String(error));
  process.exitCode = 1;
});
