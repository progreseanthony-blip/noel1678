-- Project discovery is independent from assignment dates. Dated operational
-- records remain authorized by the record date, including after an assignment ends.
-- No assignments, report dates, baseline snapshots or business data are changed.
BEGIN;
CREATE OR REPLACE FUNCTION app_private.project_assigned(p_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT app_private.is_admin() OR EXISTS(
  SELECT 1 FROM public.project_members m WHERE m.project_id=p_id
   AND m.profile_id=auth.uid() AND m.responsibility=app_private.role())
$$;


CREATE OR REPLACE FUNCTION app_private.project_access(p_id uuid, p_day date DEFAULT current_date)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
 SELECT app_private.is_admin() OR EXISTS (
 SELECT 1 FROM public.project_members m WHERE m.project_id = p_id AND m.profile_id = auth.uid()
 AND m.responsibility = app_private.role() AND m.valid_from <= p_day
 AND (m.valid_until IS NULL OR m.valid_until >= p_day) )
$$;

CREATE OR REPLACE FUNCTION app_private.leads(p_crew uuid, p_day date DEFAULT current_date)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
 SELECT app_private.role() = 'Foreman' AND EXISTS (
 SELECT 1 FROM public.crew_leaders l JOIN public.project_crews c ON c.id = l.crew_id
 WHERE l.crew_id = p_crew AND l.profile_id = auth.uid() AND c.active
 AND l.valid_from <= p_day AND (l.valid_until IS NULL OR l.valid_until >= p_day)
 AND app_private.project_access(c.project_id, p_day))
$$;

CREATE OR REPLACE FUNCTION public.get_access_context() RETURNS jsonb LANGUAGE sql STABLE
 SECURITY DEFINER SET search_path = '' AS $$
 SELECT jsonb_build_object('role',app_private.role(),'projects',coalesce((
 SELECT jsonb_agg(DISTINCT project_id) FROM public.project_members WHERE profile_id=auth.uid()
 AND responsibility=app_private.role()),'[]'::jsonb))
$$;

-- Only summary fields are exposed here, including projects not yet baselined.
CREATE OR REPLACE FUNCTION public.get_daily_operation_projects() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT coalesce(jsonb_agg(jsonb_build_object(
  'id',p.id,'title',p.title,'status',p.status,'client_name',p.client_name,'start_date',p.start_date,
  'baseline_ready',p.calculation_metadata->>'baseline_latest_version' IS NOT NULL
    OR coalesce((p.calculation_metadata->>'baseline_frozen')::boolean,false),
  'assignment_periods',coalesce((SELECT jsonb_agg(jsonb_build_object(
    'valid_from',m.valid_from,'valid_until',m.valid_until) ORDER BY m.valid_from)
    FROM public.project_members m WHERE m.project_id=p.id AND m.profile_id=auth.uid()
     AND m.responsibility=app_private.role()),'[]'::jsonb)) ORDER BY p.created_at DESC),'[]'::jsonb)
 FROM public.projects p WHERE app_private.project_assigned(p.id)
$$;

CREATE OR REPLACE FUNCTION public.get_daily_operation_reports(p_project uuid) RETURNS jsonb
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$ BEGIN
 IF NOT coalesce(app_private.is_admin() OR app_private.project_assigned(p_project),false)
 THEN RAISE EXCEPTION 'Access denied'; END IF;
 RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id',d.id,'project_id',d.project_id,
  'report_date',d.report_date,'status',d.status,'weather_condition',d.weather_condition,
  'supervisor_id',d.supervisor_id,'submitted_by',d.submitted_by,'has_sections',EXISTS(SELECT 1 FROM public.daily_report_sections WHERE daily_report_id=d.id))
  ORDER BY d.report_date DESC) FROM public.daily_reports d WHERE d.project_id=p_project AND
  (app_private.is_admin() OR (app_private.role()='Supervisor' AND app_private.project_access(p_project,d.report_date)) OR
   EXISTS(SELECT 1 FROM public.project_crews c WHERE c.project_id=p_project AND app_private.leads(c.id,d.report_date)))),'[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION public.get_daily_report_entry_context(p_project uuid,p_day date DEFAULT current_date,p_report uuid DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE d public.daily_reports; day date:=p_day; crews jsonb; allowed boolean; BEGIN
 IF NOT coalesce(app_private.is_admin() OR app_private.project_assigned(p_project),false)
 THEN RAISE EXCEPTION 'Access denied'; END IF;
 IF p_report IS NOT NULL THEN
  SELECT * INTO STRICT d FROM public.daily_reports WHERE id=p_report AND project_id=p_project;
  day:=d.report_date;
 ELSE
  IF day IS NULL THEN RAISE EXCEPTION 'Report date is required'; END IF;
  SELECT * INTO d FROM public.daily_reports WHERE project_id=p_project AND report_date=day;
 END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name) ORDER BY c.name),'[]'::jsonb)
 INTO crews FROM public.project_crews c WHERE c.project_id=p_project AND c.active AND app_private.can_report(p_project,day,c.id);
 allowed:=coalesce(app_private.is_admin() OR (app_private.role()='Supervisor' AND app_private.project_access(p_project,day))
  OR jsonb_array_length(crews)>0,false);
 IF NOT allowed THEN RAISE EXCEPTION 'No authorized crew or supervisor assignment for this date'; END IF;
 RETURN jsonb_build_object('project',(SELECT jsonb_build_object('id',id,'title',title,'status',status)
  FROM public.projects WHERE id=p_project),'date',day,'crews',crews,
  'report',CASE WHEN d.id IS NULL THEN NULL ELSE jsonb_build_object('id',d.id,'project_id',d.project_id,
   'report_date',d.report_date,'status',d.status,'weather_condition',d.weather_condition,
   'day_type',d.day_type,'stopped_at',d.stopped_at,'general_notes',d.general_notes) END,
  'has_sections',EXISTS(SELECT 1 FROM public.daily_report_sections WHERE daily_report_id=d.id),
  'legacy_resources',EXISTS(SELECT 1 FROM public.report_labor_logs WHERE daily_report_id=d.id AND section_id IS NULL)
   OR EXISTS(SELECT 1 FROM public.report_machinery_logs WHERE daily_report_id=d.id AND section_id IS NULL)
   OR EXISTS(SELECT 1 FROM public.report_material_usage WHERE daily_report_id=d.id AND section_id IS NULL));
