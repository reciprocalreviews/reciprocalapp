-- Tests for a venue's default editor, and for handing a submission on when its editor declares
-- a conflict with it. Defined in migration 20261206000000_default_editor.sql.
--
-- public._choose_editor is the one definition of who is seated: the default editor when they
-- could take the submission, else the only editor who could, else nobody. A priority-0
-- assignment is a compensation commitment (mark_submission_done pays every one), so who gets
-- seated -- and who gets unseated by a conflict -- is a money question as well as a
-- permissions one.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(37);

-- ---- Fixtures (owner context) ------------------------------------------------
select tests.clear_authentication();
select tests.create_scholar('de_minter@test.local') as minter \gset
select tests.create_scholar('de_admin@test.local') as admin \gset
select tests.create_scholar('de_chief@test.local') as chief \gset
select tests.create_scholar('de_acting@test.local') as acting \gset
select tests.create_scholar('de_third@test.local') as third \gset
select tests.create_scholar('de_fourth@test.local') as fourth \gset
select tests.create_scholar('de_reviewer@test.local') as reviewer \gset
select tests.create_scholar('de_author@test.local') as author \gset
select tests.create_scholar('de_outsider@test.local') as outsider \gset

select tests.create_currency(array[:'minter']::uuid[]) as cur \gset

-- Venue A: an editor-in-chief and an acting editor, both in the top role, plus a reviewer.
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as editor_role \gset
-- Takes offers, so the reviewer can see the venue's submissions and declare conflicts on them.
select tests.create_role(:'ven', 1, null, true) as reviewer_role \gset
select tests.create_volunteer(:'chief', :'editor_role') as v_chief \gset
select tests.create_volunteer(:'acting', :'editor_role') as v_acting \gset
select tests.create_volunteer(:'reviewer', :'reviewer_role') as v_reviewer \gset
select tests.create_submission_type(:'ven', 0) as stype \gset

-- Venue B: the same two editors, and no default.
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven2 \gset
select tests.create_role(:'ven2', 0) as editor_role2 \gset
select tests.create_volunteer(:'chief', :'editor_role2') as v_chief2 \gset
select tests.create_volunteer(:'acting', :'editor_role2') as v_acting2 \gset
select tests.create_submission_type(:'ven2', 0) as stype2 \gset

-- Venue C: four editors, so a departing default leaves at least two who could take over.
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven3 \gset
select tests.create_role(:'ven3', 0) as editor_role3 \gset
select tests.create_volunteer(:'chief', :'editor_role3') as v_chief3 \gset
select tests.create_volunteer(:'acting', :'editor_role3') as v_acting3 \gset
select tests.create_volunteer(:'third', :'editor_role3') as v_third3 \gset
select tests.create_volunteer(:'fourth', :'editor_role3') as v_fourth3 \gset
update public.venues set default_editor = :'chief' where id = :'ven3';

--------------------------------------------------------------------------------
-- Setting the default editor
--------------------------------------------------------------------------------
select tests.authenticate_as(:'admin');
select lives_ok(
	format('update public.venues set default_editor = %L where id = %L', :'chief', :'ven'),
	'an admin can make one of the venue''s editors its default editor'
);
select throws_ok(
	format('update public.venues set default_editor = %L where id = %L', :'reviewer', :'ven'),
	'RR030',
	null,
	'a volunteer in another role cannot be the default editor'
);
select throws_ok(
	format('update public.venues set default_editor = %L where id = %L', :'outsider', :'ven'),
	'RR030',
	null,
	'someone who does not volunteer at the venue cannot be the default editor'
);
select lives_ok(
	format('update public.venues set default_editor = null where id = %L', :'ven'),
	'an admin can clear the default editor'
);
select lives_ok(
	format('update public.venues set default_editor = %L where id = %L', :'chief', :'ven'),
	'and set it again'
);
select tests.clear_authentication();

