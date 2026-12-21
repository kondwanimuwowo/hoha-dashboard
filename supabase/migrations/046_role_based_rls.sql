-- Enforce the application roles in Postgres instead of relying on route guards.
-- Read-Only users retain personal preferences and notification read state.

BEGIN;

-- The profile lookup runs as its owner to avoid recursive user_profiles RLS checks.
-- Inactive profiles and unknown role values receive no application access.
CREATE OR REPLACE FUNCTION public.hoha_current_user_role()
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT up.role
  FROM public.user_profiles AS up
  WHERE up.id = (SELECT auth.uid())
    AND up.is_active = true
$$;

CREATE OR REPLACE FUNCTION public.hoha_can_read()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT COALESCE(
    public.hoha_current_user_role() = ANY (
      ARRAY['Admin', 'Program Manager', 'Data Entry', 'Read-Only']::text[]
    ),
    false
  )
$$;

CREATE OR REPLACE FUNCTION public.hoha_can_edit()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT COALESCE(
    public.hoha_current_user_role() = ANY (
      ARRAY['Admin', 'Program Manager', 'Data Entry']::text[]
    ),
    false
  )
$$;

CREATE OR REPLACE FUNCTION public.hoha_is_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT COALESCE(public.hoha_current_user_role() = 'Admin', false)
$$;

REVOKE ALL ON FUNCTION public.hoha_current_user_role() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.hoha_can_read() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.hoha_can_edit() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.hoha_is_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.hoha_current_user_role() TO authenticated;
GRANT EXECUTE ON FUNCTION public.hoha_can_read() TO authenticated;
GRANT EXECUTE ON FUNCTION public.hoha_can_edit() TO authenticated;
GRANT EXECUTE ON FUNCTION public.hoha_is_admin() TO authenticated;

-- Remove every old policy on application tables so no permissive policy remains
-- to bypass the new role checks through PostgreSQL's permissive-policy OR rules.
DO $$
DECLARE
  target_table text;
  existing_policy record;
BEGIN
  FOREACH target_table IN ARRAY ARRAY[
    'people',
    'relationships',
    'government_schools',
    'educare_enrollment',
    'tuition_schedule',
    'tuition_attendance',
    'legacy_women_enrollment',
    'legacy_program_attendance',
    'clinicare_visits',
    'food_distribution',
    'food_recipients',
    'user_profiles',
    'medical_facilities',
    'emergency_relief_distributions',
    'emergency_relief_recipients',
    'case_notes',
    'student_documents',
    'parent_emergency_contacts',
    'health_facilities',
    'user_preferences',
    'outreach_locations',
    'community_outreach',
    'outreach_participants',
    'outreach_expenses',
    'school_awards',
    'award_recipients',
    'notification_reads',
    'award_resource_types',
    'award_event_resources',
    'deworming_events',
    'deworming_records',
    'person_documents',
    'family_members'
  ] LOOP
    -- Some setups expose family_members as a view instead of a table.
    IF target_table = 'family_members'
      AND NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_class AS c
        JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname = 'family_members'
          AND c.relkind IN ('r', 'p')
      ) THEN
      CONTINUE;
    END IF;

    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', target_table);

    FOR existing_policy IN
      SELECT p.policyname
      FROM pg_policies AS p
      WHERE p.schemaname = 'public'
        AND p.tablename = target_table
    LOOP
      EXECUTE format(
        'DROP POLICY %I ON public.%I',
        existing_policy.policyname,
        target_table
      );
    END LOOP;
  END LOOP;
END $$;

-- Tables where Admin, Program Manager, and Data Entry users can manage records.
DO $$
DECLARE
  target_table text;
