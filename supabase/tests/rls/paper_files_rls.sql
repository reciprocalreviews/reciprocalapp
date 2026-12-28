-- The files of a paper submitted here (#59, #292): who can open which versions and under what
-- name, when its authors can add new ones, who is told, and who can see who opened them.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select plan(81);

select tests.clear_authentication();
alter table public.emails disable trigger send_on_email_insert;
select tests.create_scholar('pf_steward@test.local', true) as steward \gset
select tests.create_scholar('pf_steward2@test.local', true) as steward2 \gset
select tests.create_scholar('pf_admin@test.local') as admin \gset
select tests.create_scholar('pf_admin2@test.local') as admin2 \gset
select tests.create_scholar('pf_editor@test.local') as editor \gset
select tests.create_scholar('pf_author@test.local') as author \gset
select tests.create_scholar('pf_coauthor@test.local') as coauthor \gset
select tests.create_scholar('pf_reviewer@test.local') as reviewer \gset
select tests.create_scholar('pf_late@test.local') as late \gset
select tests.create_scholar('pf_other@test.local') as other \gset
select tests.create_scholar('pf_offered@test.local') as offered \gset
select tests.create_scholar('pf_open@test.local') as knows \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'admin2']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as rev \gset
select tests.create_role(:'ven', 2) as named \gset
update public.roles set approver = :'top', takes_offers = true, anonymous_authors = true where id = :'rev';
update public.roles set approver = :'top', anonymous_authors = false where id = :'named';
select tests.create_volunteer(:'editor', :'top');
select tests.create_volunteer(s, :'rev') from unnest(array[:'reviewer', :'late', :'other', :'offered']::uuid[]) s;
select tests.create_volunteer(:'knows', :'named');
select tests.create_submission_type(:'ven', 0) as stype \gset
update public.venues
set hosting_enabled = true, manuscript_id_pattern = 'PF-{number}', hosts_reviews = true, review_waits_for_payment = false
where id = :'ven';
delete from public.venue_file_kinds where venueid = :'ven';
insert into public.venue_file_kinds (venueid, name, formats, max_mb, required, audience, rank) values
	(:'ven', 'Manuscript: Main/File', '{pdf}', 10, true, 'assigned', 0),
	(:'ven', 'Cover letter', '{pdf}', 10, false, 'editors', 1);
select id as ms from public.venue_file_kinds where venueid = :'ven' and rank = 0 \gset
select id as cover from public.venue_file_kinds where venueid = :'ven' and rank = 1 \gset

-- A paper with a manuscript and a cover letter, submitted a month ago.
create function pg_temp.paper (_title text, _ven uuid, _type uuid, _a uuid, _b uuid) returns uuid language plpgsql as $$
declare
	_draft uuid;
	_paper uuid;
begin
	insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people)
	values (_ven, _a, _type, _title, 'Abstract.', jsonb_build_array(
		jsonb_build_object('scholar', _a, 'payment', 0), jsonb_build_object('scholar', _b, 'payment', 0)
	)) returning id into _draft;
	insert into public.submission_files (draft, kind, original_name, size, format, state, sha256, ready_at, uploader)
	select _draft, k.id, 'Ann Author ' || k.rank || '.pdf', 9, 'pdf', 'ready', repeat('0', 64), now() - interval '30 days', _a
	from public.venue_file_kinds k where k.venueid = _ven;
	perform tests.authenticate_as(_a);
	_paper := public.submit_draft(_draft, 1) ->> 'submission_id';
	perform tests.clear_authentication();
	return _paper;
end;
$$;
-- An author adds a version, which the server accepts. Then it is made to have arrived when said,
-- since one transaction has one time.
create function pg_temp.add_version (_author uuid, _paper uuid, _kind uuid, _ago interval) returns uuid language plpgsql as $$
declare
	_id uuid;
begin
	perform tests.authenticate_as(_author);
	_id := public.start_version_upload(_paper, _kind, 'Ann again.pdf', 9);
	perform tests.clear_authentication();
	perform public.finish_file_upload(_id, repeat('1', 64));
	update public.submission_files set ready_at = now() - _ago where id = _id;
	return _id;
