import {
  buildSupplierOrderPrintableSnapshot,
  formatSupplierMoney,
  type SupplierOrderPayload,
} from '@/lib/commercial-supplier-orders/validation';
import {
  formatShanghaiDateTime,
  supplierOrderSystemLocks,
} from '@/lib/commercial-supplier-orders/system-lock';

export default function SupplierOrderPreview({
  snapshot,
  confirmedNo,
  version,
  userName,
  photoUrls,
  canViewSystemLockPassword = true,
}: {
  snapshot: SupplierOrderPayload;
  confirmedNo: string;
  version: number;
  userName: string;
  photoUrls: Record<string, string>;
  canViewSystemLockPassword?: boolean;
}) {
  const order = snapshot.order;
  const attachments = snapshot.attachments ?? [];
  const printable = buildSupplierOrderPrintableSnapshot(snapshot);
  const systemLocks = supplierOrderSystemLocks(order, snapshot.systemLocks);

  return (
    <article id="supplier-print"
      className="supplier-order-preview commercial-print mx-auto max-w-[780px] bg-white p-6 text-slate-900 shadow-sm sm:p-7">
      <header className="border-b border-slate-200 pb-3 text-center">
        <img src="/document-headers/hongda-quotation-header-zh.png"
          alt="宏达印业公司抬头" className="mx-auto w-full max-w-[620px]" />
        <h2 className="mt-4 text-xl font-bold">外协布产单</h2>
        <p className="mt-1 text-[11px] text-slate-500">HONGDA PRINTING · OUTSOURCING PRODUCTION ORDER</p>
      </header>
      <section className="mt-4 grid grid-cols-1 gap-x-4 gap-y-1.5 text-[11px] leading-5 sm:grid-cols-2">
        <p><strong>布产单号：</strong>{confirmedNo || '未正式开具'}</p>
        <p><strong>版本：</strong>{version ? 'V' + version : '—'}</p>
        <p><strong>下单日期：</strong>{order.orderDate || '—'}</p>
        <p><strong>要求交货：</strong>{order.deliveryDate || '—'}</p>
        <p><strong>采购 / 业务负责人：</strong>{order.buyerName || userName}</p>
        <p className="col-span-2"><strong>供应商：</strong>{order.supplier || '—'} · {order.contact || '—'} · {order.phone || '—'}</p>
        <p className="col-span-2"><strong>供应商地址：</strong>{order.address || '—'}</p>
      </section>
      <table className="supplier-order-table mt-4 w-full table-fixed border-collapse text-[10px] leading-tight">
        <colgroup>
          {[4,25,17,14,20,20].map((width, index) => (
            <col key={index} style={{ width: width + '%' }} />
          ))}
        </colgroup>
        <thead><tr className="bg-slate-800 text-white">
          <th className="whitespace-nowrap border px-1.5 py-1.5 text-center">序</th>
          <th className="whitespace-nowrap border px-1.5 py-1.5 text-left">产品 / 工序</th>
          <th className="whitespace-nowrap border px-1.5 py-1.5 text-left">规格</th>
          <th className="whitespace-nowrap border px-1.5 py-1.5 text-center">数量 / 单位</th>
          <th className="whitespace-nowrap border px-1.5 py-1.5 text-right">单价 / 类型</th>
          <th className="whitespace-nowrap border px-1.5 py-1.5 text-right">金额</th>
        </tr></thead>
        <tbody>
          {printable.lines.map((row, index) => (
            <tr key={row.line.id} className="align-top">
              <td className="border px-1.5 py-1.5 text-center tabular-nums">{index + 1}</td>
              <td className="border px-1.5 py-1.5 break-words">
                <p className="font-semibold leading-4">{row.line.name}</p>
                {row.line.material && <p className="mt-0.5 text-slate-500">{row.line.material}</p>}
                {row.line.photoPath && photoUrls[row.line.photoPath] && (
                  <img src={photoUrls[row.line.photoPath]} alt={row.line.name}
                    className="mt-1 max-h-12 max-w-16 border object-contain" />
                )}
              </td>
              <td className="border px-1.5 py-1.5 break-words">{row.line.spec || '—'}</td>
              <td className="whitespace-nowrap border px-1.5 py-1.5 text-center tabular-nums">
                {row.line.quantity}
                {row.line.unit ? ' ' + row.line.unit : ''}
              </td>
              <td className="border px-1.5 py-1.5">
                <div className="flex items-baseline justify-end gap-2">
                  <span className="font-medium tabular-nums">{row.line.price || '—'}</span>
                  <span className="whitespace-nowrap text-[9px] text-slate-600">
                    {row.line.priceType === 'FIXED' ? '固定价'
                      : row.line.priceType === 'NEGOTIATED' ? '本次议价' : '临时产品'}
                  </span>
                </div>
              </td>
              <td className="border px-1.5 py-1.5 text-right tabular-nums">
                {formatSupplierMoney(row.amountThousandths)}
              </td>
            </tr>
          ))}
          {printable.lines.length === 0 && (
            <tr>
              <td colSpan={6} className="border px-3 py-4 text-center text-slate-500">
                暂无产品明细
              </td>
            </tr>
          )}
        </tbody>
      </table>
      <div className="mt-2 flex items-baseline justify-end gap-3 border-t border-slate-300 pt-2">
        <span className="text-[11px] text-slate-600">合计</span>
        <span className="text-sm font-bold tabular-nums">
          ¥ {formatSupplierMoney(printable.totalThousandths)}
        </span>
      </div>
      <section className="mt-4 space-y-1 text-[10px] leading-5">
        <p><strong>材质 / 尺寸颜色 / 印刷工艺：</strong>{[order.material, order.dimensionsColors, order.printingProcess].filter(Boolean).join('；') || '—'}</p>
        <p><strong>图纸 / 样品要求：</strong>{order.sampleRequirement || '—'}</p>
        <p><strong>质量标准：</strong>{order.qualityStandard || '—'}</p>
        <p><strong>包装与验收：</strong>{[order.packagingRequirement, order.inspectionRequirement].filter(Boolean).join('；') || '—'}</p>
        <p><strong>特殊要求：</strong>{order.specialRequirements || '—'}</p>
        <p><strong>收货信息：</strong>{order.receiver || '—'} / {order.receiverPhone || '—'} / {order.deliveryAddress || '—'}</p>
        <p><strong>运输与税费：</strong>{order.shipping || '—'}；{order.freightPayer || '—'}；{order.tax}</p>
        <p><strong>付款方式：</strong>{order.payment || '—'}</p>
        <p><strong>备注：</strong>{order.remarks || '—'}</p>
        {attachments.length > 0 && <p><strong>技术附件：</strong>{attachments.map(row => row.name).join('、')}</p>}
      </section>
      {systemLocks.length > 0 && (
        <section className="supplier-system-lock mt-4 border-y border-slate-300 py-2 text-[10px] leading-5">
          <div className="flex items-center justify-between gap-3">
            <p className="font-bold">机器系统锁</p>
            <p className="text-slate-500">共 {systemLocks.length} 道</p>
          </div>
          <div className="mt-1 overflow-hidden border border-slate-300">
            <div className="grid grid-cols-[40px_minmax(0,1fr)_120px] bg-slate-100 font-semibold">
              <span className="border-r border-slate-300 px-2 py-1 text-center">序号</span>
              <span className="border-r border-slate-300 px-2 py-1">锁定时间（中国时间）</span>
              <span className="px-2 py-1 text-center">8 位数字密码</span>
            </div>
            {systemLocks.map((lock, index) => (
              <div key={index}
                className="grid grid-cols-[40px_minmax(0,1fr)_120px] border-t border-slate-300">
                <span className="border-r border-slate-300 px-2 py-1 text-center">{index + 1}</span>
                <span className="border-r border-slate-300 px-2 py-1">
                  {formatShanghaiDateTime(lock.lockTime)}
                </span>
                <span className="px-2 py-1 text-center font-mono tracking-[0.14em]">
                  {canViewSystemLockPassword ? lock.password || '—' : '********'}
                </span>
              </div>
            ))}
          </div>
        </section>
      )}
      <footer className="mt-8 grid grid-cols-2 gap-6 border-t border-slate-200 pt-5 text-[10px]">
        <span>委托方确认：________________</span>
        <span className="text-right">承制方确认：________________</span>
      </footer>
      <p className="mt-4 text-center text-[9px] text-slate-500">正式保存不代表已发送供应商；供应商确认以双方另行确认记录为准。</p>
    </article>
  );
}
