import { createRequire } from 'node:module';
import { resolve } from 'node:path';
import { execFileSync } from 'node:child_process';
import { writeFileSync } from 'node:fs';

const require = createRequire('/tmp/quotation-browser/package.json');
const { chromium } = require('playwright');
const browser = await chromium.launch({ headless: true });
const results = [];
const fixedZhNotes = [
  '备注说明',
  '请收货方在签收时核对产品名称、规格及数量，如有差异，请在送货单上注明。',
  '本送货单作为货物交接凭证，产品质量验收及其他事项以双方约定为准。',
];
const fixedZhPdfNotes = [
  '备注说明',
  '请收货方在签收时核对产品名称、规格及数量，如有差异',
  '本送货单作为货物交接凭证',
  '产品质量验收及其他事项以双方约定为准。',
];
const fixedEnNotes = [
  'NOTES',
  'Please check the product name, specifications and quantity upon receipt. Any discrepancies should be noted on this delivery note.',
  "This delivery note serves as proof of handover. Product quality acceptance and other matters shall be subject to the parties' agreement.",
];
const fixedEnPdfNotes = [
  'NOTES',
  'Please check the product name, specifications and quantity',
  'upon receipt.',
  'Any discrepancies should be noted on this',
  'delivery note.',
  'This delivery note serves as proof of handover.',
  'quality acceptance and other matters shall be subject to the',
  "parties' agreement.",
];

