import type { NextRequest } from 'next/server';
import { resolveWosV1QaAppRuntime } from '@/lib/workshop-orders/production-app-contract';
import { handleWosSchedulingRequest } from '@/lib/workshop-orders/scheduling-handler';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

function config() {
  const runtime = resolveWosV1QaAppRuntime({
    vercelEnv: process.env.VERCEL_ENV,
    supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL,
    authMode: process.env.AUTH_MODE,
    qaEnabled: process.env.WOS_V1_QA_APP_ENABLED,
    qaWritesEnabled: process.env.WOS_V1_QA_APP_WRITES_ENABLED,
    qaUatM2Enabled: process.env.WOS_V1_QA_UAT_M2_ENABLED,
    qaUatM2WritesEnabled: process.env.WOS_V1_QA_UAT_M2_WRITES_ENABLED,
    qaUatAuthorizationId: process.env.WOS_V1_QA_UAT_AUTHORIZATION_ID,
  });
  return {
    adapter: 'qa-preview' as const,
    readsEnabled: runtime.readsEnabled,
    writesEnabled: runtime.writesEnabled,
  };
}

export async function GET(request: NextRequest): Promise<Response> {
  return handleWosSchedulingRequest(request, config());
}

export async function POST(request: NextRequest): Promise<Response> {
  return handleWosSchedulingRequest(request, config());
}
