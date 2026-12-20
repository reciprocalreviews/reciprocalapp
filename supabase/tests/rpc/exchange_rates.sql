-- Exchange rates and conversion (#34).
--
-- What these assert, in the order a rate lives:
--   1. Only a minter of one of the two currencies proposes; one open proposal per pair.
--   2. It takes EVERY current minter of both to make it active, and the others are told.
--   3. A scholar converts their own tokens in whole bundles, and both currencies stay
--      conserved, holder by holder.
--   4. A new rate replaces the old one in the same moment.
--   5. A change of minters can complete a proposal.
--   6. One minter declines; only the proposer withdraws; ONE minter ends an active rate.
--   7. The sole minter of both currencies needs nobody else.
--   8. A proposal left open is chased weekly, and only with whoever has not answered.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(45);

select tests.clear_authentication();
select tests.create_scholar('xr_a1@test.local') as a1 \gset
select tests.create_scholar('xr_a2@test.local') as a2 \gset
select tests.create_scholar('xr_b1@test.local') as b1 \gset
select tests.create_scholar('xr_admin@test.local') as admin \gset
select tests.create_scholar('xr_holder@test.local') as holder \gset
select tests.create_scholar('xr_outsider@test.local') as outsider \gset
select tests.create_currency(array[:'a1', :'a2']::uuid[]) as cur_a \gset
select tests.create_currency(array[:'b1']::uuid[]) as cur_b \gset
select tests.create_currency(array[:'b1']::uuid[]) as cur_c \gset
update public.currencies set name = 'Alpha' where id = :'cur_a';
update public.currencies set name = 'Beta' where id = :'cur_b';
select tests.create_venue(:'cur_a', array[:'admin']::uuid[]) as ven_a \gset

-- The holder gets 8 Alpha, the way anyone does: minted into a reserve, then paid out.
select tests.authenticate_as(:'a1');
select public.mint_tokens(:'cur_a', 8, :'ven_a', 'Seed the reserve') as _m \gset
select tests.authenticate_as(:'admin');
select public.transfer_tokens(:'cur_a', :'ven_a', 'venueid', :'holder', 'scholarid', 8, 'Pay', null) as _t \gset
select tests.clear_authentication();

-- ---- 1. Proposing -----------------------------------------------------------------
select tests.authenticate_as(:'outsider');
select throws_ok(
	format($$ select public.propose_exchange(%L, %L, 3, 2, 'Let me in') $$, :'cur_a', :'cur_b'),
	null, null,
	'someone who mints neither currency cannot propose a rate'
);

select tests.authenticate_as(:'a1');
select public.propose_exchange(:'cur_a', :'cur_b', 3, 2, 'A Beta review is longer') as proposed \gset
select (:'proposed'::jsonb->>'id')::uuid as xch \gset
select tests.clear_authentication();
select is((:'proposed'::jsonb->>'active')::boolean, false, 'a proposal others must approve is not active');
select is(
	(select array[status::text, kind::text, amount_from::text, amount_to::text] from public.exchanges where id = :'xch'),
	array['proposed', 'rate', '3', '2'],
	'it is recorded as a proposed rate of 3 for 2'
);
select is(
	(select approvers from public.exchanges where id = :'xch'),
	array[:'a1']::uuid[],
	'the proposer counts as its first approval'
);
select is(
	(select array_agg(scholar order by scholar) from public.emails where event = 'ExchangeProposed' and args->>1 = 'Alpha'),
	(select array_agg(s order by s) from unnest(array[:'a2', :'b1']::uuid[]) s),
	'the other minters of both currencies are asked, and the proposer is not'
);
select is(
	(select args->>6 from public.emails where event = 'ExchangeProposed' and scholar = :'b1'),
	:'cur_b',
	'each is sent to the exchange page of a currency they mint'
);

select tests.authenticate_as(:'b1');
select throws_ok(
	format($$ select public.propose_exchange(%L, %L, 1, 1, 'Mine instead') $$, :'cur_a', :'cur_b'),
	'RR038', null,
	'a second proposal for the same pair and direction is refused while one is open'
);
select throws_ok(
	format($$ select public.propose_exchange(%L, %L, 0, 1, '') $$, :'cur_b', :'cur_a'),
	'23514', null,
	'a rate needs whole amounts of at least one'
);

-- ---- 2. Approving -----------------------------------------------------------------
select is(public.approve_exchange(:'xch'), false, 'one of two outstanding approvals does not activate it');

select tests.authenticate_as(:'holder');
select throws_ok(
	format($$ select public.convert_tokens(%L, 1) $$, :'xch'),
	'RR041', null,
	'nobody converts at a rate that is only proposed'
);
select throws_ok(
	format($$ select public.approve_exchange(%L) $$, :'xch'),
	null, null,
	'someone who mints neither currency cannot approve'
);

select tests.authenticate_as(:'a2');
select is(public.approve_exchange(:'xch'), true, 'the last approval activates it');
select tests.clear_authentication();
select is(
	(select array[status::text, decided_by::text] from public.exchanges where id = :'xch'),
	array['active', :'a2'],
	'and it is recorded as active, decided by that minter'
);
select is(
	(select count(*)::int from public.emails where event = 'ExchangeApproved' and scholar in (:'a1', :'b1')),
	2,
	'the other minters are told it is in effect'
);
select tests.authenticate_as(:'a1');
select throws_ok(
	format($$ select public.approve_exchange(%L) $$, :'xch'),
	'RR039', null,
	'an active rate is no longer open to approve'
);

-- ---- 3. Converting ----------------------------------------------------------------
select tests.authenticate_as(:'holder');
select is(
	public.convert_tokens(:'xch', 2),
	'{"given": 6, "received": 4}'::jsonb,
	'two bundles at 3 for 2 give 6 and receive 4'
);
select tests.clear_authentication();
select is(
	(select array[
		(select count(*)::int from public.tokens where scholar = :'holder' and currency = :'cur_a'),
		(select count(*)::int from public.tokens where scholar = :'holder' and currency = :'cur_b')
	]),
	array[2, 4],
	'the holder has 2 Alpha left and 4 Beta'
);
select is(
	(select array_agg(array[currency::text, amount::text, (from_scholar is not null)::text, (to_scholar is not null)::text, purpose]
		order by seq)
		from public.transactions where exchange = :'xch'),
	array[
		array[:'cur_a', '6', 'true', 'false', 'Converted 6 Alpha to 4 Beta'],
		array[:'cur_b', '4', 'false', 'true', 'Converted 6 Alpha to 4 Beta']
	],
	'recorded as a burn of 6 Alpha and a mint of 4 Beta, both naming the exchange'
);
select is_empty(
	format($$ select * from public.conservation_violations(%L::uuid) $$, :'cur_a'),
	'the currency converted from is conserved'
);
select is_empty(
	format($$ select * from public.conservation_violations(%L::uuid) $$, :'cur_b'),
	'the currency converted to is conserved'
);
select is(
	(select count(*)::int from public.token_events e
		join public.transactions t on t.id = e.txn
		where t.exchange = :'xch' and e.op in ('burn', 'mint')),
	10,
	'every token destroyed or created is attributed to its transaction'
);
select is(
	(select converted_90d from public.exchange_volumes(:'cur_b') where exchange = :'xch'),
	6,
	'the rate reports 6 tokens converted'
);

select tests.authenticate_as(:'holder');
select throws_ok(
	format($$ select public.convert_tokens(%L, 1) $$, :'xch'),
	'RR003', null,
	'converting more than one holds is refused'
);
select throws_ok(
	format($$ select public.convert_tokens(%L, 34) $$, :'xch'),
	'RR040', null,
	'a conversion of more than 100 tokens is refused'
);

-- ---- 4. Changing a rate -----------------------------------------------------------
select tests.authenticate_as(:'b1');
select (public.propose_exchange(:'cur_a', :'cur_b', 1, 1, 'Evened out')->>'id')::uuid as xch2 \gset
select tests.clear_authentication();
select is(
	(select replaces from public.exchanges where id = :'xch2'),
	:'xch'::uuid,
	'a proposal for a pair with an active rate names the rate it would replace'
);
select tests.authenticate_as(:'a1');
select public.approve_exchange(:'xch2') as _a \gset
select tests.authenticate_as(:'a2');
select public.approve_exchange(:'xch2') as _a \gset
select tests.clear_authentication();
select is(
	(select array_agg(status::text order by proposed, id = :'xch2') from public.exchanges where id in (:'xch', :'xch2')),
	array['replaced', 'active'],
	'once approved, the new rate is active and the old one replaced'
);

-- ---- 5. A change of minters -------------------------------------------------------
select tests.authenticate_as(:'b1');
select (public.propose_exchange(:'cur_b', :'cur_a', 1, 1, 'And back')->>'id')::uuid as back \gset
select tests.authenticate_as(:'a1');
select is(public.approve_exchange(:'back'), false, 'with a2 outstanding, the reverse rate waits');
update public.currencies set minters = array[:'a1']::uuid[] where id = :'cur_a';
select tests.clear_authentication();
select is(
	(select status::text from public.exchanges where id = :'back'),
	'active',
	'when the minter who had not approved stops minting, the proposal takes effect'
);

-- ---- 6. Declining, withdrawing, ending --------------------------------------------
select tests.authenticate_as(:'a1');
select (public.propose_exchange(:'cur_a', :'cur_c', 2, 1, '')->>'id')::uuid as to_c \gset
select tests.authenticate_as(:'b1');
select throws_ok(
	format($$ select public.decline_exchange(%L, '  ') $$, :'to_c'),
	null, null,
	'declining needs a reason'
);
select lives_ok(
	format($$ select public.decline_exchange(%L, 'Gamma is not ready') $$, :'to_c'),
	'one minter of either currency declines a proposal'
);
select tests.clear_authentication();
select is(
	(select array[status::text, decline_reason] from public.exchanges where id = :'to_c'),
	array['declined', 'Gamma is not ready'],
	'and it is recorded with their reason'
);

select tests.authenticate_as(:'a1');
select (public.propose_exchange(:'cur_a', :'cur_c', 2, 1, 'Again')->>'id')::uuid as to_c2 \gset
select tests.authenticate_as(:'b1');
select throws_ok(
	format($$ select public.withdraw_exchange(%L) $$, :'to_c2'),
	null, null,
	'only the proposer withdraws a proposal'
);
select tests.authenticate_as(:'a1');
select lives_ok(format($$ select public.withdraw_exchange(%L) $$, :'to_c2'), 'the proposer withdraws it');
select throws_ok(
	format($$ select public.approve_exchange(%L) $$, :'to_c2'),
	'RR039', null,
	'a withdrawn proposal cannot be approved'
);

select tests.authenticate_as(:'outsider');
select throws_ok(
	format($$ select public.end_exchange(%L, 'Not mine') $$, :'xch2'),
	null, null,
	'someone who mints neither currency cannot end a rate'
);
select tests.authenticate_as(:'b1');
select lives_ok(
	format($$ select public.end_exchange(%L, 'Alpha minted too much') $$, :'xch2'),
	'ONE minter of either currency ends an active rate'
);
select tests.authenticate_as(:'holder');
select throws_ok(
	format($$ select public.convert_tokens(%L, 1) $$, :'xch2'),
	'RR041', null,
	'nobody converts at a rate that has ended'
);
select tests.clear_authentication();
select is(
	(select count(*)::int from public.emails where event = 'ExchangeEnded' and scholar = :'a1'),
	1,
	'the other minters are told it ended'
);

-- ---- 7. One minter of both, and merged currencies ---------------------------------
select tests.authenticate_as(:'b1');
select is(
	(public.propose_exchange(:'cur_b', :'cur_c', 1, 2, 'Both mine')->>'active')::boolean,
	true,
	'the sole minter of both currencies needs nobody else'
);
select tests.clear_authentication();
select is(
	(select count(*)::int from public.emails where event in ('ExchangeProposed', 'ExchangeApproved')
		and args->>1 = 'Beta' and args->>2 = 'Test Currency'),
	0,
	'and nobody is emailed, there being nobody else'
);

-- ---- 8. Reminders -----------------------------------------------------------------
-- Read through the emails this test's own currencies produced, never the function's
-- count: a restored production database has open proposals of its own. Alpha's only
-- minter by now is a1, who proposed it, so it waits on b1 alone.
select tests.authenticate_as(:'a1');
select (public.propose_exchange(:'cur_a', :'cur_b', 5, 4, 'Try again')->>'id')::uuid as xch3 \gset
select tests.clear_authentication();
select public.queue_exchange_reminders() as _r1 \gset
select is(
	(select count(*)::int from public.emails where event = 'ExchangePending' and args->>1 = 'Alpha'),
	0,
	'a proposal made today is not chased'
);
update public.exchanges set proposed = now() - interval '8 days' where id = :'xch3';
select public.queue_exchange_reminders() as _r2 \gset
select is(
	(select array_agg(scholar) from public.emails where event = 'ExchangePending' and args->>1 = 'Alpha'),
	array[:'b1']::uuid[],
	'after a week only the minter who has not answered is reminded'
);
select public.queue_exchange_reminders() as _r3 \gset
select is(
	(select count(*)::int from public.emails where event = 'ExchangePending' and args->>1 = 'Alpha'),
	1,
	'and not again the same week'
);
set local role authenticated;
select throws_ok(
	$$ select public.queue_exchange_reminders() $$,
	'42501', null,
	'only the reminder job can queue them'
);
reset role;

update public.currencies set merged_into = :'cur_b', merged_at = now() where id = :'cur_c';
select tests.authenticate_as(:'b1');
select throws_ok(
	format($$ select public.propose_exchange(%L, %L, 1, 1, '') $$, :'cur_a', :'cur_c'),
	'RR034', null,
	'no rate is proposed with a currency that was merged'
);

select * from finish();
rollback;