const fixtures = [
  {
    name: 'delivery-zh',
    language: 'zh',
    allowed: [
      '送货信息', '包装方式:', '箱/件数:',
      ...fixedZhNotes,
      '送货/签收确认', '送货方', '收货方',
    ],
    pdfAllowed: [
      '送货信息', '包装方式:', '箱/件数:',
      ...fixedZhPdfNotes,
      '送货/签收确认', '送货方', '收货方',
    ],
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
    allowed: [
      'DELIVERY DETAILS', 'Packaging:', 'Packages:',
      ...fixedEnNotes,
      'DELIVERY / RECEIPT CONFIRMATION', 'Delivering Party', 'Receiving Party',
    ],
    pdfAllowed: [
      'DELIVERY DETAILS', 'Packaging:', 'Packages:',
      ...fixedEnPdfNotes,
      'DELIVERY / RECEIPT CONFIRMATION', 'Delivering Party', 'Receiving Party',
    ],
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
    allowed: ['版本 V2', '送货信息', '包装方式:', '箱/件数:', ...fixedZhNotes],
    pdfAllowed: ['版本 V2', '送货信息', '包装方式:', '箱/件数:', ...fixedZhPdfNotes],
  },
  {
    name: 'delivery-zh-no-logistics',
    language: 'zh',
    allowed: [...fixedZhNotes, '送货/签收确认'],
    pdfAllowed: [...fixedZhPdfNotes, '送货/签收确认'],
    forbidden: ['送货信息'],
  },
  {
    name: 'delivery-zh-legacy',
    language: 'zh',
    allowed: ['送货/签收确认', '送货方', '收货方'],
    pdfAllowed: ['送货/签收确认', '送货方', '收货方'],
    forbidden: ['备注说明'],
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

    const signoffMeasurements = [];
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
      const signoff = await page.evaluate(() => {
        const footer = document.querySelector('#commercial-print .commercial-delivery-signoff');
        const grid = footer?.querySelector('.commercial-delivery-signoff-grid');
        const delivering = footer?.querySelector('[data-signoff-party="delivering"]');
        const receiving = footer?.querySelector('[data-signoff-party="receiving"]');
        if (!footer || !grid || !delivering || !receiving) {
          throw new Error('Missing delivery signoff grid');
        }
        const footerRect = footer.getBoundingClientRect();
        const leftRect = delivering.getBoundingClientRect();
        const rightRect = receiving.getBoundingClientRect();
        return {
          gridDisplay: getComputedStyle(grid).display,
          gridColumns: getComputedStyle(grid).gridTemplateColumns,
          leftInset: leftRect.left - footerRect.left,
          rightInset: footerRect.right - rightRect.right,
          baselineOffset: Math.abs(
            (leftRect.top + leftRect.bottom) / 2
              - (rightRect.top + rightRect.bottom) / 2,
          ),
          centerGap: (rightRect.left + rightRect.right) / 2
            - (leftRect.left + leftRect.right) / 2,
          overlaps: leftRect.right > rightRect.left,
          sameRow: Math.abs(leftRect.top - rightRect.top) < 1,
        };
      });
      if (signoff.gridDisplay !== 'grid'
        || signoff.gridColumns.split(' ').length !== 2
        || Math.abs(signoff.leftInset) > 1.5
        || Math.abs(signoff.rightInset) > 1.5
        || signoff.baselineOffset > 1
        || signoff.centerGap < 40
        || signoff.overlaps
        || !signoff.sameRow) {
        throw new Error(`Invalid delivery signoff alignment at ${width}px: ${JSON.stringify(signoff)}`);
      }
      signoffMeasurements.push({ width, ...signoff });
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

    const layout = await page.evaluate((fixtureName) => {
      const section = document.querySelector('#commercial-print .commercial-delivery-logistics');
      const fields = Array.from(section?.querySelectorAll('[data-delivery-field]') ?? []);
      const signoff = document.querySelector('#commercial-print .commercial-delivery-signoff');
      const signoffTitle = signoff?.querySelector('h2');
      const versionNote = document.querySelector('#commercial-print .commercial-delivery-version-note');
      const signoffGrid = signoff?.querySelector('.commercial-delivery-signoff-grid');
      const delivering = signoff?.querySelector('[data-signoff-party="delivering"]');
      const receiving = signoff?.querySelector('[data-signoff-party="receiving"]');
      if (!signoff || !signoffTitle || !versionNote
        || !signoffGrid || !delivering || !receiving) {
        throw new Error('Missing delivery layout sections');
      }
      if (fixtureName === 'delivery-zh-no-logistics' ? Boolean(section) : !section) {
        throw new Error('Unexpected delivery logistics section state');
      }
      const signoffBox = signoff.getBoundingClientRect();
      const versionBox = versionNote.getBoundingClientRect();
      const leftRect = delivering.getBoundingClientRect();
      const rightRect = receiving.getBoundingClientRect();
      return {
        fields: fields.map(field => ({
          key: field.getAttribute('data-delivery-field'),
          text: field.textContent?.trim() ?? '',
        })),
        signoffHeight: signoffBox.height,
        signoffTitleBorderBottom: getComputedStyle(signoffTitle).borderBottomWidth,
        signoffBottomToVersionTop: versionBox.top - signoffBox.bottom,
        signoffText: signoff.textContent?.replace(/\s+/g, ' ').trim() ?? '',
        footerLabels: [...versionNote.children].map(node => node.textContent?.trim() ?? ''),
        signoffGridDisplay: getComputedStyle(signoffGrid).display,
        signoffLeftInset: leftRect.left - signoffBox.left,
        signoffRightInset: signoffBox.right - rightRect.right,
        signoffBaselineOffset: Math.abs(
          (leftRect.top + leftRect.bottom) / 2
            - (rightRect.top + rightRect.bottom) / 2,
        ),
        signoffCenterGap: (rightRect.left + rightRect.right) / 2
          - (leftRect.left + leftRect.right) / 2,
        signoffOverlaps: leftRect.right > rightRect.left,
      };
    }, fixture.name);
    if (fixture.name !== 'delivery-zh-no-logistics' && layout.fields.length !== 3) {
      throw new Error(`Expected exactly 3 logistics fields in ${fixture.name}: ${JSON.stringify(layout.fields)}`);
    }
    if (layout.signoffHeight > 55
      || layout.signoffTitleBorderBottom !== '0px'
      || layout.signoffBottomToVersionTop > 20
      || layout.signoffGridDisplay !== 'grid'
      || Math.abs(layout.signoffLeftInset) > 1.5
      || Math.abs(layout.signoffRightInset) > 1.5
      || layout.signoffBaselineOffset > 1
      || layout.signoffCenterGap < 40
      || layout.signoffOverlaps) {
      throw new Error(`Signature area still reserves excessive blank space in ${fixture.name}: ${JSON.stringify(layout)}`);
    }
    if (layout.signoffText.includes('____')
      || /送货人签名|收货人签字|Signature|Seal|Date Received/.test(layout.signoffText)) {
      throw new Error(`Obsolete signature placeholders remain in ${fixture.name}: ${layout.signoffText}`);
    }

    const expectedCopyLabel = fixture.language === 'en'
      ? 'CUSTOMER COPY / COMPANY COPY'
      : '客户联 / 公司留存联';
    const expectedVersionLabel = fixture.name === 'delivery-zh-history'
      ? '版本 V2'
      : fixture.name === 'delivery-zh-legacy'
        ? '版本 V1'
        : null;
    if (layout.footerLabels.length !== (expectedVersionLabel ? 2 : 1)
      || layout.footerLabels.at(-1) !== expectedCopyLabel
      || (expectedVersionLabel && layout.footerLabels[0] !== expectedVersionLabel)
      || layout.footerLabels.some(value =>
        /草稿预览|未正式开具|DRAFT PREVIEW|NOT ISSUED/i.test(value))) {
      throw new Error('Draft footer or copy alignment incorrect in '
        + fixture.name + ': ' + JSON.stringify(layout.footerLabels));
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
    const obsoleteDraftLabels = fixture.language === 'en'
      ? ['DRAFT PREVIEW', 'NOT ISSUED']
      : ['草稿预览', '未正式开具'];
    if (obsoleteDraftLabels.some(value => compactPdfText.includes(compact(value)))) {
      throw new Error('Obsolete draft footer text remains in printed '
        + fixture.name + ': ' + obsoleteDraftLabels.join(', '));
    }
    if (/SHOULD-NOT-PRINT|____/.test(compactPdfText)) {
      throw new Error(`PDF contains hidden delivery content in ${fixture.name}`);
    }

    results.push({ ...fixture, header, layout, signoffMeasurements, pageCount });
    await page.close();
  }

  // Regression: exercise the actual client-side React component while toggling
  // the mode repeatedly. Static SSR PDF fixtures cannot detect stale 7-column
  // table layout after switching back to the 5-column no-amounts view.
  const togglePage = await browser.newPage({ viewport: { width: 1280, height: 1200 } });
  let togglePageError = null;
  togglePage.on('pageerror', error => { togglePageError = error.message; });
  await togglePage.goto('file://' + resolve('output/delivery-qa/delivery-amount-toggle.html'));
  await togglePage.waitForSelector('table[data-delivery-amount-mode="without-amounts"]');
  const toggleResults = [];
  for (const width of [1280, 390, 360]) {
    await togglePage.setViewportSize({ width, height: 1200 });
    for (const [step, mode] of [
      'without-amounts',
      'with-amounts',
      'without-amounts',
      'with-amounts',
      'without-amounts',
    ].entries()) {
      if (step > 0) await togglePage.locator('#qa-toggle-amounts').click();
      await togglePage.waitForFunction(
        expected => document.querySelector(
          '#commercial-print table[data-delivery-amount-mode]',
        )?.getAttribute('data-delivery-amount-mode') === expected,
        mode,
      );
      const metrics = await togglePage.evaluate(() => {
        const table = document.querySelector('#commercial-print .document-section table');
        const title = table?.querySelector('thead tr:first-child th');
        const product = table?.querySelector('thead tr:nth-child(2) th:nth-child(2)');
        if (!table || !title || !product) throw new Error('Missing amount-toggle table');
        const headers = [...table.querySelectorAll('thead tr:nth-child(2) th')];
        const compactHeaders = headers.filter(header =>
          ['数量', '单位', '单价', '金额'].includes(header.textContent?.trim() ?? ''));
        return {
          mode: table.getAttribute('data-delivery-amount-mode'),
          cols: table.querySelectorAll('colgroup col').length,
          headings: headers.length,
          titleSpan: title.colSpan,
          titleWidth: title.getBoundingClientRect().width,
          productWidth: product.getBoundingClientRect().width,
          tableWidth: table.getBoundingClientRect().width,
          parentWidth: table.parentElement.getBoundingClientRect().width,
          compactHeadersHorizontal: compactHeaders.every(header =>
            getComputedStyle(header).writingMode === 'horizontal-tb'),
          compactHeadersNowrap: compactHeaders.every(header =>
            getComputedStyle(header).whiteSpace === 'nowrap'),
        };
      });
      const count = mode === 'with-amounts' ? 7 : 5;
      if (togglePageError
        || metrics.mode !== mode
        || metrics.cols !== count
        || metrics.headings !== count
        || metrics.titleSpan !== count
        || metrics.tableWidth < metrics.parentWidth * 0.98
        || metrics.titleWidth < metrics.tableWidth * 0.97
        || metrics.productWidth < metrics.tableWidth * (count === 5 ? 0.28 : 0.22)
        || !metrics.compactHeadersHorizontal
        || !metrics.compactHeadersNowrap) {
        throw new Error(
          'Amount toggle breaks product table at ' + width + 'px, step '
            + step + ': ' + JSON.stringify({ metrics, togglePageError }),
        );
      }
      toggleResults.push({ viewport: width, step, ...metrics });
      if (((step === 0 || step === 2) && width !== 390)
        || (step === 1 && width === 360)) {
        await togglePage.screenshot({
          path: 'output/delivery-qa/delivery-amount-toggle-' + width + '-' + step + '.png',
          fullPage: true,
        });
      }
    }
  }
  await togglePage.emulateMedia({ media: 'print' });
  await togglePage.pdf({
    path: 'output/delivery-qa/delivery-amount-toggle-after-off.pdf',
    preferCSSPageSize: true,
    printBackground: true,
  });
  const toggledPdfPageCount = Number(
    execFileSync('pdfinfo', [
      'output/delivery-qa/delivery-amount-toggle-after-off.pdf',
    ], { encoding: 'utf8' }).match(/^Pages:\s+(\d+)$/m)?.[1],
  );
  if (toggledPdfPageCount !== 1) {
    throw new Error('Amount-toggle off should print one A4 page');
  }
  results.push({
    name: 'live-react-amount-toggle',
    steps: toggleResults.length,
    widths: [1280, 390, 360],
    pdfPages: toggledPdfPageCount,
  });
  await togglePage.close();
} finally {
  await browser.close();
}

writeFileSync(
  'output/delivery-qa/browser-results.json',
  JSON.stringify({ engine: 'Chromium', results }, null, 2),
);
