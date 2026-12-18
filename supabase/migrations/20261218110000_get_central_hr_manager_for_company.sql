CREATE OR REPLACE FUNCTION public.get_central_hr_manager_for_company(p_company_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT jsonb_build_object(
    'profile_id', p.id,
    'full_name', p.full_name,
    'role', p.role::text,
    'is_active', p.is_active,
    'employee_id', e.id,
    'default_company_id', p.default_company_id,
    'job_title', e.job_title,
    'employee_code', e.employee_code,
    'first_name', e.first_name,
    'last_name', e.last_name,
    'company_id', e.company_id,
    'department_id', e.department_id,
    'status', e.status,
    'employment_start_date', e.employment_start_date
  )
  FROM public.profiles p
  JOIN public.employees e ON e.id = p.employee_id
  JOIN public.companies c ON c.id = p_company_id AND c.is_active = true
  WHERE auth.uid() IS NOT NULL
    AND EXISTS (
      SELECT 1 FROM public.profiles caller
      WHERE caller.id = auth.uid()
        AND caller.is_active = true
        AND (
          caller.role::text = 'system_admin'
          OR caller.default_company_id = p_company_id
          OR EXISTS (
            SELECT 1 FROM public.user_company_access caller_access
            WHERE caller_access.profile_id = caller.id
              AND caller_access.company_id = p_company_id
          )
        )
    )
    AND p.is_active = true
    AND p.role::text = 'hr_manager'
    AND e.employee_code = 'ST68037'
    AND e.status = 'active'
    AND (
      p.default_company_id = p_company_id
      OR EXISTS (
        SELECT 1 FROM public.user_company_access manager_access
        WHERE manager_access.profile_id = p.id
          AND manager_access.company_id = p_company_id
      )
    )
  LIMIT 1;
$function$;

REVOKE ALL ON FUNCTION public.get_central_hr_manager_for_company(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_central_hr_manager_for_company(uuid) TO authenticated;