-- An editor who is not an admin cannot change it: venues are updated by admins only.
select tests.authenticate_as(:'acting');
update public.venues set default_editor = :'acting' where id = :'ven';
select tests.clear_authentication();
select is(
	(select default_editor from public.venues where id = :'ven'),
	:'chief'::uuid,
	'an editor who is not an admin cannot change the default editor'
);

-- An invited, not yet accepted, editor cannot be the default.
select tests.create_scholar('de_invited@test.local') as invited \gset
select tests.create_volunteer(:'invited', :'editor_role', 'invited') as v_invited \gset
select throws_ok(
	format('update public.venues set default_editor = %L where id = %L', :'invited', :'ven'),
	'RR030',
	null,
	'an editor who has not accepted cannot be the default editor'
);

--------------------------------------------------------------------------------
-- Seating on create_submission
--------------------------------------------------------------------------------
-- Two editors and a default: the default is seated.
select tests.authenticate_as(:'author');
select is(
	(public.create_submission(:'ven', 'DE-1', null, null, :'stype', array[:'author']::uuid[],
		array[0]::integer[], 'Default editor', 'expertise', null, 'DE-1') ->> 'editor')::uuid,
	:'chief'::uuid,
	'create_submission reports the default editor as seated'
);
select tests.clear_authentication();
select results_eq(
	format($$ select a.scholar, a.approved, a.offer from public.assignments a
		join public.submissions s on s.id = a.submission where s.externalid = 'DE-1' and s.venue = %L $$, :'ven'),
	format($$ values (%L::uuid, true, false) $$, :'chief'),
	'the default editor, and only they, is seated as an approved non-offer assignment'
);

-- The default editor is an author: the only other editor is seated instead.
select tests.authenticate_as(:'chief');
select is(
	(public.create_submission(:'ven', 'DE-2', null, null, :'stype', array[:'chief']::uuid[],
		array[0]::integer[], 'Chief''s own paper', 'expertise', null, 'DE-2') ->> 'editor')::uuid,
	:'acting'::uuid,
	'when the default editor is an author, the only other editor is seated'
);
select tests.clear_authentication();

-- No default, two editors, one an author: the other is seated. This used to seat nobody,
-- because the author check ran after counting both editors.
select tests.authenticate_as(:'chief');
select is(
	(public.create_submission(:'ven2', 'DE-3', null, null, :'stype2', array[:'chief']::uuid[],
		array[0]::integer[], 'No default', 'expertise', null, 'DE-3') ->> 'editor')::uuid,
	:'acting'::uuid,
	'with no default, an editor who is an author does not keep the other from being seated'
);
select tests.clear_authentication();

-- No default, two eligible editors: nobody, as before.
select tests.authenticate_as(:'author');
select is(
	public.create_submission(:'ven2', 'DE-4', null, null, :'stype2', array[:'author']::uuid[],
		array[0]::integer[], 'Ambiguous', 'expertise', null, 'DE-4') ->> 'editor',
	null,
	'with no default and two editors who could take it, nobody is seated'
);
select tests.clear_authentication();

-- A paused default editor is passed over, and stays the default.
update public.volunteers set active = false where id = :'v_chief';
select tests.authenticate_as(:'author');
select is(
	(public.create_submission(:'ven', 'DE-5', null, null, :'stype', array[:'author']::uuid[],
		array[0]::integer[], 'Chief paused', 'expertise', null, 'DE-5') ->> 'editor')::uuid,
	:'acting'::uuid,
	'a paused default editor is passed over for the only other editor'
);
select tests.clear_authentication();
select is(
	(select default_editor from public.venues where id = :'ven'),
	:'chief'::uuid,
	'pausing does not clear the default editor'
);
update public.volunteers set active = true where id = :'v_chief';

