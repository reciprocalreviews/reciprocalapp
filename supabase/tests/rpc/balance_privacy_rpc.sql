-- Who may see another scholar's balance: public.can_see_balances and the two
-- RPCs that depend on it.
--
-- #109 resolved: balances are not public. The audience is the holder, the people who
-- assign work at a venue using that currency (its admins, and volunteers in its top role
-- or a role that approves another), and that currency's minters.
--
-- And what the audience sees of someone else is what they held at the start of the week
-- (public.balance_snapshots), not what they hold now: a live balance moves when its
-- holder is paid, which says who was just paid. Only your own balance is live.
--
-- WHY THE RULE IS HERE RATHER THAN IN THE POLICY
--
-- A policy is evaluated once PER ROW, and public.tokens has one row per token, so
-- a reserve holding a community's supply would pay for the audience test a
-- quarter of a million times. The tokens policy therefore answers only what a
-- per-row test must -- is this row mine, or a venue's -- and every cross-scholar
-- read goes through scholar_balances, which asks can_see_balances ONCE per call.
-- tokens_rls.sql asserts the table side; this file asserts the RPC side. Neither
-- is meaningful without the other.
begin;

\ir ../_helpers/helpers.sql.inc
select plan(21);

--------------------------------------------------------------------------------
-- Fixtures: one currency, one venue on it, and a second venue on a DIFFERENT
-- currency, so the tests can prove the audience is currency-scoped rather than
-- "anyone who volunteers anywhere".
--------------------------------------------------------------------------------
select tests.clear_authentication();
select tests.create_scholar('bp_holder@test.local') as holder \gset
select tests.create_scholar('bp_minter@test.local') as minter \gset
select tests.create_scholar('bp_admin@test.local') as vadmin \gset
select tests.create_scholar('bp_reviewer@test.local') as reviewer \gset
select tests.create_scholar('bp_quit@test.local') as quitter \gset
select tests.create_scholar('bp_elsewhere@test.local') as elsewhere \gset
select tests.create_scholar('bp_nobody@test.local') as nobody \gset

select tests.create_currency(array[:'minter']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'vadmin']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as role \gset
select tests.create_volunteer(:'reviewer', :'role') as vol \gset

-- A role approved by the top role, with an ordinary volunteer who assigns nobody; and a
-- role that approves it in turn, with a volunteer who does.
select tests.create_scholar('bp_plain@test.local') as plain \gset
select tests.create_scholar('bp_approver@test.local') as approver \gset
select tests.create_role(:'ven', 1, :'role') as mid_role \gset
select tests.create_role(:'ven', 2, :'mid_role') as plain_role \gset
select tests.create_volunteer(:'approver', :'mid_role') as vol_approver \gset
select tests.create_volunteer(:'plain', :'plain_role') as vol_plain \gset

-- A volunteer who stepped down. The row survives on purpose (it is what stops a
-- welcome grant being made twice), so `accepted` alone would leave visibility
-- behind forever -- can_see_balances requires `active` as well.
select tests.create_volunteer(:'quitter', :'role') as vol_quit \gset
update public.volunteers set active = false where id = :'vol_quit';

-- An accepted, active volunteer at a venue on a DIFFERENT currency.
select tests.create_currency(array[:'minter']::uuid[]) as other_cur \gset
select tests.create_venue(:'other_cur', array[:'nobody']::uuid[]) as other_ven \gset
select tests.create_role(:'other_ven', 0) as other_role \gset
select tests.create_volunteer(:'elsewhere', :'other_role') as vol_elsewhere \gset

-- Nine tokens for the holder, in the currency under test.
insert into public.tokens (currency, scholar)
select :'cur', :'holder' from generate_series(1, 9);

-- The week's snapshot, taken now: the holder has nine.
select public.take_balance_snapshot(clock_timestamp());

create or replace function pg_temp.balance_rows (p_viewer uuid) returns bigint language plpgsql as $$
declare _n bigint;
begin
	perform tests.authenticate_as(p_viewer);
	select count(*) into _n from public.scholar_balances(
		(select id from public.currencies where id = current_setting('pg_temp.cur')::uuid),
		array[current_setting('pg_temp.holder')::uuid]
	);
	return _n;
end;
$$;

select set_config('pg_temp.cur', :'cur', false);
select set_config('pg_temp.holder', :'holder', false);

--------------------------------------------------------------------------------
-- In the audience.
--------------------------------------------------------------------------------
select tests.authenticate_as(:'vadmin');
select ok(public.can_see_balances(:'cur'), 'a venue admin on this currency is in the audience');

