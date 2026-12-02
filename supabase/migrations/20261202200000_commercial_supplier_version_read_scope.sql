-- Restrict immutable supplier-order version snapshots to the order owner
-- or an active Admin/Manager in the same organization.
drop policy if exists supplier_order_versions_read
  on public.commercial_supplier_order_versions;

create policy supplier_order_versions_read
  on public.commercial_supplier_order_versions
  for select
  to authenticated
  using (
    exists (
      select 1
      from public.commercial_supplier_orders o
      join public.profiles p
        on p.org_id = o.org_id
      where o.id = commercial_supplier_order_versions.order_id
        and o.org_id = commercial_supplier_order_versions.org_id
        and p.user_id = (select auth.uid())
        and p.is_active
        and (
          p.id = o.owner_profile_id
          or p.role in ('admin', 'manager')
        )
    )
  );