END $$;

CREATE OR REPLACE FUNCTION app_private.row_scope_for_date(t text, r jsonb, depth integer, p_day date)
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE fk record; parent jsonb; val text; BEGIN
 IF app_private.is_admin() THEN RETURN true; END IF;
 IF app_private.role() IS DISTINCT FROM 'Supervisor' OR depth>8 THEN RETURN false; END IF;
 IF t='daily_reports' THEN
   RETURN app_private.project_access((r->>'project_id')::uuid,(r->>'report_date')::date); END IF;
 IF t='crew_daily_reports' THEN RETURN EXISTS(SELECT 1 FROM public.project_crews c
   WHERE c.id=(r->>'crew_id')::uuid AND app_private.project_access(c.project_id,(r->>'report_date')::date)); END IF;
 IF t='project_non_working_days' THEN
   RETURN app_private.project_access((r->>'project_id')::uuid,(r->>'date')::date); END IF;
 IF t='projects' THEN RETURN (CASE WHEN p_day IS NULL THEN app_private.project_assigned((r->>'id')::uuid) ELSE app_private.project_access((r->>'id')::uuid,p_day) END); END IF;
 IF t='quotes' THEN RETURN EXISTS(SELECT 1 FROM public.projects p WHERE p.quote_id=(r->>'id')::uuid AND (CASE WHEN p_day IS NULL THEN app_private.project_assigned(p.id) ELSE app_private.project_access(p.id,p_day) END)); END IF;
 IF r ? 'project_id' AND r->>'project_id' IS NOT NULL THEN
   RETURN (CASE WHEN p_day IS NULL THEN app_private.project_assigned((r->>'project_id')::uuid) ELSE app_private.project_access((r->>'project_id')::uuid,p_day) END); END IF;
 -- A detail belongs to its report, not to any arbitrarily selected resource FK.
 IF r->>'daily_report_id' IS NOT NULL THEN RETURN EXISTS(SELECT 1 FROM public.daily_reports
   WHERE id=(r->>'daily_report_id')::uuid AND app_private.project_access(project_id,report_date)); END IF;
 IF r ? 'quote_id' AND r->>'quote_id' IS NOT NULL THEN
   RETURN EXISTS(SELECT 1 FROM public.projects p WHERE p.quote_id=(r->>'quote_id')::uuid AND (CASE WHEN p_day IS NULL THEN app_private.project_assigned(p.id) ELSE app_private.project_access(p.id,p_day) END)); END IF;
 FOR fk IN SELECT a.attname col, pc.relname parent_table, pa.attname parent_col
   FROM pg_catalog.pg_constraint c
   JOIN pg_catalog.pg_class tc ON tc.oid=c.conrelid
   JOIN pg_catalog.pg_namespace n ON n.oid=tc.relnamespace
   JOIN pg_catalog.pg_class pc ON pc.oid=c.confrelid
   JOIN pg_catalog.pg_attribute a ON a.attrelid=tc.oid AND a.attnum=c.conkey[1]
   JOIN pg_catalog.pg_attribute pa ON pa.attrelid=pc.oid AND pa.attnum=c.confkey[1]
   WHERE c.contype='f' AND n.nspname='public' AND tc.relname=t
   AND pc.relname IN ('projects','quotes','quote_services','quote_service_estimations',
    'quote_service_labors','quote_service_machineries','quote_service_materials',
    'quote_service_instruments','project_services','project_labor','project_machinery',
    'project_materials','project_instruments','daily_reports','project_crews','crew_daily_reports')
 LOOP
   val := r->>fk.col;
   IF val IS NOT NULL THEN
     EXECUTE format('SELECT to_jsonb(x) FROM public.%I x WHERE %I::text=$1',fk.parent_table,fk.parent_col)
       INTO parent USING val;
     IF parent IS NOT NULL AND app_private.row_scope_for_date(fk.parent_table,parent,depth+1,p_day) THEN RETURN true; END IF;
   END IF;
 END LOOP; RETURN false;
