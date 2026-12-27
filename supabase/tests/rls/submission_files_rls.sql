-- Files authors send with a paper reviewed here (#59, #292): who can add, open and remove one
-- while it is a draft, what submitting does with them, and that nothing removed is left behind.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select plan(52);

select tests.clear_authentication();
select tests.create_scholar('sf_steward@test.local', true) as steward \gset
select tests.create_scholar('sf_admin@test.local') as admin \gset
select tests.create_scholar('sf_author@test.local') as author \gset
select tests.create_scholar('sf_coauthor@test.local') as coauthor \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_venue(:'cur', array[:'steward']::uuid[]) as other \gset
select tests.create_submission_type(:'ven', 0) as stype \gset
update public.venues
set hosting_enabled = true, manuscript_id_pattern = 'SF-{number}', hosts_reviews = true, slug = 'file-tests'
where id = :'ven';
insert into public.venue_file_kinds (venueid, name, formats, max_mb, required, audience, rank) values
	(:'ven', 'Manuscript', '{pdf}', 10, true, 'assigned', 0),
	(:'ven', 'Supplement', '{zip,jpg}', 50, false, 'editors', 1),
	(:'other', 'Elsewhere', '{pdf}', 50, false, 'editors', 0);
select id as ms from public.venue_file_kinds where venueid = :'ven' and rank = 0 \gset
select id as supp from public.venue_file_kinds where venueid = :'ven' and rank = 1 \gset
select id as foreign_kind from public.venue_file_kinds where venueid = :'other' \gset

insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people)
values (:'ven', :'author', :'stype', 'A method', 'What it does.', jsonb_build_array(
	jsonb_build_object('scholar', :'author', 'payment', 0), jsonb_build_object('scholar', :'coauthor', 'payment', 0)
)) returning id as draft \gset

-- ---- The bucket ----------------------------------------------------------------------
select results_eq(
	$$ select public, file_size_limit, 'text/html' = any (allowed_mime_types), cardinality(allowed_mime_types) from storage.buckets where id = 'submission-files' $$,
	$$ values (false, 52428800::bigint, false, 9) $$,
	'files are kept in a private bucket of 50 MB files and nine formats'
);
select is(
	(select count(*)::int from pg_policies where schemaname = 'storage'), 0,
	'which no policy opens to anyone'
);

-- ---- Starting an upload -----------------------------------------------------------------
create function pg_temp.start (_d uuid, _k uuid, _n text, _s bigint) returns text language sql as $$
	select format('select public.start_file_upload(%L, %L, %L, %s)', _d, _k, _n, _s)
$$;
grant execute on function pg_temp.start (uuid, uuid, text, bigint) to authenticated, anon;
select tests.authenticate_as_anon();
select throws_ok(pg_temp.start(:'draft', :'ms', 'a.pdf', 5), '42501', null, 'a visitor cannot upload');
select tests.authenticate_as(:'coauthor');
select throws_ok(pg_temp.start(:'draft', :'ms', 'a.pdf', 5), 'RR049', null, 'nor a listed co-author, to a draft that is not theirs');
select tests.authenticate_as(:'admin');
select throws_ok(pg_temp.start(:'draft', :'ms', 'a.pdf', 5), 'RR049', null, 'nor an admin');
select tests.authenticate_as(:'author');
select throws_ok(pg_temp.start(:'draft', :'foreign_kind', 'a.pdf', 5), 'RR060', null, 'the kind is one of this venue''s');
select throws_ok(pg_temp.start(:'draft', :'ms', 'a.zip', 5), 'RR060', null, 'in a format it takes');
select throws_ok(pg_temp.start(:'draft', :'ms', 'paper.pdf.html', 5), 'RR060', null, 'going by the end of the name');
select throws_ok(pg_temp.start(:'draft', :'ms', 'pdf', 5), 'RR060', null, 'which has to have one');
select throws_ok(pg_temp.start(:'draft', :'ms', 'a.pdf', 10485761), 'RR060', null, 'no larger than the kind allows');
select throws_ok(pg_temp.start(:'draft', :'ms', 'a.pdf', 0), 'RR060', null, 'and not empty');
select public.start_file_upload(:'draft', :'ms', 'Ann''s paper.PDF', 10485760) as first \gset
select public.start_file_upload(:'draft', :'supp', 'photo.jpeg', 100) as photo \gset
select throws_ok('select 1 from public.submission_files', '42501', null, 'nobody reads the table directly');
select throws_ok('select 1 from public.file_downloads', '42501', null, 'or the log of downloads');
select is((select count(*)::int from public.draft_files(:'draft')), 0, 'an unfinished upload is not listed');
select throws_ok(format('select * from public.open_file(%L)', :'first'), 'RR062', null, 'and cannot be opened');

