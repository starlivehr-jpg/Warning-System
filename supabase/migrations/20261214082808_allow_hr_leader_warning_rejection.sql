-- Allow HR Leader to decide warning approvals, but never delete them.
-- System Admin remains the only role allowed to permanently delete warning documents.
DROP POLICY IF EXISTS approvals_assigned_update ON public.warning_approvals;
CREATE POLICY approvals_assigned_update ON public.warning_approvals
FOR UPDATE TO authenticated
USING (
  (
    approver_id = (SELECT auth.uid())
    OR (SELECT private.has_any_role(ARRAY['system_admin','hr_leader']::public.app_role[]))
  )
  AND EXISTS (
    SELECT 1 FROM public.warning_cases w
    WHERE w.id = warning_approvals.warning_id
      AND private.has_company_access(w.company_id)
  )
)
WITH CHECK (
  (
    approver_id = (SELECT auth.uid())
    OR (SELECT private.has_any_role(ARRAY['system_admin','hr_leader']::public.app_role[]))
  )
  AND EXISTS (
    SELECT 1 FROM public.warning_cases w
    WHERE w.id = warning_approvals.warning_id
      AND private.has_company_access(w.company_id)
  )
);
