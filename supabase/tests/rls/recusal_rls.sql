-- Recusal: an author of a submission, and anyone with a declared conflict on it, has no
-- part in handling it -- whatever else they are at the venue.
--
-- Three people who would otherwise have every right over the submission:
--   admin_author    a venue admin who is one of its authors
--   editor_author   a top-role volunteer who is one of its authors, and (as a row from
--                   before this rule) is seated as its editor
--   admin_conflict  a venue admin with a declared conflict on it
--
-- Each must be unable to read who is assigned to it, who offered and what they said, or
-- which names are waiting to be matched; and unable to seat, approve, complete, decline
-- or pay anyone on it, close it, or open it to volunteers.
--
-- Two things must NOT change: open review still shows an author the approved assignees
-- of their own submission, and an admin with no stake in the submission keeps everything.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(51);

-- ---- Fixtures (owner context) -------------------------------------------------
select tests.clear_authentication();

select tests.create_scholar('rec_minter@test.local') as minter \gset
select tests.create_scholar('rec_admin_author@test.local') as admin_author \gset
select tests.create_scholar('rec_editor_author@test.local') as editor_author \gset
select tests.create_scholar('rec_admin_conflict@test.local') as admin_conflict \gset
select tests.create_scholar('rec_admin_clean@test.local') as admin_clean \gset
select tests.create_scholar('rec_reviewer@test.local') as reviewer \gset
select tests.create_scholar('rec_offerer@test.local') as offerer \gset
select tests.create_scholar('rec_outsider@test.local') as outsider \gset

select tests.create_currency(array[:'minter']::uuid[]) as cur \gset
select tests.create_venue(
	:'cur', array[:'admin_author', :'admin_conflict', :'admin_clean']::uuid[]
) as ven \gset

-- Editor (priority 0) approves Reviewer, which takes offers.
select tests.create_role(:'ven', 0, null, false, false) as role_editor \gset
select tests.create_role(:'ven', 1, :'role_editor', true, false) as role_reviewer \gset

select tests.create_volunteer(:'editor_author', :'role_editor', 'accepted') as v_editor_author \gset
select tests.create_volunteer(:'reviewer', :'role_reviewer', 'accepted') as v_reviewer \gset
select tests.create_volunteer(:'offerer', :'role_reviewer', 'accepted') as v_offerer \gset

select tests.create_submission_type(:'ven') as stype \gset
select tests.create_submission(
	:'ven', :'stype', array[:'admin_author', :'editor_author']::uuid[]
) as sub \gset

-- The editor-author seated as editor of their own submission. Nothing creates this row
-- any more; it stands for one made before the rule, which must still buy nothing.
select tests.create_assignment(:'ven', :'sub', :'editor_author', :'role_editor', true, false) as asg_editor \gset

-- A reviewer, assigned and approved; and a volunteer's pending offer with its answer.
select tests.create_assignment(:'ven', :'sub', :'reviewer', :'role_reviewer', true, false) as asg \gset
select tests.create_assignment(:'ven', :'sub', :'offerer', :'role_reviewer', false, true) as offer \gset
insert into public.offer_expertise (assignment, expertise) values (:'offer', 'I know this method');

-- A name waiting to be matched to an account. One per (submission, role), so it sits on
-- the editor role.
insert into public.unmatched_assignments (venue, submission, role, name)
values (:'ven', :'sub', :'role_editor', 'A. Reviewer') returning id as unmatched \gset

insert into public.conflicts (submissionid, scholarid) values (:'sub', :'admin_conflict');

-- A second submission by the same editor-author that nobody edits yet, to claim.
select tests.create_submission(:'ven', :'stype', array[:'editor_author']::uuid[]) as unclaimed \gset

-- ---- An admin with no stake keeps everything ----------------------------------
select tests.authenticate_as(:'admin_clean');
select isnt_empty(
	format('select 1 from public.assignments where id = %L', :'asg'),
	'an admin with no stake sees who is assigned'
);
select isnt_empty(
	format('select 1 from public.offer_expertise where assignment = %L', :'offer'),
	'an admin with no stake sees what a volunteer offered'
);
select isnt_empty(
	format('select 1 from public.unmatched_assignments where id = %L', :'unmatched'),
	'an admin with no stake sees names waiting to be matched'
);
select lives_ok(
	format(
		'insert into public.assignments (venue, submission, scholar, role) values (%L, %L, %L, %L)',
		:'ven', :'sub', :'outsider', :'role_reviewer'
	),
	'an admin with no stake can seat a reviewer'
);
select tests.clear_authentication();
delete from public.assignments where submission = :'sub' and scholar = :'outsider';