END $$;

CREATE OR REPLACE FUNCTION app_private.row_scope(t text,r jsonb,depth integer DEFAULT 0)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT app_private.row_scope_for_date(t,r,depth,current_date)
$$;

CREATE OR REPLACE FUNCTION app_private.table_access(t text,r jsonb,writing boolean)
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p uuid; BEGIN
 IF app_private.is_admin() THEN RETURN true; END IF;
 IF t='profiles' THEN RETURN NOT writing AND (r->>'id'=auth.uid()::text OR
   (app_private.role()='Supervisor' AND EXISTS(SELECT 1 FROM public.project_members m
     WHERE m.profile_id=(r->>'id')::uuid AND app_private.project_access(m.project_id)))); END IF;
 IF app_private.role() IS DISTINCT FROM 'Supervisor' THEN RETURN false; END IF;
 IF t=ANY(ARRAY['roles','workers','labor_roles','machinery','materials','instruments','customers',
 'services','units','logistics_equipment','logistics_applications','machinery_applications',
 'deviation_reasons','disruption_reasons']) THEN RETURN NOT writing; END IF;
 IF t=ANY(ARRAY['project_members','crew_daily_reports']) THEN
   RETURN NOT writing AND app_private.row_scope_for_date(t,r,0,CASE WHEN writing THEN current_date ELSE NULL::date END); END IF;
 IF t=ANY(ARRAY['project_crews','crew_leaders','crew_members']) THEN
   IF NOT writing THEN RETURN app_private.row_scope_for_date(t,r,0,CASE WHEN writing THEN current_date ELSE NULL::date END); END IF;
   IF t='project_crews' THEN p:=(r->>'project_id')::uuid;
   ELSE SELECT project_id INTO p FROM public.project_crews WHERE id=(r->>'crew_id')::uuid; END IF;
   RETURN coalesce(app_private.organize_project_team(p),false);
 END IF;
 IF t=ANY(ARRAY['quotes','quote_services','quote_service_machineries','quote_service_labors',
 'quote_service_materials','quote_service_instruments','quote_service_estimations','quote_service_estimation_resources'])
 THEN RETURN NOT writing AND app_private.row_scope_for_date(t,r,0,CASE WHEN writing THEN current_date ELSE NULL::date END); END IF;
 IF t=ANY(ARRAY['projects','project_services','project_labor','project_labor_assignments',
 'project_machinery','project_machinery_assignments','project_materials','project_instruments',
 'project_instrument_assignments','project_tasks','daily_reports','report_labor_logs',
 'report_machinery_logs','report_material_usage','project_baseline_snapshots','project_non_working_days'])
 THEN RETURN app_private.row_scope_for_date(t,r,0,CASE WHEN writing THEN current_date ELSE NULL::date END); END IF;
 RETURN false;
