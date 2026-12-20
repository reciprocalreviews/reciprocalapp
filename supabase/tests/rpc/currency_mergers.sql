-- Currency mergers (#35).
--
-- What these assert:
--   1. Only a minter of one of the two proposes, and it takes every minter of both.
--   2. A merger replaces every holder's tokens, reserves included, rounding UP, and both
--      currencies stay conserved holder by holder.
--   3. The closing step moves the venue, converts its prices, re-prices what is still
--      awaiting approval, ends the old currency's rates, and joins the minters.
--   4. The old currency is gone for good: nothing mints or moves in it, and a charge
--      paid in it is worth its converted amount.
--   5. Everyone affected is told.
--   6. A merger done in small batches ends exactly where one done at once does, and the
--      currency is frozen in between.
--   7. One merger at a time; the batch functions are not a client's to call.
--   8. A charge paid before the merger is refunded in the surviving currency.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(41);

select tests.clear_authentication();
select tests.create_scholar('mg_a1@test.local') as a1 \gset
select tests.create_scholar('mg_b1@test.local') as b1 \gset
select tests.create_scholar('mg_admin@test.local') as admin \gset
select tests.create_scholar('mg_h1@test.local') as h1 \gset
select tests.create_scholar('mg_h2@test.local') as h2 \gset
select tests.create_scholar('mg_outsider@test.local') as outsider \gset
select tests.create_currency(array[:'a1']::uuid[]) as cur_a \gset
select tests.create_currency(array[:'b1']::uuid[]) as cur_b \gset
select tests.create_currency(array[:'b1']::uuid[]) as cur_c \gset
update public.currencies set name = 'Alpha' where id = :'cur_a';
update public.currencies set name = 'Beta' where id = :'cur_b';
update public.currencies set name = 'Gamma' where id = :'cur_c';
select tests.create_venue(:'cur_b', array[:'admin']::uuid[], 10) as ven_b \gset
select tests.create_venue(:'cur_c', array[:'admin']::uuid[]) as ven_c \gset
select tests.create_submission_type(:'ven_b', 10) as st_paid \gset
select tests.create_submission_type(:'ven_b', 0) as st_free \gset
select tests.create_role(:'ven_b') as role_b \gset
insert into public.compensation (submission_type, role, amount) values (:'st_paid', :'role_b', 5);

-- Beta: 20 minted into the reserve; h1 is paid 7 and h2 3, leaving 10 in the reserve.
select tests.authenticate_as(:'b1');
select public.mint_tokens(:'cur_b', 20, :'ven_b', 'Seed') as _m \gset
select public.mint_tokens(:'cur_c', 12, :'ven_c', 'Seed') as _m2 \gset
select tests.authenticate_as(:'admin');
select public.transfer_tokens(:'cur_b', :'ven_b', 'venueid', :'h1', 'scholarid', 7, 'Pay', null) as _t1 \gset
select public.transfer_tokens(:'cur_b', :'ven_b', 'venueid', :'h2', 'scholarid', 3, 'Pay', null) as _t2 \gset
select public.transfer_tokens(:'cur_c', :'ven_c', 'venueid', :'h1', 'scholarid', 7, 'Pay', null) as _t3 \gset
select tests.clear_authentication();

-- A charge of 4 Beta still awaiting h1's approval, and a Beta rate that will have to end.
insert into public.transactions (creator, from_scholar, to_venue, tokens, currency, purpose, status)
values (:'admin', :'h1', :'ven_b', array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[4]), :'cur_b', 'Open charge', 'proposed')
returning id as open_txn \gset
select tests.authenticate_as(:'b1');
select (public.propose_exchange(:'cur_b', :'cur_c', 1, 1, 'Both mine')->>'id')::uuid as rate_bc \gset

-- ---- 1. Proposing and agreeing ----------------------------------------------------
select tests.authenticate_as(:'outsider');
select throws_ok(
	format($$ select public.propose_merger(%L, %L, 3, 2, '') $$, :'cur_b', :'cur_a'),
	null, null,
	'someone who mints neither currency cannot propose a merger'
);
select throws_ok(
	format($$ select public.merger_preview(%L, %L, 3, 2) $$, :'cur_b', :'cur_a'),
	null, null,
	'or preview one'
);

select tests.authenticate_as(:'b1');
select public.merger_preview(:'cur_b', :'cur_a', 3, 2) as preview \gset
select is((:'preview'::jsonb->>'holders')::int, 2, 'the preview counts the scholars who hold it');
select is((:'preview'::jsonb->>'supply_from')::int, 20, 'and the supply to be replaced');
select is((:'preview'::jsonb->>'created')::int, 14, 'and what replaces it: 5 + 2 + 7, each holder rounded up');
select is(
	:'preview'::jsonb #>> '{venues,0,prices,0,after}',
	'7',
	'and each price after conversion'
);