--------------------------------------------------------------------------------
-- Seating on bulk import
--------------------------------------------------------------------------------
select tests.authenticate_as(:'admin');
select is(
	(public.bulk_import_submissions(:'ven',
		('[{"externalid": "DE-IMP-1", "title": "Imported", "submission_type": "' || :'stype' || '"}]')::jsonb,
		'') ->> 'waiting')::int,
	0,
	'an import at a venue with a default editor leaves nothing waiting'
);
select tests.clear_authentication();
select is(
	(select a.scholar from public.assignments a
		join public.submissions s on s.id = a.submission
		where s.externalid = 'DE-IMP-1' and s.venue = :'ven'),
	:'chief'::uuid,
	'the default editor is seated on imported submissions'
);

--------------------------------------------------------------------------------
-- Conflicts: who may record them
--------------------------------------------------------------------------------
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as sub_a \gset
select tests.create_assignment(:'ven', :'sub_a', :'chief', :'editor_role') as seat_a \gset

select tests.authenticate_as(:'reviewer');
select throws_ok(
	format('insert into public.conflicts (submissionid, scholarid) values (%L, %L)', :'sub_a', :'chief'),
	'42501',
	null,
	'a volunteer cannot record a conflict in an editor''s name'
);
select lives_ok(
	format('insert into public.conflicts (submissionid, scholarid) values (%L, %L)', :'sub_a', :'reviewer'),
	'a volunteer can declare their own conflict'
);
select tests.clear_authentication();
select is(
	(select scholar from public.assignments where submission = :'sub_a' and role = :'editor_role'),
	:'chief'::uuid,
	'a reviewer''s conflict leaves the editor seated'
);

--------------------------------------------------------------------------------
-- Handoff: the editor declares a conflict and the acting editor takes over
--------------------------------------------------------------------------------
select tests.authenticate_as(:'chief');
select lives_ok(
	format('insert into public.conflicts (submissionid, scholarid, reason) values (%L, %L, %L)',
		:'sub_a', :'chief', 'Former student'),
	'the seated editor can declare a conflict'
);
select tests.clear_authentication();
select is(
	(select count(*)::int from public.assignments where submission = :'sub_a' and scholar = :'chief'),
	0,
	'the editor who declared a conflict is no longer seated'
);
select results_eq(
	format($$ select scholar, role, approved, offer from public.assignments
		where submission = %L and role = %L $$, :'sub_a', :'editor_role'),
	format($$ values (%L::uuid, %L::uuid, true, false) $$, :'acting', :'editor_role'),
	'the only other editor is seated in their place'
);
select results_eq(
	format($$ select scholar, sender, args ->> 3 from public.emails
		where event = 'SubmissionHandedOff' and venue = %L $$, :'ven'),
	format($$ values (%L::uuid, null::uuid, %L) $$, :'acting', :'sub_a'),
	'the new editor is told, by an unattributed email'
);
select is(
	(select count(*)::int from public.emails where event = 'AssignmentRemoved' and scholar = :'chief'),
	0,
	'an editor who steps down themselves is not told they were removed'
);
select is(
	(select count(*)::int from public.emails where event = 'SubmissionEditorConflicted' and venue = :'ven'),
	0,
	'nobody is told the submission needs an editor, because it has one'
);

--------------------------------------------------------------------------------
-- Handoff: nobody can take over, so the editors are told
--------------------------------------------------------------------------------
select tests.create_submission_type(:'ven3', 0) as stype3 \gset
select tests.create_submission(:'ven3', :'stype3', array[:'author']::uuid[]) as sub_c \gset
select tests.create_assignment(:'ven3', :'sub_c', :'chief', :'editor_role3') as seat_c \gset
-- The fourth editor is conflicted already, so they are not told about it.
insert into public.conflicts (submissionid, scholarid) values (:'sub_c', :'fourth');

