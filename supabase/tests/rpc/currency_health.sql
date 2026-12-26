-- RPC tests for currency health: public.currency_health, currency_flows, currency_reserves,
-- currency_reciprocity, the currencies target band, and the monthly digest's
-- currency_digest_candidates / queue_currency_digest.
--
--   WHAT     the figures match a hand-built ledger: payment-free venues excluded, gifts
--            neutral to circulation, welcome grants told from payouts by their purpose.
--   FLOOR    per-scholar breakdowns are null below ten active scholars.
--   WHO MAY  any signed-in scholar reads the aggregates; anon cannot; only minters change
--            the target band; the digest is the service role's alone.
--   ONCE     a minter is sent at most one digest per currency per month.
--
-- The send_on_email_insert trigger is disabled, as in volunteer_digest.sql.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan (63);

alter table public.emails disable trigger send_on_email_insert;

-- ---- Fixtures (owner context) -------------------------------------------------
select tests.clear_authentication();

select tests.create_scholar('ch_minter@test.local') as minter \gset
select tests.create_scholar('ch_admin@test.local') as admin \gset
select tests.create_scholar('ch_outsider@test.local') as outsider \gset
select tests.create_scholar('ch_lapsed@test.local') as lapsed \gset
select tests.create_scholar('ch_freeonly@test.local') as freeonly \gset