-- ---- Reading ------------------------------------------------------------------
select tests.authenticate_as(:'admin_author');
select is_empty(
	format('select 1 from public.assignments where id in (%L, %L)', :'asg', :'offer'),
	'an admin who is an author cannot see who is assigned or offered'
);
select is_empty(
	format('select 1 from public.offer_expertise where assignment = %L', :'offer'),
	'an admin who is an author cannot see what a volunteer offered'
);
select is_empty(
	format('select 1 from public.unmatched_assignments where id = %L', :'unmatched'),
	'an admin who is an author cannot see names waiting to be matched'
);

select tests.authenticate_as(:'editor_author');
select is_empty(
	format('select 1 from public.assignments where id in (%L, %L)', :'asg', :'offer'),
	'an editor who is an author cannot see who is assigned or offered'
);
select is_empty(
	format('select 1 from public.offer_expertise where assignment = %L', :'offer'),
	'an editor who is an author cannot see what a volunteer offered'
);
select is_empty(
	format('select 1 from public.unmatched_assignments where id = %L', :'unmatched'),
	'an editor who is an author cannot see names waiting to be matched'
);

select tests.authenticate_as(:'admin_conflict');
select is_empty(
	format('select 1 from public.assignments where id in (%L, %L)', :'asg', :'offer'),
	'a conflicted admin cannot see who is assigned or offered'
);
select is_empty(
	format('select 1 from public.offer_expertise where assignment = %L', :'offer'),
	'a conflicted admin cannot see what a volunteer offered'
);
select is_empty(
	format('select 1 from public.unmatched_assignments where id = %L', :'unmatched'),
	'a conflicted admin cannot see names waiting to be matched'
);

-- ---- Seating ------------------------------------------------------------------
select tests.authenticate_as(:'admin_author');
select throws_ok(
	format(
		'insert into public.assignments (venue, submission, scholar, role) values (%L, %L, %L, %L)',
		:'ven', :'sub', :'outsider', :'role_reviewer'
	),
	'42501', null,
	'an admin who is an author cannot seat a reviewer'
);
select tests.authenticate_as(:'editor_author');
select throws_ok(
	format(
		'insert into public.assignments (venue, submission, scholar, role) values (%L, %L, %L, %L)',
		:'ven', :'sub', :'outsider', :'role_reviewer'
	),
	'42501', null,
	'an editor who is an author cannot seat a reviewer'
);
select throws_ok(
	format(
		'insert into public.assignments (venue, submission, scholar, role) values (%L, %L, %L, %L)',
		:'ven', :'unclaimed', :'editor_author', :'role_editor'
	),
	'42501', null,
	'an editor cannot claim a submission they wrote'
);
select tests.authenticate_as(:'admin_conflict');
select throws_ok(
	format(
		'insert into public.assignments (venue, submission, scholar, role) values (%L, %L, %L, %L)',
		:'ven', :'sub', :'outsider', :'role_reviewer'
	),
	'42501', null,
	'a conflicted admin cannot seat a reviewer'
);

-- ---- Approving (a write the policy hides is a no-op, so read the row back) ----
select tests.authenticate_as(:'admin_author');
update public.assignments set approved = true where id = :'offer';
select tests.clear_authentication();
select is(
	(select approved from public.assignments where id = :'offer'), false,
	'an admin who is an author cannot approve an offer'
);
select tests.authenticate_as(:'editor_author');
update public.assignments set approved = true where id = :'offer';
select tests.clear_authentication();
select is(
	(select approved from public.assignments where id = :'offer'), false,
	'an editor who is an author cannot approve an offer'
);
select tests.authenticate_as(:'admin_conflict');
update public.assignments set approved = true where id = :'offer';
select tests.clear_authentication();
select is(
	(select approved from public.assignments where id = :'offer'), false,
	'a conflicted admin cannot approve an offer'
);

-- ---- Dismissing a waiting name ------------------------------------------------
select tests.authenticate_as(:'admin_author');
delete from public.unmatched_assignments where id = :'unmatched';
select tests.authenticate_as(:'editor_author');
delete from public.unmatched_assignments where id = :'unmatched';
select tests.authenticate_as(:'admin_conflict');
delete from public.unmatched_assignments where id = :'unmatched';
select tests.clear_authentication();
select isnt_empty(
	format('select 1 from public.unmatched_assignments where id = %L', :'unmatched'),
	'nobody recused can dismiss a name waiting to be matched'
);

