import { createRequire } from 'node:module';
import { resolve } from 'node:path';
import { execFileSync } from 'node:child_process';
import { writeFileSync } from 'node:fs';

const require = createRequire('/tmp/quotation-browser/package.json');
const { chromium } = require('playwright');
const browser = await chromium.launch({ headless: true });
const results = [];

const fixtures = [
  {
    name: 'delivery-zh',
    language: 'zh',
    allowed: ['送货信息', '包装方式:', '箱/件数:', '签收确认', '送货方', '收货方'],
    pdfAllowed: ['送货信息', '包装方式:', '箱/件数:', '签收确认', '送货方', '收货方'],
    forbidden: [
      '客户：',
      '联系人：',
      '报价单号：',
      '送货方式：',
      '物流公司：',
      '物流单号：',
      '车牌号：',
      '送货人 / 司机：',
      '预计到货日期：',
      '特殊要求：',
      '备注：',
    ],
  },
  {
    name: 'delivery-en',
    language: 'en',
    allowed: ['DELIVERY DETAILS', 'Packaging:', 'Packages:', 'RECEIPT CONFIRMATION', 'Delivered by', 'Received by'],
    // macOS PDFKit reorders isolated short glyph runs in the compact footer.
    // The browser DOM check above validates both footer labels; the PDF check
    // verifies the printable footer heading and the other retained fields.
    pdfAllowed: ['DELIVERY DETAILS', 'Packaging:', 'Packages:', 'RECEIPT CONFIRMATION'],
    forbidden: [
      'Customer:',
      'Contact Person:',
      'Quotation No.:',
      'Delivery Method:',
      'Carrier:',
      'Tracking No.:',
      'Vehicle No.:',
      'Delivered By:',
      'Expected Arrival:',
      'Special Requirements:',
      'Remarks:',
    ],
  },
  { name: 'delivery-zh-amounts', language: 'zh' },
  {
    name: 'delivery-zh-history',
    language: 'zh',
    allowed: ['版本 V2', '送货信息', '包装方式:', '箱/件数:'],
    pdfAllowed: ['版本 V2', '送货信息', '包装方式:', '箱/件数:'],
  },
];

function normalize(value) {
  return value.replaceAll('：', ':').replace(/\s+/g, ' ').trim();
}

function compact(value) {
  return normalize(value).replace(/\s+/g, '');
}

function extractPdfText(pdfPath) {
  try {
    return execFileSync('pdftotext', ['-layout', pdfPath, '-'], {
      encoding: 'utf8',
    });
  } catch (error) {
    if (error?.code !== 'ENOENT' || process.platform !== 'darwin') throw error;
  }
  const swift = [
    'import Foundation',
    'import PDFKit',
    'let url = URL(fileURLWithPath: CommandLine.arguments[1])',
    'guard let document = PDFDocument(url: url), let text = document.string else { exit(2) }',
    'print(text)',
  ].join('; ');
  return execFileSync('swift', ['-e', swift, pdfPath], { encoding: 'utf8' });
}

