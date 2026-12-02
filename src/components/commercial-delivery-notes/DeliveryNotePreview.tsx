import {
  deliveryLineAmountThousandths,
  deliveryQuantitySummaries,
  deliveryTotalThousandths,
  formatDeliveryMoney,
  type DeliveryNoteSnapshot,
} from '@/lib/commercial-delivery-notes/contract';
import { commercialPrintStyles } from '@/components/commercial-documents/DocumentPreview';

const deliveryPrintStyles = [
  '@media print {',
  ' .commercial-status { display: none !important; }',
  ' .commercial-pane-switch { display: none !important; }',
  ' #commercial-print .commercial-delivery-logistics p { margin-top: 2px !important; }',
  ' #commercial-print .commercial-delivery-logistics h2 { padding-bottom: 0 !important; border-bottom: 0 !important; }',
  ' #commercial-print .commercial-delivery-fixed-notes { margin-top: 6px !important; }',
  ' #commercial-print .commercial-delivery-fixed-notes h2 { padding-bottom: 0 !important; border-bottom: 0 !important; margin-bottom: 2px !important; }',
  ' #commercial-print .commercial-delivery-signoff { margin-top: 6px !important; font-size: 11px !important; }',
  ' #commercial-print .commercial-delivery-signoff h2 { padding-bottom: 0 !important; margin-bottom: 4px !important; border-bottom: 0 !important; }',
  ' #commercial-print .commercial-delivery-signoff-grid { display: grid !important; grid-template-columns: repeat(2, minmax(0, 1fr)) !important; }',
  ' #commercial-print .commercial-delivery-version-note { margin-top: 2px !important; padding-top: 2px !important; }',
  '}',
].join('\n');

function text(value: string, fallback = '—'): string {
  return value.trim() || fallback;
}

