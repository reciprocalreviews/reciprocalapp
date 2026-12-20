--------------------------------------
-- Exchange rates between currencies, and mergers of one into another (#34, #35).
--
-- There are many currencies rather than one so that a community's minting mistakes stay
-- its own. Moving value between two of them is therefore never a default: it happens only
-- at a rate, or by a merger, that EVERY minter of both currencies has approved.
--
-- A row is one such agreement, from proposal to its end:
--
--   proposed   a minter of either currency proposed it; the others are approving
--   active     a rate every minter approved; scholars may convert at it
--   declined   a minter of either currency declined it
--   withdrawn  its proposer withdrew it
--   ended      an active rate a minter of either currency stopped
--   replaced   an active rate superseded by a newer one for the same pair and direction
--   merging    a merger every minter approved, whose tokens are being replaced
--   merged     a merger that has finished
--
-- A rate is ONE direction and two whole numbers: `amount_from` tokens of `currency_from`
-- buy `amount_to` tokens of `currency_to`. Whole numbers because a token is indivisible:
-- a scholar converts in bundles of `amount_from`, so nothing is ever rounded and no value
-- is created or lost in the arithmetic. The opposite direction is a separate agreement.
--
-- Agreeing takes everyone; stopping takes one. Any minter of either currency can end an
-- active rate at once, so a community can protect itself if the other over-mints.
--
-- Nothing here is written by a client. See the policies at the bottom.
--------------------------------------
-- Schema
create type "public"."exchange_kind" as enum('rate', 'merger');

alter type "public"."exchange_kind" OWNER to "postgres";

create type "public"."exchange_status" as enum(
	'proposed',
	'active',
	'declined',
	'withdrawn',
	'ended',
	'replaced',
	'merging',
	'merged'
);

alter type "public"."exchange_status" OWNER to "postgres";

create table if not exists "public"."exchanges" (
	-- The unique id of the agreement
	id uuid default gen_random_uuid() not null,
	-- A rate scholars convert at, or a merger of currency_from into currency_to
	kind public.exchange_kind default 'rate' not null,
	status public.exchange_status default 'proposed' not null,
	-- The currency tokens are converted from; for a merger, the one that is retired
	currency_from uuid not null,
	-- The currency tokens are converted to; for a merger, the one that survives
	currency_to uuid not null,
	-- This many tokens of currency_from...
	amount_from integer not null,
	-- ...buy this many of currency_to
	amount_to integer not null,
	-- The minter who proposed it, and why, in their words
	proposer uuid not null,
	note text default ''::text not null,
	proposed timestamp with time zone default now() not null,
	-- The minters who have approved, the proposer included. It takes effect when this
	-- covers every CURRENT minter of both currencies, so one added since must approve too.
	approvers uuid[] default '{}'::uuid[] not null,
	-- For a proposal that changes a rate: the active rate it replaces once approved
	replaces uuid,
	-- When it stopped being a proposal (became active, declined or withdrawn), and whose
	-- act decided it: the last approver, the decliner or the withdrawer. Null when a
	-- change of minters completed the approval.
	decided_at timestamp with time zone,
	decided_by uuid,
	-- Why it was declined
	decline_reason text,
	-- When an active rate stopped (ended or replaced), who stopped it, and why
	ended_at timestamp with time zone,
	ended_by uuid,
	end_reason text,
	-- When the minters who have not answered a proposal were last reminded of it
	reminded timestamp with time zone,
	constraint exchanges_currencies_differ check (currency_from<>currency_to),
	-- At most 100 either way: a conversion destroys and creates one row per token, and
	-- convert_tokens bounds both sides of it at 100 for the reason mints are bounded.
	constraint exchanges_amounts_check check (
		amount_from between 1 and 100
		and amount_to between 1 and 100
	),
	constraint exchanges_note_length check (char_length(note)<=1000)
);

alter table only "public"."exchanges"
add constraint "exchanges_pkey" primary key ("id");

alter table only "public"."exchanges"
add constraint "exchanges_currency_from_fkey" foreign KEY ("currency_from") references "public"."currencies" ("id");

alter table only "public"."exchanges"
add constraint "exchanges_currency_to_fkey" foreign KEY ("currency_to") references "public"."currencies" ("id");

alter table only "public"."exchanges"
add constraint "exchanges_proposer_fkey" foreign KEY ("proposer") references "public"."scholars" ("id");

alter table only "public"."exchanges"
add constraint "exchanges_replaces_fkey" foreign KEY ("replaces") references "public"."exchanges" ("id");

-- One active rate per pair and direction. These replace `from_index` and `to_index`,
-- which were unique on each currency ALONE and so allowed a currency one exchange in
-- each direction, ever, with anyone.
create unique index exchanges_one_active_rate on public.exchanges using btree (currency_from, currency_to)
where
	kind='rate'
	and status='active';

-- One open proposal per pair, direction and kind, so approvals are never split
-- between two versions of the same question.
create unique index exchanges_one_open_proposal on public.exchanges using btree (currency_from, currency_to, kind)
where
	status='proposed';

-- "Every agreement this currency is part of", from either side.
create index exchanges_currency_to_index on public.exchanges using btree (currency_to);

--------------------------------------
-- Functions
create or replace function "public"."isminter" ("_scholarid" "uuid", "_currencyid" "uuid") RETURNS boolean LANGUAGE "sql" SECURITY DEFINER STABLE
set
	"search_path" to '' as $$
    select (exists (select id from public.currencies where id = _currencyid and _scholarid = any(minters)));
$$;

alter function "public"."isminter" ("_scholarid" "uuid", "_currencyid" "uuid") OWNER to "postgres";

grant all on FUNCTION "public"."isminter" ("_scholarid" "uuid", "_currencyid" "uuid") to "anon";

grant all on FUNCTION "public"."isminter" ("_scholarid" "uuid", "_currencyid" "uuid") to "authenticated";

grant all on FUNCTION "public"."isminter" ("_scholarid" "uuid", "_currencyid" "uuid") to "service_role";

--------------------------------------
-- Security
alter table "public"."exchanges" OWNER to "postgres";

alter table "public"."exchanges" ENABLE row LEVEL SECURITY;

create policy "anyone can view exchanges" on "public"."exchanges" for
select
	to authenticated,
	anon using (true);

-- An exchange is an agreement between EVERY minter of two currencies, so no one of
-- them may write it. These three policies used to admit a minter of either currency,
-- which let a single minter insert a row already marked approved, or approve, rewrite
-- or delete one the others had agreed. Nothing in the app ever wrote this table; the
-- functions that will (#34, #35) are SECURITY DEFINER and count the approvals
-- themselves. The privilege is revoked below as well, as on tokens, and these record
-- the intent so policies_are() can assert it.
create policy "exchanges are only created by definer rpcs" on "public"."exchanges" for INSERT to authenticated
with
	check (false);

create policy "exchanges are only updated by definer rpcs" on "public"."exchanges"
for update
	to authenticated using (false);

create policy "exchanges cannot be deleted" on "public"."exchanges" for DELETE to authenticated using (false);

grant all on table "public"."exchanges" to "anon";

grant all on table "public"."exchanges" to "authenticated";

grant all on table "public"."exchanges" to "service_role";

revoke insert,
update,
delete on public.exchanges
from
	authenticated,
	anon;

-- The exchange page shows who has approved a proposal, and whether a rate is still in
-- effect, to minters who are deciding in different browsers. Rows here are few and
-- change only when a minter acts.
alter publication supabase_realtime
add table exchanges;
