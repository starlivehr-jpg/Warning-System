-- Add the dedicated HR Leader role. Keep the enum change isolated so PostgreSQL
-- commits the new enum value before policies/functions begin using it.
ALTER TYPE public.app_role ADD VALUE IF NOT EXISTS 'hr_leader';

COMMENT ON TYPE public.app_role IS
'Application roles including the dedicated hr_leader role for HR leadership warning issuance.';
