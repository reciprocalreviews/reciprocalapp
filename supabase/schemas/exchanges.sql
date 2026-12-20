--------------------------------------
-- Schema
create type "public"."exchange_proposal_kind" as enum('create', 'modify', 'merge');

alter type "public"."exchange_proposal_kind" OWNER to "postgres";

-- Agreements between owners of currencies
create table if not exists "public"."exchanges" (
	-- The unique id of the currency
	id uuid default gen_random_uuid() not null,
	-- The time the exchange was created
	proposed timestamp with time zone default now() not null,
	-- Whether the minters have approved. Only set when all current active minters have approved.
	approved timestamp with time zone,
	-- The first currency of the exchange
	currency_from uuid not null,
	-- The second currenty of the exchange
	currency_to uuid not null,
	-- The multiplier to convert from currency_from to currency_to
	ratio numeric not null,
	-- List of minters who have approved
	approvers uuid[] default '{}'::uuid[] not null,
	-- The kind of exchange
	kind public.exchange_proposal_kind
);

alter table only "public"."exchanges"
add constraint "exchanges_pkey" primary key ("id");

alter table only "public"."exchanges"
add constraint "exchanges_currency_from_fkey" foreign KEY ("currency_from") references "public"."currencies" ("id");

alter table only "public"."exchanges"
add constraint "exchanges_currency_to_fkey" foreign KEY ("currency_to") references "public"."currencies" ("id");

create unique index "from_index" on "public"."exchanges" using "btree" ("currency_from");

create unique index "to_index" on "public"."exchanges" using "btree" ("currency_to");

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
