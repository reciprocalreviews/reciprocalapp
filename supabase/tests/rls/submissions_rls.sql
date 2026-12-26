-- RLS tests for public.submissions.
--
-- Authorization model under test:
--   SELECT  authors, accepted volunteers on a role that takes offers at the venue (only
--           while it is open to volunteers, unless they hold an assignment on it), and
--           scholars with an approved assignment to the submission. Approving a
--           role does NOT by itself confer sight of the submissions that role is
--           assigned to -- the approver must be seated on the submission.
--   INSERT  anyone authenticated may create a submission.
--   UPDATE  authors, or scholars with an approved priority-0 role assignment.
--   DELETE  no one (denied by policy AND the table privilege is revoked, since
--           deletion would destroy the submission's assignment history).
--   IMMUTABILITY  status/completed_at are revoked from authenticated at the
--           column level: even a permitted updater (an author) gets 42501.
--   AUTHOR-LIST LOCK  the enforce_submission_author_edits trigger forbids any
--           non-priority-0 actor (e.g. an author) from changing
--           authors/payments/transactions; a priority-0 assigned scholar may.
--   VOLUNTEERING  offers_closed is out of the column grant, so no client may write it
--           directly, not even the editor; set_submission_open_to_volunteers does
--           (see rpc/submission_open_to_volunteers.sql).

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(28);

-- ---- Fixtures (owner context) -------------------------------------------------
select tests.clear_authentication();
select tests.create_scholar('sub_author@test.local')   as author    \gset
select tests.create_scholar('sub_offerer@test.local')   as volunteer    \gset
select tests.create_scholar('sub_assigned@test.local') as assigned  \gset
select tests.create_scholar('sub_prio0@test.local')    as prio0     \gset
select tests.create_scholar('sub_admin@test.local')    as admin     \gset
select tests.create_scholar('sub_minter@test.local')   as minter    \gset
select tests.create_scholar('sub_outsider@test.local') as outsider  \gset

-- Currency minter and venue admin are DISTINCT scholars here; the overlap is permitted
-- but nothing in this file turns on it.
select tests.create_currency(array[:'minter']::uuid[])                  as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[])              as ven \gset
select tests.create_submission_type(:'ven')                            as styp \gset

-- A role that takes offers at the venue + an accepted volunteer on it.
select tests.create_role(:'ven', 1, null, true, false)                  as takes_offers_role \gset
select tests.create_volunteer(:'volunteer', :'takes_offers_role', 'accepted')  as takes_offers_vol  \gset

-- A non-priority-0 role used for the plain "assigned scholar" SELECT case.
select tests.create_role(:'ven', 2, null, false, false)                 as review_role \gset
-- A priority-0 role used for the editor (priority-0) UPDATE / author-lock cases.
select tests.create_role(:'ven', 0, null, false, false)                 as editor_role \gset

-- An approver role and the role it approves, for the "approving a role is not the
-- same as approving THIS submission" cases below. Priority is deliberately non-zero:
-- a priority-0 volunteer sees the whole venue through isPriorityZero, which would
-- mask what these two tests are actually asking.
select tests.create_role(:'ven', 3, null, false, false)                 as ae_role    \gset
select tests.create_role(:'ven', 4, :'ae_role', false, false)           as child_role \gset

-- Two volunteers on the approving role. Neither volunteers on the role that takes offers,
-- which would grant venue-wide sight on its own.
select tests.create_scholar('sub_unseated_ae@test.local')               as unseated_ae \gset
select tests.create_scholar('sub_child@test.local')                     as child_holder \gset
select tests.create_scholar('sub_seated_ae@test.local')                 as seated_ae   \gset
select tests.create_volunteer(:'unseated_ae', :'ae_role', 'accepted')   as vol_unseated \gset
select tests.create_volunteer(:'seated_ae', :'ae_role', 'accepted')     as vol_seated   \gset

-- The main submission, authored by :author.
select tests.create_submission(:'ven', :'styp', array[:'author']::uuid[]) as sub_main \gset
-- A second submission used solely for the DELETE cases.
select tests.create_submission(:'ven', :'styp', array[:'author']::uuid[]) as sub_del  \gset

-- :assigned has an approved (non-priority-0) assignment to sub_main → may SELECT.
select tests.create_assignment(:'ven', :'sub_main', :'assigned', :'review_role', true, false) as asn_review \gset
-- :prio0 has an approved priority-0 assignment to sub_main → may UPDATE + edit authors.
select tests.create_assignment(:'ven', :'sub_main', :'prio0', :'editor_role', true, false)    as asn_editor \gset
-- Somebody holds the approved-by role on sub_main. This is what used to make the
-- submission visible to every volunteer on :ae_role across the whole venue.
select tests.create_assignment(:'ven', :'sub_main', :'child_holder', :'child_role', true, false) as asn_child \gset
-- :seated_ae actually holds the approving role ON sub_main.
select tests.create_assignment(:'ven', :'sub_main', :'seated_ae', :'ae_role', true, false)    as asn_ae     \gset