-- ---- Finishing one --------------------------------------------------------------------------
select results_eq(
	format('select format::text, size from public.check_file_upload(%L)', :'first'), $$ values ('pdf', 10485760::bigint) $$,
	'its uploader asks for it to be checked'
);
select throws_ok(
	format($$ select public.finish_file_upload(%L, 'abc') $$, :'first'), '42501', null,
	'but cannot say that it passed'
);
select throws_ok(format('select public.reject_file_upload(%L)', :'first'), '42501', null, 'or that it failed');
select tests.authenticate_as(:'coauthor');
select throws_ok(format('select * from public.check_file_upload(%L)', :'first'), 'RR062', null, 'nobody else can ask');
select tests.clear_authentication();
set local role service_role;
select lives_ok(
	format($$ select public.finish_file_upload(%L, repeat('a', 64)) $$, :'first'), 'the server says that it passed'
);
select public.finish_file_upload(:'photo', repeat('b', 64));
reset role;
select tests.authenticate_as(:'author');
select results_eq(
	format('select original_name, format::text, size from public.draft_files(%L) order by size desc', :'draft'),
	$$ values ('Ann''s paper.PDF', 'pdf', 10485760::bigint), ('photo.jpeg', 'jpg', 100::bigint) $$,
	'the author sees what they uploaded, whatever the case or spelling of its ending'
);
select throws_ok(format('select * from public.check_file_upload(%L)', :'first'), 'RR062', null, 'a finished upload is not checked twice');

-- ---- Opening one -------------------------------------------------------------------------------
select results_eq(
	format('select name from public.open_file(%L)', :'first'), $$ values ('Ann''s paper.PDF') $$,
	'the author opens their own, under its own name'
);
select tests.authenticate_as(:'coauthor');
select throws_ok(format('select * from public.open_file(%L)', :'first'), 'RR062', null, 'a co-author cannot open a draft''s file');
select is((select count(*)::int from public.draft_files(:'draft')), 0, 'or see that there is one');
select tests.authenticate_as(:'admin');
select throws_ok(format('select * from public.open_file(%L)', :'first'), 'RR062', null, 'nor can an admin');
select tests.authenticate_as(:'steward');
select throws_ok(format('select * from public.open_file(%L)', :'first'), 'RR062', null, 'nor a steward');
select tests.authenticate_as_anon();
select throws_ok(format('select * from public.open_file(%L)', :'first'), '42501', null, 'nor a visitor');
select tests.clear_authentication();
select results_eq(
	'select file, scholar from public.file_downloads where at = now()',
	format('values (%L::uuid, %L::uuid)', :'first', :'author'),
	'the one that worked is logged, and only that one'
);

-- ---- Replacing and removing -------------------------------------------------------------------------
select tests.authenticate_as(:'author');
select public.start_file_upload(:'draft', :'ms', 'second.pdf', 50) as second \gset
select is((select count(*)::int from public.draft_files(:'draft')), 2, 'the old file stays until the new one arrives');
select tests.clear_authentication();
set local role service_role;
select public.finish_file_upload(:'second', repeat('c', 64));
reset role;
select is(
	(select array_agg(original_name) from public.submission_files where draft = :'draft' and kind = :'ms'),
	array['second.pdf'], 'which then takes its place'
);
select is((select count(*)::int from public.deleted_files where id = :'first' and removed_at is null), 1, 'and the old one waits to be removed');
select tests.authenticate_as(:'coauthor');
select throws_ok(format('select public.remove_draft_file(%L)', :'photo'), 'RR062', null, 'nobody else removes a file');
select tests.authenticate_as(:'author');
select lives_ok(format('select public.remove_draft_file(%L)', :'photo'), 'its author does');
select throws_ok('select 1 from public.deleted_files', '42501', null, 'nobody reads what was deleted');