try {
  for (const fixture of fixtures) {
    const page = await browser.newPage({ viewport: { width: 1280, height: 1200 } });
    await page.goto('file://' + resolve(`output/delivery-qa/${fixture.name}.html`));
    await page.evaluate(async () => {
      await document.fonts.ready;
      await Promise.all([...document.images].map(image => image.decode()));
    });

    const header = await page.locator('#commercial-print header img').evaluate(image => ({
      naturalWidth: image.naturalWidth,
      naturalHeight: image.naturalHeight,
      renderedWidth: image.width,
      renderedHeight: image.height,
    }));
    const expectedHeader = fixture.language === 'en'
      ? { width: 2048, height: 464 }
      : { width: 2047, height: 515 };
    if (header.naturalWidth !== expectedHeader.width
      || header.naturalHeight !== expectedHeader.height
      || header.renderedWidth <= 0
      || header.renderedHeight <= 0) {
      throw new Error(`Header failed to render for ${fixture.name}: ${JSON.stringify(header)}`);
    }

    for (const width of [1280, 390, 360]) {
      await page.setViewportSize({ width, height: 1100 });
      const screenLayout = await page.evaluate(() => {
        const article = document.querySelector('#commercial-print');
        if (!article) throw new Error('Missing delivery note preview');
        const box = article.getBoundingClientRect();
        return {
          documentWidth: document.documentElement.scrollWidth,
          articleLeft: box.left,
          articleRight: box.right,
          viewportWidth: window.innerWidth,
        };
      });
      if (screenLayout.documentWidth > width + 1
        || screenLayout.articleLeft < -1
        || screenLayout.articleRight > width + 1) {
        throw new Error(`Delivery note overflows at ${width}px: ${JSON.stringify(screenLayout)}`);
      }
      await page.screenshot({
        path: `output/delivery-qa/${fixture.name}-${width}.png`,
        fullPage: true,
      });
    }

    await page.setViewportSize({ width: 900, height: 1200 });
    await page.emulateMedia({ media: 'print' });
    const bodyText = normalize(await page.locator('#commercial-print').innerText());
    const compactBodyText = compact(bodyText);
    for (const text of fixture.allowed ?? []) {
      if (!compactBodyText.includes(compact(text))) {
        throw new Error(`Missing required delivery label "${text}" in ${fixture.name}`);
      }
    }
    for (const text of fixture.forbidden ?? []) {
      if (compactBodyText.includes(compact(text))) {
        throw new Error(`Obsolete delivery label "${text}" remains in ${fixture.name}`);
      }
    }
    for (const sentinel of [
      'SHOULD-NOT-PRINT',
      '____',
      'QA-QUOTATION',
    ]) {
      if (compactBodyText.includes(compact(sentinel))) {
        throw new Error(`Hidden delivery value "${sentinel}" leaked into ${fixture.name}`);
      }
    }

    const layout = await page.evaluate(() => {
      const section = document.querySelector('#commercial-print .commercial-delivery-logistics');
      const fields = Array.from(section?.querySelectorAll('[data-delivery-field]') ?? []);
      const signoff = document.querySelector('#commercial-print .commercial-delivery-signoff');
      const signoffTitle = signoff?.querySelector('h2');
      const versionNote = document.querySelector('#commercial-print .commercial-delivery-version-note');
      if (!section || !signoff || !signoffTitle || !versionNote) {
        throw new Error('Missing delivery layout sections');
      }
      const signoffBox = signoff.getBoundingClientRect();
      const versionBox = versionNote.getBoundingClientRect();
      return {
        fields: fields.map(field => ({
          key: field.getAttribute('data-delivery-field'),
          text: field.textContent?.trim() ?? '',
        })),
        signoffHeight: signoffBox.height,
        signoffTitleBorderBottom: getComputedStyle(signoffTitle).borderBottomWidth,
        signoffBottomToVersionTop: versionBox.top - signoffBox.bottom,
        signoffText: signoff.textContent?.replace(/\s+/g, ' ').trim() ?? '',
      };
    });
    if (layout.fields.length !== 3) {
      throw new Error(`Expected exactly 3 logistics fields in ${fixture.name}: ${JSON.stringify(layout.fields)}`);
    }
    if (layout.signoffHeight > 55
      || layout.signoffTitleBorderBottom !== '0px'
      || layout.signoffBottomToVersionTop > 20) {
      throw new Error(`Signature area still reserves excessive blank space in ${fixture.name}: ${JSON.stringify(layout)}`);
    }
    if (layout.signoffText.includes('____')
      || /送货人签名|收货人签字|Signature|Seal|Date Received/.test(layout.signoffText)) {
      throw new Error(`Obsolete signature placeholders remain in ${fixture.name}: ${layout.signoffText}`);
    }

    const pdfPath = `output/delivery-qa/${fixture.name}.pdf`;
    await page.pdf({
      path: pdfPath,
      preferCSSPageSize: true,
      printBackground: true,
      displayHeaderFooter: false,
    });
    const pageCount = Number(
      execFileSync('pdfinfo', [pdfPath], { encoding: 'utf8' })
        .match(/^Pages:\s+(\d+)$/m)?.[1],
    );
    if (pageCount !== 1) {
      throw new Error(`Expected one-page delivery PDF for ${fixture.name}, received ${pageCount}`);
    }
    const pdfText = normalize(extractPdfText(pdfPath));
    const compactPdfText = compact(pdfText);
    for (const text of fixture.pdfAllowed ?? fixture.allowed ?? []) {
      if (!compactPdfText.includes(compact(text))) {
        throw new Error(`PDF missing required label "${text}" in ${fixture.name}`);
      }
    }
    for (const text of fixture.forbidden ?? []) {
      if (compactPdfText.includes(compact(text))) {
        throw new Error(`PDF still contains obsolete label "${text}" in ${fixture.name}`);
      }
    }
    if (/SHOULD-NOT-PRINT|____/.test(compactPdfText)) {
      throw new Error(`PDF contains hidden delivery content in ${fixture.name}`);
    }

    results.push({ ...fixture, header, layout, pageCount });
    await page.close();
  }
} finally {
  await browser.close();
}

writeFileSync(
  'output/delivery-qa/browser-results.json',
  JSON.stringify({ engine: 'Chromium', results }, null, 2),
);