-- ---- Policy shape -------------------------------------------------------------
select policies_are(
	'public', 'submissions',
	array[
		'admins, authors, assigned, and volunteers can view submissions',
		'authors and editors can update submissions',
		'submissions cannot be deleted'
	]
);

-- ---- SELECT -------------------------------------------------------------------
select tests.authenticate_as(:'author');
select isnt_empty(
	$$ select 1 from public.submissions where id = $$ || quote_literal(:'sub_main'),
	'an author can see their own submission'
);

select tests.authenticate_as(:'volunteer');
select isnt_empty(
	$$ select 1 from public.submissions where id = $$ || quote_literal(:'sub_main'),
	'an accepted volunteer on a role that takes offers at the venue can see the submission'
);

select tests.authenticate_as(:'assigned');
select isnt_empty(
	$$ select 1 from public.submissions where id = $$ || quote_literal(:'sub_main'),
	'a scholar with an approved assignment can see the submission'
);

-- Regression: an accepted volunteer on a role that approves :child_role, with no
-- assignment of their own on this submission. sub_main has a :child_role assignment,
-- which previously satisfied the venue-wide approver branch and exposed the
-- submission -- and its reviewers -- to every such volunteer at the venue.
select tests.authenticate_as(:'unseated_ae');
select is_empty(
	$$ select 1 from public.submissions where id = $$ || quote_literal(:'sub_main'),
	'approving a role venue-wide does not expose a submission the approver is not seated on'
);

-- The same scholar, seated on this submission in the approving role, does see it.
select tests.authenticate_as(:'seated_ae');
select isnt_empty(
	$$ select 1 from public.submissions where id = $$ || quote_literal(:'sub_main'),
	'an approver seated on the submission can see it'
);

select tests.authenticate_as(:'outsider');
select is_empty(
	$$ select 1 from public.submissions where id = $$ || quote_literal(:'sub_main'),
	'an unrelated scholar cannot see the submission'
);

select tests.authenticate_as_anon();
select is_empty(
	$$ select 1 from public.submissions where id = $$ || quote_literal(:'sub_main'),
	'anonymous visitors cannot see submissions'
);

-- ---- UPDATE (policy branches) -------------------------------------------------
-- An author may update an editable column (title).
select tests.authenticate_as(:'author');
select lives_ok(
	$$ update public.submissions set title = 'by-author' where id = $$ || quote_literal(:'sub_main'),
	'an author can update an editable column on their submission'
);
select tests.clear_authentication();
select is(
	(select title from public.submissions where id = :'sub_main'),
	'by-author',
	'the author edit took effect'
);

-- A priority-0 assigned scholar (editor) may also update.
select tests.authenticate_as(:'prio0');
select lives_ok(
	$$ update public.submissions set title = 'by-editor' where id = $$ || quote_literal(:'sub_main'),
	'a priority-0 assigned scholar (editor) can update the submission'
);

-- An unrelated scholar's UPDATE is filtered by the using clause (0 rows, no error).
select tests.authenticate_as(:'outsider');
update public.submissions set title = 'by-outsider' where id = :'sub_main';
select tests.clear_authentication();
select is(
	(select title from public.submissions where id = :'sub_main'),
	'by-editor',
	'an unrelated scholar cannot update the submission (no-op)'
);

-- ---- UPDATE (immutability of status/completed_at) -----------------------------
-- status is revoked from authenticated at the column level: even an author,
-- who passes the row policy, cannot write it.
select tests.authenticate_as(:'author');
select throws_ok(
	$$ update public.submissions set status = 'done' where id = $$ || quote_literal(:'sub_main'),
	'42501',
	null,
	'status is immutable: even an author cannot set it directly'
);

-- ---- UPDATE (author-list lock trigger) ----------------------------------------
-- An author passes RLS but the enforce_submission_author_edits trigger forbids
-- them from changing the author list (they are not priority-0 assigned).
select tests.authenticate_as(:'author');
select throws_ok(
	$$ update public.submissions
	   set authors = array[ $$ || quote_literal(:'author') || $$, $$ || quote_literal(:'outsider') || $$ ]::uuid[],
	       payments = array[0, 0],
	       transactions = array['00000000-0000-0000-0000-000000000000'::uuid, '00000000-0000-0000-0000-000000000000'::uuid]
	   where id = $$ || quote_literal(:'sub_main'),
	null,
	null,
	'an author cannot change the author list (trigger raises)'
);

-- Not even its editor may rewrite the author list, payments or transactions: only definer
-- functions write them. An editor who could rewrite `transactions` could point a refund at
-- someone else's payment.
select tests.authenticate_as(:'prio0');
select throws_ok(
	$$ update public.submissions
	   set authors = array[ $$ || quote_literal(:'author') || $$, $$ || quote_literal(:'outsider') || $$ ]::uuid[],
	       payments = array[0, 0],
	       transactions = array['00000000-0000-0000-0000-000000000000'::uuid, '00000000-0000-0000-0000-000000000000'::uuid]
	   where id = $$ || quote_literal(:'sub_main'),
	'42501',
	null,
	'a priority-0 assigned scholar cannot change the author list'
);
select tests.clear_authentication();
select isnt(
	(select cardinality(authors) from public.submissions where id = :'sub_main'),
	2,
	'the author list is unchanged'
);

