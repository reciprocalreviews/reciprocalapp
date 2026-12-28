-- Accessible versions of a paper's PDFs, and asking for one (#59, #293): who can add, open and ask
-- for one, that an open request unlocks nothing else, and that nothing says who asked.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select plan(68);

select tests.clear_authentication();
alter table public.emails disable trigger send_on_email_insert;
select tests.create_scholar('av_steward@test.local', true) as steward \gset
select tests.create_scholar('av_admin@test.local') as admin \gset
select tests.create_scholar('av_editor@test.local') as editor \gset
select tests.create_scholar('av_author@test.local') as author \gset
select tests.create_scholar('av_coauthor@test.local') as coauthor \gset
select tests.create_scholar('av_reviewer@test.local') as reviewer \gset
select tests.create_scholar('av_second@test.local') as second \gset
select tests.create_scholar('av_conflicted@test.local') as conflicted \gset
select tests.create_scholar('av_offered@test.local') as offered \gset
select tests.create_scholar('av_outsider@test.local') as outsider \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'steward']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as rev \gset
update public.roles set approver = :'top', takes_offers = true, anonymous_authors = true where id = :'rev';
select tests.create_volunteer(:'editor', :'top');
select tests.create_volunteer(s, :'rev') from unnest(array[:'reviewer', :'second', :'conflicted', :'offered']::uuid[]) s;
select tests.create_submission_type(:'ven', 0) as stype \gset
update public.venues
set hosting_enabled = true, manuscript_id_pattern = 'AV-{number}', hosts_reviews = true, review_waits_for_payment = false
where id = :'ven';
delete from public.venue_file_kinds where venueid = :'ven';
insert into public.venue_file_kinds (venueid, name, formats, max_mb, required, audience, rank) values
	(:'ven', 'Manuscript', '{pdf,zip}', 10, true, 'assigned', 0),
	(:'ven', 'Cover letter', '{pdf}', 10, false, 'editors', 1),
	(:'ven', 'Data', '{csv}', 10, false, 'assigned', 2);
select id as ms from public.venue_file_kinds where venueid = :'ven' and rank = 0 \gset
select id as cover from public.venue_file_kinds where venueid = :'ven' and rank = 1 \gset
select id as data from public.venue_file_kinds where venueid = :'ven' and rank = 2 \gset

create function pg_temp.draft (_ven uuid, _type uuid, _a uuid, _b uuid) returns uuid language sql as $$
	insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people)
	values (_ven, _a, _type, 'Paper', 'Abstract.', jsonb_build_array(
		jsonb_build_object('scholar', _a, 'payment', 0), jsonb_build_object('scholar', _b, 'payment', 0)
	)) returning id
$$;
-- Upload as an author does, and have the server accept it.
create function pg_temp.to_draft (_who uuid, _draft uuid, _kind uuid, _name text, _alternative boolean) returns uuid language plpgsql as $$
declare
	_id uuid;
begin
	perform tests.authenticate_as(_who);
	_id := public.start_file_upload(_draft, _kind, _name, 9, _alternative);
	perform tests.clear_authentication();
	perform public.finish_file_upload(_id, repeat('0', 64));
	return _id;
end;
$$;
create function pg_temp.to_paper (_who uuid, _paper uuid, _kind uuid, _name text, _alternative boolean) returns uuid language plpgsql as $$
declare
	_id uuid;
begin
	perform tests.authenticate_as(_who);
	_id := public.start_version_upload(_paper, _kind, _name, 9, _alternative);
	perform tests.clear_authentication();
	perform public.finish_file_upload(_id, repeat('1', 64));
	return _id;
end;
$$;
create function pg_temp.told (_event text) returns uuid[] language sql as $$
	select coalesce(array_agg(scholar order by scholar), '{}') from public.emails where event = _event
