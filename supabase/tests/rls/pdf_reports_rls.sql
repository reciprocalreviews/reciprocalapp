-- What a venue makes of the reports on authors' PDFs (#293): who chooses, who says they have read
-- one, and that submitting waits for it only where the venue says so.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select plan(23);

select tests.clear_authentication();
select tests.create_scholar('pr_steward@test.local', true) as steward \gset
select tests.create_scholar('pr_admin@test.local') as admin \gset
select tests.create_scholar('pr_author@test.local') as author \gset
select tests.create_scholar('pr_coauthor@test.local') as coauthor \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_submission_type(:'ven', 0) as stype \gset
update public.venues
set hosting_enabled = true, manuscript_id_pattern = 'PR-{number}', hosts_reviews = true
where id = :'ven';
insert into public.venue_file_kinds (venueid, name, formats, required, audience, rank) values
	(:'ven', 'Manuscript', '{pdf}', true, 'assigned', 0),
	(:'ven', 'Appendix', '{pdf,zip}', false, 'assigned', 1);
select id as ms from public.venue_file_kinds where venueid = :'ven' and rank = 0 \gset
select id as app from public.venue_file_kinds where venueid = :'ven' and rank = 1 \gset

create function pg_temp.draft (_ven uuid, _author uuid, _coauthor uuid, _type uuid) returns uuid language sql as $$
	insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people)
	values (_ven, _author, _type, 'A method', 'What it does.', jsonb_build_array(
		jsonb_build_object('scholar', _author, 'payment', 0), jsonb_build_object('scholar', _coauthor, 'payment', 0)
	)) returning id
$$;
create function pg_temp.file (_draft uuid, _kind uuid, _format public.file_format, _by uuid) returns uuid language sql as $$
	insert into public.submission_files (draft, kind, original_name, size, format, state, sha256, ready_at, uploader)
	values (_draft, _kind, 'x.' || _format, 9, _format, 'ready', repeat('a', 64), now(), _by) returning id
$$;
select pg_temp.draft(:'ven', :'author', :'coauthor', :'stype') as draft \gset
select pg_temp.file(:'draft', :'ms', 'pdf', :'author') as paper \gset
select pg_temp.file(:'draft', :'app', 'zip', :'author') as data \gset

-- ---- The setting ----------------------------------------------------------------------
select is((select pdf_reports::text from public.venues where id = :'ven'), 'advice', 'reports are advice unless a venue says otherwise');
select tests.authenticate_as(:'author');
update public.venues set pdf_reports = 'off' where id = :'ven';
select tests.clear_authentication();
select is((select pdf_reports::text from public.venues where id = :'ven'), 'advice', 'only an admin chooses');
select tests.authenticate_as(:'admin');
select lives_ok(format($$ update public.venues set pdf_reports = 'acknowledge' where id = %L $$, :'ven'), 'and one does');
select throws_ok(format($$ update public.venues set pdf_reports = 'block' where id = %L $$, :'ven'), '22P02', null, 'from what there is');

-- ---- Saying one was read --------------------------------------------------------------
create function pg_temp.read (_f uuid, _on boolean) returns text language sql as $$
	select format('select public.acknowledge_report(%L, %L)', _f, _on)
$$;
grant execute on function pg_temp.read (uuid, boolean) to authenticated, anon;
select throws_ok(pg_temp.read(:'paper', true), 'RR062', null, 'an admin cannot say it for an author');
select tests.authenticate_as(:'steward');
select throws_ok(pg_temp.read(:'paper', true), 'RR062', null, 'nor can a steward');
select tests.authenticate_as(:'coauthor');
select throws_ok(pg_temp.read(:'paper', true), 'RR062', null, 'nor a co-author, who cannot see the draft');
select tests.authenticate_as_anon();
select throws_ok(pg_temp.read(:'paper', true), '42501', null, 'nor a visitor');
select tests.authenticate_as(:'author');
select results_eq(
	format('select acknowledged from public.draft_files(%L) order by format', :'draft'), $$ values (false), (false) $$,
	'nothing is read to begin with'
);
select throws_ok(format('select public.submit_draft(%L, 1)', :'draft'), 'RR067', null, 'so the paper cannot be submitted');
select throws_ok(pg_temp.read(:'data', true), 'RR062', null, 'only a PDF has a report');
select lives_ok(pg_temp.read(:'paper', true), 'its writer says they read it');
select is((select acknowledged from public.draft_files(:'draft') where id = :'paper'), true, 'which is remembered');
select lives_ok(pg_temp.read(:'paper', false), 'and can take it back');
select throws_ok(format('select public.submit_draft(%L, 1)', :'draft'), 'RR067', null, 'which counts');
select public.acknowledge_report(:'paper', true);

-- ---- Replacing the file ---------------------------------------------------------------
select public.start_file_upload(:'draft', :'ms', 'second.pdf', 50) as second \gset
select throws_ok(pg_temp.read(:'second', true), 'RR062', null, 'a report on an upload under way cannot be read');
select tests.clear_authentication();
set local role service_role;
select public.finish_file_upload(:'second', repeat('c', 64));
reset role;
select tests.authenticate_as(:'author');
select is((select acknowledged from public.draft_files(:'draft') where id = :'second'), false, 'a new file has a new report');
select throws_ok(format('select public.submit_draft(%L, 1)', :'draft'), 'RR067', null, 'which has to be read too');
select public.acknowledge_report(:'second', true);
select lives_ok(format('select public.submit_draft(%L, 1)', :'draft'), 'then the paper is submitted, whatever the report said');
select throws_ok(pg_temp.read(:'second', false), 'RR062', null, 'and it cannot be taken back');

-- ---- Where it is not asked for --------------------------------------------------------
select tests.clear_authentication();
select pg_temp.draft(:'ven', :'author', :'coauthor', :'stype') as advised \gset
select pg_temp.file(:'advised', :'ms', 'pdf', :'author') \gset unused_
select pg_temp.draft(:'ven', :'author', :'coauthor', :'stype') as unasked \gset
select pg_temp.file(:'unasked', :'ms', 'pdf', :'author') \gset unused_
update public.venues set pdf_reports = 'advice' where id = :'ven';
select tests.authenticate_as(:'author');
select lives_ok(format('select public.submit_draft(%L, 1)', :'advised'), 'advice need not be read');
select tests.clear_authentication();
update public.venues set pdf_reports = 'off' where id = :'ven';
select tests.authenticate_as(:'author');
select lives_ok(format('select public.submit_draft(%L, 1)', :'unasked'), 'nor a report that is off');
select throws_ok('select acknowledged_at from public.submission_files', '42501', null, 'nobody reads the table directly');

select * from finish();
rollback;