END $$;

CREATE OR REPLACE FUNCTION app_private.guard_report() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
 SET search_path = '' AS $$ BEGIN
 IF TG_OP='DELETE' THEN
   IF OLD.status='approved' THEN RAISE EXCEPTION 'Approved reports cannot be deleted'; END IF;
   RETURN OLD;
 END IF;
 IF TG_OP='UPDATE' THEN
   IF NEW.project_id<>OLD.project_id OR NEW.report_date<>OLD.report_date OR NEW.supervisor_id<>OLD.supervisor_id
   THEN RAISE EXCEPTION 'Report identity cannot be changed'; END IF;
   IF OLD.status='approved' THEN
     IF NOT app_private.is_admin() OR NEW.status<>'draft' OR nullif(trim(NEW.general_notes),'') IS NULL
     THEN RAISE EXCEPTION 'Administrator must reopen with a reason'; END IF;
   ELSIF NEW.status IN ('approved','rejected') AND NEW.status IS DISTINCT FROM OLD.status THEN
     IF OLD.status<>'submitted' OR auth.uid()=OLD.supervisor_id OR
       NOT (app_private.is_admin() OR (app_private.role()='Supervisor' AND app_private.project_access(OLD.project_id,OLD.report_date)))
     THEN RAISE EXCEPTION 'An independent approver is required'; END IF;
     NEW.approved_by:=auth.uid(); NEW.approved_at:=now();
   ELSIF OLD.status='submitted' AND NEW.status<>'rejected' THEN
     RAISE EXCEPTION 'Submitted report is locked';
   END IF;
 ELSIF NEW.status<>'draft' OR NEW.supervisor_id IS DISTINCT FROM auth.uid() THEN
   RAISE EXCEPTION 'New reports must be owned drafts';
 END IF; RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.review_crew_report(p_report uuid,p_approve boolean,p_reason text DEFAULT NULL)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r public.crew_daily_reports; p uuid; dr uuid; e jsonb; net numeric; BEGIN
 SELECT * INTO r FROM public.crew_daily_reports WHERE id=p_report FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Report not found'; END IF;
 SELECT project_id INTO p FROM public.project_crews WHERE id=r.crew_id;
 IF NOT coalesce(app_private.is_admin() OR (app_private.role()='Supervisor' AND app_private.project_access(p,r.report_date)),false)
 OR r.created_by=auth.uid() THEN RAISE EXCEPTION 'An independent approver is required'; END IF;
 PERFORM 1 FROM public.projects WHERE id=p AND status='active' FOR UPDATE;
 IF NOT FOUND OR r.status<>'submitted' THEN RAISE EXCEPTION 'Project or report is locked'; END IF;
 IF NOT p_approve THEN
   IF nullif(trim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'Return reason is required'; END IF;
   UPDATE public.crew_daily_reports SET status='returned',review_notes=p_reason,
     reviewed_by=auth.uid(),reviewed_at=now() WHERE id=p_report; RETURN;
 END IF;
 SELECT id INTO dr FROM public.daily_reports WHERE project_id=p AND report_date=r.report_date FOR UPDATE;
 IF dr IS NULL THEN
   INSERT INTO public.daily_reports(project_id,report_date,supervisor_id,status)
   VALUES(p,r.report_date,auth.uid(),'draft') RETURNING id INTO dr;
 ELSIF EXISTS(SELECT 1 FROM public.daily_reports WHERE id=dr AND status IN ('submitted','approved')) THEN
   RAISE EXCEPTION 'Consolidated report is locked; reopen it before adding contributions';
 END IF;
 INSERT INTO app_private.crew_merge_authorizations VALUES(txid_current(),r.id);
 FOR e IN SELECT value FROM jsonb_array_elements(r.labor) LOOP
   -- Cross-project/day lock prevents duplicate worker hours across crews/projects.
   PERFORM pg_advisory_xact_lock(hashtext(e->>'worker_id'),hashtext(r.report_date::text));
   IF EXISTS(SELECT 1 FROM public.report_labor_logs l JOIN public.daily_reports d ON d.id=l.daily_report_id
     WHERE l.worker_id=(e->>'worker_id')::uuid AND d.report_date=r.report_date)
   THEN RAISE EXCEPTION 'Worker already has a time entry on this date'; END IF;
   net:=extract(epoch FROM (e->>'check_out_time')::time-(e->>'check_in_time')::time)/3600
        -(e->>'break_minutes')::numeric/60;
   INSERT INTO public.report_labor_logs(daily_report_id,worker_id,project_labor_id,
     check_in_time,check_out_time,break_minutes,total_net_hours,regular_hours,overtime_hours,crew_report_id)
   VALUES(dr,(e->>'worker_id')::uuid,(e->>'project_labor_id')::uuid,(e->>'check_in_time')::time,
     (e->>'check_out_time')::time,(e->>'break_minutes')::integer,net,least(8,net),greatest(0,net-8),r.id);
 END LOOP;
 FOR e IN SELECT value FROM jsonb_array_elements(r.machinery) LOOP
   PERFORM pg_advisory_xact_lock(hashtext(e->>'project_machinery_id'),hashtext(r.report_date::text));
   IF EXISTS(SELECT 1 FROM public.report_machinery_logs l WHERE l.daily_report_id=dr
     AND l.project_machinery_id=(e->>'project_machinery_id')::uuid)
   THEN RAISE EXCEPTION 'Machinery already has an entry on this date'; END IF;
   INSERT INTO public.report_machinery_logs(daily_report_id,machinery_id,project_machinery_id,operator_id,
     start_meter,end_meter,total_hours,production_value,production_unit,crew_report_id)
   SELECT dr,machinery_id,id,(e->>'operator_id')::uuid,(e->>'start_meter')::numeric,
     (e->>'end_meter')::numeric,(e->>'end_meter')::numeric-(e->>'start_meter')::numeric,
     coalesce((e->>'production_value')::numeric,0),e->>'production_unit',r.id
   FROM public.project_machinery WHERE id=(e->>'project_machinery_id')::uuid AND project_id=p;
 END LOOP;
 FOR e IN SELECT value FROM jsonb_array_elements(r.materials) LOOP
   INSERT INTO public.report_material_usage(daily_report_id,material_id,project_material_id,quantity_used,crew_report_id)
   SELECT dr,material_id,id,(e->>'quantity_used')::numeric,r.id FROM public.project_materials
   WHERE id=(e->>'project_material_id')::uuid AND project_id=p;
 END LOOP;
 UPDATE public.crew_daily_reports SET status='approved',daily_report_id=dr,
 reviewed_by=auth.uid(),reviewed_at=now() WHERE id=p_report;
 DELETE FROM app_private.crew_merge_authorizations WHERE transaction_id=txid_current() AND report_id=r.id;
END $$;

CREATE OR REPLACE FUNCTION public.get_crew_workspace(p_crew uuid DEFAULT NULL, p_day date DEFAULT current_date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p uuid; BEGIN
 IF p_crew IS NULL THEN RETURN coalesce((SELECT jsonb_agg(jsonb_build_object(
 'id',c.id,'name',c.name,'project_id',c.project_id,'project_title',p.title))
 FROM public.project_crews c JOIN public.projects p ON p.id=c.project_id
 WHERE app_private.leads(c.id,p_day) OR (app_private.role()='Supervisor' AND app_private.project_access(p.id,p_day))
 OR app_private.is_admin()),'[]'::jsonb); END IF;
 SELECT project_id INTO p FROM public.project_crews WHERE id=p_crew;
 IF NOT coalesce(app_private.leads(p_crew,p_day) OR app_private.is_admin() OR
 (app_private.role()='Supervisor' AND app_private.project_access(p,p_day)),false) THEN RAISE EXCEPTION 'Access denied'; END IF;
 RETURN jsonb_build_object(
 'workers',coalesce((SELECT jsonb_agg(jsonb_build_object('id',w.id,'name',w.full_name,
 'project_labor_id',a.project_labor_id)) FROM public.crew_members m
 JOIN public.workers w ON w.id=m.worker_id
 JOIN public.project_labor_assignments a ON a.worker_id=w.id
 JOIN public.project_labor l ON l.id=a.project_labor_id AND l.project_id=p
 WHERE m.crew_id=p_crew AND w.status='Active' AND m.valid_from<=p_day
 AND (m.valid_until IS NULL OR m.valid_until>=p_day)
 AND (a.start_date IS NULL OR a.start_date<=p_day) AND (a.end_date IS NULL OR a.end_date>=p_day)),'[]'::jsonb),
 'machinery',coalesce((SELECT jsonb_agg(jsonb_build_object('id',id,'name',machinery_name,'machinery_id',machinery_id))
 FROM public.project_machinery WHERE project_id=p),'[]'::jsonb),
 'materials',coalesce((SELECT jsonb_agg(jsonb_build_object('id',id,'name',material_name,'material_id',material_id))
 FROM public.project_materials WHERE project_id=p),'[]'::jsonb),
 'reports',coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY report_date DESC) FROM public.crew_daily_reports r
 WHERE crew_id=p_crew AND app_private.can_report(p,r.report_date,p_crew)
 AND (created_by=auth.uid() OR app_private.is_admin() OR app_private.role()='Supervisor')),'[]'::jsonb),
 'project_status',(SELECT status FROM public.projects WHERE id=p));
