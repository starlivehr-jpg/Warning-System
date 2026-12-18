CREATE OR REPLACE FUNCTION private.guard_central_hr_manager_signature()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF NEW.signature_step = 'hr_manager_ack' AND NOT EXISTS (
    SELECT 1
    FROM public.profiles p
    JOIN public.employees e ON e.id = p.employee_id
    WHERE p.id = NEW.signer_id
      AND p.is_active = true
      AND p.role::text = 'hr_manager'
      AND e.employee_code = 'ST68037'
      AND e.status = 'active'
  ) THEN
    RAISE EXCEPTION 'Only the central HR Manager account ST68037 may sign as HR Manager';
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS central_hr_manager_signature_guard ON public.warning_signatures;
CREATE TRIGGER central_hr_manager_signature_guard
BEFORE INSERT ON public.warning_signatures
FOR EACH ROW
EXECUTE FUNCTION private.guard_central_hr_manager_signature();
