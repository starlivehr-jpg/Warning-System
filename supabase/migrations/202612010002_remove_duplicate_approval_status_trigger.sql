-- Remove the duplicate status-sync trigger; the original
-- warning_approval_status_sync trigger already invokes this function.
DROP TRIGGER IF EXISTS warning_approval_sync_case_status ON public.warning_approvals;
