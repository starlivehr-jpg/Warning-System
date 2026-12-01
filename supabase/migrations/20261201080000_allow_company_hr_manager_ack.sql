-- Allow any active HR Manager assigned to the warning's company to sign the HR acknowledgment.
-- Approval decision remains a separate workflow step; signing is not restricted to the account
-- that clicked Approve. Company scope and authenticated identity remain enforced.
-- Additive, non-destructive: no warning, approval, or signature records are modified.

DO $$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_get_functiondef('private.sign_warning(uuid,text,text,text)'::regprocedure);

  v_old := 'if not exists (
      select 1 from public.warning_approvals a
       where a.warning_id = p_warning_id
         and a.approver_id = v_uid
         and a.decision = ''approved''
    ) then
      raise exception ''Only the assigned HR Manager who approved this warning can sign the HR acknowledgment'';
    end if;';
  v_new := 'if not exists (
      select 1
        from public.profiles p
       where p.id = v_uid
         and p.is_active = true
         and p.role::text = ''hr_manager''
         and (
           p.default_company_id = v_warning.company_id
           or exists (
             select 1
               from public.user_company_access uca
              where uca.profile_id = p.id
                and uca.company_id = v_warning.company_id
           )
         )
    ) then
      raise exception ''HR Manager does not have access to this warning company'';
    end if;';

  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Could not locate the existing assigned-HR-Manager signature guard';
  END IF;

  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;
END;
$$;

COMMENT ON FUNCTION private.sign_warning(uuid,text,text,text) IS
'Signs a warning after authenticating the signer and validating role/company scope. Any active HR Manager assigned to the warning company may provide HR acknowledgment after issuer signature.';
