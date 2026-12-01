-- Break the warning_cases <-> warning_signatures RLS policy cycle.
-- Preserve the same read scope as warnings_read_authorized without evaluating
-- warning_cases RLS recursively from the warning_signatures policy.

create or replace function private.can_read_warning_signature(p_warning_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.warning_cases w
    join public.profiles p
      on p.id = (select auth.uid())
     and p.is_active = true
    where w.id = p_warning_id
      and private.has_company_access(w.company_id)
      and (
        p.role::text = any (array[
          'system_admin','hr_officer','approver','viewer',
          'supervisor','hr_manager','executive'
        ])
        or (p.role::text = 'employee' and p.employee_id = w.employee_id)
      )
  );
$$;

revoke all on function private.can_read_warning_signature(uuid) from public;
grant execute on function private.can_read_warning_signature(uuid) to authenticated;

drop policy if exists warning_signatures_read_authorized on public.warning_signatures;
create policy warning_signatures_read_authorized
on public.warning_signatures
for select
to authenticated
using (private.can_read_warning_signature(warning_id));