end;
$$;
create function pg_temp.assign (_s uuid, _paper uuid, _role uuid, _ven uuid) returns uuid language sql as $$
	insert into public.assignments (venue, submission, scholar, role, approved, confirmed_at) values (_ven, _paper, _s, _role, true, now()) returning id
$$;
create function pg_temp.told (_event text) returns uuid[] language sql as $$
	select coalesce(array_agg(scholar order by scholar), '{}') from public.emails where event = _event
$$;
create function pg_temp.sorted (_ids uuid[]) returns uuid[] language sql as $$
	select array_agg(i order by i) from unnest(_ids) i
$$;
create function pg_temp.logged () returns int language sql security definer as $$ select count(*)::int from public.file_downloads where at = now() $$;
-- What the caller sees, as kind and version, and whether each opens. An empty list if nothing.
create function pg_temp.sees (_paper uuid) returns text language sql as $$
	select coalesce(string_agg(left(kind_name, 1) || version || case when since_assigned then '+' else '' end, ',' order by kind_name desc, version), '')
	from public.paper_files(_paper)
$$;
create function pg_temp.opens (_file uuid) returns text language sql as $$ select format('select * from public.open_file(%L)', _file) $$;
grant execute on all functions in schema pg_temp to authenticated, anon;

select pg_temp.paper('Main', :'ven', :'stype', :'author', :'coauthor') as paper \gset
select pg_temp.paper('Another', :'ven', :'stype', :'author', :'coauthor') as paper2 \gset
select id as ms1 from public.submission_files where submission = :'paper' and kind = :'ms' \gset
select id as cover1 from public.submission_files where submission = :'paper' and kind = :'cover' \gset
select is((select count(*)::int from public.assignments where submission = :'paper' and scholar = :'editor' and approved), 1, 'the paper has an editor');

-- ---- When an assignment was approved ---------------------------------------------------
select isnt((select approved_at from public.assignments where submission = :'paper'), null, 'an approved assignment says since when');
insert into public.assignments (venue, submission, scholar, role, offer, approved_at) values (:'ven', :'paper', :'offered', :'rev', true, now()) returning id as offer \gset
select is((select approved_at from public.assignments where id = :'offer'), null, 'an offer does not, whatever it claims');

-- ---- Before a reviewer is assigned ---------------------------------------------------
select tests.authenticate_as(:'author');
select is(public.files_status(:'paper')::text, 'open', 'its authors can change its files before anyone reviews it');
select is(pg_temp.sees(:'paper'), 'M1,C1', 'and see them all');
select tests.authenticate_as(:'editor');
select is(public.files_status(:'paper')::text, 'open', 'as its editor is told');
select throws_ok(format($$ select public.start_version_upload(%L, %L, 'a.pdf', 9) $$, :'paper', :'ms'), '42501', null, 'but its editor cannot change them');
select tests.authenticate_as(:'offered');
select is(public.files_status(:'paper'), null, 'someone who only offered to review is not told');
select tests.authenticate_as(:'coauthor');
select throws_ok(format($$ select public.start_version_upload(%L, %L, 'a.zip', 9) $$, :'paper', :'ms'), 'RR060', null, 'a new version has to be a file the venue takes');
select tests.authenticate_as(:'author');
select public.start_version_upload(:'paper', :'ms', 'abandoned.pdf', 9) as abandoned \gset
select tests.clear_authentication();
select pg_temp.add_version(:'coauthor', :'paper', :'ms', '20 days') as ms2 \gset
select is((select version from public.submission_files where id = :'ms2'), 2, 'any author can add one, numbered after the last');
select is((select count(*)::int from public.submission_files where submission = :'paper' and kind = :'ms' and state = 'ready'), 2, 'and the last stays');
select is(pg_temp.told('NewFileVersion'), array[:'editor']::uuid[], 'its editor is told');