export default function DeliveryNotePreview({
  snapshot,
  imageUrls = {},
  version,
}: {
  snapshot: DeliveryNoteSnapshot;
  imageUrls?: Record<string, string>;
  version?: number;
}) {
  const en = snapshot.language === 'en';
  const label = (zh: string, english: string) => en ? english : zh;
  const header = en
    ? {
        src: '/document-headers/hongda-quotation-header-en.jpg',
        width: 2048,
        height: 464,
        alt: 'Hongda Printing company header',
      }
    : {
        src: '/document-headers/hongda-quotation-header-zh.png',
        width: 2047,
        height: 515,
        alt: '宏达印业公司抬头',
      };
  const total = deliveryTotalThousandths(snapshot);
  const quantitySummaries = deliveryQuantitySummaries(snapshot.items);
  const logistics = snapshot.logistics;
  // Changing 7 amount columns to 5 quantity-only columns must recreate the
  // table, otherwise Chromium may keep stale colgroup layout slots.
  const tableMode = snapshot.showAmounts ? 'with-amounts' : 'without-amounts';
  const hasDeliveryDetails = Boolean(
    snapshot.deliveryAddress.trim()
    || logistics.packaging.trim()
    || logistics.packageCount.trim(),
  );

  return (
    <article
      id="commercial-print"
      className="commercial-print compact-quotation bg-white text-gray-900 w-full max-w-[810px] mx-auto border border-gray-200 shadow-sm p-7 sm:p-10"
    >
      <style
        dangerouslySetInnerHTML={{
          __html: commercialPrintStyles + '\n' + deliveryPrintStyles,
        }}
      />
      <header className="no-split">
        <img
          src={header.src}
          alt={header.alt}
          width={header.width}
          height={header.height}
          loading="eager"
          style={{ display: 'block', width: '100%', height: 'auto' }}
        />
        <div className="py-4 text-center">
          <h1 className="font-bold text-xl text-gray-900">
            {label('送货单', 'DELIVERY NOTE')}
          </h1>
          <p className="text-[11px] mt-1 text-gray-500">
            HONGDA PRINTING · DELIVERY NOTE
          </p>
        </div>
      </header>

      <section className="grid grid-cols-2 gap-x-6 gap-y-2 text-xs pb-4 border-b border-gray-200">
        <p>
          <strong>{label('送货单号', 'Delivery Note No.')}：</strong>
          {text(snapshot.documentNo, label('未正式开具', 'NOT YET ISSUED'))}
        </p>
        <p><strong>{label('送货日期', 'Delivery Date')}：</strong>{text(snapshot.date)}</p>
        <p><strong>{label('业务负责人', 'Sales representative')}：</strong>{text(snapshot.salespersonName)}</p>
        <p><strong>{label('收货单位', 'Ship To')}：</strong>{text(snapshot.shipToCompany, snapshot.customerName)}</p>
        {snapshot.phone.trim() && (
          <p><strong>{label('联系电话', 'Phone')}：</strong>{snapshot.phone}</p>
        )}
        {snapshot.customerOrderNo.trim() && (
          <p><strong>{label('客户订单号', 'Customer Order No.')}：</strong>{snapshot.customerOrderNo}</p>
        )}
        {snapshot.projectName.trim() && (
          <p className="col-span-2"><strong>{label('项目', 'Project')}：</strong>{snapshot.projectName}</p>
        )}
      </section>

      <main className="document-body pt-5 space-y-5">
        <section className="document-section">
          <table
            key={tableMode}
            data-delivery-amount-mode={tableMode}
            className="w-full table-fixed text-xs border-collapse"
          >
            <colgroup>
              {snapshot.showAmounts
                ? [5, 30, 12, 9, 11, 12, 21].map(width => (
                    <col key={width} style={{ width: `${width}%` }} />
                  ))
                : [6, 38, 12, 10, 34].map(width => (
                    <col key={width} style={{ width: `${width}%` }} />
                  ))}
            </colgroup>
            <thead className="bg-gray-100 text-gray-700">
              <tr>
                <th colSpan={snapshot.showAmounts ? 7 : 5}
                  className="document-section-title bg-gray-700 text-white text-xs font-bold py-2 px-3 text-left">
                  {label('送货产品明细', 'DELIVERY ITEMS')}
                </th>
              </tr>
              <tr>
                <th className="p-2 text-left">{label('序', '#')}</th>
                <th className="p-2 text-left">{label('产品名称 / 规格', 'Product / Specification')}</th>
                <th className="p-2 text-right whitespace-nowrap">{label('数量', 'Qty')}</th>
                <th className="p-2 text-right whitespace-nowrap">{label('单位', 'Unit')}</th>
                {snapshot.showAmounts && <>
                  <th className="p-2 text-right whitespace-nowrap">{label('单价', 'Unit Price')}</th>
                  <th className="p-2 text-right whitespace-nowrap">{label('金额', 'Amount')}</th>
                  <th className="p-2 text-left">{label('批次 / 备注', 'Batch / Remarks')}</th>
                </>}
                {!snapshot.showAmounts && (
                  <th className="p-2 text-left">{label('批次 / 备注', 'Batch / Remarks')}</th>
                )}
              </tr>
            </thead>
            <tbody>
              {snapshot.items.map((item, index) => {
                const amount = deliveryLineAmountThousandths(item);
                return (
                  <tr key={item.id} className="border-b border-gray-200 align-top">
                    <td className="p-2">{index + 1}</td>
                    <td className="p-2 break-words">
                      <p className="font-medium whitespace-pre-wrap">{text(item.name)}</p>
                      {item.specification && (
                        <p className="text-[11px] text-gray-600 whitespace-pre-wrap">{item.specification}</p>
                      )}
                      {item.material && (
                        <p className="text-[11px] text-gray-600 whitespace-pre-wrap">
                          {label('材质 / 工艺', 'Material / Process')}：{item.material}
                        </p>
                      )}
                      {item.customerPartNo && (
                        <p className="text-[11px] text-gray-600">
                          {label('客户料号', 'Customer Part No.')}：{item.customerPartNo}
                        </p>
                      )}
                      {item.photoPath && imageUrls[item.photoPath] && (
                        <img
                          className="document-item-photo"
                          data-item-photo="true"
                          src={imageUrls[item.photoPath]}
                          alt={(en ? 'Delivery item photo: ' : '送货产品照片：') + item.name}
                          loading="eager"
                        />
                      )}
                    </td>
                    <td className="p-2 text-right">{text(item.quantity, '0')}</td>
                    <td className="p-2 text-right">{text(item.unit)}</td>
                    {snapshot.showAmounts && <>
                      <td className="p-2 text-right">{text(item.unitPrice)}</td>
                      <td className="p-2 text-right">
                        {amount === null ? '—' : formatDeliveryMoney(amount, snapshot.currency)}
                      </td>
                      <td className="p-2 break-words">
                        {item.batch && <p>{label('批次', 'Batch')}：{item.batch}</p>}
                        {item.note && <p className="whitespace-pre-wrap">{item.note}</p>}
                        {!item.batch && !item.note && '—'}
                      </td>
                    </>}
                    {!snapshot.showAmounts && (
                      <td className="p-2 break-words">
                        {item.batch && <p>{label('批次', 'Batch')}：{item.batch}</p>}
                        {item.note && <p className="whitespace-pre-wrap">{item.note}</p>}
                        {!item.batch && !item.note && '—'}
                      </td>
                    )}
                  </tr>
                );
              })}
            </tbody>
            <tfoot>
              <tr className="bg-gray-100 font-bold">
                <td colSpan={2} className="p-2 text-left">
                  {label('数量汇总（按单位）', 'Quantity summary by unit')}
                </td>
                <td colSpan={snapshot.showAmounts ? 5 : 3} className="p-2 text-left">
                  {quantitySummaries.length > 0
                    ? quantitySummaries.map(row => row.quantity + ' ' + row.unit).join(' · ')
                    : '—'}
                </td>
              </tr>
            </tfoot>
          </table>
        </section>

        {snapshot.showAmounts && (
          <div className="document-total no-split bg-red-700 text-white px-4 py-3 flex justify-between items-center gap-4">
            <p className="document-total-label font-bold text-sm">
              {label('送货金额合计', 'DELIVERY TOTAL')}
            </p>
            <p className="document-total-amount text-lg font-bold whitespace-nowrap">
              {total === null ? '—' : formatDeliveryMoney(total, snapshot.currency)}
            </p>
          </div>
        )}

        {hasDeliveryDetails && (
          <section className="commercial-delivery-logistics document-terms no-split text-xs">
            <h2 className="font-bold text-gray-800">
              {label('送货信息', 'DELIVERY DETAILS')}
            </h2>
            <div className="mt-1 grid gap-2 sm:grid-cols-[minmax(0,2fr)_minmax(0,1fr)_minmax(0,0.8fr)]">
              {snapshot.deliveryAddress.trim() && (
                <p data-delivery-field="address" className="whitespace-pre-wrap">
                  {snapshot.deliveryAddress}
                </p>
              )}
              {logistics.packaging.trim() && (
                <p data-delivery-field="packaging" className="whitespace-pre-wrap">
                  <strong>{label('包装方式', 'Packaging')}：</strong>
                  {logistics.packaging}
                </p>
              )}
              {logistics.packageCount.trim() && (
                <p data-delivery-field="packageCount" className="whitespace-pre-wrap">
                  <strong>{label('箱/件数', 'Packages')}：</strong>
                  {logistics.packageCount}
                </p>
              )}
            </div>
          </section>
        )}

        {snapshot.templateVersion === 'delivery_note_v2' && (
          <section
            className="commercial-delivery-fixed-notes no-split text-xs leading-5"
            data-delivery-fixed-notes="true"
          >
            <h2 className="font-bold text-gray-800">
              {label('备注说明', 'NOTES')}
            </h2>
            <ol className="mt-1 list-decimal space-y-1 pl-4">
              <li>
                {label(
                  '请收货方在签收时核对产品名称、规格及数量，如有差异，请在送货单上注明。',
                  'Please check the product name, specifications and quantity upon receipt. Any discrepancies should be noted on this delivery note.',
                )}
              </li>
              <li>
                {label(
                  '本送货单作为货物交接凭证，产品质量验收及其他事项以双方约定为准。',
                  "This delivery note serves as proof of handover. Product quality acceptance and other matters shall be subject to the parties' agreement.",
                )}
              </li>
            </ol>
          </section>
        )}
      </main>

      <footer className="commercial-delivery-signoff no-split mt-3 text-xs">
        <h2 className="font-bold text-gray-800">
          {label('送货/签收确认', 'DELIVERY / RECEIPT CONFIRMATION')}
        </h2>
        <div className="commercial-delivery-signoff-grid mt-1 grid grid-cols-2 text-gray-700">
          <span className="text-left" data-signoff-party="delivering">
            {label('送货方', 'Delivering Party')}
          </span>
          <span className="text-right" data-signoff-party="receiving">
            {label('收货方', 'Receiving Party')}
          </span>
        </div>
      </footer>

      <div className="commercial-delivery-version-note document-draft-notice no-split mt-7 pt-2 border-t border-gray-200 text-[10px] text-gray-500 flex justify-between gap-3">
        {version ? (
          <span>{label('版本 V' + version, 'VERSION V' + version)}</span>
        ) : null}
        <span className="ml-auto">{label('客户联 / 公司留存联', 'CUSTOMER COPY / COMPANY COPY')}</span>
      </div>
    </article>
  );
}
