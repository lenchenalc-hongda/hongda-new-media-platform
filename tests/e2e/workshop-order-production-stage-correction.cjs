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
const orderNumber = process.env.WOS_STAGE_CORRECTION_ORDER
  || 'QA-NONPROD-43a12974-bb25-4af3-93cf-83c26d6dc801';
const identityService = 'WOS_V1_QA_IDENTITY_OFFICE_ADMIN';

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
    baseUrl + '/login?redirect=' + encodeURIComponent(
      '/workshop-orders/production/new',
    ),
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
  assert.equal((await loginResponse).status(), 200);
  await page.waitForURL(url => !url.pathname.startsWith('/login'), {
    timeout: 60000,
  });
}

async function assertNoPageOverflow(page, label) {
  const dimensions = await page.evaluate(() => ({
    width: window.innerWidth,
    scrollWidth: document.documentElement.scrollWidth,
  }));
  assert(
    dimensions.scrollWidth <= dimensions.width + 1,
    label + ' overflow: ' + JSON.stringify(dimensions),
  );
}

async function officePayload(response) {
  assert.equal(response.status(), 200);
  const payload = await response.json();
  assert.equal(payload.ok, true);
  assert.equal(payload.code, 'OK');
  return payload.data;
}

async function inboxPayload(response) {
  assert.equal(response.status(), 200);
  const payload = await response.json();
  assert.equal(payload.ok, true);
  assert.equal(payload.code, 'OK');
  return payload.data;
}

