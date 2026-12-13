-- Expertise, asked for where it matters.
--
-- Under test:
--   * public.place_offer: an offer is made only with an answer about the volunteer's
--     expertise (RR031), only by an accepted volunteer in the role, only with the venue's own
--     preference levels, and its answer is stored with it in one step.
--   * offer_expertise: the answer is read by the volunteer and the submission's approvers,
--     not by its authors even in open review, nor by other volunteers; it cannot be written
--     directly; withdrawing the offer removes it.
--   * create_volunteer and accept_role_invite: a scholar joining a role themselves answers
--     what they can evaluate and how many assignments they will take at a time (RR031);
--     whoever seats someone else is not asked to answer for them.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(22);

-- ---- Fixtures (owner context) -------------------------------------------------
select tests.clear_authentication();

select tests.create_scholar('po_minter@test.local') as minter \gset
select tests.create_scholar('po_admin@test.local') as admin \gset
select tests.create_scholar('po_approver@test.local') as approver \gset
select tests.create_scholar('po_volunteer@test.local') as volunteer \gset
select tests.create_scholar('po_other@test.local') as other \gset
select tests.create_scholar('po_author@test.local') as author \gset
select tests.create_scholar('po_outsider@test.local') as outsider \gset
select tests.create_scholar('po_joiner@test.local') as joiner \gset
select tests.create_scholar('po_invitee@test.local') as invitee \gset

select tests.create_currency(array[:'minter']::uuid[]) as cur \gset
-- Open review: the authors may read the submission's approved assignments.
select tests.create_venue(:'cur', array[:'admin']::uuid[], 0, false) as ven \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[], 0, false) as elsewhere \gset

select tests.create_role(:'ven', 0, null, false, false) as roleapprover \gset
select tests.create_role(:'ven', 1, :'roleapprover', true, false) as rolechild \gset
select tests.create_role(:'ven', 2, null, false, true) as roleinvite \gset

select tests.create_volunteer(:'volunteer', :'rolechild', 'accepted') as v_volunteer \gset
select tests.create_volunteer(:'other', :'rolechild', 'accepted') as v_other \gset

select tests.create_submission_type(:'ven') as stype \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as sub \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as sub2 \gset
select tests.create_assignment(:'ven', :'sub', :'approver', :'roleapprover', true, false) as asg_approver \gset

insert into public.preference_levels (venueid, label, rank)
values (:'elsewhere', 'Preferred', 0)
returning id as foreign_level \gset

-- ---- place_offer --------------------------------------------------------------
select tests.authenticate_as(:'volunteer');
select throws_ok(
	format('select public.place_offer(%L, %L, %L)', :'sub', :'rolechild', '   '),
	'RR031',
	null,
	'an offer without an answer is refused'
);
select throws_ok(
	format('select public.place_offer(%L, %L, %L, %L)', :'sub', :'rolechild', 'qualitative methods', :'foreign_level'),
	null,
	'That preference level does not belong to this venue',
	'an offer cannot carry another venue''s preference level'
);

select tests.authenticate_as(:'outsider');
select throws_ok(
	format('select public.place_offer(%L, %L, %L)', :'sub', :'rolechild', 'qualitative methods'),
	'42501',
	null,
	'someone who does not volunteer in the role cannot offer'
);

select tests.authenticate_as(:'volunteer');
select public.place_offer(:'sub', :'rolechild', '  qualitative methods, K-12 education  ') as offer \gset
select tests.clear_authentication();
select is(
	(select offer and not approved from public.assignments where id = :'offer'),
	true,
	'place_offer records a pending offer'
);
select is(
	(select expertise from public.offer_expertise where assignment = :'offer'),
	'qualitative methods, K-12 education',
	'and its answer, trimmed, in the same step'
);

-- ---- Who reads the answer -----------------------------------------------------
select tests.authenticate_as(:'volunteer');
select is(
	(select expertise from public.offer_expertise where assignment = :'offer'),
	'qualitative methods, K-12 education',
	'the volunteer reads their own answer'
);
select throws_ok(
	format('insert into public.offer_expertise (assignment, expertise) values (%L, %L)', :'offer', 'more'),
	'42501',
	null,
	'nobody writes an answer directly'
);

