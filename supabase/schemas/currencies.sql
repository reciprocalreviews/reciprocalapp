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