select tests.authenticate_as(:'reviewer');
select ok(public.can_see_balances(:'cur'), 'an active volunteer in the top role is in the audience');

select tests.authenticate_as(:'approver');
select ok(
	public.can_see_balances(:'cur'),
	'an active volunteer in a role that approves another is in the audience'
);

select tests.authenticate_as(:'minter');
select ok(public.can_see_balances(:'cur'), 'a minter of the currency is in the audience');

--------------------------------------------------------------------------------
-- Out of it.
--------------------------------------------------------------------------------
select tests.authenticate_as(:'nobody');
select ok(not public.can_see_balances(:'cur'), 'an unaffiliated scholar is not in the audience');

select tests.authenticate_as(:'plain');
select ok(
	not public.can_see_balances(:'cur'),
	'a volunteer in a role that approves nobody is not in the audience'
);

select tests.authenticate_as(:'quitter');
select ok(
	not public.can_see_balances(:'cur'),
	'a volunteer who stepped down loses the audience -- the row survives, the access does not'
);

select tests.authenticate_as(:'elsewhere');
select ok(
	not public.can_see_balances(:'cur'),
	'volunteering at a venue on another currency confers nothing here'
);

select tests.authenticate_as(:'holder');
select ok(
	not public.can_see_balances(:'cur'),
	'holding tokens does not put you in the audience for everyone else''s'
);

--------------------------------------------------------------------------------
-- scholar_balances honours it, and always returns you your own row.
--------------------------------------------------------------------------------
select is(pg_temp.balance_rows(:'vadmin'), 1::bigint, 'a venue admin gets the holder''s balance');
select is(pg_temp.balance_rows(:'nobody'), 0::bigint, 'an outsider gets nothing back');
select is(pg_temp.balance_rows(:'holder'), 1::bigint, 'the holder always gets their own row');
select is(pg_temp.balance_rows(:'plain'), 0::bigint, 'an ordinary volunteer gets nothing back');

--------------------------------------------------------------------------------
-- Other people's balances are as of the snapshot; your own is live.
--------------------------------------------------------------------------------
select tests.clear_authentication();
insert into public.tokens (currency, scholar)
select :'cur', :'holder' from generate_series(1, 4);

select tests.authenticate_as(:'vadmin');
select is(
	(select count from public.scholar_balances(:'cur', array[:'holder']::uuid[])),
	9::bigint,
	'an admin sees what the holder had at the snapshot, not the four tokens since'
);
select tests.authenticate_as(:'holder');
select is(
	(select count from public.scholar_balances(:'cur', array[:'holder']::uuid[])),
	13::bigint,
	'the holder sees their own balance as it stands now'
);

select tests.clear_authentication();
select public.take_balance_snapshot(clock_timestamp());
select tests.authenticate_as(:'vadmin');
select is(
	(select count from public.scholar_balances(:'cur', array[:'holder']::uuid[])),
	13::bigint,
	'the next snapshot brings the admin up to date'
);

-- The snapshot is not a table anyone reads directly, and only the service role takes one.
select throws_ok(
	'select 1 from public.balance_snapshots', '42501', null,
	'the snapshot table is not readable through the API'
);
select throws_ok(
	'select public.take_balance_snapshot()', '42501', null,
	'a signed-in scholar cannot take a snapshot'
);

--------------------------------------------------------------------------------
-- A submitter learns nothing about whether a co-author can pay. The check that
-- answered yes or no for anyone let repeated questions find an exact balance.
-- Submitting works without it: the co-author's charge waits for their approval.
--------------------------------------------------------------------------------
select tests.clear_authentication();
reset role;
select hasnt_function('public', 'authors_can_cover', 'nothing answers whether someone else can cover a charge');
select tests.create_submission_type(:'ven', 5) as stype \gset
select tests.authenticate_as(:'holder');
select lives_ok(
	format(
		$$ select public.create_submission(%L, 'BP-1', null, null, %L, array[%L, %L]::uuid[], array[3, 2], 'T', 'E', null, 'Payment') $$,
		:'ven', :'stype', :'holder', :'nobody'
	),
	'a submission can be made with a co-author who holds nothing'
);
select tests.clear_authentication();
reset role;
select results_eq(
	$$ select t.from_scholar = current_setting('pg_temp.holder')::uuid, t.status::text
		from public.transactions t join public.submissions s on s.id = t.submission
		where s.externalid = 'BP-1' order by 1 $$,
	$$ values (false, 'proposed'), (true, 'approved') $$,
	'the submitter has paid their share and the co-author has been asked for theirs'
);

select * from finish();

rollback;
