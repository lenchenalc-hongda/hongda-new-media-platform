export const OPERATOR_WORKSPACE_HOME = '/workshop-orders';

const UUID = '[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}';
const SUPPLIER_ORDER_PAGE = '/commercial-documents/production-orders';
const SUPPLIER_ORDER_API = '/api/commercial-documents/production-orders';
const SUPPLIER_SELECTION_API = new RegExp(
  `^/api/commercial-documents/suppliers(?:/${UUID}(?:/products)?)?$`,
  'i',
);

export function isWorkshopOperatorOnlyPath(pathname: string): boolean {
  const normalized = pathname.split('?')[0].split('#')[0];
  return normalized === OPERATOR_WORKSPACE_HOME
    || normalized.startsWith(`${OPERATOR_WORKSPACE_HOME}/`)
    || normalized === '/api/workshop-orders'
    || normalized.startsWith('/api/workshop-orders/')
    || normalized === SUPPLIER_ORDER_PAGE
    || normalized === SUPPLIER_ORDER_API
    || normalized.startsWith(`${SUPPLIER_ORDER_API}/`)
    || SUPPLIER_SELECTION_API.test(normalized);
}