END $$;

CREATE OR REPLACE FUNCTION public.get_operational_hours(p_crew uuid,p_start date,p_end date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p uuid; BEGIN
 SELECT project_id INTO p FROM public.project_crews WHERE id=p_crew;
 IF p_start IS NULL OR p_end IS NULL OR p_end<p_start OR p_end-p_start>365
 THEN RAISE EXCEPTION 'Choose a date range of up to 366 days'; END IF;
 IF NOT EXISTS(SELECT 1 FROM generate_series(p_start::timestamp,p_end::timestamp,interval '1 day') day
   WHERE app_private.can_report(p,day::date,p_crew))
 THEN RAISE EXCEPTION 'Access denied'; END IF;
 RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('date',r.report_date,'worker',w.full_name,
 'check_in',l.check_in_time,'check_out',l.check_out_time,'break_minutes',l.break_minutes,
 'hours',l.total_net_hours,'status',d.status) ORDER BY r.report_date,w.full_name)
 FROM public.report_labor_logs l JOIN public.crew_daily_reports r ON r.id=l.crew_report_id
 JOIN public.daily_reports d ON d.id=l.daily_report_id JOIN public.workers w ON w.id=l.worker_id
 WHERE r.crew_id=p_crew AND r.report_date BETWEEN p_start AND p_end
 AND app_private.can_report(p,r.report_date,p_crew)
 AND (app_private.role()<>'Foreman' OR r.created_by=auth.uid())),'[]'::jsonb);
END $$;

REVOKE ALL ON FUNCTION app_private.project_assigned(uuid),
 app_private.row_scope_for_date(text,jsonb,integer,date) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION app_private.project_assigned(uuid),
 app_private.row_scope_for_date(text,jsonb,integer,date) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
