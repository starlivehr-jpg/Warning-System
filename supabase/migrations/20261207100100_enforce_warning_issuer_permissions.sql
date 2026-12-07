-- HR warning issuer permissions and supervisor scope.
-- Additive and non-destructive: no existing employee, warning, approval or signature
-- records are deleted or rewritten.

CREATE OR REPLACE FUNCTION private.is_supervisor_for_employee(
  p_employee_id uuid,
  p_company_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM public.profiles supervisor_profile
      JOIN public.employees supervisor_employee
        ON supervisor_employee.id = supervisor_profile.employee_id
      JOIN public.employees target_employee
        ON target_employee.id = p_employee_id
     WHERE supervisor_profile.id = (SELECT auth.uid())
       AND supervisor_profile.is_active = true
       AND supervisor_profile.role::text = 'supervisor'
       AND supervisor_employee.company_id = p_company_id
       AND target_employee.company_id = p_company_id
       AND supervisor_employee.department_id IS NOT NULL
       AND target_employee.department_id = supervisor_employee.department_id
  );
$$;

REVOKE ALL ON FUNCTION private.is_supervisor_for_employee(uuid,uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.is_supervisor_for_employee(uuid,uuid) TO authenticated;

-- Enforce supervisor issue limits even when requests bypass the browser UI.
CREATE OR REPLACE FUNCTION private.enforce_warning_issuer_scope()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_role text;
BEGIN
  SELECT p.role::text
    INTO v_role
    FROM public.profiles p
   WHERE p.id = (SELECT auth.uid())
     AND p.is_active = true;

  IF v_role = 'supervisor' THEN
    IF NEW.created_by IS DISTINCT FROM (SELECT auth.uid()) THEN
      RAISE EXCEPTION 'Supervisors may create only their own warning records';
    END IF;

    IF NEW.warning_level <> 'verbal' THEN
      RAISE EXCEPTION 'Supervisors may issue verbal warnings only';
    END IF;

    IF NOT private.is_supervisor_for_employee(NEW.employee_id, NEW.company_id) THEN
      RAISE EXCEPTION 'Supervisors may issue warnings only to employees in their assigned department';
    END IF;

    -- Serialize incidents for this employee to prevent duplicate verbal records
    -- for the same matter being created concurrently.
    PERFORM 1
      FROM public.employees e
     WHERE e.id = NEW.employee_id
     FOR UPDATE;

    IF EXISTS (
      SELECT 1
        FROM public.warning_cases existing
       WHERE existing.id IS DISTINCT FROM NEW.id
         AND existing.employee_id = NEW.employee_id
         AND existing.company_id = NEW.company_id
         AND existing.incident_date = NEW.incident_date
         AND lower(trim(coalesce(existing.category, ''))) = lower(trim(coalesce(NEW.category, '')))
         AND regexp_replace(lower(trim(coalesce(existing.incident_description, ''))), '\s+', ' ', 'g')
             = regexp_replace(lower(trim(coalesce(NEW.incident_description, ''))), '\s+', ' ', 'g')
         AND existing.status <> 'cancelled'
    ) THEN
      RAISE EXCEPTION 'A verbal warning for this employee and incident has already been recorded';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.enforce_warning_issuer_scope() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS warning_issuer_scope_guard ON public.warning_cases;
CREATE TRIGGER warning_issuer_scope_guard
BEFORE INSERT OR UPDATE OF employee_id, company_id, incident_date, category, incident_description, warning_level, created_by
ON public.warning_cases
FOR EACH ROW
EXECUTE FUNCTION private.enforce_warning_issuer_scope();

-- Profiles: HR leadership must be able to resolve HR Manager approvers and signer names.
DROP POLICY IF EXISTS profiles_select_authorized ON public.profiles;
CREATE POLICY profiles_select_authorized ON public.profiles
FOR SELECT TO authenticated
USING (
  id = (SELECT auth.uid())
  OR (SELECT private.has_any_role(ARRAY[
    'system_admin','hr_officer','hr_leader','hr_manager'
  ]::public.app_role[]))
);

-- Employees: supervisors see only employees in their own assigned department.
DROP POLICY IF EXISTS employees_select_authorized ON public.employees;
CREATE POLICY employees_select_authorized ON public.employees
FOR SELECT TO authenticated
USING (
  private.has_company_access(company_id)
  AND (
    (SELECT private.has_any_role(ARRAY[
      'system_admin','hr_officer','hr_leader','hr_manager','approver','viewer','executive'
    ]::public.app_role[]))
    OR private.is_supervisor_for_employee(id, company_id)
    OR EXISTS (
      SELECT 1 FROM public.profiles p
       WHERE p.id = (SELECT auth.uid())
         AND p.is_active = true
         AND p.role::text = 'employee'
         AND p.employee_id = employees.id
    )
  )
);

-- Warning register: HR Officer, HR Leader and HR Manager may issue every level.
-- Supervisors may create verbal warnings for employees in their own department only.
DROP POLICY IF EXISTS warnings_read_authorized ON public.warning_cases;
CREATE POLICY warnings_read_authorized ON public.warning_cases
FOR SELECT TO authenticated
USING (
  private.has_company_access(company_id)
  AND (
    (SELECT private.has_any_role(ARRAY[
      'system_admin','hr_officer','hr_leader','hr_manager','approver','viewer','executive'
    ]::public.app_role[]))
    OR private.is_supervisor_for_employee(employee_id, company_id)
    OR EXISTS (
      SELECT 1 FROM public.profiles p
       WHERE p.id = (SELECT auth.uid())
         AND p.is_active = true
         AND p.role::text = 'employee'
         AND p.employee_id = warning_cases.employee_id
    )
  )
);

DROP POLICY IF EXISTS warnings_authorized_insert ON public.warning_cases;
DROP POLICY IF EXISTS warnings_hr_insert ON public.warning_cases;
CREATE POLICY warnings_authorized_insert ON public.warning_cases
FOR INSERT TO authenticated
WITH CHECK (
  created_by = (SELECT auth.uid())
  AND private.has_company_access(company_id)
  AND EXISTS (
    SELECT 1 FROM public.employees e
     WHERE e.id = warning_cases.employee_id
       AND e.company_id = warning_cases.company_id
  )
  AND (
    (SELECT private.has_any_role(ARRAY[
      'system_admin','hr_officer','hr_leader','hr_manager'
    ]::public.app_role[]))
    OR (
      (SELECT p.role::text FROM public.profiles p
        WHERE p.id = (SELECT auth.uid()) AND p.is_active = true) = 'supervisor'
      AND warning_level = 'verbal'
      AND private.is_supervisor_for_employee(employee_id, company_id)
    )
  )
);

DROP POLICY IF EXISTS warnings_hr_update ON public.warning_cases;
CREATE POLICY warnings_hr_update ON public.warning_cases
FOR UPDATE TO authenticated
USING (
  private.has_company_access(company_id)
  AND (SELECT private.has_any_role(ARRAY[
    'system_admin','hr_officer','hr_leader','hr_manager'
  ]::public.app_role[]))
)
WITH CHECK (
  private.has_company_access(company_id)
  AND (SELECT private.has_any_role(ARRAY[
    'system_admin','hr_officer','hr_leader','hr_manager'
  ]::public.app_role[]))
);

-- HR Leaders/Managers can route a new warning to an active HR Manager for approval.
DROP POLICY IF EXISTS approvals_hr_insert ON public.warning_approvals;
DROP POLICY IF EXISTS approvals_authorized_insert ON public.warning_approvals;
CREATE POLICY approvals_authorized_insert ON public.warning_approvals
FOR INSERT TO authenticated
WITH CHECK (
  (SELECT private.has_any_role(ARRAY[
    'system_admin','hr_officer','hr_leader','hr_manager','supervisor'
  ]::public.app_role[]))
  AND EXISTS (
    SELECT 1 FROM public.warning_cases w
     WHERE w.id = warning_approvals.warning_id
       AND w.status = 'pending_approval'
       AND private.has_company_access(w.company_id)
  )
);

DROP POLICY IF EXISTS approvals_select_authorized ON public.warning_approvals;
CREATE POLICY approvals_select_authorized ON public.warning_approvals
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.warning_cases w
     WHERE w.id = warning_approvals.warning_id
       AND private.has_company_access(w.company_id)
  )
  AND (
    approver_id = (SELECT auth.uid())
    OR (SELECT private.has_any_role(ARRAY[
      'system_admin','hr_officer','hr_leader','hr_manager'
    ]::public.app_role[]))
  )
);