async function run() {
  const account = identity(identityService);
  const browser = await chromium.launch({ headless: true });
  let saveExecuted = false;
  let resultingVersion = null;
  let resultingLabel = null;
  try {
    const context = await browser.newContext({
      viewport: { width: 1280, height: 900 },
      acceptDownloads: false,
    });
    const page = await context.newPage();
    await login(page, account);

    const officeResponsePromise = page.waitForResponse(response => {
      const url = new URL(response.url());
      return url.pathname === '/api/workshop-orders/v1-qa'
        && url.searchParams.get('view') === 'office'
        && response.request().method() === 'GET';
    }, { timeout: 30000 });
    await page.goto(baseUrl + '/workshop-orders/production/new', {
      waitUntil: 'domcontentloaded',
    });
    const officeData = await officePayload(await officeResponsePromise);
    const loadedOrders = [...officeData.items];
    let order = loadedOrders.find(item => item.order_number === orderNumber);
    for (let pageIndex = 0; !order && pageIndex < 6; pageIndex++) {
      const loadMore = page.getByRole('button', {
        name: '加载更多正式订单',
        exact: true,
      });
      if (await loadMore.count() === 0) break;
      const nextResponse = page.waitForResponse(response => {
        const url = new URL(response.url());
        return url.pathname === '/api/workshop-orders/v1-qa'
          && url.searchParams.get('view') === 'office'
          && url.searchParams.get('cursor') !== null
          && response.request().method() === 'GET';
      }, { timeout: 30000 });
      await loadMore.click();
      const nextData = await officePayload(await nextResponse);
      loadedOrders.push(...nextData.items);
      order = loadedOrders.find(item => item.order_number === orderNumber);
    }
    assert(order, 'QA synthetic correction order not found');
    assert.equal(order.workflow_status, 'NEEDS_INFORMATION');
    resultingVersion = order.version;
    resultingLabel = order.version_label;

    if (order.version < 5) {
      const orderCard = page.locator('article').filter({
        hasText: orderNumber,
      }).first();
      await orderCard.getByRole('button', {
        name: '查看当前版本、退回原因与图片缺口',
        exact: true,
      }).click();
      const productName = orderCard.getByLabel('产品名称', { exact: true });
      await productName.waitFor({ state: 'visible', timeout: 30000 });
      await productName.fill('QA stage origin correction');
      await orderCard.getByLabel('修订原因（10 至 500 字）', { exact: true })
        .fill('QA verifies that office save without resubmit preserves the stage.');
      const saveResponsePromise = page.waitForResponse(response => {
        const request = response.request();
        return new URL(response.url()).pathname === '/api/workshop-orders/v1-qa'
          && request.method() === 'POST'
          && String(request.postData() || '').includes('SAVE_CORRECTION');
      }, { timeout: 30000 });
      await orderCard.getByRole('button', {
        name: '保存实际变更',
        exact: true,
      }).click();
      const saveResponse = await saveResponsePromise;
      assert.equal(saveResponse.status(), 200);
      const savePayload = await saveResponse.json();
      assert.equal(savePayload.ok, true);
      const result = savePayload.data?.result;
      assert(result);
      assert.equal(result.workflowStatus, 'NEEDS_INFORMATION');
      resultingVersion = Number(result.version);
      resultingLabel = String(result.versionLabel);
      saveExecuted = true;
    }

    const inboxInitial = page.waitForResponse(response => {
      const url = new URL(response.url());
      return url.pathname === '/api/workshop-orders/v1-qa'
        && url.searchParams.get('view') === 'inbox'
        && url.searchParams.get('stage') === 'ALL'
        && response.request().method() === 'GET';
    }, { timeout: 30000 });
    await page.goto(baseUrl + '/workshop-orders/inbox', {
      waitUntil: 'domcontentloaded',
    });
    await inboxPayload(await inboxInitial);

    const documentStageResponse = page.waitForResponse(response => {
      const url = new URL(response.url());
      return url.pathname === '/api/workshop-orders/v1-qa'
        && url.searchParams.get('view') === 'inbox'
        && url.searchParams.get('stage') === 'DOCUMENT_REVIEW'
        && response.request().method() === 'GET';
    }, { timeout: 30000 });
    await page.locator('[data-stage-filter="DOCUMENT_REVIEW"]').click();
    await inboxPayload(await documentStageResponse);

    const searchResponse = page.waitForResponse(response => {
      const url = new URL(response.url());
      return url.pathname === '/api/workshop-orders/v1-qa'
        && url.searchParams.get('view') === 'inbox'
        && url.searchParams.get('stage') === 'DOCUMENT_REVIEW'
        && url.searchParams.get('query') === orderNumber
        && response.request().method() === 'GET';
    }, { timeout: 30000 });
    await page.getByPlaceholder('输入关键字').fill(orderNumber);
    const searched = await inboxPayload(await searchResponse);
    assert.equal(searched.total, 1);
    const item = searched.items[0];
    assert.equal(item.id, order.id);
    assert.equal(item.workflow_status, 'NEEDS_INFORMATION');
    assert.equal(item.status_origin, 'WORKSHOP_REVIEW');
    assert.equal(item.stage_key, 'DOCUMENT_REVIEW');

    const card = page.locator(`[data-order-id="${order.id}"]`);
    await card.waitFor({ state: 'visible', timeout: 30000 });
    assert.equal(await card.getAttribute('data-stage-key'), 'DOCUMENT_REVIEW');
    const cardText = await card.innerText();
    assert(cardText.includes('当前阶段：资料核对'));
    assert(cardText.includes('资料退回 · 待补充'));
    const progress = card.getByRole('progressbar', {
      name: '订单业务流程阶段',
    });
    assert.match(
      (await progress.getAttribute('aria-valuetext')) || '',
      /资料核对，第 2 \/ 8 阶段/,
    );

    await assertNoPageOverflow(page, '1280');
    await page.screenshot({
      path: 'output/playwright/wos-stage-save-without-resubmit-1280.png',
      fullPage: false,
    });
    for (const viewport of [
      { width: 390, height: 844, suffix: '390' },
      { width: 360, height: 800, suffix: '360' },
    ]) {
      await page.setViewportSize({
        width: viewport.width,
        height: viewport.height,
      });
      await assertNoPageOverflow(page, viewport.suffix);
      await card.scrollIntoViewIfNeeded();
      await page.screenshot({
        path:
          'output/playwright/wos-stage-save-without-resubmit-'
          + viewport.suffix + '.png',
        fullPage: false,
      });
    }

    await context.close();
  } finally {
    await browser.close();
  }
  return { saveExecuted, resultingVersion, resultingLabel };
}

run().then(result => {
  console.log('QA_SAVE_WITHOUT_RESUBMIT_WRITE=' + (result.saveExecuted ? 'EXECUTED' : 'ALREADY_PRESENT'));
  console.log('QA_SAVE_WITHOUT_RESUBMIT_VERSION=' + result.resultingVersion);
  console.log('QA_SAVE_WITHOUT_RESUBMIT_LABEL=' + result.resultingLabel);
  console.log('QA_SAVE_WITHOUT_RESUBMIT_BROWSER=PASS');
  console.log('BROWSER_1280=PASS');
  console.log('BROWSER_390=PASS');
  console.log('BROWSER_360=PASS');
}).catch(error => {
  console.error('QA_SAVE_WITHOUT_RESUBMIT_BROWSER=FAIL');
  console.error(error instanceof Error ? error.message : String(error));
  process.exitCode = 1;
});