-- offers_closed is not in the column grant: no direct write, by an author or even
-- the editor. The RPC is the only client path.
select tests.authenticate_as(:'author');
select throws_ok(
	$$ update public.submissions set offers_closed = true where id = $$ || quote_literal(:'sub_main'),
	'42501',
	null,
	'an author cannot write offers_closed directly'
);

select tests.authenticate_as(:'prio0');
select throws_ok(
	$$ update public.submissions set offers_closed = true where id = $$ || quote_literal(:'sub_main'),
	'42501',
	null,
	'nor can the editor: offers_closed is written only by the RPC'
);

-- Close it as the owner for the visibility cases below.
select tests.clear_authentication();
update public.submissions set offers_closed = true where id = :'sub_main';
select is(
	(select offers_closed from public.submissions where id = :'sub_main'),
	true,
	'closing volunteering took effect'
);

-- ---- SELECT once it is closed to volunteers ---------------------------------------------
-- A volunteer with no assignment on it no longer sees it...
select tests.authenticate_as(:'volunteer');
select is_empty(
	$$ select 1 from public.submissions where id = $$ || quote_literal(:'sub_main'),
	'a volunteer on a role that takes offers cannot see a submission closed to volunteering'
);

-- ...while a scholar seated on it still does.
select tests.authenticate_as(:'assigned');
select isnt_empty(
	$$ select 1 from public.submissions where id = $$ || quote_literal(:'sub_main'),
	'a seated scholar still sees a submission closed to volunteering'
);

-- A volunteer whose offer is still pending keeps sight of the submission it is on.
select tests.clear_authentication();
select tests.create_assignment(:'ven', :'sub_main', :'volunteer', :'takes_offers_role', false, true) as asn_offer \gset
select tests.authenticate_as(:'volunteer');
select isnt_empty(
	$$ select 1 from public.submissions where id = $$ || quote_literal(:'sub_main'),
	'a volunteer with a pending offer still sees a submission closed to volunteering'
);

-- ---- INSERT -------------------------------------------------------------------
-- Clients create submissions only through create_submission and bulk_import_submissions, which
-- check the authors and take the payment. A direct insert could claim any of it.
select tests.authenticate_as(:'outsider');
select throws_ok(
	$$ insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions)
	   values ( $$ || quote_literal(:'ven') || $$, 'new-ext', $$ || quote_literal(:'styp') || $$,
	            array[ $$ || quote_literal(:'outsider') || $$ ]::uuid[],
	            array[0], array['00000000-0000-0000-0000-000000000000'::uuid]) $$,
	'42501',
	null,
	'a scholar cannot insert a submission directly'
);
select tests.clear_authentication();
reset role;

-- Manuscript IDs are stored trimmed (submissions_externalid_trimmed): lookups match them
-- exactly, so a stray space made a paid submission unfindable.
select throws_ok(
	$$ insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions)
	   values ( $$ || quote_literal(:'ven') || $$, 'spaced-ext ', $$ || quote_literal(:'styp') || $$,
	            array[ $$ || quote_literal(:'outsider') || $$ ]::uuid[],
	            array[0], array['00000000-0000-0000-0000-000000000000'::uuid]) $$,
	'23514',
	null,
	'a manuscript ID with trailing whitespace is refused'
);

select throws_ok(
	$$ insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions)
	   values ( $$ || quote_literal(:'ven') || $$, E'\tspaced-ext', $$ || quote_literal(:'styp') || $$,
	            array[ $$ || quote_literal(:'outsider') || $$ ]::uuid[],
	            array[0], array['00000000-0000-0000-0000-000000000000'::uuid]) $$,
	'23514',
	null,
	'a manuscript ID with leading whitespace is refused'
);

-- Nor can anonymous visitors.
select tests.authenticate_as_anon();
select throws_ok(
	$$ insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions)
	   values ( $$ || quote_literal(:'ven') || $$, 'anon-ext', $$ || quote_literal(:'styp') || $$,
	            array[ $$ || quote_literal(:'outsider') || $$ ]::uuid[],
	            array[0], array['00000000-0000-0000-0000-000000000000'::uuid]) $$,
	'42501',
	null,
	'an anonymous visitor cannot create a submission'
);

-- ---- DELETE -------------------------------------------------------------------
-- The table privilege is revoked, so every client DELETE fails with 42501 —
-- outsiders and venue admins alike.
select tests.authenticate_as(:'outsider');
select throws_ok(
	$$ delete from public.submissions where id = $$ || quote_literal(:'sub_del'),
	'42501',
	null,
	'a non-admin cannot delete a submission'
);

select tests.authenticate_as(:'admin');
select throws_ok(
	$$ delete from public.submissions where id = $$ || quote_literal(:'sub_del'),
	'42501',
	null,
	'a venue admin cannot delete a submission'
);

select * from finish();
rollback;