$$;
create function pg_temp.sorted (_ids uuid[]) returns uuid[] language sql as $$ select array_agg(i order by i) from unnest(_ids) i $$;
create function pg_temp.sees (_paper uuid) returns text language sql as $$
	select coalesce(string_agg(left(kind_name, 1) || case when alternative then 'a' else '' end || version, ',' order by kind_name desc, alternative, version), '')
	from public.paper_files(_paper)
$$;
create function pg_temp.holds (_draft uuid) returns text language sql security definer as $$
	select coalesce(string_agg(original_name, ',' order by original_name), '') from public.submission_files where draft = _draft and state = 'ready'
$$;
create function pg_temp.asks (_paper uuid, _kind uuid) returns text language sql as $$ select format('select public.request_accessible_version(%L, %L)', _paper, _kind) $$;
create function pg_temp.starts (_paper uuid, _kind uuid, _name text, _alternative boolean) returns text language sql as $$
	select format('select public.start_version_upload(%L, %L, %L, 9, %L)', _paper, _kind, _name, _alternative)
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

-- ---- In a draft ---------------------------------------------------------------------------
select pg_temp.draft(:'ven', :'stype', :'author', :'coauthor') as draft \gset
select tests.authenticate_as(:'author');
select throws_ok(
	format($$ select public.start_file_upload(%L, %L, 'a.docx', 9, true) $$, :'draft', :'ms'), 'RR060', null,
	'an accessible version needs a PDF to be a version of'
);
select tests.clear_authentication();
select pg_temp.to_draft(:'author', :'draft', :'data', 'd.csv', false);
select tests.authenticate_as(:'author');
select throws_ok(
	format($$ select public.start_file_upload(%L, %L, 'a.docx', 9, true) $$, :'draft', :'data'), 'RR060', null, 'and not another file'
);
select tests.clear_authentication();
select pg_temp.to_draft(:'author', :'draft', :'ms', 'm.pdf', false) as dm \gset
select tests.authenticate_as(:'author');
select throws_ok(
	format($$ select public.start_file_upload(%L, %L, 'a.zip', 9, true) $$, :'draft', :'ms'), 'RR060', null,
	'it is a document, even where the venue takes other files'
);
select throws_ok(
	format($$ select public.start_file_upload(%L, %L, 'a.docx', 9) $$, :'draft', :'ms'), 'RR060', null, 'while the main file still has to be one it takes'
);
select throws_ok(
	format($$ select public.start_file_upload(%L, %L, 'a.docx', 11 * 1048576, true) $$, :'draft', :'ms'), 'RR060', null, 'within the same size'
);
select tests.authenticate_as(:'coauthor');
select throws_ok(
	format($$ select public.start_file_upload(%L, %L, 'a.docx', 9, true) $$, :'draft', :'ms'), 'RR049', null, 'and only from the draft''s writer'
);
select tests.clear_authentication();
select pg_temp.to_draft(:'author', :'draft', :'ms', 'a.docx', true);
select is(pg_temp.holds(:'draft'), 'a.docx,d.csv,m.pdf', 'it sits beside the PDF, in a format of its own');
select pg_temp.to_draft(:'author', :'draft', :'ms', 'b.txt', true);
select is(pg_temp.holds(:'draft'), 'b.txt,d.csv,m.pdf', 'a new one replaces it and not the PDF');
select pg_temp.to_draft(:'author', :'draft', :'ms', 'n.pdf', false) as dm \gset
select is(pg_temp.holds(:'draft'), 'b.txt,d.csv,n.pdf', 'and a new PDF leaves it');
select tests.authenticate_as(:'author');
select results_eq(
	format('select original_name, alternative from public.draft_files(%L) order by 1', :'draft'),
	$$ values ('b.txt', true), ('d.csv', false), ('n.pdf', false) $$, 'its writer can tell them apart'
);
select public.start_file_upload(:'draft', :'ms', 'late.docx', 9, true) as late \gset
select public.remove_draft_file(:'dm');
select is(pg_temp.holds(:'draft'), 'd.csv', 'removing the PDF removes it too');
select tests.clear_authentication();
select throws_ok(format($$ select public.finish_file_upload(%L, repeat('0', 64)) $$, :'late'), 'RR060', null, 'and one on its way is refused');
select pg_temp.to_draft(:'author', :'draft', :'ms', 'm.pdf', false);
select pg_temp.to_draft(:'author', :'draft', :'ms', 'a.docx', true);
select pg_temp.to_draft(:'author', :'draft', :'ms', 'm.zip', false);
select is(pg_temp.holds(:'draft'), 'd.csv,m.zip', 'so does replacing the PDF with something else');

