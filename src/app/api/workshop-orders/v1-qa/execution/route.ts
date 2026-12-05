import 'server-only';

import {
  createWosBatchProductionQaDependencies,
  handleWosBatchProductionRequest,
} from '@/lib/workshop-orders/batch-delivery-production-server';
import {
  resolveWosV1QaAppRuntime,
} from '@/lib/workshop-orders/production-app-contract';

export const dynamic = 'force-dynamic';

function config() {
  return resolveWosV1QaAppRuntime({
    vercelEnv: process.env.VERCEL_ENV,
    supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL,
    authMode: process.env.AUTH_MODE,
    qaEnabled: process.env.WOS_V1_QA_APP_ENABLED,
    qaWritesEnabled: process.env.WOS_V1_QA_APP_WRITES_ENABLED,
    qaUatM2Enabled: process.env.WOS_V1_QA_UAT_M2_ENABLED,
    qaUatM2WritesEnabled: process.env.WOS_V1_QA_UAT_M2_WRITES_ENABLED,
    qaUatAuthorizationId: process.env.WOS_V1_QA_UAT_AUTHORIZATION_ID,
  });
}

export async function GET(request: Request): Promise<Response> {
  const runtime = config();
  return handleWosBatchProductionRequest(
    request,
    {
      adapter: 'qa-preview',
      readsEnabled: runtime.readsEnabled,
      writesEnabled: runtime.writesEnabled,
    },
    await createWosBatchProductionQaDependencies(),
  );
}

export async function POST(request: Request): Promise<Response> {
  const runtime = config();
  return handleWosBatchProductionRequest(
    request,
    {
      adapter: 'qa-preview',
      readsEnabled: runtime.readsEnabled,
      writesEnabled: runtime.writesEnabled,
    },
    await createWosBatchProductionQaDependencies(),
  );
}