-- Evidence metadata and private Storage access follow the same issuer permissions.
DROP POLICY IF EXISTS attachments_select_authorized ON public.warning_attachments;
CREATE POLICY attachments_select_authorized ON public.warning_attachments
FOR SELECT TO authenticated
USING (
  private.has_company_access(company_id)
  AND (
    (SELECT private.has_any_role(ARRAY[
      'system_admin','hr_officer','hr_leader','hr_manager'
    ]::public.app_role[]))
    OR EXISTS (
      SELECT 1 FROM public.warning_approvals a
       WHERE a.warning_id = warning_attachments.warning_id
         AND a.approver_id = (SELECT auth.uid())
    )
    OR EXISTS (
      SELECT 1 FROM public.warning_cases w
       WHERE w.id = warning_attachments.warning_id
         AND w.created_by = (SELECT auth.uid())
    )
  )
);

DROP POLICY IF EXISTS attachments_hr_insert ON public.warning_attachments;
CREATE POLICY attachments_hr_insert ON public.warning_attachments
FOR INSERT TO authenticated
WITH CHECK (
  private.has_company_access(company_id)
  AND uploaded_by = (SELECT auth.uid())
  AND EXISTS (
    SELECT 1 FROM public.warning_cases w
     WHERE w.id = warning_attachments.warning_id
       AND w.company_id = warning_attachments.company_id
       AND (
         (SELECT private.has_any_role(ARRAY[
           'system_admin','hr_officer','hr_leader','hr_manager'
         ]::public.app_role[]))
         OR (
           w.created_by = (SELECT auth.uid())
           AND w.warning_level = 'verbal'
           AND private.is_supervisor_for_employee(w.employee_id, w.company_id)
         )
       )
  )
);

