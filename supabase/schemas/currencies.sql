--------------------------------------
-- Schema
create table if not exists "public"."currencies" (
	-- The unique id of the currency
	id uuid default "gen_random_uuid" () not null,
	-- The name of the currency
	name text default ''::"text" not null,
	-- The description of the currency
	description text default ''::"text" not null,
	-- The minters of the currency, corresponding to scholar is in the scholars table. Must be at least one minter.
	minters uuid[] default '{}'::"uuid" [] not null,
	-- The healthy range of submissions an active scholar can afford with what they hold, set
	-- by the minters. Below the low end, people cannot find the tokens to submit and
	-- publishing slows; above the high end, everyone can publish without reviewing. Drives
	-- the currency page's alerts and mint planner (see currency_health.sql).
	-- Whole submissions from 1 to 5: past five, nobody needs to review to publish.
	target_min integer default 1 not null,
	target_max integer default 3 not null,
	-- True from the moment every minter has approved merging this currency into another
	-- until the last of its tokens has been replaced (#35). While it is set the currency
	-- is frozen: nothing mints, moves or converts its tokens, so the batches that replace
	-- them never race a payment. See public._require_live_currency.
	merging boolean default false not null,
	-- The currency this one was merged into, once the merger has finished, and when. A
	-- merged currency holds no tokens and no venue uses it; it is kept because its
	-- transactions are history, and they still name it.
	merged_into uuid,
	merged_at timestamp with time zone,
	constraint currencies_merged_check check (
		(merged_into is null)=(merged_at is null)
		and merged_into is distinct from id
	),
	constraint currencies_minters_check check (("cardinality" ("minters")>0)),
	constraint currencies_target_check check (
		target_min>=1
		and target_min<target_max
		and target_max<=5
	)
);

alter table "public"."currencies" OWNER to "postgres";

grant all on table "public"."currencies" to "anon";

grant all on table "public"."currencies" to "authenticated";

grant all on table "public"."currencies" to "service_role";

-- `grant all` above confers TABLE-level DELETE; deletion is denied to clients
-- (see the deny policy below), so remove the privilege as well.
revoke delete on public.currencies
from
	authenticated,
	anon;

alter table only "public"."currencies"
add constraint "currencies_pkey" primary key ("id");

alter table only "public"."currencies"
add constraint "currencies_merged_into_fkey" foreign key ("merged_into") references "public"."currencies" ("id");

-- A minter edits what a currency is called and who mints it, and nothing else.
-- `grant all` above confers a TABLE-level UPDATE that a column-level revoke cannot
-- subtract, and the update policy below has no WITH CHECK, so until this a minter could
-- PATCH any column of their currency -- its id included. That was untidy while every
-- column was theirs to edit; `merging`, `merged_into` and `merged_at` are not. They are
-- set only by the merger functions, on the agreement of every minter of both
-- currencies, and a currency one minter could un-merge is not merged.
revoke
update on public.currencies
from
	authenticated,
	anon;

grant
update (
	name,
	description,
	minters,
	target_min,
	target_max
) on public.currencies to authenticated;

--------------------------------------
-- Functions
-- Refuse to touch a currency that is being merged, or has been. Called by everything
-- that creates or moves tokens: mint_tokens, _move_tokens (and so every payment, charge,
-- gift and refund) and approve_transaction.
--
-- Two codes, because the two are different news. RR035 is temporary -- a merger replaces
-- a currency's tokens in batches, which takes minutes for a large one -- and the app
-- says to try again shortly. RR034 is permanent.
--
-- Underscore-prefixed and owner-only: it is a step of those functions, and it reads no
-- more than the currency row any visitor can already see.
create or replace function public._require_live_currency (_currency uuid) returns void language plpgsql stable security definer
set
	search_path='' as $$
declare
	_merging boolean;
	_merged_into uuid;
begin
	select c.merging, c.merged_into into _merging, _merged_into
	from public.currencies c where c.id = _currency;
	if _merged_into is not null then
		raise exception 'This currency was merged into another and is no longer in use'
			using errcode = 'RR034';
	end if;
	if _merging then
		raise exception 'This currency is being merged into another; try again in a few minutes'
			using errcode = 'RR035';
	end if;
end;
$$;

alter function public._require_live_currency (uuid) OWNER to "postgres";

revoke
execute on function public._require_live_currency (uuid)
from
	public,
	anon,
	authenticated;

--------------------------------------
-- Security
alter table "public"."currencies" ENABLE row LEVEL SECURITY;

create policy "only stewards can create currencies" on "public"."currencies" for INSERT to authenticated
with
	check ("public"."issteward" ());

create policy "anyone can view currencies" on "public"."currencies" for
select
	to "authenticated",
	"anon" using (true);

-- No client path deletes a currency; its tokens and transactions must outlive
-- any attempt. service_role keeps its grant for administrative and recovery work.
create policy "currencies cannot be deleted" on public.currencies for DELETE to authenticated using (false);

create policy "minters can update currencies" on "public"."currencies"
for update
	to authenticated using (
		(
			(
				select
					"auth"."uid" () as "uid"
			)=any ("minters")
		)
	);

alter publication supabase_realtime
add table currencies;
