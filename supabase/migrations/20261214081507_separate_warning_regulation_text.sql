ALTER TABLE public.warning_cases ADD COLUMN IF NOT EXISTS regulation_text text;

DO $$
DECLARE
  marker text := E'\n\n[ข้อบังคับที่เกี่ยวข้อง]\n';
BEGIN
  -- Preserve signed documents: the existing immutability trigger protects them.
  -- Backfill only unsigned records, moving the legacy appended text into its own field.
  UPDATE public.warning_cases AS w
  SET regulation_text = substring(w.incident_description FROM position(marker IN w.incident_description) + char_length(marker)),
      incident_description = substring(w.incident_description FROM 1 FOR position(marker IN w.incident_description) - 1)
  WHERE position(marker IN w.incident_description) > 0
    AND (w.regulation_text IS NULL OR btrim(w.regulation_text) = '')
    AND NOT EXISTS (
      SELECT 1 FROM public.warning_signatures AS s WHERE s.warning_id = w.id
    );
END $$;