-- ---- Functions: decline, complete, pay, open to volunteers --------------------
select tests.authenticate_as(:'admin_author');
select throws_ok(
	format('select public.decline_offer(%L, %L)', :'offer', 'no'),
	null, 'You are not authorized to decline this offer',
	'an admin who is an author cannot decline an offer'
);
select throws_ok(
	format('select public.complete_assignment(%L, %L, %L)', :'asg', 'p', 'm'),
	null, 'You are not authorized to compensate this assignment',
	'an admin who is an author cannot complete an assignment'
);
select throws_ok(
	format('select public.set_submission_open_to_volunteers(%L, false)', :'sub'),
	'42501', null,
	'an admin who is an author cannot close their submission to volunteers'
);

select tests.authenticate_as(:'editor_author');
select throws_ok(
	format('select public.decline_offer(%L, %L)', :'offer', 'no'),
	null, 'You are not authorized to decline this offer',
	'an editor who is an author cannot decline an offer'
);
select throws_ok(
	format('select public.complete_assignment(%L, %L, %L)', :'asg', 'p', 'm'),
	null, 'You are not authorized to compensate this assignment',
	'an editor who is an author cannot complete an assignment'
);
select throws_ok(
	format('select public.set_submission_open_to_volunteers(%L, false)', :'sub'),
	'42501', null,
	'an editor who is an author cannot close their submission to volunteers'
);
select throws_ok(
	format('select public.mark_submission_done(%L, %L, %L)', :'sub', 'p', 'm'),
	'42501', null,
	'an editor who is an author cannot mark their submission done'
);
select throws_ok(
	format(
		'select public.close_submission(%L, %L::uuid[], %L::uuid[], %L, %L)',
		:'sub', '{}', '{}', 'p', 'm'
	),
	'42501', null,
	'an editor who is an author cannot close their submission'
);

select tests.authenticate_as(:'admin_conflict');
select throws_ok(
	format('select public.decline_offer(%L, %L)', :'offer', 'no'),
	null, 'You are not authorized to decline this offer',
	'a conflicted admin cannot decline an offer'
);
select throws_ok(
	format('select public.complete_assignment(%L, %L, %L)', :'asg', 'p', 'm'),
	null, 'You are not authorized to compensate this assignment',
	'a conflicted admin cannot complete an assignment'
);
select throws_ok(
	format('select public.set_submission_open_to_volunteers(%L, false)', :'sub'),
	'42501', null,
	'a conflicted admin cannot close the submission to volunteers'
);

-- Paying work that was missed needs a done submission; the refusal comes first.
select tests.clear_authentication();
update public.submissions set status = 'done' where id = :'sub';
select tests.authenticate_as(:'admin_author');
select throws_ok(
	format(
		'select public.pay_missed_work(%L, %L, %L, %L, %L)',
		:'sub', :'role_reviewer', :'outsider', 'p', 'm'
	),
	'42501', null,
	'an admin who is an author cannot pay missed work on their submission'
);
select tests.authenticate_as(:'editor_author');
select throws_ok(
	format(
		'select public.pay_missed_work(%L, %L, %L, %L, %L)',
		:'sub', :'role_reviewer', :'outsider', 'p', 'm'
	),
	'42501', null,
	'an editor who is an author cannot pay missed work on their submission'
);
select tests.authenticate_as(:'admin_conflict');
select throws_ok(
	format(
		'select public.pay_missed_work(%L, %L, %L, %L, %L)',
		:'sub', :'role_reviewer', :'outsider', 'p', 'm'
	),
	'42501', null,
	'a conflicted admin cannot pay missed work on the submission'
);
select tests.clear_authentication();
update public.submissions set status = 'reviewing' where id = :'sub';

-- ---- Conflicts: who may read and withdraw one ---------------------------------
select tests.authenticate_as(:'admin_conflict');
select isnt_empty(
	format(
		'select 1 from public.conflicts where submissionid = %L and scholarid = %L',
		:'sub', :'admin_conflict'
	),
	'a scholar sees their own conflict'
);
delete from public.conflicts where submissionid = :'sub' and scholarid = :'admin_conflict';
select tests.clear_authentication();
select isnt_empty(
	format(
		'select 1 from public.conflicts where submissionid = %L and scholarid = %L',
		:'sub', :'admin_conflict'
	),
	'a conflicted admin cannot withdraw their own conflict to regain access'
);

