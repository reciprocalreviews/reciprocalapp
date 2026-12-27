-- The files a venue that reviews papers here asks its authors for (#59, #292): admins define
-- them, any scholar can read them, and turning hosting on starts with a manuscript.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select plan(24);

select tests.clear_authentication();
select tests.create_scholar('fk_steward@test.local', true) as steward \gset
select tests.create_scholar('fk_admin@test.local') as admin \gset
select tests.create_scholar('fk_editor@test.local') as editor \gset
select tests.create_scholar('fk_author@test.local') as author \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_venue(:'cur', array[:'editor']::uuid[]) as other \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_volunteer(:'editor', :'top');
update public.venues set manuscript_id_pattern = 'FK-{number}' where id = :'ven';

-- ---- Turning hosting on --------------------------------------------------------
select tests.authenticate_as(:'steward');
select public.set_venue_hosting_enabled(:'ven', true);
select is(
	(select count(*)::int from public.venue_file_kinds where venueid = :'ven'), 0,
	'letting a venue host asks for nothing yet'
);
select tests.authenticate_as(:'admin');
select lives_ok(format('select public.set_venue_hosts_reviews(%L, true)', :'ven'), 'an admin turns hosting on');
select results_eq(
	format('select name, formats::text[], max_mb, required, audience::text from public.venue_file_kinds where venueid = %L', :'ven'),
	$$ values ('Manuscript', array['pdf'], 50, true, 'assigned') $$,
	'which starts with a required manuscript that reviewers see'
);
update public.venue_file_kinds set name = 'Paper' where venueid = :'ven';
select public.set_venue_hosts_reviews(:'ven', false);
select public.set_venue_hosts_reviews(:'ven', true);
select results_eq(
	format('select name from public.venue_file_kinds where venueid = %L', :'ven'),
	$$ values ('Paper') $$,
	'turning it off and on again keeps what the venue chose'
);

-- ---- What a kind can be ----------------------------------------------------------
select lives_ok(
	format($$ insert into public.venue_file_kinds (venueid, name, formats, rank) values (%L, 'Supplement', '{zip,csv}', 1) $$, :'ven'),
	'an admin adds a kind'
);
select results_eq(
	$$ select required, audience::text, max_mb, guidance from public.venue_file_kinds where name = 'Supplement' $$,
	$$ values (false, 'editors', 50, '') $$,
	'which is optional and for editors until they say otherwise'
);
select throws_ok(
	format($$ insert into public.venue_file_kinds (venueid, name, formats, rank) values (%L, 'Empty', '{}', 2) $$, :'ven'),
	'23514', null, 'a kind takes at least one format'
);
select throws_ok(
	format($$ insert into public.venue_file_kinds (venueid, name, formats, rank) values (%L, 'Null', array[null]::public.file_format[], 2) $$, :'ven'),
	'23514', null, 'and not an unknown one'
);
select throws_ok(
	format($$ insert into public.venue_file_kinds (venueid, name, formats, rank) values (%L, 'Page', '{html}', 2) $$, :'ven'),
	'22P02', null, 'nor a web page'
);
select throws_ok(
	format($$ insert into public.venue_file_kinds (venueid, name, formats, rank) values (%L, '  ', '{pdf}', 2) $$, :'ven'),
	'23514', null, 'it has a name'
);
select throws_ok(
	format($$ insert into public.venue_file_kinds (venueid, name, formats, rank) values (%L, 'SUPPLEMENT', '{pdf}', 2) $$, :'ven'),
	'23505', null, 'that no other kind at the venue has'
);
select throws_ok(
	$$ update public.venue_file_kinds set max_mb = 51 where name = 'Supplement' $$,
	'23514', null, 'no kind takes more than 50 MB'
);
select throws_ok(
	$$ update public.venue_file_kinds set max_mb = 0 where name = 'Supplement' $$,
	'23514', null, 'or nothing at all'
);
select lives_ok(
	$$ update public.venue_file_kinds set guidance = 'Data and code.', audience = 'assigned', required = true, max_mb = 10, formats = '{zip}' where name = 'Supplement' $$,
	'an admin changes everything else about it'
);
select throws_ok(
	format('update public.venue_file_kinds set venueid = %L', :'other'), '42501', null,
	'but not which venue it belongs to'
);
select throws_ok(
	format($$ insert into public.venue_file_kinds (venueid, name, formats, rank) values (%L, 'Theirs', '{pdf}', 0) $$, :'other'),
	'42501', null, 'nor add one to somebody else''s venue'
);

-- ---- Everyone else -----------------------------------------------------------------
select tests.authenticate_as(:'author');
select is(
	(select count(*)::int from public.venue_file_kinds where venueid = :'ven'), 2,
	'any scholar reads what a venue asks for'
);
select throws_ok(
	format($$ insert into public.venue_file_kinds (venueid, name, formats, rank) values (%L, 'Mine', '{pdf}', 5) $$, :'ven'),
	'42501', null, 'only admins add a kind'
);
update public.venue_file_kinds set name = 'Changed' where venueid = :'ven';
select throws_ok('delete from public.venue_file_kinds', '42501', null, 'nobody deletes one directly');
select results_eq(
	format('select name from public.venue_file_kinds where venueid = %L order by rank', :'ven'),
	$$ values ('Paper'), ('Supplement') $$,
	'or change one'
);
select tests.authenticate_as_anon();
select throws_ok('select 1 from public.venue_file_kinds', '42501', null, 'visitors are not shown them');

select tests.authenticate_as(:'admin');
select lives_ok(
	$$ select public.remove_file_kind(id) from public.venue_file_kinds where name = 'Supplement' $$, 'an admin deletes one'
);
select tests.clear_authentication();
select is(
	(select count(*)::int from public.venue_file_kinds where venueid = :'ven'), 1, 'and only that one'
);
select is(
	(select count(*)::int from public.audit_log where tbl = 'venue_file_kinds' and op = 'DELETE' and actor = :'admin'), 1,
	'which the change log records'
);

select * from finish();
rollback;