-- ---- A kind a venue stops taking ----------------------------------------------------------------------
select public.start_file_upload(:'draft', :'supp', 'data.zip', 9) as data \gset
select tests.authenticate_as(:'author');
select throws_ok(format('select public.remove_file_kind(%L)', :'supp'), 'RR006', null, 'only an admin stops taking a kind');
select tests.authenticate_as(:'admin');
select throws_ok(format('delete from public.venue_file_kinds where id = %L', :'supp'), '42501', null, 'and not by deleting it directly');
select lives_ok(format('select public.remove_file_kind(%L)', :'supp'), 'they stop taking one that only drafts have');
select tests.clear_authentication();
select is((select count(*)::int from public.venue_file_kinds where id = :'supp'), 0, 'which goes');
select is((select count(*)::int from public.deleted_files where id = :'data'), 1, 'with the drafts'' files');

-- ---- Submitting --------------------------------------------------------------------------------------------
select tests.authenticate_as(:'author');
select public.start_file_upload(:'draft', :'ms', 'third.pdf', 60) as third \gset
select public.remove_draft_file(:'second');
select throws_ok(format('select public.submit_draft(%L, 1)', :'draft'), 'RR051', null, 'a required file has to have arrived');
select tests.clear_authentication();
set local role service_role;
select public.finish_file_upload(:'third', repeat('d', 64));
reset role;
update public.venue_file_kinds set formats = '{docx}' where id = :'ms';
select tests.authenticate_as(:'author');
select throws_ok(format('select public.submit_draft(%L, 1)', :'draft'), 'RR051', null, 'in a format the venue still takes');
select tests.clear_authentication();
update public.venue_file_kinds set formats = '{pdf}' where id = :'ms';
select tests.authenticate_as(:'author');
select public.start_file_upload(:'draft', :'ms', 'late.pdf', 70) as late \gset
select lives_ok(format('select public.submit_draft(%L, 1)', :'draft'), 'then the paper is submitted');
select tests.clear_authentication();
select results_eq(
	format('select f.id, f.version, s.authors[1] from public.submission_files f join public.submissions s on s.id = f.submission where f.kind = %L', :'ms'),
	format('values (%L::uuid, 1, %L::uuid)', :'third', :'author'),
	'its file goes with it, as the first version'
);
set local role service_role;
select throws_ok(format($$ select public.finish_file_upload(%L, repeat('e', 64)) $$, :'late'), 'RR062', null, 'an upload still under way does not');
reset role;
select tests.authenticate_as(:'author');
select throws_ok(format('select public.remove_draft_file(%L)', :'third'), 'RR062', null, 'and a submitted file is not removed');
select tests.authenticate_as(:'admin');
select public.remove_file_kind(:'ms');
select tests.clear_authentication();
select is((select retired from public.venue_file_kinds where id = :'ms'), true, 'a kind that papers have is retired instead');

-- ---- Limits, clean up and erasure -------------------------------------------------------------------------------
insert into public.submission_drafts (venue, creator, title) values (:'ven', :'author', 'Another') returning id as another \gset
insert into public.venue_file_kinds (venueid, name, formats, rank) values (:'ven', 'Manuscript', '{pdf}', 0) returning id as again \gset
select tests.authenticate_as(:'author');
select count(public.start_file_upload(:'another', :'again', 'x.pdf', 1)) from generate_series(1, 30) \gset
select throws_ok(pg_temp.start(:'another', :'again', 'x.pdf', 1), 'RR061', null, 'there is a limit on unfinished uploads');
select tests.clear_authentication();
update public.submission_files set created_at = now() - interval '25 hours' where draft = :'another';
select private.sweep_files();
select is((select count(*)::int from public.submission_files where draft = :'another'), 0, 'which are given up after a day');
set local role service_role;
select public.files_removed(array[:'first']::uuid[]);
reset role;
select is((select removed_at is not null from public.deleted_files where id = :'first'), true, 'the record of a removed file is kept');

select tests.authenticate_as(:'author');
select is(
	(select jsonb_array_length(e -> 'submission_files') + jsonb_array_length(e -> 'file_downloads') from public.export_scholar_data() e), 1,
	'a scholar''s data lists their files and downloads'
);
select public.erase_scholar();
select tests.clear_authentication();
select results_eq(
	format('select uploader, original_name from public.submission_files where id = %L', :'third'), $$ values (null::uuid, '') $$,
	'erasing an account keeps a submitted file and forgets who sent it'
);

select * from finish();
rollback;