select tests.authenticate_as(:'admin_clean');
select isnt_empty(
	format('select 1 from public.conflicts where submissionid = %L', :'sub'),
	'an admin with no stake sees the conflicts on a submission'
);

select tests.authenticate_as(:'admin_author');
select is_empty(
	format('select 1 from public.conflicts where submissionid = %L', :'sub'),
	'an admin who is an author cannot see who declared a conflict on it'
);
select throws_ok(
	format(
		'insert into public.conflicts (submissionid, scholarid) values (%L, %L)',
		:'sub', :'reviewer'
	),
	'42501', null,
	'an admin who is an author cannot record a conflict for someone else on it'
);
delete from public.conflicts where submissionid = :'sub';
select tests.clear_authentication();
select isnt_empty(
	format('select 1 from public.conflicts where submissionid = %L', :'sub'),
	'an admin who is an author cannot remove a conflict on it'
);

select tests.authenticate_as(:'reviewer');
select is_empty(
	format('select 1 from public.conflicts where submissionid = %L', :'sub'),
	'a reviewer cannot see who else declared a conflict'
);
select tests.authenticate_as(:'outsider');
select is_empty(
	'select 1 from public.conflicts',
	'an unrelated scholar sees no conflicts at all'
);

-- ---- The email log ------------------------------------------------------------
select tests.clear_authentication();
insert into public.emails (venue, scholar, event, email, subject, message)
values (:'ven', :'reviewer', 'test event', 'rec_reviewer@test.local', 'Assigned', 'You were assigned')
returning id as mail \gset
select tests.authenticate_as(:'admin_clean');
select is_empty(
	format('select 1 from public.emails where id = %L', :'mail'),
	'a venue admin cannot read mail sent to someone else about the venue'
);
select tests.authenticate_as(:'reviewer');
select isnt_empty(
	format('select 1 from public.emails where id = %L', :'mail'),
	'the recipient can read their own mail'
);

-- ---- Open review is unchanged -------------------------------------------------
select tests.clear_authentication();
update public.venues set anonymous_assignments = false where id = :'ven';
select tests.authenticate_as(:'admin_author');
select isnt_empty(
	format('select 1 from public.assignments where id = %L', :'asg'),
	'under open review an author still sees the approved assignees'
);
select is_empty(
	format('select 1 from public.assignments where id = %L', :'offer'),
	'under open review an author still does not see a pending offer'
);
select tests.clear_authentication();
update public.venues set anonymous_assignments = true where id = :'ven';

-- ---- Mail about one submission skips the recused ------------------------------
select tests.authenticate_as(:'admin_clean');
select lives_ok(
	format(
		'select public.queue_email(%L, %L::text[], %L::uuid[], null, %L, %L)',
		'SubmissionNeedsEditor', '{a,b,c}',
		array[:'admin_author', :'admin_conflict', :'reviewer']::uuid[]::text,
		:'ven', :'sub'
	),
	'a staff notice can name the submission it is about'
);
select tests.clear_authentication();
select results_eq(
	format(
		'select scholar from public.emails where venue = %L and event = %L',
		:'ven', 'SubmissionNeedsEditor'
	),
	array[:'reviewer']::uuid[],
	'a notice about a submission reaches nobody recused on it'
);

-- ---- Who is told about an offer or a compensation request ---------------------
-- The only scholar seated in the approving role here is one of the authors, so nobody is
-- told about the offer, and the request falls through to the one admin with no stake.
select tests.authenticate_as(:'offerer');
select is_empty(
	format('select * from public.offer_notice_recipients(%L, %L)', :'sub', :'role_reviewer'),
	'an author seated as approver is not told who offered to review their submission'
);

select tests.clear_authentication();
select tests.create_scholar('rec_claimant@test.local') as claimant \gset
select tests.create_volunteer(:'claimant', :'role_reviewer', 'accepted') as v_claimant \gset
select tests.authenticate_as(:'claimant');
select is(
	(select public.request_compensation(:'ven', :'sub', :'role_reviewer') -> 'recipients'),
	to_jsonb(array[:'admin_clean']::uuid[]),
	'a compensation request reaches no author and nobody conflicted'
);

select * from finish();
rollback;
