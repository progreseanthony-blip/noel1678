-- Run against the local schema after all migrations. All fixtures roll back.
BEGIN;
CREATE FUNCTION pg_temp.assert_true(ok boolean,label text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF ok IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAILED: %',label; END IF; END $$;
CREATE FUNCTION pg_temp.denied(q text,label text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
 BEGIN EXECUTE q; EXCEPTION WHEN OTHERS THEN RETURN; END;
 RAISE EXCEPTION 'FAILED (allowed): %',label;
END $$;
INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES
 ('11000000-0000-0000-0000-000000000001','date-admin@example.test','{}'),
 ('11000000-0000-0000-0000-000000000002','date-supervisor@example.test','{}'),
 ('11000000-0000-0000-0000-000000000003','date-foreman@example.test','{}'),
 ('11000000-0000-0000-0000-000000000004','date-pending@example.test','{}');
UPDATE public.profiles SET access_status='active',role=CASE right(id::text,1)
 WHEN '1' THEN 'Admin' WHEN '2' THEN 'Supervisor' ELSE 'Foreman' END
 WHERE id::text LIKE '11000000-%' AND right(id::text,1)<>'4';
SELECT set_config('request.jwt.claim.sub','11000000-0000-0000-0000-000000000001',true);
INSERT INTO public.projects(id,title) VALUES
 ('22000000-0000-0000-0000-000000000001','Past assignment'),
 ('22000000-0000-0000-0000-000000000002','Future assignment'),
 ('22000000-0000-0000-0000-000000000003','Unassigned'),
 ('22000000-0000-0000-0000-000000000004','Associated without crew or baseline');
INSERT INTO public.project_members(project_id,profile_id,responsibility,valid_from,valid_until)
 SELECT p.id,u.id,u.role,current_date+CASE right(p.id::text,1) WHEN '1' THEN -20 ELSE 10 END,
 current_date+CASE right(p.id::text,1) WHEN '1' THEN -10 ELSE 20 END
 FROM public.projects p CROSS JOIN public.profiles u
 WHERE p.id::text LIKE '22000000-%' AND right(p.id::text,1) IN ('1','2','4')
 AND u.id IN ('11000000-0000-0000-0000-000000000002','11000000-0000-0000-0000-000000000003');
INSERT INTO public.project_crews(id,project_id,name) VALUES
 ('55000000-0000-0000-0000-000000000001','22000000-0000-0000-0000-000000000001','Past crew'),
 ('55000000-0000-0000-0000-000000000002','22000000-0000-0000-0000-000000000002','Future crew');
INSERT INTO public.crew_leaders(crew_id,profile_id,valid_from,valid_until) VALUES
 ('55000000-0000-0000-0000-000000000001','11000000-0000-0000-0000-000000000003',current_date-18,current_date-12),
 ('55000000-0000-0000-0000-000000000002','11000000-0000-0000-0000-000000000003',current_date+12,current_date+18);
INSERT INTO public.daily_reports(project_id,report_date,supervisor_id,status,general_notes)
 SELECT p.id,current_date+day,'11000000-0000-0000-0000-000000000001','draft','Private report'
 FROM public.projects p CROSS JOIN unnest(ARRAY[-21,-20,-18,-15,-12,-10,-9,0,9,10,12,15,18,20,21]) day
 WHERE p.id IN ('22000000-0000-0000-0000-000000000001','22000000-0000-0000-0000-000000000002');
SELECT id AS outside_report FROM public.daily_reports WHERE project_id='22000000-0000-0000-0000-000000000001' AND report_date=current_date \gset
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','11000000-0000-0000-0000-000000000003',true);
SELECT pg_temp.assert_true(jsonb_array_length(public.get_access_context()->'projects')=3,'foreman routes include past/future associations');
SELECT pg_temp.assert_true(jsonb_array_length(public.get_daily_operation_projects())=3,'foreman sees all associated projects without baseline or crew');
SELECT pg_temp.assert_true((SELECT bool_and(NOT (p->>'baseline_ready')::boolean) FROM jsonb_array_elements(public.get_daily_operation_projects()) p),'baseline readiness is metadata, not project visibility');
SELECT pg_temp.assert_true(NOT(public.get_daily_operation_projects()::text ~ 'cost|rate|salary|quote_id|calculation_metadata'),'foreman summary has no financial data');
SELECT pg_temp.assert_true(jsonb_array_length(public.get_daily_operation_reports('22000000-0000-0000-0000-000000000001'))=3,'past reports require both project and crew dates, inclusive');
SELECT pg_temp.assert_true(jsonb_array_length(public.get_daily_operation_reports('22000000-0000-0000-0000-000000000002'))=3,'future reports require both project and crew dates, inclusive');
SELECT pg_temp.assert_true(jsonb_array_length(public.get_daily_operation_reports('22000000-0000-0000-0000-000000000004'))=0,'association alone allows browsing the empty project');
SELECT pg_temp.assert_true((SELECT count(*)=0 FROM public.projects),'foreman cannot query financial project tables');
SELECT public.open_daily_report_section('22000000-0000-0000-0000-000000000001',current_date-15,'55000000-0000-0000-0000-000000000001')->>'id' AS past_section \gset
SELECT pg_temp.assert_true((public.save_daily_report_section_v2(:'past_section',0,'Historical work','[]','[]','[]',false)->>'revision')::integer=1,'foreman can actually save past work after assignment expires');
SELECT public.open_daily_report_section('22000000-0000-0000-0000-000000000002',current_date+15,'55000000-0000-0000-0000-000000000002')->>'id' AS future_section \gset
SELECT pg_temp.assert_true((public.save_daily_report_section_v2(:'future_section',0,'Planned work','[]','[]','[]',false)->>'revision')::integer=1,'foreman can save a date within future assignment');
SELECT pg_temp.denied($q$SELECT public.open_daily_report_section('22000000-0000-0000-0000-000000000001',current_date-20,'55000000-0000-0000-0000-000000000001')$q$,'membership alone is insufficient before crew assignment');
SELECT pg_temp.denied($q$SELECT public.open_daily_report_section('22000000-0000-0000-0000-000000000001',current_date,'55000000-0000-0000-0000-000000000001')$q$,'today remains denied after expiry');
SELECT pg_temp.denied($q$SELECT public.get_daily_report_entry_context('22000000-0000-0000-0000-000000000002',current_date+19)$q$,'no record information outside crew period');
SELECT pg_temp.denied($q$SELECT public.get_daily_operation_reports('22000000-0000-0000-0000-000000000003')$q$,'unassigned projects remain denied');
SELECT pg_temp.denied(format($q$SELECT public.get_daily_report_entry_context('22000000-0000-0000-0000-000000000001',current_date-15,%L)$q$,:'outside_report'),'foreman cannot disguise an out-of-period report with a permitted date');
SELECT pg_temp.denied($q$SELECT public.get_daily_report_entry_context('22000000-0000-0000-0000-000000000004',current_date+15)$q$,'no crew means no foreman report entry');
SELECT pg_temp.assert_true(jsonb_array_length(public.get_labor_hours('22000000-0000-0000-0000-000000000001',current_date-20,current_date-10)->'rows')=0,'labor hours accepts past authorized interval');

SELECT set_config('request.jwt.claim.sub','11000000-0000-0000-0000-000000000002',true);
SELECT pg_temp.assert_true(jsonb_array_length(public.get_access_context()->'projects')=3,'supervisor routes include past/future associations');
SELECT pg_temp.assert_true(jsonb_array_length(public.get_daily_operation_projects())=3,'supervisor sees all associated projects');
SELECT pg_temp.assert_true((SELECT count(*)=3 FROM public.projects),'supervisor portfolio lists past and future projects only');
SELECT pg_temp.assert_true(jsonb_array_length(public.get_daily_operation_reports('22000000-0000-0000-0000-000000000001'))=5,'supervisor past reports respect inclusive membership boundaries');
SELECT pg_temp.assert_true(jsonb_array_length(public.get_daily_operation_reports('22000000-0000-0000-0000-000000000002'))=5,'supervisor future reports respect inclusive membership boundaries');
SELECT pg_temp.assert_true((SELECT count(*)=10 FROM public.daily_reports),'raw report RLS checks report dates, not today');
SELECT pg_temp.assert_true(public.get_daily_report_entry_context('22000000-0000-0000-0000-000000000001',current_date-20)->>'date'=(current_date-20)::text,'supervisor can enter a past boundary date');
SELECT pg_temp.assert_true(public.ensure_daily_report('22000000-0000-0000-0000-000000000002',current_date+20)->>'report_date'=(current_date+20)::text,'supervisor can enter a future boundary date');
WITH changed AS (UPDATE public.daily_reports SET general_notes='Supervisor historical edit'
 WHERE project_id='22000000-0000-0000-0000-000000000001' AND report_date=current_date-15 RETURNING id)
 SELECT pg_temp.assert_true((SELECT count(*)=1 FROM changed),'supervisor can actually edit a historical record');
WITH changed AS (UPDATE public.daily_reports SET general_notes='Forbidden edit'
 WHERE project_id='22000000-0000-0000-0000-000000000001' AND report_date=current_date RETURNING id)
 SELECT pg_temp.assert_true((SELECT count(*)=0 FROM changed),'supervisor cannot edit a record dated outside assignment');
SELECT pg_temp.denied($q$SELECT public.ensure_daily_report('22000000-0000-0000-0000-000000000001',current_date-21)$q$,'supervisor cannot create before assignment');
SELECT pg_temp.denied($q$SELECT public.ensure_daily_report('22000000-0000-0000-0000-000000000002',current_date+21)$q$,'supervisor cannot create after assignment');
SELECT pg_temp.denied($q$SELECT public.get_daily_report_entry_context('22000000-0000-0000-0000-000000000001',current_date)$q$,'supervisor cannot read out-of-period context');
SELECT pg_temp.denied(format($q$SELECT public.get_daily_report_entry_context('22000000-0000-0000-0000-000000000001',current_date-15,%L)$q$,:'outside_report'),'supervisor cannot disguise an out-of-period report with a permitted date');
SELECT pg_temp.denied($q$INSERT INTO public.daily_reports(project_id,report_date,supervisor_id,status) VALUES('22000000-0000-0000-0000-000000000004',current_date,'11000000-0000-0000-0000-000000000002','draft')$q$,'direct inserts cannot bypass record period');
SELECT pg_temp.assert_true(NOT app_private.table_access('projects','{"id":"22000000-0000-0000-0000-000000000001"}',true),'undated planning writes retain current-assignment requirement');

SELECT set_config('request.jwt.claim.sub','11000000-0000-0000-0000-000000000001',true);
UPDATE public.profiles SET access_status='disabled' WHERE id='11000000-0000-0000-0000-000000000003';
SELECT set_config('request.jwt.claim.sub','11000000-0000-0000-0000-000000000003',true);
SELECT pg_temp.denied(format($q$SELECT public.save_daily_report_section_v2(%L,1,'Cannot edit revoked date','[]','[]','[]',false)$q$,:'past_section'),'disabled foreman cannot save an existing authorized-date section');
SELECT pg_temp.denied($q$SELECT public.get_daily_execution_workspace('22000000-0000-0000-0000-000000000001',current_date-15,'55000000-0000-0000-0000-000000000001')$q$,'disabled foreman cannot load an existing workspace');
SELECT pg_temp.assert_true(jsonb_array_length(public.get_daily_operation_projects())=0,'disabled accounts see no projects');
SELECT set_config('request.jwt.claim.sub','11000000-0000-0000-0000-000000000001',true);
UPDATE public.profiles SET access_status='disabled' WHERE id='11000000-0000-0000-0000-000000000002';
SELECT set_config('request.jwt.claim.sub','11000000-0000-0000-0000-000000000002',true);
SELECT pg_temp.assert_true((SELECT count(*)=0 FROM public.projects),'disabled supervisor loses raw project access');
SELECT pg_temp.assert_true(jsonb_array_length(public.get_daily_operation_projects())=0,'disabled supervisor loses project discovery');
SELECT set_config('request.jwt.claim.sub','11000000-0000-0000-0000-000000000004',true);
SELECT pg_temp.assert_true(jsonb_array_length(public.get_daily_operation_projects())=0,'pending accounts see no projects');
SELECT pg_temp.denied($q$SELECT public.get_daily_operation_reports('22000000-0000-0000-0000-000000000001')$q$,'pending account denied');
RESET ROLE;
SELECT 'Assignment date access tests passed' AS result;
ROLLBACK;