-- ---- Submitting ---------------------------------------------------------------------------
select pg_temp.to_draft(:'author', :'draft', :'ms', 'm.pdf', false) as msfile \gset
select pg_temp.to_draft(:'author', :'draft', :'ms', 'Ann.docx', true);
select pg_temp.to_draft(:'author', :'draft', :'cover', 'c.pdf', false);
select tests.authenticate_as(:'author');
select public.submit_draft(:'draft', 1) ->> 'submission_id' as paper \gset
select is(pg_temp.sees(:'paper'), 'M1,Ma1,D1,C1', 'a paper keeps it, though the venue takes no such format');
select ok(
	(select name ~ '-manuscript-accessible-v1\.docx$' from public.paper_files(:'paper') where alternative), 'under a name that says what it is and not whose'
);
select tests.clear_authentication();
-- A draft whose only manuscript is an accessible version, which nothing here allows.
select pg_temp.draft(:'ven', :'stype', :'author', :'coauthor') as bare \gset
insert into public.submission_files (draft, kind, alternative, original_name, size, format, state, sha256, ready_at)
values (:'bare', :'ms', true, 'a.pdf', 9, 'pdf', 'ready', repeat('0', 64), now());
select tests.authenticate_as(:'author');
select throws_ok(format('select public.submit_draft(%L, 1)', :'bare'), 'RR051', null, 'it does not count as the file a venue requires');

-- ---- Before a reviewer is assigned --------------------------------------------------------
select tests.clear_authentication();
update public.submission_files set ready_at = now() - interval '30 days' where submission = :'paper';
delete from public.emails;
select pg_temp.to_paper(:'coauthor', :'paper', :'ms', 'better.odt', true) as alt2 \gset
update public.submission_files set ready_at = now() - interval '20 days' where id = :'alt2';
select is((select version from public.submission_files where id = :'alt2'), 2, 'a new one has versions of its own');
select is(pg_temp.told('AccessibleVersionAdded'), array[:'editor']::uuid[], 'and its editor is told');
select is(pg_temp.told('NewFileVersion'), '{}'::uuid[], 'once');

-- ---- Who can open it ----------------------------------------------------------------------
update public.submissions set stage = 'checked' where id = :'paper';
insert into public.assignments (venue, submission, scholar, role, approved, offer, confirmed_at)
select :'ven', :'paper', s, :'rev', s <> :'offered', s = :'offered', now() from unnest(array[:'reviewer', :'second', :'conflicted', :'offered']::uuid[]) s;
insert into public.conflicts (submissionid, scholarid, reason) values (:'paper', :'conflicted', 'Friends');
select tests.authenticate_as(:'reviewer');
select is(pg_temp.sees(:'paper'), 'M1,Ma2,D1', 'a reviewer sees the current one beside the PDF');
select lives_ok(format('select * from public.open_file(%L)', :'alt2'), 'and can open it');
select is((select original_name from public.paper_files(:'paper') where alternative), null, 'without what its author called it');
select tests.authenticate_as(:'conflicted');
select throws_ok(format('select * from public.open_file(%L)', :'alt2'), 'RR062', null, 'someone with a conflict cannot');
select tests.authenticate_as(:'outsider');
select throws_ok(format('select * from public.open_file(%L)', :'alt2'), 'RR062', null, 'nor an outsider');

