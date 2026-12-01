-- Complete the warning approval route: explicit HR Manager assignment,
-- an actionable inbox, and database-enforced status/signature sequence.
-- Additive and non-destructive: no existing warning or approval records are deleted.

-- Only an active HR Manager assigned to the warning's company may receive a request.
CREATE OR REPLACE FUNCTION private.validate_warning_approval_assignment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_company_id uuid;
BEGIN
  SELECT w.company_id, w.status
    INTO v_company_id, STRICT
    FROM public.warning_cases w
   WHERE w.id = NEW.warning_id;

  IF NOT EXISTS (
    SELECT 1
      FROM public.profiles p
     WHERE p.id = NEW.approver_id
       AND p.is_active = true
       AND p.role::text = 'hr_manager'
       AND (
         p.default_company_id = v_company_id
         OR EXISTS (
           SELECT 1 FROM public.user_company_access uca
            WHERE uca.profile_id = p.id
              AND uca.company_id = v_company_id
         )
       )
  ) THEN
    RAISE EXCEPTION 'Selected approver must be an active HR Manager assigned to this company';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.warning_cases w
     WHERE w.id = NEW.warning_id
       AND w.status = 'pending_approval'
  ) THEN
    RAISE EXCEPTION 'Warning must be submitted for approval before an approval request is created';
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.validate_warning_approval_assignment() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS warning_approval_validate_assignment ON public.warning_approvals;
CREATE TRIGGER warning_approval_validate_assignment
BEFORE INSERT ON public.warning_approvals
FOR EACH ROW
EXECUTE FUNCTION private.validate_warning_approval_assignment();

-- A single active approval request per warning prevents duplicate inbox items.
CREATE UNIQUE INDEX IF NOT EXISTS warning_approvals_one_pending_per_warning_idx
  ON public.warning_approvals(warning_id)
  WHERE decision = 'pending';

-- Supervisors may submit the verbal warning they created; HR and System Admin
-- retain their existing ability to submit warnings.
DROP POLICY IF EXISTS approvals_hr_insert ON public.warning_approvals;
DROP POLICY IF EXISTS approvals_authorized_insert ON public.warning_approvals;
CREATE POLICY approvals_authorized_insert
ON public.warning_approvals
FOR INSERT TO authenticated
WITH CHECK (
  private.has_any_role(ARRAY['system_admin','hr_officer','supervisor']::public.app_role[])
  AND EXISTS (
    SELECT 1
      FROM public.warning_cases w
     WHERE w.id = warning_approvals.warning_id
       AND w.status = 'pending_approval'
       AND private.has_company_access(w.company_id)
  )
);

-- Keep the warning status synchronized with the decision in the approval inbox.
CREATE OR REPLACE FUNCTION private.sync_warning_status_from_approval()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_status public.warning_status;
BEGIN
  IF NEW.decision = 'pending' THEN
    v_status := 'pending_approval';
  ELSIF NEW.decision = 'approved' THEN
    v_status := 'approved';
  ELSIF NEW.decision = 'rejected' THEN
    v_status := 'rejected';
  ELSE
    RETURN NEW;
  END IF;

  UPDATE public.warning_cases
     SET status = v_status,
         updated_at = now(),
         updated_by = COALESCE(auth.uid(), NEW.approver_id)
   WHERE id = NEW.warning_id;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.sync_warning_status_from_approval() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS warning_approval_sync_case_status ON public.warning_approvals;
CREATE TRIGGER warning_approval_sync_case_status
AFTER INSERT OR UPDATE OF decision ON public.warning_approvals
FOR EACH ROW
EXECUTE FUNCTION private.sync_warning_status_from_approval();

-- Enforce that the issuer signs only after the assigned HR Manager has approved,
-- and only that same HR Manager may provide the subsequent HR acknowledgment.
DO $$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_get_functiondef('private.sign_warning(uuid,text,text,text)'::regprocedure);

  v_old := 'if v_warning.status not in (''draft'',''approved'') then';
  v_new := 'if v_warning.status <> ''approved'' then';
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Could not locate issuer status guard in private.sign_warning';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := 'elsif p_signature_step = ''hr_manager_ack'' then
    if v_role::text <> ''hr_manager'' then raise exception ''HR Manager role required''; end if;
    if not v_issuer then raise exception ''Issuer signature is required first''; end if;';
  v_new := 'elsif p_signature_step = ''hr_manager_ack'' then
    if v_role::text <> ''hr_manager'' then raise exception ''HR Manager role required''; end if;
    if not exists (
      select 1 from public.warning_approvals a
       where a.warning_id = p_warning_id
         and a.approver_id = v_uid
         and a.decision = ''approved''
    ) then
      raise exception ''Only the assigned HR Manager who approved this warning can sign the HR acknowledgment'';
    end if;
    if not v_issuer then raise exception ''Issuer signature is required first''; end if;';
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Could not locate HR Manager signature guard in private.sign_warning';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  EXECUTE v_definition;
END;
$$;