-- ---- Who can open them ------------------------------------------------------------------
update public.submissions set stage = 'checked' where id in (:'paper', :'paper2');
select pg_temp.assign(:'reviewer', :'paper', :'rev', :'ven') as seat \gset
select pg_temp.assign(:'other', :'paper2', :'rev', :'ven');
select tests.authenticate_as(:'reviewer');
select is(pg_temp.sees(:'paper'), 'M2', 'a reviewer sees the version there was when they were assigned, of what is for them');
select lives_ok(pg_temp.opens(:'ms2'), 'and can open it');
select is(pg_temp.logged(), 1, 'which is logged once');
select throws_ok(pg_temp.opens(:'ms1'), 'RR062', null, 'but not one already replaced');
select throws_ok(pg_temp.opens(:'cover1'), 'RR062', null, 'nor one for editors only');
select is(public.files_status(:'paper'), null, 'nor are they told whether its files are locked');
select results_eq(
	format('select name, original_name from public.paper_files(%L)', :'paper'),
	format('select externalid || %L, null::text from public.submissions where id = %L', '-manuscript-main-file-v2.pdf', :'paper'),
	'it is named for the paper, without what its author called it'
);
select is(
	(select name from public.open_file(:'ms2')), (select name from public.paper_files(:'paper')), 'and saves under that name'
);
select tests.authenticate_as(:'other');
select is(pg_temp.sees(:'paper'), '', 'a reviewer of another paper sees nothing');
select throws_ok(pg_temp.opens(:'ms2'), 'RR062', null, 'and opens nothing');
select tests.authenticate_as(:'offered');
select is(pg_temp.sees(:'paper'), '', 'nor does someone who only offered');
select throws_ok(pg_temp.opens(:'ms2'), 'RR062', null, 'to whom it is refused');
select tests.authenticate_as(:'steward');
select is(pg_temp.sees(:'paper'), '', 'nor a steward');
select throws_ok(pg_temp.opens(:'ms2'), 'RR062', null, 'to whom it is refused');
select tests.authenticate_as_anon();
select throws_ok(format('select * from public.paper_files(%L)', :'paper'), '42501', null, 'nor a visitor');
select throws_ok(pg_temp.opens(:'ms2'), '42501', null, 'to whom it is refused');
select throws_ok(format('select public.files_status(%L)', :'paper'), '42501', null, 'and who cannot ask whether they are locked');
select tests.authenticate_as(:'admin');
select is(pg_temp.sees(:'paper'), 'M1,M2,C1', 'an admin sees every version of every file');
select tests.clear_authentication();
insert into public.conflicts (submissionid, scholarid, reason) values (:'paper', :'admin2', 'Friends');
select tests.authenticate_as(:'admin2');
select is(pg_temp.sees(:'paper'), '', 'but not one with a conflict');
select throws_ok(pg_temp.opens(:'ms2'), 'RR062', null, 'to whom it is refused');
select throws_ok(format('select public.allow_new_files(%L, true)', :'paper'), '42501', null, 'and who cannot unlock them');
select tests.authenticate_as(:'editor');
select is(pg_temp.sees(:'paper'), 'M1,M2,C1', 'its editor sees them all, and is marked nothing that came before them');
select is((select original_name from public.paper_files(:'paper') where version = 2), 'Ann again.pdf', 'with what its author called it');
select is(pg_temp.logged(), 2, 'nobody refused was logged');

