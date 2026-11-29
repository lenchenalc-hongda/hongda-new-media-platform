import type { NextRequest } from 'next/server';
import { handleWosAssignmentRequest } from '@/lib/workshop-orders/production-assignment-handler';
import { resolveWosV1QaAppRuntime } from '@/lib/workshop-orders/production-app-contract';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

function resolveRuntime() {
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

export async function GET(req: NextRequest): Promise<Response> {
  const state = resolveRuntime();
  return handleWosAssignmentRequest(req, {
    adapter: 'qa-preview',
    readsEnabled: state.readsEnabled,
    writesEnabled: state.writesEnabled,
  });
}

export async function POST(req: NextRequest): Promise<Response> {
  const state = resolveRuntime();
  return handleWosAssignmentRequest(req, {
    adapter: 'qa-preview',
    readsEnabled: state.readsEnabled,
    writesEnabled: state.writesEnabled,
  });
}
