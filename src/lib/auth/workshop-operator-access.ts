export const OPERATOR_WORKSPACE_HOME = '/workshop-orders';

export function isWorkshopOperatorOnlyPath(pathname: string): boolean {
  const normalized = pathname.split('?')[0].split('#')[0];
  return normalized === OPERATOR_WORKSPACE_HOME
    || normalized.startsWith(`${OPERATOR_WORKSPACE_HOME}/`)
    || normalized === '/api/workshop-orders'
    || normalized.startsWith('/api/workshop-orders/');
}
