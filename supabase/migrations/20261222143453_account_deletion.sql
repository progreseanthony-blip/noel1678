-- Supabase Auth's irreversible soft deletion removes credentials, identities
-- and sessions while preserving the foreign keys of company work records.
-- This migration creates safeguards only. No existing account is modified.
ALTER TABLE public.profiles ADD COLUMN deleted_at timestamptz;

-- Only the Auth lifecycle trigger can set deleted_at. In particular, an old
-- access token cannot use the existing own_contact policy to restore a profile.
CREATE POLICY hide_erased_profiles ON public.profiles AS RESTRICTIVE
  FOR ALL TO authenticated USING (deleted_at IS NULL) WITH CHECK (deleted_at IS NULL);

CREATE FUNCTION app_private.account_exists() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (
    SELECT 1 FROM auth.users WHERE id = auth.uid() AND deleted_at IS NULL
  )
$$;
REVOKE ALL ON FUNCTION app_private.account_exists() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION app_private.account_exists() TO authenticated;
CREATE POLICY require_existing_account ON storage.objects AS RESTRICTIVE
  FOR ALL TO authenticated USING ((SELECT app_private.account_exists()))
  WITH CHECK ((SELECT app_private.account_exists()));

CREATE FUNCTION app_private.erase_deleted_profile() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  pii CONSTANT text[] := ARRAY['name','email','phone','avatar_url','worker_id'];
BEGIN
  -- protect_profile serializes changes to the admin set. Its exception rolls
  -- back the entire Auth deletion if this is the final active administrator.
  UPDATE public.profiles
    SET name = 'Deleted user', email = NULL, phone = NULL, avatar_url = NULL,
        worker_id = NULL, access_status = 'disabled', role = 'Employee',
        deleted_at = NEW.deleted_at, updated_at = NEW.deleted_at
    WHERE id = NEW.id;
  -- Includes the final snapshot written by the access_audit trigger above.
  UPDATE public.access_audit
     SET old_data = old_data - pii, new_data = new_data - pii
   WHERE entity = 'profiles'
     AND (old_data->>'id' = NEW.id::text OR new_data->>'id' = NEW.id::text);
  RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION app_private.erase_deleted_profile() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER erase_deleted_profile
  AFTER UPDATE OF deleted_at ON auth.users FOR EACH ROW
  WHEN (OLD.deleted_at IS NULL AND NEW.deleted_at IS NOT NULL)
  EXECUTE FUNCTION app_private.erase_deleted_profile();

-- Keep the check service-only. The DB trigger remains authoritative if
-- another administrator is demoted between this check and Auth deletion.
CREATE FUNCTION public.account_deletion_check(target_id uuid) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE
    WHEN NOT EXISTS (SELECT 1 FROM pg_catalog.pg_trigger
      WHERE tgrelid = 'auth.users'::regclass AND tgname = 'erase_deleted_profile'
        AND tgenabled IN ('O', 'A')) THEN 'unavailable'
    WHEN NOT EXISTS (SELECT 1 FROM auth.users WHERE id = target_id AND deleted_at IS NULL)
      THEN 'unavailable'
    WHEN EXISTS (SELECT 1 FROM public.profiles WHERE id = target_id
      AND role = 'Admin' AND access_status = 'active')
      AND NOT EXISTS (SELECT 1 FROM public.profiles WHERE id <> target_id
      AND role = 'Admin' AND access_status = 'active') THEN 'last_admin'
    ELSE 'ready' END
$$;
REVOKE ALL ON FUNCTION public.account_deletion_check(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.account_deletion_check(uuid) TO service_role;