DROP POLICY IF EXISTS warning_evidence_read ON storage.objects;
CREATE POLICY warning_evidence_read ON storage.objects
FOR SELECT TO authenticated
USING (
  bucket_id = 'warning-evidence'
  AND EXISTS (
    SELECT 1
      FROM public.warning_attachments wa
      JOIN public.warning_cases w ON w.id = wa.warning_id
     WHERE wa.storage_path = objects.name
       AND wa.company_id = w.company_id
       AND private.has_company_access(w.company_id)
       AND (
         (SELECT private.has_any_role(ARRAY[
           'system_admin','hr_officer','hr_leader','hr_manager'
         ]::public.app_role[]))
         OR EXISTS (
           SELECT 1 FROM public.warning_approvals a
            WHERE a.warning_id = w.id
              AND a.approver_id = (SELECT auth.uid())
         )
         OR w.created_by = (SELECT auth.uid())
       )
  )
);

DROP POLICY IF EXISTS warning_evidence_upload ON storage.objects;
CREATE POLICY warning_evidence_upload ON storage.objects
FOR INSERT TO authenticated
WITH CHECK (
  bucket_id = 'warning-evidence'
  AND EXISTS (
    SELECT 1 FROM public.warning_cases w
     WHERE w.id::text = split_part(objects.name, '/', 1)
       AND private.has_company_access(w.company_id)
       AND (
         (SELECT private.has_any_role(ARRAY[
           'system_admin','hr_officer','hr_leader','hr_manager'
         ]::public.app_role[]))
         OR (
           w.created_by = (SELECT auth.uid())
           AND w.warning_level = 'verbal'
           AND private.is_supervisor_for_employee(w.employee_id, w.company_id)
         )
       )
  )
);

-- Add HR Leader to the signature read scope without widening employee visibility.
CREATE OR REPLACE FUNCTION private.can_read_warning_signature(p_warning_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM public.warning_cases w
      JOIN public.profiles p
        ON p.id = (SELECT auth.uid())
       AND p.is_active = true
     WHERE w.id = p_warning_id
       AND private.has_company_access(w.company_id)
       AND (
         p.role::text = ANY (ARRAY[
           'system_admin','hr_officer','hr_leader','hr_manager','approver','viewer',
           'executive'
         ])
         OR (p.role::text = 'supervisor' AND private.is_supervisor_for_employee(w.employee_id, w.company_id))
         OR (p.role::text = 'employee' AND p.employee_id = w.employee_id)
       )
  );
$$;

REVOKE ALL ON FUNCTION private.can_read_warning_signature(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.can_read_warning_signature(uuid) TO authenticated;

-- HR Manager and HR Leader may sign as the issuer after the assigned approval.
DO $$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_get_functiondef('private.sign_warning(uuid,text,text,text)'::regprocedure);
  v_old := 'if v_role::text not in (''supervisor'',''hr_officer'') then
      raise exception ''Only supervisor or HR officer can sign as issuer'';
    end if;';
  v_new := 'if v_role::text not in (''supervisor'',''hr_officer'',''hr_leader'',''hr_manager'',''system_admin'') then
      raise exception ''This role cannot sign as warning issuer'';
    end if;';
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Could not locate issuer-role guard in private.sign_warning';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;
END;
$$;