-- ---- Once a reviewer is assigned ------------------------------------------------------------
select tests.clear_authentication();
select throws_ok(
	format($$ select public.finish_file_upload(%L, repeat('2', 64)) $$, :'abandoned'), 'RR063', null,
	'an upload under way when a reviewer is assigned is refused'
);
select tests.authenticate_as(:'author');
select is(public.files_status(:'paper')::text, 'locked', 'then the files lock');
select throws_ok(format($$ select public.start_version_upload(%L, %L, 'a.pdf', 9) $$, :'paper', :'ms'), 'RR063', null, 'and authors cannot add one');
select throws_ok(format('select public.allow_new_files(%L, true)', :'paper'), '42501', null, 'or unlock them');
select tests.authenticate_as(:'reviewer');
select throws_ok(format('select public.allow_new_files(%L, true)', :'paper'), '42501', null, 'nor can a reviewer');
select tests.authenticate_as(:'editor');
select lives_ok(format('select public.allow_new_files(%L, true)', :'paper'), 'its editor can');
select lives_ok(format('select public.allow_new_files(%L, true)', :'paper'), 'and it is fine to ask twice');
select is(public.files_status(:'paper')::text, 'allowed', 'so its authors can add one');
select lives_ok(format('select public.allow_new_files(%L, false)', :'paper'), 'and change their mind');
select is(public.files_status(:'paper')::text, 'locked', 'which locks them again');
select public.allow_new_files(:'paper', true);
select throws_ok(format('update public.submissions set new_files_allowed = true where id = %L', :'paper'), '42501', null, 'only through that');
select throws_ok(format('select new_files_allowed from public.submissions where id = %L', :'paper'), '42501', null, 'and nobody reads it directly');
select tests.clear_authentication();
select is(
	pg_temp.told('NewFilesAllowed'), pg_temp.sorted(array[:'author', :'author', :'coauthor', :'coauthor']::uuid[]),
	'its authors are told each time they are unlocked, and only then'
);
delete from public.emails;
select pg_temp.assign(:'offered', :'paper', :'rev', :'ven') as conflicted_seat \gset
insert into public.conflicts (submissionid, scholarid, reason) values (:'paper', :'offered', 'Friends');
select pg_temp.add_version(:'author', :'paper', :'ms', '-1 day') as ms3 \gset
select is(
	pg_temp.told('NewFileVersion'), pg_temp.sorted(array[:'editor', :'reviewer']::uuid[]),
	'everyone assigned is told of a new version, unless they have a conflict'
);
select tests.authenticate_as(:'author');
select is(public.files_status(:'paper')::text, 'locked', 'and the files lock again');
select tests.authenticate_as(:'reviewer');
select is(pg_temp.sees(:'paper'), 'M2,M3+', 'a reviewer keeps the version they started with, and the new one is marked');
select lives_ok(pg_temp.opens(:'ms2'), 'and can open the old one');
select lives_ok(pg_temp.opens(:'ms3'), 'and the new one');
select tests.authenticate_as(:'offered');
select is(pg_temp.sees(:'paper'), '', 'someone assigned who has a conflict sees nothing');
select throws_ok(pg_temp.opens(:'ms3'), 'RR062', null, 'and opens nothing');
select tests.authenticate_as(:'editor');
select public.allow_new_files(:'paper', true);
select tests.clear_authentication();
delete from public.emails;
select pg_temp.add_version(:'author', :'paper', :'cover', '-2 days');
select is(pg_temp.told('NewFileVersion'), array[:'editor']::uuid[], 'reviewers are not told of a file they cannot open');
update public.submission_files set ready_at = now() - interval '1 hour' where id = :'ms3';
select pg_temp.assign(:'late', :'paper', :'rev', :'ven');
select pg_temp.assign(:'knows', :'paper', :'named', :'ven');
select tests.authenticate_as(:'late');
select is(pg_temp.sees(:'paper'), 'M3', 'someone assigned later sees only what was current then');
select tests.authenticate_as(:'knows');
select is((select original_name from public.paper_files(:'paper')), 'Ann again.pdf', 'someone whose role is told the authors sees what they called it');

-- An approval taken back ends access, and a new one starts from then.
select tests.clear_authentication();
update public.assignments set approved = false where id = :'seat';
select tests.authenticate_as(:'reviewer');
select is(pg_temp.sees(:'paper'), '', 'someone no longer assigned sees nothing');
select tests.clear_authentication();
update public.assignments set approved = true, confirmed_at = now() where id = :'seat';
select tests.authenticate_as(:'reviewer');
select is(pg_temp.sees(:'paper'), 'M3', 'and if assigned again, what is current by then');

