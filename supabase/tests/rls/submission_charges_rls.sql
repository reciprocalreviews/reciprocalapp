-- Tests for public.submission_charges, the status of each charge on a submission.
--
-- Authorization model under test: the statuses go to whoever the submission page shows
-- the authors to. That is an author, a venue admin, the submission's priority-0 editor,
-- and an approved assignee none of whose roles on it hide the authors. Everyone else gets
-- no rows. The transactions policy hides these charges from a non-admin Associate Editor,
-- so this RPC is how they find out an author paid.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(11);

-- ---- Fixtures (owner context) -------------------------------------------------
select tests.clear_authentication();
select tests.create_scholar('sc_minter@test.local') as minter \gset
select tests.create_scholar('sc_admin@test.local') as admin \gset
select tests.create_scholar('sc_author@test.local') as author \gset
select tests.create_scholar('sc_editor@test.local') as editor \gset
select tests.create_scholar('sc_ae@test.local') as ae \gset
select tests.create_scholar('sc_offerer@test.local') as volunteer \gset
select tests.create_scholar('sc_reviewer@test.local') as reviewer \gset
select tests.create_scholar('sc_outsider@test.local') as outsider \gset

select tests.create_currency(array[:'minter']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
-- Roles hide the authors by default. The editor's role keeps that default, because
-- priority 0 sees the authors regardless; the Associate Editor's role shows them.
select tests.create_role(:'ven', 0) as editor_role \gset
select tests.create_role(:'ven', 1) as ae_role \gset
update public.roles set anonymous_authors = false where id = :'ae_role';
select tests.create_role(:'ven', 2) as reviewer_role \gset
select tests.create_submission_type(:'ven') as stype \gset

-- The author's charge on each of two submissions, which they paid.
insert into public.transactions (creator, from_scholar, to_venue, tokens, currency, purpose, status)
values (:'author', :'author', :'ven', array[gen_random_uuid()], :'cur', 'charge', 'approved')
returning id as charge \gset
insert into public.transactions (creator, from_scholar, to_venue, tokens, currency, purpose, status)
values (:'author', :'author', :'ven', array[gen_random_uuid()], :'cur', 'charge', 'approved')
returning id as charge2 \gset
-- Inserted directly rather than through tests.create_submission, which leaves the charges
-- empty, and a trigger keeps anyone but the editor from filling them in afterward.
insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions)
values (:'ven', 'sc-1', :'stype', array[:'author']::uuid[], array[1], array[:'charge']::uuid[])
returning id as sub \gset
insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions)
values (:'ven', 'sc-2', :'stype', array[:'author']::uuid[], array[1], array[:'charge2']::uuid[])
returning id as sub2 \gset

select tests.create_assignment(:'ven', :'sub', :'editor', :'editor_role') as a1 \gset
select tests.create_assignment(:'ven', :'sub', :'ae', :'ae_role') as a2 \gset
select tests.create_assignment(:'ven', :'sub', :'volunteer', :'ae_role', false, true) as a3 \gset
select tests.create_assignment(:'ven', :'sub', :'reviewer', :'reviewer_role') as a4 \gset

-- ---- The Associate Editor ------------------------------------------------------
select tests.authenticate_as(:'ae');
select is(
	(select count(*)::int from public.transactions where id = :'charge'),
	0,
	'the transactions policy hides the charge from a non-admin Associate Editor'
);
select results_eq(
	format('select id, status::text from public.submission_charges(array[%L, %L]::uuid[])', :'sub', :'sub2'),
	format('values (%L::uuid, %L::text)', :'charge', 'approved'),
	'an Associate Editor sees the status of the charges on their submission, and no other'
);

-- ---- Others who may see the authors -------------------------------------------
select tests.authenticate_as(:'editor');
select is(
	(select count(*)::int from public.submission_charges(array[:'sub']::uuid[])),
	1,
	'the priority-0 editor sees the charge, even in a role that hides authors'
);
select tests.authenticate_as(:'admin');
select is(
	(select count(*)::int from public.submission_charges(array[:'sub', :'sub2']::uuid[])),
	2,
	'a venue admin sees every charge'
);
select tests.authenticate_as(:'author');
select is(
	(select count(*)::int from public.submission_charges(array[:'sub', :'sub2']::uuid[])),
	2,
	'an author sees their charges'
);

-- ---- Those who may not ---------------------------------------------------------
select tests.authenticate_as(:'reviewer');
select is(
	(select count(*)::int from public.submission_charges(array[:'sub']::uuid[])),
	0,
	'a reviewer in an anonymous-author role sees nothing'
);
select tests.authenticate_as(:'volunteer');
select is(
	(select count(*)::int from public.submission_charges(array[:'sub']::uuid[])),
	0,
	'an unapproved volunteer sees nothing'
);
select tests.authenticate_as(:'outsider');
select is(
	(select count(*)::int from public.submission_charges(array[:'sub']::uuid[])),
	0,
	'an unrelated scholar sees nothing'
);

-- An Associate Editor who also holds an anonymous-author role here sees what the page
-- shows them: no authors, so no charges.
select tests.clear_authentication();
select tests.create_assignment(:'ven', :'sub', :'ae', :'reviewer_role') as a5 \gset
select tests.authenticate_as(:'ae');
select is(
	(select count(*)::int from public.submission_charges(array[:'sub']::uuid[])),
	0,
	'an assignee who also holds an anonymous-author role on the submission sees nothing'
);

-- ---- anon -----------------------------------------------------------------------
select tests.authenticate_as_anon();
select throws_ok(
	format('select * from public.submission_charges(array[%L]::uuid[])', :'sub'),
	'42501',
	null,
	'anon cannot call submission_charges'
);
select tests.clear_authentication();
select ok(
	not has_function_privilege('anon', 'public.submission_charges(uuid[])', 'EXECUTE'),
	'anon holds no EXECUTE on submission_charges'
);

select * from finish();
rollback;
