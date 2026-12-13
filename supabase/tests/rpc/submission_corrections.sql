-- Authors correct a submission's details while it is under review.
--
-- Under test:
--   * The submissions column grant: no one may move a submission to another venue, and the
--     note can be edited.
--   * enforce_submission_author_edits: authors may change the manuscript IDs, title,
--     expertise and note while the submission is under review, but not its type, and nothing
--     once it is done (RR032); the seated editor still may. An on-platform predecessor must be
--     another submission at the same venue.
--   * notify_submission_id_change: a changed manuscript ID tells the seated editor, unless
--     they made the change, and not if they switched the notice off.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(19);

-- ---- Fixtures (owner context) -------------------------------------------------
select tests.clear_authentication();

select tests.create_scholar('sc_minter@test.local') as minter \gset
select tests.create_scholar('sc_admin@test.local') as admin \gset
select tests.create_scholar('sc_editor@test.local') as editor \gset
select tests.create_scholar('sc_author@test.local') as author \gset

select tests.create_currency(array[:'minter']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as elsewhere \gset
select tests.create_role(:'ven', 0) as editorrole \gset
select tests.create_volunteer(:'editor', :'editorrole', 'accepted') as v_editor \gset

select tests.create_submission_type(:'ven') as stype \gset
select tests.create_submission_type(:'ven') as stype2 \gset
select tests.create_submission_type(:'elsewhere') as stypeelsewhere \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as sub \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as earlier \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as other \gset
select tests.create_submission(:'elsewhere', :'stypeelsewhere', array[:'author']::uuid[]) as abroad \gset
update public.submissions set externalid = 'TAKEN-1' where id = :'other';

-- The submission's seated editor.
insert into public.assignments (venue, submission, scholar, role, offer, approved)
values (:'ven', :'sub', :'editor', :'editorrole', false, true);

-- Only this test's notices are counted, and none are sent.
alter table public.emails disable trigger send_on_email_insert;

-- ---- While under review, the authors correct its details ------------------------
select tests.authenticate_as(:'author');

select lives_ok(
	format($$ update public.submissions set externalid = 'SC-2026-0002' where id = %L $$, :'sub'),
	'an author can correct the manuscript ID'
);
select lives_ok(
	format($$ update public.submissions set previousid = 'SC-2026-0001', previous = %L where id = %L $$, :'earlier', :'sub'),
	'an author can correct the previous manuscript ID and link their earlier submission'
);
select lives_ok(
	format($$ update public.submissions set title = 'Corrected title', expertise = 'surveys' where id = %L $$, :'sub'),
	'an author can correct the title and expertise'
);
select lives_ok(
	format($$ update public.submissions set note = 'A note' where id = %L $$, :'sub'),
	'an author can edit the note'
);
select is(
	(select externalid || '|' || previousid || '|' || title || '|' || note from public.submissions where id = :'sub'),
	'SC-2026-0002|SC-2026-0001|Corrected title|A note',
	'and the corrections are kept'
);

select throws_ok(
	format($$ update public.submissions set externalid = 'TAKEN-1' where id = %L $$, :'sub'),
	'23505',
	null,
	'a manuscript ID another submission at the venue has is refused'
);
select throws_ok(
	format($$ update public.submissions set submission_type = %L where id = %L $$, :'stype2', :'sub'),
	'P0001',
	'Only the submission''s editor may change its type',
	'an author cannot change the type, which set the price they paid'
);
select throws_ok(
	format($$ update public.submissions set venue = %L where id = %L $$, :'elsewhere', :'sub'),
	'42501',
	null,
	'no one can move a submission to another venue'
);
select throws_ok(
	format($$ update public.submissions set previous = %L where id = %L $$, :'abroad', :'sub'),
	'P0001',
	'A previous submission must be another submission at the same venue',
	'a predecessor at another venue is refused'
);
select throws_ok(
	format($$ update public.submissions set previous = %L where id = %L $$, :'sub', :'sub'),
	'P0001',
	'A previous submission must be another submission at the same venue',
	'a submission cannot be its own predecessor'
);

-- ---- The seated editor hears of a changed manuscript ID ------------------------
select tests.clear_authentication();
select ok(
	(select count(*) = 1 from public.emails where event = 'SubmissionIDChanged' and scholar = :'editor'),
	'the seated editor is told once when an author changes the manuscript ID'
);
select is(
	(select args ->> 3 from public.emails where event = 'SubmissionIDChanged' and scholar = :'editor'),
	'SC-2026-0002',
	'with the new manuscript ID'
);

select tests.authenticate_as(:'editor');
select lives_ok(
	format($$ update public.submissions set externalid = 'SC-2026-0003' where id = %L $$, :'sub'),
	'the editor can change the manuscript ID'
);
select tests.clear_authentication();
select is(
	(select count(*)::int from public.emails where event = 'SubmissionIDChanged' and scholar = :'editor'),
	1,
	'and is not told of their own change'
);

insert into public.notification_settings (scholar, event, enabled) values (:'editor', 'SubmissionIDChanged', false);
select tests.authenticate_as(:'author');
update public.submissions set externalid = 'SC-2026-0004' where id = :'sub';
select tests.clear_authentication();
select is(
	(select count(*)::int from public.emails where event = 'SubmissionIDChanged' and scholar = :'editor'),
	1,
	'an editor who switched the notice off is not told'
);

-- ---- Once done, the record is the editor's -------------------------------------
update public.submissions set status = 'done', completed_at = now() where id = :'sub';

select tests.authenticate_as(:'author');
select throws_ok(
	format($$ update public.submissions set previousid = 'SC-LATE' where id = %L $$, :'sub'),
	'RR032',
	null,
	'an author cannot change a done submission'
);
select throws_ok(
	format($$ update public.submissions set note = 'Late note' where id = %L $$, :'sub'),
	'RR032',
	null,
	'not even its note'
);

select tests.authenticate_as(:'editor');
select lives_ok(
	format($$ update public.submissions set previousid = 'SC-EDITOR' where id = %L $$, :'sub'),
	'its seated editor still can'
);
select lives_ok(
	format($$ update public.submissions set submission_type = %L where id = %L $$, :'stype2', :'sub'),
	'including its type'
);

select * from finish();
rollback;
