-- What a venue can decide about papers reviewed here (#298): only its admins say, an outcome never
-- changes, and rejecting without review is always there.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select plan(41);

select tests.clear_authentication();
select tests.create_scholar('vd_steward@test.local', true) as steward \gset
select tests.create_scholar('vd_admin@test.local') as admin \gset
select tests.create_scholar('vd_other@test.local') as other \gset
select tests.create_scholar('vd_reviewer@test.local') as reviewer \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_venue(:'cur', array[:'other']::uuid[]) as elsewhere \gset
select tests.create_role(:'ven', 1) as role \gset
select tests.create_submission_type(:'ven') as paper \gset
select tests.create_submission_type(:'ven') as revision \gset
select tests.create_submission_type(:'elsewhere') as their_type \gset
update public.submission_types set revision_of = :'paper' where id = :'revision';

-- ---- Starting ---------------------------------------------------------------------
select is_empty(format('select 1 from public.venue_decisions where venueid = %L', :'ven'), 'a venue that reviews elsewhere has nothing to decide');
select tests.authenticate_as(:'admin');
select throws_ok(
	format($$ insert into public.venue_decisions (venueid, outcome, name, rank) values (%L, 'accept', 'Yes', 0) $$, :'ven'),
	'42501', null, 'and its admin can''t add to it'
);
select tests.clear_authentication();
update public.venues set hosting_enabled = true where id in (:'ven', :'elsewhere');
select results_eq(
	format('select name, outcome::text, due_days, revision_type from public.venue_decisions where venueid = %L order by rank', :'ven'),
	format($$ values ('Accept', 'accept', null::int, null::uuid), ('Minor revisions', 'revise', 30, %1$L), ('Major revisions', 'revise', 90, %1$L), ('Reject', 'reject', null, null), ('Rejected without review', 'desk_reject', null, null) $$, :'revision'),
	'once a steward lets it review here it has five, asking for its one type of revision'
);
select is(
	(select count(*)::int from public.venue_decisions where venueid = :'elsewhere' and revision_type is null), 5,
	'without a type of revision, they ask for none'
);
select is(
	(select letter from public.venue_decisions where venueid = :'ven' and outcome = 'desk_reject'), '',
	'an editor rejecting without review starts with a blank letter'
);
update public.venue_decisions set name = 'Accepted' where venueid = :'ven' and outcome = 'accept';
update public.venues set hosting_enabled = false where id = :'ven';
update public.venues set hosting_enabled = true where id = :'ven';
select is(
	(select string_agg(name, '|' order by rank) from public.venue_decisions where venueid = :'ven'),
	'Accepted|Minor revisions|Major revisions|Reject|Rejected without review',
	'turning it off and on again keeps what the venue has'
);

-- ---- Its admins --------------------------------------------------------------------
select tests.authenticate_as(:'admin');
select lives_ok(
	format($$ insert into public.venue_decisions (venueid, outcome, name, rank) values (%L, 'reject', 'Refer elsewhere', 4) $$, :'ven'),
	'an admin adds a decision'
);
select lives_ok(
	format($$ update public.venue_decisions set name = 'Transfer', letter = 'Try another journal.' where venueid = %L and name = 'Refer elsewhere' $$, :'ven'),
	'and rewords it'
);
select throws_ok(
	format($$ update public.venue_decisions set outcome = 'accept' where venueid = %L $$, :'ven'), '42501', null,
	'but what one does never changes'
);
select throws_ok(
	format($$ update public.venue_decisions set venueid = %L where venueid = %L $$, :'elsewhere', :'ven'), '42501', null,
	'nor whose it is'
);
select throws_ok(
	format($$ insert into public.venue_decisions (venueid, outcome, name, rank) values (%L, 'accept', 'Theirs', 9) $$, :'elsewhere'),
	'42501', null, 'an admin can''t add to another venue''s'
);
update public.venue_decisions set name = 'Changed' where venueid = :'elsewhere' and outcome = 'accept';
delete from public.venue_decisions where venueid = :'elsewhere';
select is(
	(select string_agg(name, '|' order by rank) from public.venue_decisions where venueid = :'elsewhere'),
	'Accept|Minor revisions|Major revisions|Reject|Rejected without review', 'nor change or delete them'
);

-- ---- What one can be -----------------------------------------------------------------
select throws_ok(
	format($$ insert into public.venue_decisions (venueid, outcome, name, rank) values (%L, 'accept', ' ', 9) $$, :'ven'),
	'23514', null, 'a decision has a name'
);
select throws_ok(
	format($$ insert into public.venue_decisions (venueid, outcome, name, rank) values (%L, 'accept', 'reject ', 9) $$, :'ven'),
	'23505', null, 'and no two share one'
);
select throws_ok(
	format($$ insert into public.venue_decisions (venueid, outcome, name) values (%L, 'accept', 'Unplaced') $$, :'ven'),
	'23514', null, 'it has a place among the others'
);
select throws_ok(
	format($$ insert into public.venue_decisions (venueid, outcome, name, due_days, rank) values (%L, 'accept', 'Late', 10, 9) $$, :'ven'),
	'23514', null, 'only a request to revise has a due date'
);
select throws_ok(
	format($$ insert into public.venue_decisions (venueid, outcome, name, revision_type, rank) values (%L, 'reject', 'Odd', %L, 9) $$, :'ven', :'revision'),
	'23514', null, 'or a type of revision'
);
select throws_ok(
	format($$ update public.venue_decisions set due_days = 0 where venueid = %L and name = 'Minor revisions' $$, :'ven'),
	'23514', null, 'a due date is at least a day away'
);
select lives_ok(
	format($$ update public.venue_decisions set due_days = null where venueid = %L and name = 'Minor revisions' $$, :'ven'),
	'or there needn''t be one'
);
select throws_ok(
	format($$ update public.venue_decisions set revision_type = %L where venueid = %L and name = 'Minor revisions' $$, :'their_type', :'ven'),
	'23503', null, 'a revision can''t be another venue''s type'
);
select lives_ok(format('delete from public.submission_types where id = %L', :'revision'), 'a type that decisions ask for can be deleted');
select is(
	(select count(*)::int from public.venue_decisions where venueid = :'ven' and outcome = 'revise' and revision_type is null), 2,
	'and they stay, asking for none'
);

-- ---- Rejecting without review -----------------------------------------------------------
select throws_ok(
	format($$ insert into public.venue_decisions (venueid, outcome, name) values (%L, 'desk_reject', 'Another') $$, :'ven'),
	'42501', null, 'a venue has only one way to reject without review'
);
select lives_ok(
	format($$ update public.venue_decisions set name = 'Not sent out', letter = 'Out of scope.' where venueid = %L and outcome = 'desk_reject' $$, :'ven'),
	'which it can name'
);
delete from public.venue_decisions where venueid = :'ven';
select results_eq(
	format('select name from public.venue_decisions where venueid = %L', :'ven'), $$ values ('Not sent out') $$,
	'and keeps when it deletes everything else'
);

select tests.clear_authentication();
select tests.create_scholar('vd_editor@test.local') as editor \gset
select tests.create_scholar('vd_author@test.local') as author \gset
select tests.create_role(:'ven', 0) as editing \gset
select tests.create_volunteer(:'editor', :'editing');
select tests.create_submission(:'ven', :'paper', array[:'author']::uuid[]) as sub \gset
update public.submissions set hosted = true, stage = 'submitted' where id = :'sub';
insert into public.compensation (submission_type, role, amount, rationale) values (:'paper', :'editing', 0, '');
insert into public.assignments (venue, submission, scholar, role, approved) values (:'ven', :'sub', :'editor', :'editing', true);
select tests.authenticate_as(:'editor');
select lives_ok(format($$ select public.reject_submission(%L, 'Sorry', 'none', '{role}', '{shortfall}') $$, :'sub'), 'an editor rejects a paper');
select tests.authenticate_as(:'author');
select results_eq(
	format('select kind::text, name, body from public.paper_letters(%L)', :'sub'),
	$$ values ('rejected', 'Not sent out', 'Sorry') $$, 'and its author reads what the venue calls that'
);
select tests.authenticate_as(:'admin');
update public.venue_decisions set name = 'Renamed' where venueid = :'ven';
select tests.authenticate_as(:'author');
select is((select name from public.paper_letters(:'sub')), 'Not sent out', 'which a later name doesn''t change');

-- ---- Who decides, and what reviewers see -------------------------------------------------
select is((select decision_part::text from public.roles where id = :'role'), 'none', 'only editors decide unless the venue says otherwise');
select is((select reviewers_see::text from public.venues where id = :'ven'), 'reviews', 'and reviewers see the letter and the other reviews');
select tests.authenticate_as(:'admin');
select lives_ok(format($$ update public.roles set decision_part = 'recommends' where id = %L $$, :'role'), 'an admin has a role recommend');
select lives_ok(format($$ update public.venues set reviewers_see = 'outcome' where id = %L $$, :'ven'), 'and limits what reviewers see');
select is(
	(select r.decision_part || ' ' || v.reviewers_see from public.roles r join public.venues v on v.id = r.venueid where r.id = :'role'),
	'recommends outcome', 'both are kept'
);

-- ---- Everyone else -----------------------------------------------------------------------
select tests.authenticate_as(:'reviewer');
update public.roles set decision_part = 'decides' where id = :'role';
update public.venues set reviewers_see = 'reviews' where id = :'ven';
select is(
	(select r.decision_part || ' ' || v.reviewers_see from public.roles r join public.venues v on v.id = r.venueid where r.id = :'role'),
	'recommends outcome', 'nobody else changes either'
);
select is((select count(*)::int from public.venue_decisions where venueid = :'ven'), 1, 'a signed in scholar can read a venue''s decisions');
select throws_ok(
	format($$ insert into public.venue_decisions (venueid, outcome, name, rank) values (%L, 'accept', 'Mine', 9) $$, :'ven'),
	'42501', null, 'but not add to them'
);
update public.venue_decisions set name = 'Mine' where venueid = :'ven';
delete from public.venue_decisions where venueid = :'ven';
select is((select name from public.venue_decisions where venueid = :'ven'), 'Renamed', 'change them, or delete them');
select throws_ok(format('select public._start_decisions(%L)', :'ven'), '42501', null, 'or start them over');
select tests.authenticate_as_anon();
select throws_ok('select 1 from public.venue_decisions', '42501', null, 'visitors are not shown them');

select tests.clear_authentication();
select ok(
	(select count(*) from public.audit_log where tbl = 'venue_decisions' and actor = :'admin') > 0,
	'changes to them are logged'
);
select is(
	(select count(*)::int from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'venue_decisions'), 1,
	'and shown to others with the page open'
);

select * from finish();
rollback;
