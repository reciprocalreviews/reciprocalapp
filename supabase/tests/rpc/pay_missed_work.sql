-- Paying someone whose work was missed when a submission was closed.
--
-- Under test: pay_missed_work records an approved assignment and pays it through
-- complete_assignment, in one step, only on a done submission, only for an approver of the
-- role, never for an editor role, an author or a conflicted scholar, and never twice. An
-- existing unpaid row is paid rather than duplicated, and a short reserve leaves the row
-- approved and unpaid with a proposed mint.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(17);

alter table public.emails disable trigger send_on_email_insert;

-- ---- Fixtures (owner context) -------------------------------------------------
select tests.clear_authentication();

select tests.create_scholar('pm_minter@test.local') as minter \gset
select tests.create_scholar('pm_admin@test.local') as admin \gset
select tests.create_scholar('pm_editor@test.local') as editor \gset
select tests.create_scholar('pm_missed@test.local') as missed \gset
select tests.create_scholar('pm_unpaid@test.local') as unpaid \gset
select tests.create_scholar('pm_late@test.local') as late \gset
select tests.create_scholar('pm_broke@test.local') as broke \gset
select tests.create_scholar('pm_conflicted@test.local') as conflicted \gset
select tests.create_scholar('pm_author@test.local') as author \gset

select tests.create_currency(array[:'minter']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as edrole \gset
select tests.create_role(:'ven', 1) as revrole \gset
select tests.create_submission_type(:'ven') as stype \gset

insert into public.compensation (submission_type, role, amount)
values (:'stype', :'edrole', 1), (:'stype', :'revrole', 3)
on conflict (submission_type, role) do update set amount = excluded.amount;

-- A done submission with its editor seated, and one still under review.
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as sub \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as open \gset
select tests.create_assignment(:'ven', :'sub', :'editor', :'edrole') as aeditor \gset
select tests.create_assignment(:'ven', :'open', :'editor', :'edrole') as aeditoropen \gset
-- An approved reviewer the close-out never paid.
select tests.create_assignment(:'ven', :'sub', :'unpaid', :'revrole') as aunpaid \gset
update public.submissions set status = 'done', completed_at = now() where id = :'sub';
insert into public.conflicts (submissionid, scholarid) values (:'sub', :'conflicted');

-- Enough for three payments of 3.
insert into public.tokens (currency, venue) select :'cur', :'ven' from generate_series(1, 9);

-- ---- Who may not ---------------------------------------------------------------
select tests.authenticate_as(:'missed');
select throws_ok(
	format('select public.pay_missed_work(%L, %L, %L, '''', '''')', :'sub', :'revrole', :'missed'),
	'42501',
	null,
	'someone who cannot approve the role cannot pay for missed work'
);

select tests.authenticate_as_anon();
select throws_ok(
	format('select public.pay_missed_work(%L, %L, %L, '''', '''')', :'sub', :'revrole', :'missed'),
	'42501',
	null,
	'an anonymous caller cannot call it at all'
);

-- ---- What may not be paid ------------------------------------------------------
select tests.authenticate_as(:'editor');
select throws_ok(
	format('select public.pay_missed_work(%L, %L, %L, '''', '''')', :'open', :'revrole', :'missed'),
	'RR033',
	null,
	'a submission under review is assigned and compensated as usual'
);
select throws_ok(
	format('select public.pay_missed_work(%L, %L, %L, '''', '''')', :'sub', :'edrole', :'missed'),
	'RR023',
	null,
	'editors are paid by marking a submission done, not afterwards'
);
select throws_ok(
	format('select public.pay_missed_work(%L, %L, %L, '''', '''')', :'sub', :'revrole', :'author'),
	'RR033',
	null,
	'an author cannot be paid for work on their own submission'
);
select throws_ok(
	format('select public.pay_missed_work(%L, %L, %L, '''', '''')', :'sub', :'revrole', :'conflicted'),
	'RR033',
	null,
	'a scholar with a conflict cannot be paid for work on it'
);

-- ---- The editor pays someone the close-out missed ------------------------------
select is(
	(select public.pay_missed_work(:'sub', :'revrole', :'missed', 'Paid', 'Mint') ->> 'status'),
	'transferred',
	'the editor of a done submission can pay someone whose work was missed'
);
select tests.clear_authentication();
select ok(
	(select approved and completed and not offer from public.assignments
		where submission = :'sub' and role = :'revrole' and scholar = :'missed'),
	'their work is recorded as an approved, completed assignment'
);
select is(
	(select count(*)::integer from public.tokens where scholar = :'missed'),
	3,
	'and they hold the role''s pay'
);

select tests.authenticate_as(:'editor');
select throws_ok(
	format('select public.pay_missed_work(%L, %L, %L, '''', '''')', :'sub', :'revrole', :'missed'),
	'RR021',
	null,
	'the same work cannot be paid twice'
);

-- ---- An existing unpaid row is paid, not duplicated ----------------------------
select is(
	(select public.pay_missed_work(:'sub', :'revrole', :'unpaid', 'Paid', 'Mint') ->> 'status'),
	'transferred',
	'a reviewer seated but never paid can be paid'
);
select tests.clear_authentication();
select is(
	(select count(*)::integer from public.assignments
		where submission = :'sub' and role = :'revrole' and scholar = :'unpaid'),
	1,
	'through their existing assignment rather than a second one'
);
select ok(
	(select completed from public.assignments where id = :'aunpaid'),
	'which is now completed'
);

-- ---- A venue admin may too -----------------------------------------------------
select tests.authenticate_as(:'admin');
select is(
	(select public.pay_missed_work(:'sub', :'revrole', :'late', 'Paid', 'Mint') ->> 'status'),
	'transferred',
	'a venue admin can pay for missed work'
);

-- ---- A short reserve proposes a mint and leaves the row unpaid -----------------
select is(
	(select public.pay_missed_work(:'sub', :'revrole', :'broke', 'Paid', 'Mint') ->> 'status'),
	'insufficient',
	'with the reserve spent, paying reports the shortfall'
);
select tests.clear_authentication();
select ok(
	(select approved and not completed from public.assignments
		where submission = :'sub' and role = :'revrole' and scholar = :'broke'),
	'and the work is recorded, approved and unpaid, for Complete once tokens are minted'
);
select ok(
	(select count(*) = 1 from public.transactions
		where to_venue = :'ven' and status = 'proposed' and purpose = 'Mint'),
	'with one mint proposed for the shortfall'
);

select * from finish();
rollback;
