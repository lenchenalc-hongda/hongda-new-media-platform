import type { NextRequest } from 'next/server';
import { handleWosAssignmentRequest } from '@/lib/workshop-orders/production-assignment-handler';
import { resolveWosV1AppRuntime } from '@/lib/workshop-orders/production-app-contract';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

export async function GET(req: NextRequest): Promise<Response> {
  const runtime = resolveWosV1AppRuntime({
    vercelEnv: process.env.VERCEL_ENV,
    supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL,
    authMode: process.env.AUTH_MODE,
    appEnabled: process.env.WOS_V1_APP_ENABLED,
    writesEnabled: process.env.WOS_V1_APP_WRITES_ENABLED,
  });
  return handleWosAssignmentRequest(req, {
    adapter: 'production',
    readsEnabled: runtime.readsEnabled,
    writesEnabled: runtime.writesEnabled,
  });
}

export async function POST(req: NextRequest): Promise<Response> {
  const runtime = resolveWosV1AppRuntime({
    vercelEnv: process.env.VERCEL_ENV,
    supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL,
    authMode: process.env.AUTH_MODE,
    appEnabled: process.env.WOS_V1_APP_ENABLED,
    writesEnabled: process.env.WOS_V1_APP_WRITES_ENABLED,
  });
  return handleWosAssignmentRequest(req, {
    adapter: 'production',
    readsEnabled: runtime.readsEnabled,
    writesEnabled: runtime.writesEnabled,
  });
}
