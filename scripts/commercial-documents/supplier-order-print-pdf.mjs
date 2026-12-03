import { execFileSync, spawnSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { resolve } from 'node:path';

const require = createRequire('/tmp/quotation-browser/package.json');
const { chromium } = require('playwright');
const executablePath = process.env.QUOTATION_CHROMIUM_EXECUTABLE;
const browser = await chromium.launch({
  headless: true,
  ...(executablePath ? { executablePath } : {}),
});

try {
  const page = await browser.newPage({ viewport: { width: 900, height: 1200 } });
  await page.goto('file://' + resolve('output/supplier-order-qa/system-lock.html'));
  await page.evaluate(async () => {
    await document.fonts.ready;
    await Promise.all([...document.images].map(image => image.decode()));
  });
  const text = await page.locator('#supplier-print').innerText();
  for (const expected of [
    '机器系统锁',
    '共 3 道',
    '2027/01/15 09:30',
    '00123456',
    '00234567',
    '00345678',
    'HD-BP-QA-SYSTEM-LOCK-001',
  ]) {
    if (!text.includes(expected)) {
      throw new Error('Supplier order system-lock text missing: ' + expected);
    }
  }
  await page.screenshot({
    path: 'output/supplier-order-qa/system-lock-preview.png',
    fullPage: true,
  });
  await page.emulateMedia({ media: 'print' });
  await page.pdf({
    path: 'output/supplier-order-qa/system-lock.pdf',
    format: 'A4',
    preferCSSPageSize: true,
    printBackground: true,
    displayHeaderFooter: false,
  });
  const info = execFileSync('pdfinfo', [
    'output/supplier-order-qa/system-lock.pdf',
  ], { encoding: 'utf8' });
  const pages = Number(info.match(/^Pages:\s+(\d+)/m)?.[1] ?? 0);
  if (pages !== 1) throw new Error('System-lock supplier order must fit one A4 page');
  const pdfText = spawnSync('pdftotext', [
    '-layout',
    'output/supplier-order-qa/system-lock.pdf',
    '-',
  ], { encoding: 'utf8' });
  if (pdfText.error?.code !== 'ENOENT') {
    if (pdfText.status !== 0) {
      throw new Error('pdftotext failed for supplier order system-lock PDF');
    }
    const normalizedPdfText = pdfText.stdout.replace(/\s+/g, '');
    for (const expected of [
      '机器系统锁',
      '00123456',
      '00234567',
      '00345678',
      'HD-BP-QA-SYSTEM-LOCK-001',
    ]) {
      if (!normalizedPdfText.includes(expected.replace(/\s+/g, ''))) {
        throw new Error('Supplier order system-lock PDF missing: ' + expected);
      }
    }
  } else {
    console.warn('pdftotext unavailable locally; DOM text assertions already passed');
  }
  console.log('SUPPLIER_ORDER_SYSTEM_LOCK_PDF=PASS');
} finally {
  await browser.close();
}