select tests.create_currency(array[:'minter']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_role(:'ven', 1) as role \gset
select tests.create_submission_type(:'ven', 10) as stype \gset

-- A payment-free venue on the same currency: its volunteers and its costs are not the
-- currency's business.
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as freeven \gset
update public.venues set payment_free = true where id = :'freeven';
select tests.create_role(:'freeven', 1) as freerole \gset
select tests.create_submission_type(:'freeven', 99) as freetype \gset
select tests.create_volunteer(:'freeonly', :'freerole') as freevol \gset

-- Ten active scholars at the paying venue.
create temporary table ch_scholars (n integer primary key, id uuid not null);
insert into ch_scholars
select g, tests.create_scholar('ch_s' || g || '@test.local') from generate_series(1, 10) g;
select tests.create_volunteer(id, :'role') from ch_scholars;
select id as s1 from ch_scholars where n = 1 \gset
select id as s2 from ch_scholars where n = 2 \gset
select id as s3 from ch_scholars where n = 3 \gset
select id as s4 from ch_scholars where n = 4 \gset

-- Holdings: s1 50 (five submissions' worth), s2 15, s3 5, the rest nothing; a lapsed former
-- holder 4, who is not active anywhere; the reserve 30.
insert into public.tokens (currency, scholar) select :'cur', :'s1' from generate_series(1, 50);
insert into public.tokens (currency, scholar) select :'cur', :'s2' from generate_series(1, 15);
insert into public.tokens (currency, scholar) select :'cur', :'s3' from generate_series(1, 5);
insert into public.tokens (currency, scholar) select :'cur', :'lapsed' from generate_series(1, 4);
insert into public.tokens (currency, venue) select :'cur', :'ven' from generate_series(1, 30);

create function pg_temp.toks (_n integer) returns uuid[] language sql as $$
	select array_agg(gen_random_uuid()) from generate_series(1, _n);
$$;

-- The ledger behind it, all approved.
insert into public.transactions (creator, from_scholar, from_venue, to_scholar, to_venue, tokens, currency, purpose, status, created_at)
values
	(:'minter', null, null, null, :'ven', pg_temp.toks(100), :'cur', 'Seed the reserve', 'approved', now() - interval '100 days'),
	(:'admin', null, :'ven', :'s1', null, pg_temp.toks(20), :'cur', 'Compensation for review', 'approved', now() - interval '10 days'),
	(:'admin', null, :'ven', :'s2', null, pg_temp.toks(10), :'cur', 'Welcome tokens for volunteering', 'approved', now() - interval '10 days'),
	(:'s1', :'s1', null, null, :'ven', pg_temp.toks(10), :'cur', 'Submission charge', 'approved', now() - interval '5 days'),
	(:'s1', :'s1', null, :'s3', null, pg_temp.toks(5), :'cur', 'A gift', 'approved', now() - interval '5 days');

-- A proposed shortfall mint awaiting a minter.
insert into public.transactions (creator, from_scholar, from_venue, to_scholar, to_venue, tokens, currency, purpose, status)
values (
	:'admin', null, null, null, :'ven',
	array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[7]),
	:'cur', 'The reserve cannot cover compensation', 'proposed'
);

-- What the reserve owes: s4 is seated, unpaid, on a submission still under review, in a role
-- paid 3; s3's seat is finished and owes nothing.
insert into public.compensation (submission_type, role, amount) values (:'stype', :'role', 3);
select tests.create_submission(:'ven', :'stype', array[:'s2']::uuid[]) as sub \gset
select tests.create_assignment(:'ven', :'sub', :'s4', :'role');
select tests.create_assignment(:'ven', :'sub', :'s3', :'role', true, false, true);

-- ---- Who may read ---------------------------------------------------------------
select tests.authenticate_as_anon();
select throws_ok(
	format('select public.currency_health(%L)', :'cur'), '42501', null,
	'anon cannot read currency health'
);
select throws_ok(
	format('select * from public.currency_reserves(%L)', :'cur'), '42501', null,
	'anon cannot read currency reserves'
);

select tests.authenticate_as(:'outsider');
select lives_ok(
	format('select public.currency_health(%L)', :'cur'),
	'any signed-in scholar reads currency health'
);

-- ---- currency_health --------------------------------------------------------------
select public.currency_health(:'cur') as h \gset

select is((:'h'::jsonb->>'supply')::int, 104, 'supply counts every token');
select is((:'h'::jsonb->>'reserve')::int, 30, 'reserve counts venue-held tokens');
select is((:'h'::jsonb->>'circulating')::int, 74, 'circulating counts scholar-held tokens');
select is((:'h'::jsonb->>'active')::int, 10, 'active scholars exclude payment-free venues');
select is((:'h'::jsonb->>'unit')::numeric, 10::numeric, 'the unit ignores payment-free venues');
select is((:'h'::jsonb->>'dormant')::int, 4, 'tokens held by someone not active are dormant');
select is(
	(:'h'::jsonb->>'circulating_90d')::int, 54,
	'circulating 90 days ago undoes payouts, welcomes and charges, but not gifts'
);
select is(
	:'h'::jsonb->'distribution'->'buckets',
	'{"zero": 7, "under_one": 1, "one_to_two": 1, "two_to_five": 0, "five_plus": 1}'::jsonb,
	'balances are bucketed in submission units'
);
select is(
	(:'h'::jsonb->'distribution'->>'top10_share')::numeric, 0.714,
	'the top tenth''s share of what active scholars hold'
);

-- ---- currency_flows ----------------------------------------------------------------
select is((select count(*)::int from public.currency_flows(:'cur')), 12, 'twelve months by default');
select results_eq(
	format($$select sum(minted)::int, sum(welcomed)::int, sum(paid_out)::int, sum(charged)::int, sum(gifted)::int
		from public.currency_flows(%L)$$, :'cur'),
	$$values (100, 10, 20, 10, 5)$$,
	'flows are classed by shape, and welcomes by their purpose'
);
select is(
	(select circulating_end from public.currency_flows(:'cur') order by month desc limit 1), 74,
	'this month ends at what scholars hold now'
);
select is(
	(select circulating_end from public.currency_flows(:'cur') order by month limit 1), 54,
	'the first month ends at what scholars held before the year''s net inflow'
);

-- ---- currency_reserves --------------------------------------------------------------
select results_eq(
	format($$select venue, reserve, owed, paid_out_90d, charged_90d, pending_mints, pending_mint_tokens
		from public.currency_reserves(%L)$$, :'cur'),
	format($$values (%L::uuid, 30, 3, 30, 10, 1, 7)$$, :'ven'),
	'one row per paying venue: reserve, what it owes, its 90 days, and pending mints'
);

-- ---- currency_reciprocity -----------------------------------------------------------
select is(
	public.currency_reciprocity(:'cur'),
	'{"neither": 9, "only_earned": 0, "earned_more": 0, "balanced": 1, "spent_more": 0, "only_spent": 0}'::jsonb,
	'reciprocity excludes welcomes from earnings and treats a unit''s difference as balanced'
);

-- ---- The privacy floor ---------------------------------------------------------------
select tests.clear_authentication();
update public.volunteers set active = false where scholarid = :'s4' and roleid = :'role';
select tests.authenticate_as(:'outsider');

select is(
	public.currency_health(:'cur')->'distribution', 'null'::jsonb,
	'no distribution below ten active scholars'
);
select is(public.currency_reciprocity(:'cur'), null, 'no reciprocity below ten active scholars');
select is(
	(public.currency_health(:'cur')->>'supply')::int, 104,
	'the headline figures are not floored'
);

-- ---- The target band ---------------------------------------------------------------
select is(
	(select target_min::text || '-' || target_max::text from public.currencies where id = :'cur'),
	'1-3', 'a currency starts with a target of one to three submissions'
);

select tests.authenticate_as(:'outsider');
update public.currencies set target_max = 5 where id = :'cur';
select tests.authenticate_as(:'minter');
select is(
	(select target_max from public.currencies where id = :'cur'), 3,
	'a non-minter cannot change the target'
);
update public.currencies set target_min = 2, target_max = 4 where id = :'cur';
select is(
	(select target_max from public.currencies where id = :'cur'), 4,
	'a minter can change the target'
);
select throws_ok(
	format('update public.currencies set target_min = 5 where id = %L', :'cur'), '23514', null,
	'the low end must stay below the high end'
);
select throws_ok(
	format('update public.currencies set target_max = 6 where id = %L', :'cur'), '23514', null,
	'the high end is at most five submissions'
);
select throws_ok(
	format('update public.currencies set target_min = 0 where id = %L', :'cur'), '23514', null,
	'the low end is at least one submission'
);

-- ---- The digest --------------------------------------------------------------------
select tests.authenticate_as(:'minter');
select throws_ok(
	'select * from public.currency_digest_candidates()', '42501', null,
	'a minter cannot read digest candidates directly'
);

select tests.clear_authentication();
set local role service_role;
select is(
	(select count(*)::int from public.currency_digest_candidates() where currency = :'cur'), 1,
	'each minter of a paying currency is a candidate'
);
select ok(
	(select health ? 'supply' and jsonb_array_length(flows) = 4 and jsonb_array_length(reserves) = 1
		from public.currency_digest_candidates() where currency = :'cur'),
	'a candidate carries health, four months of flows (the digest drops the one just begun), and reserves'
);
select is(
	public.queue_currency_digest(:'cur', :'minter', array['a', 'b', 'c', 'd', 'e', '']), 1,
	'the first digest this month is queued'
);
select is(
	public.queue_currency_digest(:'cur', :'minter', array['a', 'b', 'c', 'd', 'e', '']), 0,
	'a second is not'
);
select is(
	(select count(*)::int from public.currency_digest_candidates() where currency = :'cur'), 0,
	'and the minter is no longer a candidate this month'
);
select is(
	public.queue_currency_digest(:'cur', :'outsider', array['a', 'b', 'c', 'd', 'e', '']), 0,
	'someone who is not a minter is never sent one'
);


-- ---- Largest holders, and asking them to give tokens back -------------------------
select tests.clear_authentication();
reset role;
select id as s5 from ch_scholars where n = 5 \gset
insert into public.erasures (subject, completed_at) values (:'s3', now());
-- The list reads the weekly snapshot of balances, so take one of what everyone holds now.
select public.take_balance_snapshot(clock_timestamp());

select tests.authenticate_as(:'minter');
select results_eq(
	format('select scholar, balance, active, erased from public.currency_largest_holders(%L)', :'cur'),
	format($$values (%L::uuid, 50, true, false), (%L::uuid, 15, true, false), (%L::uuid, 5, true, true), (%L::uuid, 4, false, false)$$,
		:'s1', :'s2', :'s3', :'lapsed'),
	'a minter sees the largest holders, largest first, with who is active and who was erased'
);
select is(
	(select count(*)::int from public.currency_largest_holders(:'cur', 2)), 2,
	'the list is as long as asked'
);

-- Live figures would let a minter who wrote a paper see the day its reviewers were paid. Age
-- s1's row to a week ago: their submission charge five days ago must not show, in either column.
select tests.clear_authentication();
reset role;
update public.balance_snapshots set count = 60, taken_at = now() - interval '7 days'
where currency = :'cur' and scholar = :'s1';
select tests.authenticate_as(:'minter');
select results_eq(
	format('select balance, last_activity from public.currency_largest_holders(%L, 1)', :'cur'),
	$$values (60, now() - interval '10 days')$$,
	'the balance and the date of last activity are both as of the snapshot'
);
select tests.clear_authentication();
reset role;
select public.take_balance_snapshot(clock_timestamp());

select tests.authenticate_as(:'outsider');
select throws_ok(
	format('select * from public.currency_largest_holders(%L)', :'cur'), 'P0001', null,
	'someone who is not a minter cannot see the largest holders'
);
select throws_ok(
	format('select public.request_token_return(%L, %L)', :'cur', :'s1'), 'P0001', null,
	'nor ask them to give tokens back'
);
select tests.authenticate_as_anon();
select throws_ok(
	format('select * from public.currency_largest_holders(%L)', :'cur'), '42501', null,
	'anon cannot call it at all'
);

select tests.authenticate_as(:'minter');
select is(
	public.request_token_return(:'cur', :'s1', 'We are short of reviewers this term.'), 1,
	'a minter can ask a holder to give tokens back'
);
select tests.clear_authentication();
select results_eq(
	format($$select reply_to, args->>4 from public.emails where event = 'TokenReturnRequest' and scholar = %L$$, :'s1'),
	$$values ('ch_minter@test.local'::text, 'We are short of reviewers this term.'::text)$$,
	'the request replies to the minter and carries their note'
);
select tests.authenticate_as(:'minter');
select is(
	public.request_token_return(:'cur', :'s1'), 0,
	'a second request within 90 days sends nothing'
);
select isnt(
	(select requested_at from public.currency_largest_holders(:'cur') where scholar = :'s1'), null,
	'and the list shows that they were asked'
);
select throws_ok(
	format('select public.request_token_return(%L, %L)', :'cur', :'minter'), 'P0001', null,
	'a minter cannot ask themselves'
);
select throws_ok(
	format('select public.request_token_return(%L, %L)', :'cur', :'s3'), 'P0001', null,
	'an erased account cannot be asked'
);
select throws_ok(
	format('select public.request_token_return(%L, %L)', :'cur', :'s5'), 'P0001', null,
	'someone holding none of the currency cannot be asked'
);
select throws_ok(
	format('select public.request_token_return(%L, %L, %L)', :'cur', :'s2', repeat('x', 1001)), 'P0001', null,
	'a note is at most 1000 characters'
);


-- ---- The privacy floor covers dormant tokens -------------------------------------
-- s4 was deactivated above, so nine scholars are active.
select tests.authenticate_as(:'outsider');
select is(
	public.currency_health(:'cur')->'dormant', 'null'::jsonb,
	'dormant tokens are withheld below the floor, where they could be one person''s balance'
);
select is((public.currency_health(:'cur')->>'floor')::int, 10, 'the floor is reported, so the page need not copy it');

-- ---- What a reserve owes leaves out declined work and finished submissions ---------
select tests.clear_authentication();
reset role;
select id as s6 from ch_scholars where n = 6 \gset
select id as s7 from ch_scholars where n = 7 \gset
select tests.create_assignment(:'ven', :'sub', :'s6', :'role', false, true) as declined_seat \gset
update public.assignments set declined_at = now(), decline_reason = 'Not this time' where id = :'declined_seat';
select tests.create_submission(:'ven', :'stype', array[:'s2']::uuid[]) as done_sub \gset
update public.submissions set status = 'done' where id = :'done_sub';
select tests.create_assignment(:'ven', :'done_sub', :'s7', :'role');
select is(
	(select owed from public.currency_reserves(:'cur') where venue = :'ven'), 3,
	'a declined offer and a seat on a finished submission are not owed'
);

-- ---- The flow window is clamped -------------------------------------------------
select is((select count(*)::int from public.currency_flows(:'cur', 0)), 1, 'at least one month');
select is((select count(*)::int from public.currency_flows(:'cur', 100)), 60, 'at most sixty months');

-- ---- The real welcome path is counted as a welcome ------------------------------
-- Guards the coupling between private.flow_class and the purposes _welcome_volunteer's
-- callers pass: rename one, and its grants would be counted as pay.
select tests.create_scholar('ch_newcomer@test.local') as newcomer \gset
update public.venues set welcome_amount = 5 where id = :'ven';
select sum(welcomed)::int as welcomed_before, sum(paid_out)::int as paid_before from public.currency_flows(:'cur') \gset
select tests.authenticate_as(:'newcomer');
select public.create_volunteer(:'newcomer', :'role', true, true, 3, 'peer review');
select tests.clear_authentication();
reset role;
select results_eq(
	format('select sum(welcomed)::int - %s, sum(paid_out)::int - %s from public.currency_flows(%L)', :'welcomed_before', :'paid_before', :'cur'),
	$$values (5, 0)$$,
	'a welcome grant made by create_volunteer counts as a welcome, not as pay'
);

-- ---- Without a paying submission type there is no unit ---------------------------
select tests.create_currency(array[:'minter']::uuid[]) as freecost \gset
select tests.create_venue(:'freecost', array[:'admin']::uuid[]) as freecost_ven \gset
select tests.create_role(:'freecost_ven', 1) as freecost_role \gset
select tests.create_submission_type(:'freecost_ven', 0);
select tests.create_volunteer(id, :'freecost_role') from ch_scholars;
select tests.authenticate_as(:'outsider');
select is(public.currency_health(:'freecost')->'unit', 'null'::jsonb, 'no unit when no type costs anything');
select is(
	public.currency_health(:'freecost')->'distribution'->'buckets', 'null'::jsonb,
	'and no buckets to measure balances in, though the spread is still reported'
);

-- ---- Digest eligibility ------------------------------------------------------------
select tests.clear_authentication();
reset role;
select tests.create_currency(array[:'minter']::uuid[]) as freeonly_cur \gset
select tests.create_venue(:'freeonly_cur', array[:'admin']::uuid[]) as freeonly_ven \gset
update public.venues set payment_free = true where id = :'freeonly_ven';
select tests.create_scholar('ch_quiet_minter@test.local') as quiet \gset
update public.currencies set minters = minters || :'quiet'::uuid where id = :'cur';
insert into public.notification_settings (scholar, event, enabled) values (:'quiet', 'CurrencyDigest', false);
set local role service_role;
select is(
	(select count(*)::int from public.currency_digest_candidates() where currency = :'freeonly_cur'), 0,
	'a currency used only by payment-free venues gets no digest'
);
select is(
	(select count(*)::int from public.currency_digest_candidates() where scholar = :'quiet'), 0,
	'a minter who turned the digest off is not a candidate'
);

-- ---- Requests that cannot be delivered ---------------------------------------------
reset role;
update public.scholars set email = null where id = :'s2';
select tests.authenticate_as(:'minter');
select is(public.request_token_return(:'cur', :'s2'), 0, 'a holder with no verified address is not emailed');
select tests.clear_authentication();
reset role;
select is(
	(select count(*)::int from public.token_return_requests where scholar = :'s2'), 0,
	'and is not recorded as asked, so they can be asked once they have one'
);
select tests.create_scholar('ch_unverified_minter@test.local') as unverified \gset
update public.scholars set email = null where id = :'unverified';
update public.currencies set minters = minters || :'unverified'::uuid where id = :'cur';
select tests.authenticate_as(:'unverified');
select throws_ok(
	format('select public.request_token_return(%L, %L)', :'cur', :'s1'), 'P0001',
	'A request replies to you, so it needs a verified contact address',
	'a minter with no verified address cannot ask, since replies go to them'
);

-- ---- The mint cap ------------------------------------------------------------------
select tests.authenticate_as(:'minter');
select throws_ok(
	format('select public.mint_tokens(%L, 21, %L, %L)', :'cur', :'ven', 'Too many'), 'RR029', null,
	'a single mint is at most 20 tokens'
);
select lives_ok(
	format('select public.mint_tokens(%L, 20, %L, %L)', :'cur', :'ven', 'Twenty'),
	'twenty is allowed'
);

select * from finish();
rollback;
