import {
  DELIVERY_METHOD_LABELS,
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
  ' #commercial-print .commercial-delivery-terms p { margin-top: 2px !important; }',
  ' #commercial-print .commercial-delivery-terms h2 { padding-bottom: 2px !important; }',
  ' #commercial-print .commercial-delivery-signoff { margin-top: 4px !important; font-size: 11px !important; }',
  ' #commercial-print .commercial-delivery-signoff h2 { padding-bottom: 4px !important; margin-bottom: 10px !important; }',
  ' #commercial-print .commercial-delivery-signoff-grid { gap: 20px !important; }',
  ' #commercial-print .commercial-delivery-signoff-column { min-height: 24mm !important; padding-top: 4px !important; }',
  ' #commercial-print .commercial-delivery-signoff-column p { margin-top: 0 !important; }',
  ' #commercial-print .commercial-delivery-signoff-column p:nth-child(2) { margin-top: 14px !important; }',
  ' #commercial-print .commercial-delivery-signoff-column p:nth-child(n+3) { margin-top: 5px !important; }',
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
  const logisticsMethod = DELIVERY_METHOD_LABELS[logistics.method]?.[snapshot.language]
    ?? logistics.method;

  return (
    <article
      id="commercial-print"
      className="commercial-print compact-quotation bg-white text-gray-900 w-full max-w-[810px] mx-auto border border-gray-200 shadow-sm p-7 sm:p-10"
    >
      <style>{commercialPrintStyles + '\n' + deliveryPrintStyles}</style>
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
        <p><strong>{label('客户', 'Customer')}：</strong>{text(snapshot.customerName)}</p>
        <p><strong>{label('业务负责人', 'Sales representative')}：</strong>{text(snapshot.salespersonName)}</p>
        <p><strong>{label('收货单位', 'Ship To')}：</strong>{text(snapshot.shipToCompany, snapshot.customerName)}</p>
        <p><strong>{label('联系人', 'Contact Person')}：</strong>{text(snapshot.contactName)}</p>
        <p><strong>{label('联系电话', 'Phone')}：</strong>{text(snapshot.phone)}</p>
        <p><strong>{label('客户订单号', 'Customer Order No.')}：</strong>{text(snapshot.customerOrderNo)}</p>
        <p><strong>{label('报价单号', 'Quotation No.')}：</strong>{text(snapshot.quotationNo)}</p>
        <p><strong>{label('项目', 'Project')}：</strong>{text(snapshot.projectName)}</p>
        <p className="col-span-2">
          <strong>{label('送货地址', 'Delivery Address')}：</strong>
          <span className="whitespace-pre-wrap">{text(snapshot.deliveryAddress)}</span>
        </p>
      </section>

      <main className="document-body pt-5 space-y-5">
        <section className="document-section">
          <table className="w-full table-fixed text-xs border-collapse">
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
                <th className="p-2 text-right">{label('数量', 'Qty')}</th>
                <th className="p-2 text-right">{label('单位', 'Unit')}</th>
                {snapshot.showAmounts && <>
                  <th className="p-2 text-right">{label('单价', 'Unit Price')}</th>
                  <th className="p-2 text-right">{label('金额', 'Amount')}</th>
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

        <section className="commercial-delivery-terms document-terms no-split text-xs space-y-2">
          <h2 className="font-bold text-gray-800 border-b border-gray-300 pb-2">
            {label('送货及物流信息', 'DELIVERY & LOGISTICS')}
          </h2>
          <p><strong>{label('送货方式', 'Delivery Method')}：</strong>{logisticsMethod}</p>
          <p><strong>{label('物流公司', 'Carrier')}：</strong>{text(logistics.carrier)}</p>
          <p><strong>{label('物流单号', 'Tracking No.')}：</strong>{text(logistics.trackingNo)}</p>
          <p><strong>{label('车牌号', 'Vehicle No.')}：</strong>{text(logistics.plateNo)}</p>
          <p><strong>{label('送货人 / 司机', 'Delivered By')}：</strong>{text(logistics.driver)}</p>
          <p><strong>{label('包装方式', 'Packaging')}：</strong>{text(logistics.packaging)}</p>
          <p><strong>{label('箱数 / 件数', 'Packages')}：</strong>{text(logistics.packageCount)}</p>
          <p><strong>{label('预计到货日期', 'Expected Arrival')}：</strong>{text(logistics.expectedArrivalDate)}</p>
          {logistics.specialRequirements && (
            <p className="whitespace-pre-wrap">
              <strong>{label('特殊要求', 'Special Requirements')}：</strong>
              {logistics.specialRequirements}
            </p>
          )}
          {(snapshot.notes || logistics.notes) && (
            <p className="whitespace-pre-wrap">
              <strong>{label('备注', 'Remarks')}：</strong>
              {[snapshot.notes, logistics.notes].filter(Boolean).join('\n')}
            </p>
          )}
        </section>
      </main>

      <footer className="commercial-delivery-signoff no-split mt-8 text-xs">
        <h2 className="font-bold text-gray-800 border-b border-gray-300 pb-2 mb-4">
          {label('签收确认', 'RECEIPT CONFIRMATION')}
        </h2>
        <div className="commercial-delivery-signoff-grid grid grid-cols-2 gap-10">
          <div className="commercial-delivery-signoff-column min-h-[34mm] border-t border-gray-400 pt-3">
            <p className="font-semibold">{label('送货方', 'Delivered by')}</p>
            <p className="mt-10">{label('送货人签名', 'Signature')}：________________</p>
            <p className="mt-4">{label('送货日期', 'Date')}：____-__-__</p>
          </div>
          <div className="commercial-delivery-signoff-column min-h-[34mm] border-t border-gray-400 pt-3">
            <p className="font-semibold">{label('收货方', 'Received by')}</p>
            <p className="mt-10">{label('收货人签字 / 盖章', 'Signature / Seal')}：________________</p>
            <p className="mt-4">{label('收货日期', 'Date Received')}：____-__-__</p>
            <p className="mt-3">{label('实收数量 / 差异', 'Received Qty / Difference')}：________________</p>
            <p className="mt-3">{label('异常备注', 'Receipt Remarks')}：________________</p>
          </div>
        </div>
      </footer>

      <div className="commercial-delivery-version-note document-draft-notice no-split mt-7 pt-2 border-t border-gray-200 text-[10px] text-gray-500 flex justify-between gap-3">
        <span>
          {version
            ? label('版本 V' + version, 'VERSION V' + version)
            : label('草稿预览 · 未正式开具', 'DRAFT PREVIEW · NOT ISSUED')}
        </span>
        <span>{label('客户联 / 公司留存联', 'CUSTOMER COPY / COMPANY COPY')}</span>
      </div>
    </article>
  );
}