select tests.authenticate_as(:'chief');
insert into public.conflicts (submissionid, scholarid) values (:'sub_c', :'chief');
select tests.clear_authentication();
select is(
	(select count(*)::int from public.assignments where submission = :'sub_c'),
	0,
	'with the default gone and no single other editor, nobody is seated'
);
select set_eq(
	format($$ select scholar from public.emails
		where event = 'SubmissionEditorConflicted' and venue = %L $$, :'ven3'),
	format($$ values (%L::uuid), (%L::uuid), (%L::uuid) $$, :'acting', :'third', :'admin'),
	'the other editors and admins are told, except the departing and conflicted editors'
);
select is(
	(select count(*)::int from public.emails
		where event = 'SubmissionEditorConflicted' and venue = :'ven3' and sender is not null),
	0,
	'those emails are unattributed too'
);

-- With several editors and the default eligible, a non-default editor stepping
-- down hands the paper to the default.
select tests.create_submission(:'ven3', :'stype3', array[:'author']::uuid[]) as sub_c2 \gset
select tests.create_assignment(:'ven3', :'sub_c2', :'acting', :'editor_role3') as seat_c2 \gset
select tests.authenticate_as(:'acting');
insert into public.conflicts (submissionid, scholarid) values (:'sub_c2', :'acting');
select tests.clear_authentication();
select is(
	(select scholar from public.assignments where submission = :'sub_c2'),
	:'chief'::uuid,
	'when a non-default editor steps down, the default editor takes over'
);

--------------------------------------------------------------------------------
-- Handoff: an admin records the editor's conflict
--------------------------------------------------------------------------------
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as sub_b \gset
select tests.create_assignment(:'ven', :'sub_b', :'chief', :'editor_role') as seat_b \gset
select tests.authenticate_as(:'admin');
select lives_ok(
	format('insert into public.conflicts (submissionid, scholarid) values (%L, %L)', :'sub_b', :'chief'),
	'an admin can record a conflict for an editor'
);
select tests.clear_authentication();
select is(
	(select scholar from public.assignments where submission = :'sub_b'),
	:'acting'::uuid,
	'the acting editor takes over'
);
select results_eq(
	format($$ select sender, args ->> 4 from public.emails
		where event = 'AssignmentRemoved' and scholar = %L $$, :'chief'),
	format($$ values (null::uuid, %L) $$, :'sub_b'),
	'the editor is told they were removed'
);

--------------------------------------------------------------------------------
-- No handoff on a done submission, or for someone who was not its editor
--------------------------------------------------------------------------------
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as sub_d \gset
select tests.create_assignment(:'ven', :'sub_d', :'chief', :'editor_role') as seat_d \gset
update public.submissions set status = 'done' where id = :'sub_d';
select tests.authenticate_as(:'admin');
insert into public.conflicts (submissionid, scholarid) values (:'sub_d', :'chief');
select tests.clear_authentication();
select is(
	(select scholar from public.assignments where submission = :'sub_d'),
	:'chief'::uuid,
	'a done submission keeps its editor, who has been paid'
);
select is(
	(select count(*)::int from public.emails where args ->> 4 = :'sub_d' or args ->> 3 = :'sub_d'),
	0,
	'and nobody is emailed about it'
);

select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as sub_e \gset
select tests.authenticate_as(:'acting');
insert into public.conflicts (submissionid, scholarid) values (:'sub_e', :'acting');
select tests.clear_authentication();
select is(
	(select count(*)::int from public.assignments where submission = :'sub_e'),
	0,
	'a conflict on a submission with no editor seats nobody'
);
select is(
	(select count(*)::int from public.emails where args ->> 3 = :'sub_e'),
	0,
	'and sends nothing'
);

-- An unaccepted editor's conflict on a seated submission changes nothing.
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as sub_f \gset
select tests.create_assignment(:'ven', :'sub_f', :'chief', :'editor_role') as seat_f \gset
insert into public.conflicts (submissionid, scholarid) values (:'sub_f', :'acting');
select is(
	(select scholar from public.assignments where submission = :'sub_f'),
	:'chief'::uuid,
	'another editor''s conflict leaves the seated editor in place'
);

select * from finish();
rollback;
