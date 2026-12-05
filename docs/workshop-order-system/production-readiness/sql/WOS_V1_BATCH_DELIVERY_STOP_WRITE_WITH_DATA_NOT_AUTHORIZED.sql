-- Emergency stop-write plan only.
-- NOT AUTHORIZED and NOT EXECUTED by PR #324.
-- Covers the public RPC surface after all six:
--   20261205160000_wos_v1_batch_delivery_production.sql
--   20261205170000_wos_v1_batch_delivery_corrective.sql
--   20261205180000_wos_v1_batch_delivery_corrective_r2.sql
--   20261205190000_wos_v1_batch_delivery_corrective_r3.sql
--   20261205200000_wos_v1_batch_delivery_finish_workers.sql
--   20261205210000_wos_v1_batch_delivery_finish_replay.sql
-- This revokes mutating task RPC execution while preserving all stored facts
-- and all read RPCs. Run only under a separately approved incident procedure.

BEGIN;

REVOKE EXECUTE ON FUNCTION public.wos_v1_task_create(
  uuid, uuid, uuid, integer, uuid[], timestamptz, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_material_receive(
  uuid, uuid, text, text, numeric, timestamptz, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_material_allocate(
  uuid, uuid, uuid, numeric, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_material_event(
  uuid, uuid, text, numeric, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_material_ready(
  uuid, uuid, boolean, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_schedule_preview(
  uuid, uuid, uuid, integer, timestamptz, uuid, uuid[], text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_schedule_publish(
  uuid, uuid, uuid, uuid, integer, timestamptz, uuid, uuid[], text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_release(
  uuid, uuid, uuid, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_start(
  uuid, uuid, uuid, timestamptz, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_pause(
  uuid, uuid, uuid, timestamptz, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_resume(
  uuid, uuid, uuid, timestamptz, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_report(
  uuid, uuid, uuid, text, integer, integer, uuid, uuid, text, text, timestamptz
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_finish(
  uuid, uuid, uuid, text, text, timestamptz
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_goods_allocate(
  uuid, uuid, uuid, integer, text, timestamptz
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_ship(
  uuid, uuid, jsonb, timestamptz, uuid, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_shipment_correct(
  uuid, uuid, integer, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_insertion_prepare(
  uuid, uuid, uuid, uuid, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_insertion_start(
  uuid, uuid, timestamptz
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_insertion_cancel(
  uuid, uuid, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_close_order(
  uuid, uuid, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_split(
  uuid, uuid, jsonb, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_task_merge(
  uuid, uuid[], text
) FROM authenticated;

COMMIT;