-- ---- Once files lock ----------------------------------------------------------------------
select tests.authenticate_as(:'author');
select throws_ok(pg_temp.starts(:'paper', :'ms', 'a.docx', true), 'RR063', null, 'without a request, the files lock it too');

-- ---- Asking -------------------------------------------------------------------------------
select throws_ok(pg_temp.asks(:'paper', :'ms'), 'RR062', null, 'an author cannot ask');
select tests.authenticate_as(:'outsider');
select throws_ok(pg_temp.asks(:'paper', :'ms'), 'RR062', null, 'nor an outsider');
select tests.authenticate_as(:'offered');
select throws_ok(pg_temp.asks(:'paper', :'ms'), 'RR062', null, 'nor someone who only offered');
select tests.authenticate_as(:'conflicted');
select throws_ok(pg_temp.asks(:'paper', :'ms'), 'RR062', null, 'nor someone with a conflict');
select tests.authenticate_as(:'admin');
select throws_ok(pg_temp.asks(:'paper', :'ms'), 'RR062', null, 'nor an admin who is not assigned');
select tests.authenticate_as_anon();
select throws_ok(pg_temp.asks(:'paper', :'ms'), '42501', null, 'nor a visitor');
select tests.authenticate_as(:'reviewer');
select throws_ok(pg_temp.asks(:'paper', :'cover'), 'RR062', null, 'a reviewer cannot ask about a file they cannot open');
select throws_ok(pg_temp.asks(:'paper', :'data'), 'RR062', null, 'or one that is not a PDF');
select is((select count(*)::int from public.accessibility_request(:'paper')), 0, 'and is told of no request yet');
select tests.clear_authentication();
delete from public.emails;
select count(*) as logs from public.audit_log \gset
select tests.authenticate_as(:'reviewer');
select lives_ok(pg_temp.asks(:'paper', :'ms'), 'they can ask about one they can open');
select throws_ok(pg_temp.asks(:'paper', :'ms'), 'RR069', null, 'once at a time');
select tests.authenticate_as(:'second');
select results_eq(
	format('select kind, state::text from public.accessibility_request(%L)', :'paper'), format('select %L::uuid, %L', :'ms', 'open'),
	'another reviewer sees that somebody has'
);
select throws_ok(pg_temp.asks(:'paper', :'ms'), 'RR069', null, 'and cannot ask as well');
select tests.clear_authentication();
select is(
	pg_temp.told('AccessibleVersionRequested'), pg_temp.sorted(array[:'author', :'coauthor', :'editor']::uuid[]), 'the authors and the editor are told, once'
);

-- ---- Nothing says who asked ----------------------------------------------------------------
select is(
	(select count(*)::int from public.emails where sender is not null or args::text like '%' || :'reviewer' || '%' or message is not null), 0,
	'not the emails'
);
select is(
	(select count(*)::int from public.accessibility_requests r where to_jsonb(r)::text like '%' || :'reviewer' || '%'), 0, 'not the request'
);
select is((select count(*)::int from public.audit_log), :'logs'::int, 'not the change log');
select is(
	(select count(*)::int from pg_publication_tables where tablename = 'accessibility_requests'), 0, 'not live updates'
);
select tests.authenticate_as(:'steward');
select throws_ok('select * from public.accessibility_requests', '42501', null, 'and a steward cannot read the requests');
select is((select count(*)::int from public.accessibility_request(:'paper')), 1, 'only, as an admin here, that there is one');
select tests.authenticate_as(:'outsider');
select is((select count(*)::int from public.accessibility_request(:'paper')), 0, 'which an outsider is not told');
select tests.authenticate_as(:'conflicted');
select is((select count(*)::int from public.accessibility_request(:'paper')), 0, 'nor someone with a conflict');
select tests.authenticate_as_anon();
select throws_ok(format('select * from public.accessibility_request(%L)', :'paper'), '42501', null, 'nor a visitor');