BEGIN
  FOREACH target_table IN ARRAY ARRAY[
    'relationships',
    'government_schools',
    'educare_enrollment',
    'tuition_schedule',
    'tuition_attendance',
    'legacy_women_enrollment',
    'legacy_program_attendance',
    'clinicare_visits',
    'food_recipients',
    'medical_facilities',
    'emergency_relief_recipients',
    'student_documents',
    'outreach_participants',
    'outreach_expenses',
    'award_recipients',
    'award_resource_types',
    'award_event_resources',
    'deworming_events',
    'deworming_records',
    'family_members'
  ] LOOP
    -- Some setups expose family_members as a view instead of a table.
    IF target_table = 'family_members'
      AND NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_class AS c
        JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname = 'family_members'
          AND c.relkind IN ('r', 'p')
      ) THEN
      CONTINUE;
    END IF;

    EXECUTE format(
      'CREATE POLICY hoha_read ON public.%I FOR SELECT TO authenticated
       USING ((SELECT public.hoha_can_read()))',
      target_table
    );
    EXECUTE format(
      'CREATE POLICY hoha_insert ON public.%I FOR INSERT TO authenticated
       WITH CHECK ((SELECT public.hoha_can_edit()))',
      target_table
    );
    EXECUTE format(
      'CREATE POLICY hoha_update ON public.%I FOR UPDATE TO authenticated
       USING ((SELECT public.hoha_can_edit()))
       WITH CHECK ((SELECT public.hoha_can_edit()))',
      target_table
    );
    EXECUTE format(
      'CREATE POLICY hoha_delete ON public.%I FOR DELETE TO authenticated
       USING ((SELECT public.hoha_can_edit()))',
      target_table
    );
  END LOOP;

  -- These tables never exposed direct deletion in their earlier focused policies.
  FOREACH target_table IN ARRAY ARRAY[
    'people',
    'health_facilities',
    'parent_emergency_contacts'
  ] LOOP
    EXECUTE format(
      'CREATE POLICY hoha_read ON public.%I FOR SELECT TO authenticated
       USING ((SELECT public.hoha_can_read()))',
      target_table
    );
    EXECUTE format(
      'CREATE POLICY hoha_insert ON public.%I FOR INSERT TO authenticated
       WITH CHECK ((SELECT public.hoha_can_edit()))',
      target_table
    );
    EXECUTE format(
      'CREATE POLICY hoha_update ON public.%I FOR UPDATE TO authenticated
       USING ((SELECT public.hoha_can_edit()))
       WITH CHECK ((SELECT public.hoha_can_edit()))',
      target_table
    );
  END LOOP;

  -- The UI allows record creation by staff, but reserves edits and deletes for Admins.
  FOREACH target_table IN ARRAY ARRAY[
    'food_distribution',
    'emergency_relief_distributions'
  ] LOOP
    EXECUTE format(
      'CREATE POLICY hoha_read ON public.%I FOR SELECT TO authenticated
       USING ((SELECT public.hoha_can_read()))',
      target_table
    );
    EXECUTE format(
      'CREATE POLICY hoha_insert ON public.%I FOR INSERT TO authenticated
       WITH CHECK ((SELECT public.hoha_can_edit()))',
      target_table
    );
    EXECUTE format(
      'CREATE POLICY hoha_admin_update ON public.%I FOR UPDATE TO authenticated
       USING ((SELECT public.hoha_is_admin()))
       WITH CHECK ((SELECT public.hoha_is_admin()))',
      target_table
    );
    EXECUTE format(
      'CREATE POLICY hoha_admin_delete ON public.%I FOR DELETE TO authenticated
       USING ((SELECT public.hoha_is_admin()))',
      target_table
    );
  END LOOP;

  -- Preserve the existing ownership restrictions while adding the role check.
  FOREACH target_table IN ARRAY ARRAY[
    'case_notes',
    'community_outreach',
    'school_awards'
  ] LOOP
    EXECUTE format(
      'CREATE POLICY hoha_read ON public.%I FOR SELECT TO authenticated
       USING ((SELECT public.hoha_can_read()))',
      target_table
    );
    EXECUTE format(
      'CREATE POLICY hoha_insert ON public.%I FOR INSERT TO authenticated
       WITH CHECK ((SELECT public.hoha_can_edit()))',
      target_table
    );
    EXECUTE format(
      'CREATE POLICY hoha_update_own ON public.%I FOR UPDATE TO authenticated
       USING (
         created_by = (SELECT auth.uid())
         AND (SELECT public.hoha_can_edit())
       )
       WITH CHECK (
         created_by = (SELECT auth.uid())
         AND (SELECT public.hoha_can_edit())
       )',
      target_table
    );
    EXECUTE format(
      'CREATE POLICY hoha_delete_own ON public.%I FOR DELETE TO authenticated
       USING (
         created_by = (SELECT auth.uid())
         AND (SELECT public.hoha_can_edit())
       )',
      target_table
    );
  END LOOP;
END $$;

CREATE POLICY hoha_read ON public.outreach_locations
  FOR SELECT TO authenticated
  USING ((SELECT public.hoha_can_read()));
CREATE POLICY hoha_insert_custom ON public.outreach_locations
  FOR INSERT TO authenticated
  WITH CHECK (is_custom = true AND (SELECT public.hoha_can_edit()));

CREATE POLICY hoha_read ON public.person_documents
  FOR SELECT TO authenticated
  USING ((SELECT public.hoha_can_read()));
