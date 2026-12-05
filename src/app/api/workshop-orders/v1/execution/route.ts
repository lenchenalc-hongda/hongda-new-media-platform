import 'server-only';

import {
  handleWosBatchProductionRequest,
} from '@/lib/workshop-orders/batch-delivery-production-server';
import {
  createWosBatchProductionDependencies,
} from '@/lib/workshop-orders/batch-delivery-production-server';
import {
  resolveWosV1AppRuntime,
} from '@/lib/workshop-orders/production-app-contract';

export const dynamic = 'force-dynamic';

export async function GET(request: Request): Promise<Response> {
  const runtime = resolveWosV1AppRuntime({
    vercelEnv: process.env.VERCEL_ENV,
    supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL,
    authMode: process.env.AUTH_MODE,
    appEnabled: process.env.WOS_V1_APP_ENABLED,
    writesEnabled: process.env.WOS_V1_APP_WRITES_ENABLED,
  });
  return handleWosBatchProductionRequest(
    request,
    {
      adapter: 'production',
      readsEnabled: runtime.readsEnabled,
      writesEnabled: runtime.writesEnabled,
    },
    await createWosBatchProductionDependencies(),
  );
}

export async function POST(request: Request): Promise<Response> {
  const runtime = resolveWosV1AppRuntime({
    vercelEnv: process.env.VERCEL_ENV,
    supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL,
    authMode: process.env.AUTH_MODE,
    appEnabled: process.env.WOS_V1_APP_ENABLED,
    writesEnabled: process.env.WOS_V1_APP_WRITES_ENABLED,
  });
  return handleWosBatchProductionRequest(
    request,
    {
      adapter: 'production',
      readsEnabled: runtime.readsEnabled,
      writesEnabled: runtime.writesEnabled,
    },
    await createWosBatchProductionDependencies(),
  );
}
