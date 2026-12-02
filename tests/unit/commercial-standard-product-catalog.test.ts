import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  blankItem,
  initialDraft,
  isDraftShape,
  validateForPrint,
  type CommercialDocumentDraft,
} from '../../src/lib/commercial-documents/template';
import {
  INITIAL_SUPPLIER_PRODUCT_CHANGE_NOTE,
  initialProductChangeNote,
} from '../../src/lib/commercial-supplier-orders/validation';

const read = (path: string) => readFileSync(new URL('../../' + path, import.meta.url), 'utf8');
const migration = read('supabase/migrations/20261202210000_commercial_quote_standard_product_catalog.sql');
const management = read('src/components/commercial-documents/SupplierManagementWorkbench.tsx');
const productCreateApi = read('src/app/api/commercial-documents/suppliers/[id]/products/route.ts');
const selectorApi = read('src/app/api/commercial-documents/standard-products/route.ts');
const imageApi = read('src/app/api/commercial-documents/standard-products/image/route.ts');
const supplierDetailApi = read('src/app/api/commercial-documents/suppliers/[id]/route.ts');
const selector = read('src/components/commercial-documents/StandardProductSelector.tsx');
const editor = read('src/components/commercial-documents/DocumentWorkbench.tsx');
const preview = read('src/components/commercial-documents/DocumentPreview.tsx');
const library = read('src/components/commercial-documents/ConfirmedQuoteLibrary.tsx');
const template = read('src/lib/commercial-documents/template.ts');

assert(migration.includes("ALTER COLUMN unit SET DEFAULT ''"),
  'New supplier products must default to a blank unit');
assert(!migration.includes('UPDATE public.commercial_supplier_products SET unit'),
  'Existing supplier product units must not be backfilled or reset');
assert(migration.includes('sales_price_enabled'));
assert(migration.includes('standard_sales_price_cny_ten_thousandths'));
assert(migration.includes('standard_sales_price_usd_ten_thousandths'));
assert(migration.includes('standard_sales_price_eur_ten_thousandths'));
assert(migration.includes('commercial_supplier_product_sales_price_history'));
assert(migration.includes('commercial_supplier_product_addons'));
assert(migration.includes('DROP POLICY IF EXISTS commercial_supplier_price_history_read'));
assert(migration.includes("'commercial-supplier-addons:'"));
assert(migration.includes('ADDON_CYCLE_REJECTED'));
assert(migration.includes('SECURITY DEFINER'));
assert(migration.includes("SET search_path = ''"));
assert(migration.includes('commercial_supplier_catalog_search'));
assert(!selectorApi.includes('base_price'));
assert(!selectorApi.includes('price_history'));
assert(selectorApi.includes('commercial_supplier_catalog_search'));
assert(supplierDetailApi.includes("ctx.db.rpc('commercial_supplier_order_product_options'"),
  'Sales supplier-order context must use the restricted procurement RPC');
assert(supplierDetailApi.includes('priceHistory: canManage ? history.data ?? [] : []'),
  'Supplier purchase history API must remain management-only');
assert(imageApi.includes('SUPPLIER_FILE_BUCKET'));
assert(imageApi.includes('QUOTATION_IMAGE_BUCKET'));
assert(!imageApi.includes('return supplierReply({ ok: true, path: product.data.image_path'));

assert(management.includes("unit: ''"),
  'Product form must start with an empty unit');
assert(management.includes('INITIAL_SUPPLIER_PRODUCT_CHANGE_NOTE'),
  'New products must provide an initial price-change note');
assert(productCreateApi.includes('initialProductChangeNote(payload.changeNote)'),
  'The create API must supply a default note for initial fixed purchase prices');
assert(management.includes('disabled={!productForm.salesPriceEnabled}'),
  'Sales price inputs must be disabled until standard sales pricing is enabled');
assert(management.includes("setProducts(previous => editingProductId"),
  'Saving must update the visible product list from the successful transaction receipt');
assert(management.includes("setProductMessage('供应商产品及价格已保存')"),
  'Product save feedback must remain next to the form action');
assert(management.includes('产品分类（可自由填写）'));
assert(management.includes('标准销售'));
assert(management.includes('可选附加产品 / 收费项目'));
assert(!management.includes('if (!productForm.unit.trim()) validation.push'));
assert(selector.includes("'/api/commercial-documents/standard-products?q='"));
assert(selector.includes('selectedAddonIds'));
assert(editor.includes('sourceSalesPriceVersion'));
assert(editor.includes('sourcePriceAdjusted'));
assert(editor.includes('sourceAddons'));
assert(editor.includes('从标准产品库选择'));
assert(editor.includes('手动新增产品'));
assert(library.includes('复制为新报价'));
assert(editor.includes("params.get('copy')==='1'"));
assert(template.includes('sourceSupplierProductId?: string'));
assert(template.includes('sourceAddons?: DocumentItemAddonSnapshot[]'));
assert(preview.includes("item.unit.trim() ? ' ' + item.unit : ''"));
assert(preview.includes("item.unit.trim() ? ' / ' + item.unit : ''"));

assert.equal(initialProductChangeNote(''), INITIAL_SUPPLIER_PRODUCT_CHANGE_NOTE);
assert.equal(initialProductChangeNote('  actual note  '), 'actual note');

const quote: CommercialDocumentDraft = initialDraft('Sales QA');
quote.documentNo = 'HD-Q-CATALOG-001';
quote.buyerName = 'Catalog Buyer';
quote.currency = 'USD';
quote.sections = [{
  id: 'standard',
  title: '机器设备',
  items: [{
    ...blankItem('catalog-main'),
    name: 'Standard Machine',
    quantity: '2',
    unit: '',
    unitPrice: '35000',
    sourceSupplierId: '71000000-0000-4000-8000-000000000001',
    sourceSupplierProductId: '74000000-0000-4000-8000-000000000001',
    sourceSalesPriceVersion: 3,
    sourceSalesCurrency: 'USD',
    sourceStandardUnitPrice: '35000',
    sourcePriceAdjusted: false,
    sourceAddons: [{
      supplierProductId: '74000000-0000-4000-8000-000000000002',
      name: 'Installation',
      unit: '次',
      quantity: '2',
      unitPrice: '500',
      salesPriceVersion: 1,
      salesPriceCurrency: 'USD',
      quantityMode: 'LINKED',
      priceAdjusted: false,
    }],
  }],
}];
assert.equal(isDraftShape(quote), true);
assert.deepEqual(validateForPrint(quote), [],
  'A standard product with a blank unit must remain printable');
const restored = JSON.parse(JSON.stringify(quote)) as CommercialDocumentDraft;
assert.equal(restored.sections[0].items[0].sourceSupplierProductId,
  quote.sections[0].items[0].sourceSupplierProductId,
  'Price/provenance snapshot must survive JSON round-trip');

console.log('commercial-standard-product-catalog.test.ts: PASS');