CREATE POLICY hoha_insert ON public.person_documents
  FOR INSERT TO authenticated
  WITH CHECK ((SELECT public.hoha_can_edit()));
CREATE POLICY hoha_delete_own_or_admin ON public.person_documents
  FOR DELETE TO authenticated
  USING (
    (SELECT public.hoha_is_admin())
    OR (
      uploaded_by = (SELECT auth.uid())
      AND (SELECT public.hoha_can_edit())
    )
  );

-- Profile reads still support creator names. Only Admins can write profiles.
CREATE POLICY hoha_read_profiles ON public.user_profiles
  FOR SELECT TO authenticated
  USING ((SELECT public.hoha_can_read()));
CREATE POLICY hoha_admin_insert_profile ON public.user_profiles
  FOR INSERT TO authenticated
  WITH CHECK (
    (SELECT public.hoha_is_admin())
    AND role = ANY (ARRAY['Admin', 'Program Manager', 'Data Entry', 'Read-Only']::text[])
  );
CREATE POLICY hoha_admin_update_profile ON public.user_profiles
  FOR UPDATE TO authenticated
  USING ((SELECT public.hoha_is_admin()))
  WITH CHECK (
    (SELECT public.hoha_is_admin())
    AND role = ANY (ARRAY['Admin', 'Program Manager', 'Data Entry', 'Read-Only']::text[])
  );
CREATE POLICY hoha_admin_delete_profile ON public.user_profiles
  FOR DELETE TO authenticated
  USING ((SELECT public.hoha_is_admin()));

-- Personal UI state is not program data and remains writable by its owner.
CREATE POLICY hoha_own_preference_select ON public.user_preferences
  FOR SELECT TO authenticated
  USING (
    ((SELECT public.hoha_can_read()) AND user_id = (SELECT auth.uid()))
    OR (SELECT public.hoha_is_admin())
  );
CREATE POLICY hoha_own_preference_insert ON public.user_preferences
  FOR INSERT TO authenticated
  WITH CHECK (
    ((SELECT public.hoha_can_read()) AND user_id = (SELECT auth.uid()))
    OR (SELECT public.hoha_is_admin())
  );
CREATE POLICY hoha_own_preference_update ON public.user_preferences
  FOR UPDATE TO authenticated
  USING (
    ((SELECT public.hoha_can_read()) AND user_id = (SELECT auth.uid()))
    OR (SELECT public.hoha_is_admin())
  )
  WITH CHECK (
    ((SELECT public.hoha_can_read()) AND user_id = (SELECT auth.uid()))
    OR (SELECT public.hoha_is_admin())
  );

CREATE POLICY hoha_own_notification_reads ON public.notification_reads
  FOR ALL TO authenticated
  USING ((SELECT public.hoha_can_read()) AND user_id = (SELECT auth.uid()))
  WITH CHECK ((SELECT public.hoha_can_read()) AND user_id = (SELECT auth.uid()));

-- Public object reads are unchanged. Writes now require a role that can edit data.
DROP POLICY IF EXISTS "Authenticated Uploads" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated Updates" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated Deletes" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated Upload for Photos" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated Upload for Student Documents" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated Delete for Student Documents" ON storage.objects;

DROP POLICY IF EXISTS hoha_photo_insert ON storage.objects;
DROP POLICY IF EXISTS hoha_photo_update ON storage.objects;
DROP POLICY IF EXISTS hoha_photo_delete ON storage.objects;
DROP POLICY IF EXISTS hoha_student_document_insert ON storage.objects;
DROP POLICY IF EXISTS hoha_student_document_delete ON storage.objects;

CREATE POLICY hoha_photo_insert ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'photos' AND (SELECT public.hoha_can_edit()));
CREATE POLICY hoha_photo_update ON storage.objects
  FOR UPDATE TO authenticated
  USING (bucket_id = 'photos' AND (SELECT public.hoha_can_edit()))
  WITH CHECK (bucket_id = 'photos' AND (SELECT public.hoha_can_edit()));
CREATE POLICY hoha_photo_delete ON storage.objects
  FOR DELETE TO authenticated
  USING (bucket_id = 'photos' AND (SELECT public.hoha_can_edit()));
CREATE POLICY hoha_student_document_insert ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'student-documents' AND (SELECT public.hoha_can_edit()));
CREATE POLICY hoha_student_document_delete ON storage.objects
  FOR DELETE TO authenticated
  USING (bucket_id = 'student-documents' AND (SELECT public.hoha_can_edit()));

NOTIFY pgrst, 'reload config';

COMMIT;
