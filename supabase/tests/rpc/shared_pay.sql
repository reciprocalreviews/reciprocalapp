-- Roles whose holders share one compensation (roles.shares_compensation), sized by
-- public._assignment_pay everywhere a payout is.
--
-- Under test: two holders of a sharing role split its amount, the leftover token to one of
-- them by coin toss, the lower random assignment id (5 pays 3 and 2), whether they are paid
-- one at a time (complete_assignment) or as editors when the submission is marked done
-- (_finish_submission); a role that does not share
-- still pays each holder in full; close_submission's reserve check counts shares, not full
-- amounts, and leaves out the seats it is removing; and _assignment_pay is not callable by
-- clients.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

alter table public.emails disable trigger send_on_email_insert;

-- ---- Fixtures (owner context) -------------------------------------------------
select tests.clear_authentication();

select tests.create_scholar('sp_minter@test.local') as minter \gset
select tests.create_scholar('sp_admin@test.local') as admin \gset
select tests.create_scholar('sp_e1@test.local') as e1 \gset
select tests.create_scholar('sp_e2@test.local') as e2 \gset
select tests.create_scholar('sp_g1@test.local') as g1 \gset
select tests.create_scholar('sp_g2@test.local') as g2 \gset
select tests.create_scholar('sp_r1@test.local') as r1 \gset
select tests.create_scholar('sp_r2@test.local') as r2 \gset
select tests.create_scholar('sp_author@test.local') as author \gset

select tests.create_currency(array[:'minter']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as edrole \gset
select tests.create_role(:'ven', 1) as guestrole \gset
select tests.create_role(:'ven', 2) as revrole \gset
update public.roles set shares_compensation = true where id in (:'edrole', :'guestrole');
select tests.create_submission_type(:'ven') as stype \gset

insert into public.compensation (submission_type, role, amount)
values (:'stype', :'edrole', 5), (:'stype', :'guestrole', 5), (:'stype', :'revrole', 4)
on conflict (submission_type, role) do update set amount = excluded.amount;

select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as sub \gset
select tests.create_assignment(:'ven', :'sub', :'e1', :'edrole') as ae1 \gset
select tests.create_assignment(:'ven', :'sub', :'e2', :'edrole') as ae2 \gset
select tests.create_assignment(:'ven', :'sub', :'g1', :'guestrole') as ag1 \gset
select tests.create_assignment(:'ven', :'sub', :'g2', :'guestrole') as ag2 \gset
select tests.create_assignment(:'ven', :'sub', :'r1', :'revrole') as ar1 \gset
select tests.create_assignment(:'ven', :'sub', :'r2', :'revrole') as ar2 \gset

insert into public.tokens (currency, venue) select :'cur', :'ven' from generate_series(1, 100);

-- ---- Not for clients -----------------------------------------------------------
select tests.authenticate_as(:'e1');
select throws_ok(
	format('select public._assignment_pay(%L)', :'ag1'),
	'42501', null,
	'clients cannot call _assignment_pay'
);

-- ---- Paid one at a time --------------------------------------------------------
select public.complete_assignment(:'ag1', 'Pay', 'Mint');
select public.complete_assignment(:'ag2', 'Pay', 'Mint');
select public.complete_assignment(:'ar1', 'Pay', 'Mint');
select public.complete_assignment(:'ar2', 'Pay', 'Mint');
select tests.clear_authentication();

select is(
	(select array_agg(n order by n) from (
		select count(*)::integer as n from public.tokens where scholar in (:'g1', :'g2') group by scholar
	) x),
	array[2, 3],
	'two holders of a sharing role are paid 3 and 2 of its 5'
);
select is(
	(select count(*)::integer from public.tokens
		where scholar = (select scholar from public.assignments where id in (:'ag1', :'ag2') order by id limit 1)),
	3,
	'the leftover token goes by coin toss: to the holder whose random assignment id is lower'
);
select is(
	(select count(*)::integer from public.tokens where scholar = :'r1'),
	4,
	'a role that does not share pays its first holder in full'
);
select is(
	(select count(*)::integer from public.tokens where scholar = :'r2'),
	4,
	'and its second'
);

-- ---- Editors, when the submission is marked done -------------------------------
select tests.authenticate_as(:'e1');
select is(
	(select public.mark_submission_done(:'sub', 'Pay', 'Mint') ->> 'status'),
	'completed',
	'marking done pays the editors'
);
select tests.clear_authentication();
select is(
	(select array_agg(n order by n) from (
		select count(*)::integer as n from public.tokens where scholar in (:'e1', :'e2') group by scholar
	) x),
	array[2, 3],
	'two editors in a sharing role split its 5 as 3 and 2'
);

-- ---- close_submission's reserve check counts shares ----------------------------
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as sub2 \gset
select tests.create_assignment(:'ven', :'sub2', :'e1', :'edrole') as be1 \gset
select tests.create_assignment(:'ven', :'sub2', :'e2', :'edrole') as be2 \gset
select tests.create_assignment(:'ven', :'sub2', :'g1', :'guestrole') as bg1 \gset
-- Exactly what the shares need: 5 for the two editors and 5 for the lone guest. Paying each
-- editor in full would need 15.
update public.tokens set venue = null, scholar = :'minter'
where id in (select id from public.tokens where venue = :'ven' offset 10);
select is(
	(select count(*)::integer from public.tokens where venue = :'ven'),
	10,
	'the reserve holds 10'
);

select tests.authenticate_as(:'e1');
select lives_ok(
	format('select public.close_submission(%L, array[%L]::uuid[], ''{}''::uuid[], ''Pay'', ''Mint'')', :'sub2', :'bg1'),
	'closing out pays the guest and the editors from a reserve sized to their shares'
);
select tests.clear_authentication();
select is(
	(select status::text from public.submissions where id = :'sub2'),
	'done',
	'and the submission is done'
);

-- ---- A seat being removed takes no share ----------------------------------------
-- One editor (5) and two guests sharing 5; closing pays one guest and removes the other, so
-- that guest is paid the whole 5 and the close needs 10. Sized with the removed guest still
-- sharing, it looked like 7 or 8, passed a reserve of 9, and then failed paying out.
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as sub3 \gset
select tests.create_assignment(:'ven', :'sub3', :'e1', :'edrole') as ce1 \gset
select tests.create_assignment(:'ven', :'sub3', :'g1', :'guestrole') as cg1 \gset
select tests.create_assignment(:'ven', :'sub3', :'g2', :'guestrole') as cg2 \gset
update public.tokens set scholar = null, venue = :'ven'
where id in (select id from public.tokens where scholar = :'minter' limit 9);
update public.tokens set venue = null, scholar = :'minter'
where id in (select id from public.tokens where venue = :'ven' offset 9);
select tests.authenticate_as(:'e1');
select is(
	(select public.close_submission(:'sub3', array[:'cg1']::uuid[], array[:'cg2']::uuid[], 'Pay', 'Mint')
		->> 'total_amount'),
	'10',
	'the close is sized at 10, the removed guest taking no share, so a reserve of 9 proposes a mint'
);
select tests.clear_authentication();
select is(
	(select status::text from public.submissions where id = :'sub3'),
	'reviewing',
	'and nothing is closed or paid until it is covered'
);

select * from finish();
rollback;