select public.propose_merger(:'cur_b', :'cur_a', 3, 2, 'One community now') as proposed \gset
select (:'proposed'::jsonb->>'id')::uuid as mg \gset
select tests.clear_authentication();
select is((:'proposed'::jsonb->>'active')::boolean, false, 'a merger the other minter must approve has not begun');
select is(
	(select count(*)::int from public.emails where event = 'MergerProposed' and scholar = :'a1'),
	1,
	'the other currency''s minter is asked, by the merger''s own email'
);
select is(
	(select count(*)::int from public.tokens where currency = :'cur_b'),
	20,
	'and nothing has moved'
);

select tests.authenticate_as(:'a1');
select is(public.approve_exchange(:'mg'), true, 'the last approval starts it');
select tests.clear_authentication();

-- ---- 2. Tokens --------------------------------------------------------------------
select is(
	(select count(*)::int from public.tokens where currency = :'cur_b'),
	0,
	'no token of the old currency is left'
);
select is(
	(select array[
		(select count(*)::int from public.tokens where currency = :'cur_a' and scholar = :'h1'),
		(select count(*)::int from public.tokens where currency = :'cur_a' and scholar = :'h2'),
		(select count(*)::int from public.tokens where currency = :'cur_a' and venue = :'ven_b')
	]),
	array[5, 2, 7],
	'7, 3 and 10 at 3 for 2 become 5, 2 and 7: every holder rounded up'
);
select is(
	(select count(*)::int from public.conservation_violations(:'cur_a')),
	0,
	'the surviving currency is conserved, holder by holder'
);
select is(
	(select count(*)::int from public.conservation_violations(:'cur_b')),
	0,
	'and so is the one that was retired'
);
select is(
	(select count(*)::int from public.tokens_as_of(now()) where currency = :'cur_b'),
	0,
	'replaying the ledger agrees that none of it exists'
);

-- ---- 3. The closing step ----------------------------------------------------------
select is(
	(select array[status::text, (ended_at is not null)::text] from public.exchanges where id = :'mg'),
	array['merged', 'true'],
	'the merger is recorded as done'
);
select is(
	(select array[merging::text, merged_into::text] from public.currencies where id = :'cur_b'),
	array['false', :'cur_a'],
	'the old currency is marked merged into the other, and no longer merging'
);
select is(
	(select currency from public.venues where id = :'ven_b'),
	:'cur_a'::uuid,
	'its venue now uses the surviving currency'
);
select is(
	(select array[
		(select submission_cost from public.submission_types where id = :'st_paid'),
		(select submission_cost from public.submission_types where id = :'st_free'),
		(select amount from public.compensation where submission_type = :'st_paid' and role = :'role_b'),
		(select welcome_amount from public.venues where id = :'ven_b')
	]),
	array[7, 0, 4, 7],
	'a cost of 10 becomes 7, free stays free, pay of 5 becomes 4, a welcome of 10 becomes 7'
);
select is(
	(select array[currency::text, amount::text, status::text] from public.transactions where id = :'open_txn'),
	array[:'cur_a', '3', 'proposed'],
	'a charge still awaiting approval is re-priced: 4 becomes 3, in the new currency'
);
select is(
	(select status::text from public.exchanges where id = :'rate_bc'),
	'ended',
	'the old currency''s rates end'
);
select ok(
	(select :'b1'::uuid = any (minters) and :'a1'::uuid = any (minters) from public.currencies where id = :'cur_a'),
	'its minters join the surviving currency''s'
);

-- ---- 4. Gone for good -------------------------------------------------------------
select tests.authenticate_as(:'b1');
select throws_ok(
	format($$ select public.mint_tokens(%L, 1, %L, 'More') $$, :'cur_b', :'ven_b'),
	'RR034', null,
	'nothing is minted in a merged currency'
);
select throws_ok(
	format($$ select public.propose_merger(%L, %L, 1, 1, '') $$, :'cur_b', :'cur_c'),
	'RR034', null,
	'and it cannot be merged again'
);
select tests.clear_authentication();
select is(
	(select array[public._live_currency(:'cur_b')::text, public._live_amount(:'cur_b', 10)::text, public._live_amount(:'cur_a', 10)::text]),
	array[:'cur_a', '7', '10'],
	'a charge of 10 paid in it is now worth 7 of the surviving currency'
);
update public.transactions set tokens = tokens where id = :'open_txn';
select throws_ok(
	format($$ update public.transactions set tokens = tokens || tokens where id = %L $$, :'open_txn'),
	'RR005', null,
	'outside a merger, a transaction still cannot change its amount'
);

