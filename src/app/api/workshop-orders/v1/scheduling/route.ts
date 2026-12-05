import type { NextRequest } from 'next/server';
import { resolveWosV1AppRuntime } from '@/lib/workshop-orders/production-app-contract';
import { handleWosSchedulingRequest } from '@/lib/workshop-orders/scheduling-handler';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

function config() {
  const runtime = resolveWosV1AppRuntime({
    vercelEnv: process.env.VERCEL_ENV,
    supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL,
    authMode: process.env.AUTH_MODE,
    appEnabled: process.env.WOS_V1_APP_ENABLED,
    writesEnabled: process.env.WOS_V1_APP_WRITES_ENABLED,
  });
  return {
    adapter: 'production' as const,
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