-- ---- Limits ---------------------------------------------------------------------------------
select tests.clear_authentication();
select pg_temp.paper('Long', :'ven', :'stype', :'author', :'coauthor') as long \gset
insert into public.submission_files (submission, kind, version, original_name, size, format, state, sha256, ready_at)
select :'long', :'ms', v, 'x.pdf', 9, 'pdf', 'ready', repeat('0', 64), now() from generate_series(2, 19) v;
select tests.authenticate_as(:'author');
select public.start_version_upload(:'long', :'ms', 'a.pdf', 9) as twentieth \gset
select public.start_version_upload(:'long', :'ms', 'a.pdf', 9) as extra \gset
select tests.clear_authentication();
select lives_ok(format($$ select public.finish_file_upload(%L, repeat('2', 64)) $$, :'twentieth'), 'a file has up to 20 versions');
select throws_ok(format($$ select public.finish_file_upload(%L, repeat('2', 64)) $$, :'extra'), 'RR064', null, 'and no more, even if started in time');
select tests.authenticate_as(:'author');
select throws_ok(format($$ select public.start_version_upload(%L, %L, 'a.pdf', 9) $$, :'long', :'ms'), 'RR064', null, 'nor can another start');

-- Someone removed from a paper while their file was on its way.
select public.start_version_upload(:'long', :'cover', 'a.pdf', 9) as orphan \gset
select tests.clear_authentication();
alter table public.submissions disable trigger user;
update public.submissions set authors = array[:'coauthor']::uuid[], payments = array[0], transactions = transactions[2:2] where id = :'long';
alter table public.submissions enable trigger user;
select throws_ok(format($$ select public.finish_file_upload(%L, repeat('2', 64)) $$, :'orphan'), 'RR063', null, 'someone who stops being an author cannot finish an upload');

-- ---- The download log ---------------------------------------------------------------------
select externalid as mid from public.submissions where id = :'paper' \gset
select tests.authenticate_as(:'steward');
select is(
	(select count(*)::int from public.file_download_log(:'ven', ' ' || lower(:'mid') || ' ')), 4,
	'a steward sees each download of a paper, looked up by its ID'
);
select results_eq(
	format('select distinct scholar from public.file_download_log(%L, %L)', :'ven', :'mid'), array[:'reviewer']::uuid[], 'and who it was'
);
select throws_ok(format($$ select * from public.file_download_log(%L, 'nope') $$, :'ven'), 'RR065', null, 'or that there is no such paper');
select tests.authenticate_as(:'admin');
select throws_ok(format('select * from public.file_download_log(%L, %L)', :'ven', :'mid'), '42501', null, 'an admin cannot see it');
select tests.authenticate_as(:'editor');
select throws_ok(format('select * from public.file_download_log(%L, %L)', :'ven', :'mid'), '42501', null, 'nor its editor');
select tests.clear_authentication();
insert into public.conflicts (submissionid, scholarid, reason) values (:'paper', :'steward2', 'Friends');
select tests.authenticate_as(:'steward2');
select throws_ok(format('select * from public.file_download_log(%L, %L)', :'ven', :'mid'), 'RR066', null, 'nor a steward with a conflict');
select tests.clear_authentication();
delete from public.conflicts where scholarid = :'steward2';
select pg_temp.assign(:'steward2', :'paper', :'rev', :'ven');
select tests.authenticate_as(:'steward2');
select throws_ok(format('select * from public.file_download_log(%L, %L)', :'ven', :'mid'), 'RR066', null, 'nor one reviewing it');

-- ---- Withdrawal -------------------------------------------------------------------------------
select tests.authenticate_as(:'author');
select public.withdraw_submission(:'paper');
select is(public.files_status(:'paper')::text, 'closed', 'a withdrawn paper takes no files');
select throws_ok(format($$ select public.start_version_upload(%L, %L, 'a.pdf', 9) $$, :'paper', :'ms'), 'RR063', null, 'from its authors');
select is(pg_temp.sees(:'paper'), 'M1,M2,M3,C1,C2', 'who still see them');
select lives_ok(pg_temp.opens(:'ms3'), 'and open them');
select tests.authenticate_as(:'reviewer');
select is(pg_temp.sees(:'paper'), '', 'its reviewers no longer do');
select throws_ok(pg_temp.opens(:'ms3'), 'RR062', null, 'or can');
select tests.authenticate_as(:'editor');
select is(split_part(pg_temp.sees(:'paper'), ',', 1), 'M1', 'its editor still does');
select lives_ok(pg_temp.opens(:'ms3'), 'and can');
select public.allow_new_files(:'paper', true);
select is(public.files_status(:'paper')::text, 'closed', 'but cannot unlock them');

select * from finish();
rollback;