select tests.authenticate_as(:'approver');
select is(
	(select count(*)::int from public.offer_expertise where assignment = :'offer'),
	1,
	'the approver seated on the submission reads it'
);

select tests.authenticate_as(:'admin');
select is(
	(select count(*)::int from public.offer_expertise where assignment = :'offer'),
	1,
	'a venue admin reads it'
);

select tests.authenticate_as(:'other');
select is(
	(select count(*)::int from public.offer_expertise where assignment = :'offer'),
	0,
	'another volunteer does not'
);

-- Approved, the assignment becomes visible to the authors in open review; the answer does not.
select tests.authenticate_as(:'approver');
update public.assignments set approved = true where id = :'offer';
select tests.authenticate_as(:'author');
select is(
	(select count(*)::int from public.assignments where id = :'offer'),
	1,
	'in open review the author sees the approved assignment'
);
select is(
	(select count(*)::int from public.offer_expertise where assignment = :'offer'),
	0,
	'but not what the volunteer said about their expertise'
);

-- Withdrawing a pending offer takes its answer with it.
select tests.authenticate_as(:'other');
select public.place_offer(:'sub2', :'rolechild', 'mixed methods') as offer2 \gset
delete from public.assignments where id = :'offer2';
select tests.clear_authentication();
select is(
	(select count(*)::int from public.offer_expertise where assignment = :'offer2'),
	0,
	'withdrawing an offer removes its answer'
);

-- ---- Joining a role -----------------------------------------------------------
select tests.authenticate_as(:'joiner');
select throws_ok(
	format('select public.create_volunteer(%L, %L, true, true, null, null)', :'joiner', :'rolechild'),
	'RR031',
	null,
	'joining a role without answering is refused'
);
select throws_ok(
	format('select public.create_volunteer(%L, %L, true, true, 0, %L)', :'joiner', :'rolechild', 'surveys'),
	'RR031',
	null,
	'joining with no assignments at a time is refused'
);
select throws_ok(
	format('select public.create_volunteer(%L, %L, true, true, 2, %L)', :'joiner', :'rolechild', '  '),
	'RR031',
	null,
	'joining with a blank expertise answer is refused'
);
select lives_ok(
	format('select public.create_volunteer(%L, %L, true, true, 2, %L)', :'joiner', :'rolechild', ' surveys, statistics '),
	'joining with both answers succeeds'
);
select tests.clear_authentication();
select results_eq(
	format('select expertise, papers from public.volunteers where scholarid = %L and roleid = %L', :'joiner', :'rolechild'),
	$$ values ('surveys, statistics'::text, 2) $$,
	'and the answers are kept'
);

-- Staff inviting someone else cannot answer for them.
select tests.authenticate_as(:'admin');
select lives_ok(
	format('select public.create_volunteer(%L, %L, false, false, null)', :'invitee', :'roleinvite'),
	'an admin invites a scholar without answering for them'
);
select tests.clear_authentication();
select id as v_invitee from public.volunteers where scholarid = :'invitee' and roleid = :'roleinvite' \gset

select tests.authenticate_as(:'invitee');
select throws_ok(
	format('select public.accept_role_invite(%L, %L)', :'v_invitee', 'accepted'),
	'RR031',
	null,
	'accepting an invitation without answering is refused'
);
select lives_ok(
	format('select public.accept_role_invite(%L, %L, %L, 4)', :'v_invitee', 'accepted', 'ethnography'),
	'accepting with both answers succeeds'
);
select tests.clear_authentication();
select results_eq(
	format('select accepted::text, expertise, papers from public.volunteers where id = %L', :'v_invitee'),
	$$ values ('accepted'::text, 'ethnography'::text, 4) $$,
	'and the answers are kept'
);

select * from finish();
rollback;
