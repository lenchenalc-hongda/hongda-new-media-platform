import 'server-only';

import { resolveVerifiedSupabaseIdentity } from '@/lib/auth/supabase-identity';
import { createClient } from '@/lib/supabase/server';
import {
  resolveWosV1AppRuntime,
  resolveWosV1QaAppRuntime,
} from './production-app-contract';
import {
  handleWosBatchProductionRequest,
  type WosBatchProductionDataClient,
  type WosBatchProductionHandlerDependencies,
} from './batch-delivery-production-handler';

export { handleWosBatchProductionRequest };

export async function createWosBatchProductionDependencies():
Promise<WosBatchProductionHandlerDependencies> {
  const runtime = resolveWosV1AppRuntime({
    vercelEnv: process.env.VERCEL_ENV,
    supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL,
    authMode: process.env.AUTH_MODE,
    appEnabled: process.env.WOS_V1_APP_ENABLED,
    writesEnabled: process.env.WOS_V1_APP_WRITES_ENABLED,
  });
  const client = runtime.readsEnabled ? await createClient() : null;
  return {
    client: client as unknown as WosBatchProductionDataClient | null,
    resolveIdentity: async candidate =>
      resolveVerifiedSupabaseIdentity(
        candidate as unknown as NonNullable<Awaited<ReturnType<typeof createClient>>>,
      ),
  };
}

export async function createWosBatchProductionQaDependencies():
Promise<WosBatchProductionHandlerDependencies> {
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
  const client = runtime.readsEnabled ? await createClient() : null;
  return {
    client: client as unknown as WosBatchProductionDataClient | null,
    resolveIdentity: async candidate =>
      resolveVerifiedSupabaseIdentity(
        candidate as unknown as NonNullable<Awaited<ReturnType<typeof createClient>>>,
      ),
  };
}