-- ---- 5. Told ----------------------------------------------------------------------
select is(
	(select array[args->>4, args->>5] from public.emails where event = 'MergerBalance' and scholar = :'h1' and args->>0 = 'Beta'),
	array['7', '5'],
	'a holder is told what they held and what they hold now'
);
select ok(
	(select args->>5 like '%costs 7, was 10%' and args->>5 like '%Test Role: paid 4, was 5%' and args->>5 like '%welcomed with 7, was 10%'
		from public.emails where event = 'MergerPrices' and scholar = :'admin' and args->>1 = 'Beta'),
	'the venue''s admin is told every price that changed'
);
select is(
	(select array_agg(scholar order by scholar) from public.emails where event = 'MergerComplete' and args->>1 = 'Beta'),
	(select array_agg(s order by s) from unnest(array[:'a1', :'b1']::uuid[]) s),
	'and the minters of both are told it is done'
);

-- ---- 6. In batches ----------------------------------------------------------------
-- First, h1 pays 3 Gamma for a submission, to be refunded once Gamma is gone: h1 is left
-- holding 4 and the reserve 8.
select tests.create_submission_type(:'ven_c', 3) as st_c \gset
select tests.create_role(:'ven_c', 0) as edrole_c \gset
select tests.create_volunteer(:'admin', :'edrole_c', 'accepted') as v_admin \gset
select tests.authenticate_as(:'h1');
select public.create_submission(:'ven_c', 'MG-1', null, null, :'st_c',
	array[:'h1']::uuid[], array[3], 'Paid in Gamma', 'x', null, 'Payment for MG-1') as _s \gset
select tests.clear_authentication();
select id as sub_c from public.submissions where venue = :'ven_c' and externalid = 'MG-1' \gset

-- Gamma into Alpha at 3 for 2, started by hand so the first batch can be a small one.
-- b1 mints both by now, so a proposal would run to the end at once.
insert into public.exchanges (kind, status, currency_from, currency_to, amount_from, amount_to, proposer, approvers, decided_at)
values ('merger', 'merging', :'cur_c', :'cur_a', 3, 2, :'b1', array[:'b1', :'a1']::uuid[], now())
returning id as mg2 \gset
update public.currencies set merging = true where id = :'cur_c';

select is(public._merge_step(:'mg2', 5), false, 'a small batch does not finish it');
select ok(
	(select count(*) from public.tokens where currency = :'cur_c') between 1 and 11,
	'but it makes progress'
);
select tests.authenticate_as(:'admin');
select throws_ok(
	format($$ select public.transfer_tokens(%L, %L, 'venueid', %L, 'scholarid', 1, 'Pay', null) $$, :'cur_c', :'ven_c', :'h2'),
	'RR035', null,
	'nothing moves in a currency while it is being merged'
);
select throws_ok(
	format($$ select public._merge_step(%L, 5) $$, :'mg2'),
	'42501', null,
	'a client cannot run a batch'
);
select throws_ok(
	$$ select public.continue_mergers() $$,
	'42501', null,
	'or the job that runs them'
);
select tests.authenticate_as(:'a1');
select throws_ok(
	format($$ select public.propose_merger(%L, %L, 1, 1, '') $$, :'cur_a', :'cur_c'),
	null, null,
	'and no second merger starts on a currency in the middle of one'
);
select tests.clear_authentication();

select public.continue_mergers() as _c1 \gset
select is(
	(select array[
		(select count(*)::int from public.tokens where currency = :'cur_c'),
		-- h1: 5 from Beta, and 4 Gamma that become 3 however the batches fell.
		(select count(*)::int from public.tokens where currency = :'cur_a' and scholar = :'h1'),
		(select count(*)::int from public.tokens where currency = :'cur_a' and venue = :'ven_c')
	]),
	array[0, 8, 6],
	'the job finishes it, and 4 and 8 still become 3 and 6'
);
select is(
	(select array[x.status::text, c.merged_into::text]
		from public.exchanges x join public.currencies c on c.id = x.currency_from where x.id = :'mg2'),
	array['merged', :'cur_a'],
	'and closes it'
);
select is(
	(select count(*)::int from public.conservation_violations(:'cur_a'))
		+ (select count(*)::int from public.conservation_violations(:'cur_c')),
	0,
	'with both currencies conserved'
);

-- ---- 8. Refunds after a merger ----------------------------------------------------
select tests.authenticate_as(:'admin');
select is(
	(select r->>'verdict' from jsonb_array_elements(
		(public.refund_submissions(:'ven_c', array[:'sub_c']::uuid[], 'Refund'))->'rows') r),
	'refunded',
	'a submission paid for in the retired currency can still be refunded'
);
select tests.clear_authentication();
select is(
	(select array[
		(select count(*)::int from public.tokens where currency = :'cur_a' and scholar = :'h1'),
		(select count(*)::int from public.tokens where currency = :'cur_a' and venue = :'ven_c')
	]),
	array[10, 4],
	'the 3 Gamma paid come back as 2 of the surviving currency, from the reserve'
);
select is(
	(select count(*)::int from public.conservation_violations(:'cur_a')),
	0,
	'and the surviving currency is still conserved'
);

select * from finish();
rollback;
