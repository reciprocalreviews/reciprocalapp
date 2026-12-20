-- The ledger survives a token being destroyed, and the paths around it are closed.
--
-- Until currencies could be exchanged and merged (#34, #35) nothing ever deleted a
-- token, and the integrity checks were written as if nothing ever would: a burned
-- token replayed as a row owned by nobody, and every transaction that had ever cited
-- it became a dangling reference. This asserts the groundwork those features stand
-- on, before either exists:
--
--   1. A RECORDED burn leaves replay, dangling refs and conservation clean.
--   2. An UNRECORDED burn is reported.
--   3. A transaction may lack a destination only as half of an exchange, and a
--      client cannot write that half.
--   4. Nothing mints or moves in a currency that is being merged or has been, and a
--      mint lands only in a venue that uses the currency.
--   5. A minter cannot mark their currency merged; an admin cannot change a venue's
--      currency.
--   6. Conversions are classed by their exchange, not by their shape.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(25);

select tests.clear_authentication();
select tests.create_scholar('burn_minter@test.local') as minter \gset
select tests.create_scholar('burn_admin@test.local') as admin \gset
select tests.create_scholar('burn_holder@test.local') as holder \gset
select tests.create_currency(array[:'minter']::uuid[]) as cur \gset
select tests.create_currency(array[:'minter']::uuid[]) as other \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_venue(:'other', array[:'admin']::uuid[]) as other_ven \gset

insert into public.exchanges (currency_from, currency_to, amount_from, amount_to, proposer)
values (:'cur', :'other', 1, 1, :'minter')
returning id as xch \gset

select tests.authenticate_as(:'minter');
select public.mint_tokens(:'cur', 5, :'ven', 'Seed the reserve') as _m \gset
select tests.clear_authentication();

-- What the whole-database checks say before anything is burned. The seed leaves them
-- at zero, but comparing against a baseline keeps this honest on a database that has
-- seen other work.
select (r->'invariants'->>'replay_mismatches')::int as replay0,
	(r->'invariants'->>'dangling_token_refs')::int as dangling0,
	(r->'invariants'->>'unattributed_moves')::int as unattributed0
from public.reconcile_ledger() r \gset

-- ---- 1. A recorded burn ---------------------------------------------------------
-- Destroy two of the reserve's tokens the way a merger will: the burn is a
-- transaction with a source, no destination and an exchange, and the deletes are
-- attributed to it through app.txn.
select gen_random_uuid() as burn_txn \gset
select array_agg(id) as burned from (
	select id from public.tokens where venue = :'ven' and currency = :'cur' limit 2
) t \gset
select set_config('app.txn', :'burn_txn', true) \gset _
insert into public.transactions (id, creator, from_venue, tokens, currency, purpose, status, exchange)
values (:'burn_txn', :'minter', :'ven', :'burned', :'cur', 'Merged into another currency', 'approved', :'xch');
delete from public.tokens where id = any(:'burned'::uuid[]);
select set_config('app.txn', '', true) \gset _

select is(
	(select count(*)::int from public.token_events where token = any(:'burned'::uuid[]) and op = 'burn' and txn = :'burn_txn'),
	2,
	'each destroyed token logs a burn attributed to its transaction'
);
select is_empty(
	format($$ select 1 from public.tokens_as_of() where token = any(%L::uuid[]) $$, :'burned'),
	'a burned token is absent from tokens_as_of, not a row owned by nobody'
);
select isnt_empty(
	format(
		$$ select 1 from public.tokens_as_of((select min(at) from public.token_events where txn = %L)
			- interval '1 microsecond') where token = any(%L::uuid[]) $$,
		:'burn_txn', :'burned'
	),
	'and is still there as of the moment before it was burned'
);
select is_empty(
	format($$ select * from public.conservation_violations(%L::uuid) $$, :'cur'),
	'a burn recorded as a transaction keeps the currency conserved'
);

select (r->'invariants'->>'replay_mismatches')::int as replay1,
	(r->'invariants'->>'dangling_token_refs')::int as dangling1,
	(r->'invariants'->>'unattributed_moves')::int as unattributed1
from public.reconcile_ledger() r \gset
select is(:replay1, :replay0, 'a recorded burn is not a replay mismatch');
select is(:dangling1, :dangling0, 'transactions citing a burned token are not dangling references');
select is(:unattributed1, :unattributed0, 'a recorded burn is not unattributed');

-- ---- 2. An unrecorded burn ------------------------------------------------------
delete from public.tokens where id = (
	select id from public.tokens where venue = :'ven' and currency = :'cur' limit 1
);
select is(
	(public.reconcile_ledger()->'invariants'->>'unattributed_moves')::int,
	:unattributed0 + 1,
	'a token destroyed with no transaction behind it is reported'
);
select isnt_empty(
	format($$ select * from public.conservation_violations(%L::uuid) $$, :'cur'),
	'and breaks conservation, since nothing debited its holder'
);

-- ---- 3. The shape of a burn -----------------------------------------------------
select throws_ok(
	format(
		$$ insert into public.transactions (creator, from_venue, tokens, currency, purpose, status)
		   values (%L, %L, '{}', %L, 'No destination', 'approved') $$,
		:'minter', :'ven', :'cur'
	),
	'23514', null,
	'a transaction with no destination and no exchange is refused'
);
select throws_ok(
	format(
		$$ insert into public.transactions (creator, tokens, currency, purpose, status, exchange)
		   values (%L, '{}', %L, 'Neither end', 'approved', %L) $$,
		:'minter', :'cur', :'xch'
	),
	'23514', null,
	'even with an exchange, a transaction needs a source or a destination'
);

select tests.authenticate_as(:'holder');
select throws_ok(
	format(
		$$ insert into public.transactions (creator, from_scholar, tokens, currency, purpose, status, exchange)
		   values (%L, %L, '{}', %L, 'Forged burn', 'approved', %L) $$,
		:'holder', :'holder', :'cur', :'xch'
	),
	'42501', null,
	'a client cannot write the exchange column, so cannot record a burn'
);
select tests.clear_authentication();

-- ---- 4. Frozen and merged currencies, and mismatched venues ----------------------
select tests.authenticate_as(:'minter');
select throws_ok(
	format($$ select public.mint_tokens(%L, 1, %L, 'Wrong venue') $$, :'cur', :'other_ven'),
	'RR036', null,
	'mint_tokens refuses a venue that does not use the currency'
);
select tests.clear_authentication();

-- A proposed mint, to approve once the currency is frozen.
insert into public.transactions (creator, to_venue, tokens, currency, purpose, status)
values (:'admin', :'ven', array['00000000-0000-0000-0000-000000000000']::uuid[], :'cur', 'Shortfall', 'proposed')
returning id as proposed_mint \gset

update public.currencies set merging = true where id = :'cur';

select tests.authenticate_as(:'minter');
select throws_ok(
	format($$ select public.mint_tokens(%L, 1, %L, 'While merging') $$, :'cur', :'ven'),
	'RR035', null,
	'mint_tokens refuses a currency that is being merged'
);
select throws_ok(
	format($$ select public.approve_transaction(%L) $$, :'proposed_mint'),
	'RR035', null,
	'approve_transaction refuses a currency that is being merged'
);
select tests.authenticate_as(:'admin');
select throws_ok(
	format(
		$$ select public.transfer_tokens(%L, %L, 'venueid', %L, 'scholarid', 1, 'While merging', null) $$,
		:'cur', :'ven', :'holder'
	),
	'RR035', null,
	'tokens do not move in a currency that is being merged'
);
select tests.clear_authentication();

update public.currencies set merging = false, merged_into = :'other', merged_at = now() where id = :'cur';
select tests.authenticate_as(:'minter');
select throws_ok(
	format($$ select public.mint_tokens(%L, 1, %L, 'After merging') $$, :'cur', :'ven'),
	'RR034', null,
	'mint_tokens refuses a currency that was merged'
);

-- ---- 5. What minters and admins cannot write -------------------------------------
select throws_ok(
	format($$ update public.currencies set merged_into = null, merged_at = null where id = %L $$, :'cur'),
	'42501', null,
	'a minter cannot un-merge their currency'
);
select throws_ok(
	format($$ update public.currencies set merging = true where id = %L $$, :'other'),
	'42501', null,
	'a minter cannot freeze a currency'
);
select lives_ok(
	format($$ update public.currencies set name = 'Renamed', target_max = 4 where id = %L $$, :'other'),
	'a minter can still rename their currency and set its target'
);

select tests.authenticate_as(:'admin');
select throws_ok(
	format($$ update public.venues set currency = %L where id = %L $$, :'other', :'ven'),
	'42501', null,
	'a venue admin has no privilege to change the venue''s currency'
);
select tests.clear_authentication();
select throws_ok(
	format($$ update public.venues set currency = %L where id = %L $$, :'other', :'ven'),
	'RR037', null,
	'outside a merger, the trigger refuses even a role that holds the privilege'
);
select set_config('app.merger', 'on', true) \gset _
select lives_ok(
	format($$ update public.venues set currency = %L where id = %L $$, :'other', :'ven'),
	'a merger can'
);
select set_config('app.merger', '', true) \gset _

-- ---- 6. Classification -----------------------------------------------------------
select is(
	array[
		private.flow_class(:'holder', null, null, 'Converted', :'xch'),
		private.flow_class(null, null, :'holder', 'Converted', :'xch'),
		private.flow_class(null, :'ven', null, 'Merged', :'xch'),
		private.flow_class(null, null, null, 'Merged', :'xch')
	],
	array['converted_out', 'converted_in', 'converted_reserve', 'converted_reserve'],
	'the halves of a conversion or merger are classed by their exchange'
);
select is(
	array[
		private.flow_class(:'holder', null, null, 'Charge', null),
		private.flow_class(null, null, null, 'Mint', null),
		private.flow_class(null, :'ven', :'holder', 'Welcome tokens for x', null),
		private.flow_class(null, :'ven', :'holder', 'Pay', null),
		private.flow_class(:'holder', null, :'admin', 'Gift', null)
	],
	array['charge', 'mint', 'welcome', 'payout', 'gift'],
	'and everything else is classed by shape, as before'
);

select * from finish();
rollback;