-- ---- What a request unlocks ----------------------------------------------------------------
select tests.authenticate_as(:'author');
select is((select state::text from public.accessibility_request(:'paper')), 'open', 'an author sees the request');
select is(public.files_status(:'paper')::text, 'locked', 'the files stay locked');
select throws_ok(pg_temp.starts(:'paper', :'ms', 'm.pdf', false), 'RR063', null, 'so the PDF cannot be replaced');
select throws_ok(pg_temp.starts(:'paper', :'cover', 'c.docx', true), 'RR063', null, 'nor an accessible version of another file added');
select tests.authenticate_as(:'editor');
select public.allow_new_files(:'paper', true);
select tests.clear_authentication();
delete from public.emails;
select pg_temp.to_paper(:'author', :'paper', :'ms', 'readable.docx', true) as alt3 \gset
select is(
	pg_temp.told('AccessibleVersionAdded'), pg_temp.sorted(array[:'editor', :'reviewer', :'second']::uuid[]),
	'one of this file can be, and everyone assigned who can open it is told'
);
select tests.authenticate_as(:'author');
select is((select state::text from public.accessibility_request(:'paper')), 'added', 'which answers the request');
select is(public.files_status(:'paper')::text, 'allowed', 'without using up a new file the editor allowed');
select tests.clear_authentication();
select pg_temp.to_paper(:'author', :'paper', :'ms', 'again.docx', true);
select tests.authenticate_as(:'author');
select is(public.files_status(:'paper')::text, 'locked', 'while one nobody asked for does');
select throws_ok(pg_temp.starts(:'paper', :'ms', 'a.docx', true), 'RR063', null, 'and then they are locked again');

-- ---- Closing a request ---------------------------------------------------------------------
select tests.clear_authentication();
update public.accessibility_requests set closed_at = now() - interval '1 day' where submission = :'paper';
select tests.authenticate_as(:'editor');
select lives_ok(pg_temp.asks(:'paper', :'cover'), 'an editor assigned to it can ask too, about any PDF');
select tests.authenticate_as(:'reviewer');
select is((select state::text from public.accessibility_request(:'paper')), 'added', 'a reviewer is not told of a request about a file they cannot open');
select throws_ok(format('select public.close_accessibility_request(%L)', :'paper'), '42501', null, 'or able to close one');
select tests.authenticate_as(:'author');
select throws_ok(format('select public.close_accessibility_request(%L)', :'paper'), '42501', null, 'nor is an author');
select public.start_version_upload(:'paper', :'cover', 'c.docx', 9, true) as slow \gset
select tests.authenticate_as(:'editor');
select lives_ok(format('select public.close_accessibility_request(%L)', :'paper'), 'its editor is');
select is((select state::text from public.accessibility_request(:'paper')), 'closed', 'which is said');
select tests.clear_authentication();
select throws_ok(format($$ select public.finish_file_upload(%L, repeat('0', 64)) $$, :'slow'), 'RR063', null, 'and stops a version on its way');

-- ---- Withdrawal ----------------------------------------------------------------------------
select tests.authenticate_as(:'reviewer');
select public.request_accessible_version(:'paper', :'ms');
select tests.authenticate_as(:'author');
select public.withdraw_submission(:'paper');
select throws_ok(pg_temp.starts(:'paper', :'ms', 'a.docx', true), 'RR063', null, 'a withdrawn paper takes no accessible version, even one asked for');
select is((select count(*)::int from public.accessibility_request(:'paper')), 0, 'and says nothing of the request');
select tests.authenticate_as(:'reviewer');
select throws_ok(format('select * from public.open_file(%L)', :'alt3'), 'RR062', null, 'its reviewers cannot open the one it had');
select tests.authenticate_as(:'editor');
select throws_ok(pg_temp.asks(:'paper', :'ms'), 'RR068', null, 'and nobody can ask for another');

select * from finish();
rollback;
