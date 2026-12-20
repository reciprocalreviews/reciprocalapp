-- Who wrote a submission is private (#254).
--
-- The submissions SELECT policy admits a venue's volunteers and reviewers to the row, so they
-- can decide what to review, and row-level security cannot hide a column. So `authors`,
-- `payments` and `transactions` are not granted to clients at all: selecting them, or
-- filtering by them, is a permission error. They are read through submission_authors, which
-- answers only for the people can_see_submission_authors admits (an author, a venue admin, a
-- holder of the venue's top role, an approved assignee in no anonymous-author role), and
-- through my_submissions, which answers for the caller's own.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(25);

-- ---- Fixtures (owner context) -------------------------------------------------
select tests.clear_authentication();
select tests.create_scholar('sa_minter@test.local') as minter \gset
select tests.create_scholar('sa_admin@test.local') as admin \gset
select tests.create_scholar('sa_author@test.local') as author \gset
select tests.create_scholar('sa_editor@test.local') as editor \gset
select tests.create_scholar('sa_ae@test.local') as ae \gset
select tests.create_scholar('sa_reviewer@test.local') as reviewer \gset
select tests.create_scholar('sa_offerer@test.local') as offerer \gset
select tests.create_scholar('sa_outsider@test.local') as outsider \gset

select tests.create_currency(array[:'minter']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
-- Roles hide the authors by default. The Associate Editor's role shows them; the reviewer
-- role keeps the default and takes offers, so its volunteers can see the submission itself.
select tests.create_role(:'ven', 0) as editor_role \gset
select tests.create_role(:'ven', 1) as ae_role \gset
update public.roles set anonymous_authors = false where id = :'ae_role';
select tests.create_role(:'ven', 2, null, true) as reviewer_role \gset
select tests.create_submission_type(:'ven') as stype \gset

select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as sub \gset
select tests.create_submission(:'ven', :'stype', array[:'outsider']::uuid[]) as other_sub \gset

-- The editor holds the top role but is not seated on the submission.
select tests.create_volunteer(:'editor', :'editor_role') as v1 \gset
select tests.create_assignment(:'ven', :'sub', :'ae', :'ae_role') as a1 \gset
select tests.create_assignment(:'ven', :'sub', :'reviewer', :'reviewer_role') as a2 \gset
-- An accepted volunteer in a role that takes offers, deciding what to offer on.
select tests.create_volunteer(:'offerer', :'reviewer_role') as v2 \gset

-- ---- A volunteer can see the submission, but not who wrote it -----------------
select tests.authenticate_as(:'offerer');
select is(
	(select count(*)::int from public.submissions where id = :'sub'),
	1,
	'a volunteer in a role that takes offers can see the submission'
);
select is(
	(select title from public.submissions where id = :'sub'),
	'',
	'and read its public columns'
);
select throws_ok(
	format('select authors from public.submissions where id = %L', :'sub'),
	'42501',
	null,
	'but cannot select its authors'
);
select throws_ok(
	format('select id from public.submissions where %L = any (authors)', :'author'),
	'42501',
	null,
	'nor filter submissions by author'
);
select throws_ok(
	'select * from public.submissions',
	'42501',
	null,
	'nor select every column'
);
select throws_ok(
	format('select payments, transactions from public.submissions where id = %L', :'sub'),
	'42501',
	null,
	'nor the payments and charges that line up with the authors'
);
select is(
	(select count(*)::int from public.submission_authors(array[:'sub']::uuid[])),
	0,
	'and submission_authors tells them nothing'
);

-- ---- Others who may not see the authors ---------------------------------------
select tests.authenticate_as(:'reviewer');
select is(
	(select count(*)::int from public.submission_authors(array[:'sub']::uuid[])),
	0,
	'a reviewer in an anonymous-author role sees no authors'
);
select throws_ok(
	format('select authors from public.submissions where id = %L', :'sub'),
	'42501',
	null,
	'and cannot select them directly'
);
select tests.authenticate_as(:'outsider');
select is(
	(select count(*)::int from public.submission_authors(array[:'sub']::uuid[])),
	0,
	'an unrelated scholar sees no authors'
);

-- ---- Those who may ------------------------------------------------------------
select tests.authenticate_as(:'author');
select results_eq(
	format('select authors from public.submission_authors(array[%L, %L]::uuid[])', :'sub', :'other_sub'),
	format('values (array[%L]::uuid[])', :'author'),
	'an author sees the authors of their own submission, and no other'
);
select tests.authenticate_as(:'admin');
select is(
	(select count(*)::int from public.submission_authors(array[:'sub', :'other_sub']::uuid[])),
	2,
	'a venue admin sees the authors of every submission'
);
select tests.authenticate_as(:'editor');
select is(
	(select count(*)::int from public.submission_authors(array[:'sub']::uuid[])),
	1,
	'a holder of the venue''s top role sees the authors, seated or not'
);
select tests.authenticate_as(:'ae');
select is(
	(select count(*)::int from public.submission_authors(array[:'sub']::uuid[])),
	1,
	'an assignee in a role that shows authors sees them'
);

-- An Associate Editor who also holds an anonymous-author role on it sees what the page
-- shows them: no authors.
select tests.clear_authentication();
select tests.create_assignment(:'ven', :'sub', :'ae', :'reviewer_role') as a3 \gset
select tests.authenticate_as(:'ae');
select is(
	(select count(*)::int from public.submission_authors(array[:'sub']::uuid[])),
	0,
	'an assignee who also holds an anonymous-author role on the submission sees none'
);

-- ---- my_submissions -----------------------------------------------------------
select tests.authenticate_as(:'author');
select results_eq(
	'select id from public.my_submissions()',
	format('values (%L::uuid)', :'sub'),
	'my_submissions returns the caller''s own submissions'
);
select tests.authenticate_as(:'admin');
select is(
	(select count(*)::int from public.my_submissions()),
	0,
	'and nobody else''s, even to a venue admin'
);

-- ---- thanks.author -------------------------------------------------------------
-- A note's author is the submission's author, and its recipients include reviewers in
-- anonymous-author roles, so the column is withheld from clients too.
select tests.clear_authentication();
insert into public.thanks (submission, venue, author, message, status)
values (:'sub', :'ven', :'author', 'Thank you all!', 'approved')
returning id as note \gset
select tests.authenticate_as(:'reviewer');
select is(
	(select message from public.thanks where id = :'note'),
	'Thank you all!',
	'a reviewer can read an approved thank-you note'
);
select throws_ok(
	format('select author from public.thanks where id = %L', :'note'),
	'42501',
	null,
	'but not who wrote it'
);
select is(
	(select count(*)::int from public.my_thanks(:'sub')),
	0,
	'and my_thanks does not count it as theirs'
);
select tests.authenticate_as(:'author');
select results_eq(
	format('select id from public.my_thanks(%L)', :'sub'),
	format('values (%L::uuid)', :'note'),
	'my_thanks finds the author''s own note'
);

-- ---- anon ---------------------------------------------------------------------
select tests.authenticate_as_anon();
select throws_ok(
	format('select authors from public.submissions where id = %L', :'sub'),
	'42501',
	null,
	'anon cannot select authors'
);
select tests.clear_authentication();
select ok(
	not has_function_privilege('anon', 'public.submission_authors(uuid[])', 'EXECUTE'),
	'anon holds no EXECUTE on submission_authors'
);
select ok(
	not has_function_privilege('anon', 'public.my_submissions()', 'EXECUTE'),
	'anon holds no EXECUTE on my_submissions'
);
select ok(
	not has_function_privilege('anon', 'public.can_see_submission_authors(uuid)', 'EXECUTE'),
	'anon holds no EXECUTE on can_see_submission_authors'
);

select * from finish();
rollback;
