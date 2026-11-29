-- Currency health: the aggregates behind the currency page's health section, the target band
-- minters steer by, and the monthly minter digest. See supabase/schemas/currency_health.sql.

alter table public.currencies
add column if not exists target_min integer default 1 not null,
add column if not exists target_max integer default 3 not null;

alter table public.currencies
add constraint currencies_target_check check (
	target_min >= 1
	and target_min < target_max
	and target_max <= 5
);

-- Schema
--
-- One row per (currency, minter, month) the monthly digest reached. Service role only:
-- when someone was emailed is nobody else's business.
create table if not exists public.currency_digests (
	currency uuid not null,
	scholar uuid not null,
	month date not null,
	sent_at timestamp with time zone default now() not null
);

alter table public.currency_digests OWNER to "postgres";

alter table only public.currency_digests
add constraint "currency_digests_pkey" primary key (currency, scholar, month);

alter table only public.currency_digests
add constraint "currency_digests_currency_fkey" foreign KEY (currency) references public.currencies (id) on delete cascade;

alter table only public.currency_digests
add constraint "currency_digests_scholar_fkey" foreign KEY (scholar) references public.scholars (id) on delete cascade;

alter table public.currency_digests ENABLE row LEVEL SECURITY;

revoke all on table public.currency_digests
from
	anon,
	authenticated;

grant all on table public.currency_digests to "service_role";

--------------------------------------
-- Helpers. In `private`, which the API does not expose. Plain SQL and not SECURITY
-- DEFINER, so the public functions below can inline them; those are all definers.
--
-- The smallest number of active scholars for which per-scholar breakdowns are shown.
create or replace function private.currency_privacy_floor () returns integer language sql immutable
set
	search_path='' as $$
	select 10;
$$;

alter function private.currency_privacy_floor () OWNER to "postgres";

-- The venues using a currency that take payment.
create or replace function private.currency_venues (_currency uuid) returns setof uuid language sql stable
set
	search_path='' as $$
	select v.id from public.venues v where v.currency = _currency and not v.payment_free;
$$;

alter function private.currency_venues (uuid) OWNER to "postgres";

-- The scholars active at any of those venues.
create or replace function private.currency_active_scholars (_currency uuid) returns setof uuid language sql stable
set
	search_path='' as $$
	select distinct v.scholarid
	from public.volunteers v
	join public.roles r on r.id = v.roleid
	where r.venueid in (select private.currency_venues (_currency))
		and v.active
		and v.accepted = 'accepted';
$$;

alter function private.currency_active_scholars (uuid) OWNER to "postgres";

-- What one submission costs, typically, in this currency: the median over every submission type
-- with a positive cost at its paying venues. Revision types count too, which pulls it down where
-- cheap revisions are common; that is deliberate, since it is what people actually pay.
create or replace function private.currency_unit (_currency uuid) returns numeric language sql stable
set
	search_path='' as $$
	select percentile_cont(0.5) within group (order by st.submission_cost)::numeric
	from public.submission_types st
	where st.venue in (select private.currency_venues (_currency))
		and st.submission_cost > 0;
$$;

alter function private.currency_unit (uuid) OWNER to "postgres";

-- What kind of movement a transaction is, from its shape, since the ledger stores none:
--   mint     no source; lands in a venue reserve
--   welcome  venue -> scholar, written by public._welcome_volunteer, whose three callers in
--            volunteers.sql pass purposes beginning 'Welcome tokens for '. A gift whose
--            free-text purpose happened to begin the same way would be counted here too.
--   payout   any other venue -> scholar: compensation, and gifts from a venue
--   charge   scholar -> venue: submission charges, and gifts to a venue
--   gift     scholar -> scholar, neutral to circulation
--   transfer venue -> venue, neutral to circulation
create or replace function private.flow_class (
	_from_scholar uuid,
	_from_venue uuid,
	_to_scholar uuid,
	_purpose text
) returns text language sql immutable
set
	search_path='' as $$
	select case
		when _from_scholar is null and _from_venue is null then 'mint'
		when _from_venue is not null and _to_scholar is not null then
			case when _purpose like 'Welcome tokens for %' then 'welcome' else 'payout' end
		when _from_scholar is not null and _to_scholar is null then 'charge'
		when _from_scholar is not null then 'gift'
		else 'transfer'
	end;
$$;

alter function private.flow_class (uuid, uuid, uuid, text) OWNER to "postgres";

revoke
execute on function private.currency_privacy_floor (),
private.currency_venues (uuid),
private.currency_active_scholars (uuid),
private.currency_unit (uuid),
private.flow_class (uuid, uuid, uuid, text)
from
	public,
	anon,
	authenticated;

--------------------------------------
-- Public reads. Any signed-in scholar, extending the principle that the oversight on
-- minting is the public ledger; none reveals an individual balance.
--
-- currency_health: the headline figures and, above the privacy floor, how balances are
-- spread across active scholars, in submission units.
--
--   supply, circulating, reserve            token counts
--   dormant                                 tokens held by scholars not active here or with no
--                                           approved transaction in 180 days (DormantDays in
--                                           currencyHealth.ts). Null below the floor: in a small
--                                           community one lapsed holder's dormant tokens ARE
--                                           their balance.
--   floor                                   the privacy floor, so the page need not copy it
--   circulating_90d                         circulating 90 days ago: now, less the net of
--                                           approved flows into scholar holdings since
--   active                                  active scholars
--   unit                                    median submission cost, or null
--   distribution                            null below the floor; else bucket counts of
--                                           active scholars {zero, under_one, one_to_two,
--                                           two_to_five, five_plus} (null without a unit),
--                                           top10_share of active scholars' holdings, and
--                                           their gini coefficient (both null when they
--                                           hold nothing)
--
-- Transactions are dated by created_at, when they were proposed, not when they were approved:
-- approval time is recorded only in audit_log. A charge approved later counts in the 90 days
-- it was proposed in. The same holds for currency_flows' months.
create or replace function public.currency_health (_currency uuid) returns jsonb language sql stable security definer
set
	search_path='' as $$
	with
	active as materialized (
		select a as scholar from private.currency_active_scholars (_currency) a
	),
	held as materialized (
		select t.scholar, count(*)::integer as n
		from public.tokens t
		where t.currency = _currency and t.scholar is not null
		group by t.scholar
	),
	recent as (
		select x.s
		from public.transactions t
		cross join lateral (values (t.from_scholar), (t.to_scholar)) x (s)
		where t.currency = _currency
			and t.status = 'approved'
			-- DormantDays in currencyHealth.ts mirrors this.
			and t.created_at > now() - interval '180 days'
			and x.s is not null
	),
	balances as materialized (
		select a.scholar, coalesce(h.n, 0) as n
		from active a
		left join held h on h.scholar = a.scholar
	),
	ranked as (
		select
			b.n,
			row_number() over (order by b.n desc, b.scholar) as top,
			row_number() over (order by b.n, b.scholar) as bottom,
			count(*) over () as k
		from balances b
	),
	stats as (
		select
			(select count(*)::integer from active) as active,
			private.currency_unit (_currency) as unit,
			(select count(*)::integer from public.tokens t where t.currency = _currency) as supply,
			(
				select count(*)::integer from public.tokens t
				where t.currency = _currency and t.venue is not null
			) as reserve,
			(
				select coalesce(sum(h.n), 0)::integer from held h
				where h.scholar not in (select scholar from active)
					or h.scholar not in (select s from recent)
			) as dormant,
			(
				select coalesce(sum(
					case
						when t.to_scholar is not null and t.from_scholar is null then t.amount
						when t.from_scholar is not null and t.to_scholar is null then -t.amount
						else 0
					end
				), 0)::integer
				from public.transactions t
				where t.currency = _currency
					and t.status = 'approved'
					and t.created_at > now() - interval '90 days'
			) as net90
	)
	select jsonb_build_object(
		'supply', s.supply,
		'reserve', s.reserve,
		'circulating', s.supply - s.reserve,
		'circulating_90d', s.supply - s.reserve - s.net90,
		'dormant', case when s.active < private.currency_privacy_floor () then null else s.dormant end,
		'active', s.active,
		'floor', private.currency_privacy_floor (),
		'unit', s.unit,
		'distribution', case
			when s.active < private.currency_privacy_floor () then null
			else (
				select jsonb_build_object(
					'buckets', case when s.unit is null then null else jsonb_build_object(
						'zero', count(*) filter (where r.n = 0),
						'under_one', count(*) filter (where r.n > 0 and r.n < s.unit),
						'one_to_two', count(*) filter (where r.n >= s.unit and r.n < 2 * s.unit),
						'two_to_five', count(*) filter (where r.n >= 2 * s.unit and r.n < 5 * s.unit),
						'five_plus', count(*) filter (where r.n >= 5 * s.unit)
					) end,
					'top10_share', case when sum(r.n) = 0 then null else round(
						(sum(r.n) filter (where r.top <= ceil(r.k * 0.1)))::numeric / sum(r.n), 3
					) end,
					'gini', case when sum(r.n) = 0 then null else round(
						2 * sum(r.bottom * r.n)::numeric / (max(r.k) * sum(r.n)) - (max(r.k) + 1)::numeric / max(r.k),
						3
					) end
				)
				from ranked r
			)
		end
	)
	from stats s;
$$;

alter function public.currency_health (uuid) OWNER to "postgres";

-- currency_flows: approved movements per calendar month (UTC) for the last _months months,
-- this one included, by flow class, and how many tokens scholars held at each month's end.
-- Months with no activity are zeros rather than missing. The current month's end is now.
-- Transactions are dated by created_at; see currency_health. _months is clamped to 1..60.
create or replace function public.currency_flows (_currency uuid, _months integer default 12) returns table (
	month date,
	minted integer,
	welcomed integer,
	paid_out integer,
	charged integer,
	gifted integer,
	circulating_end integer
) language sql stable security definer
set
	search_path='' as $$
	with
	months as (
		select g::date as month
		from generate_series(
			date_trunc('month', now()) - make_interval(months => greatest(least(_months, 60), 1) - 1),
			date_trunc('month', now()),
			interval '1 month'
		) g
	),
	moves as (
		select
			date_trunc('month', t.created_at)::date as month,
			private.flow_class (t.from_scholar, t.from_venue, t.to_scholar, t.purpose) as class,
			t.amount
		from public.transactions t
		where t.currency = _currency
			and t.status = 'approved'
			and t.created_at >= (select min(m.month) from months m)
	),
	monthly as (
		select
			m.month,
			coalesce(sum(v.amount) filter (where v.class = 'mint'), 0)::integer as minted,
			coalesce(sum(v.amount) filter (where v.class = 'welcome'), 0)::integer as welcomed,
			coalesce(sum(v.amount) filter (where v.class = 'payout'), 0)::integer as paid_out,
			coalesce(sum(v.amount) filter (where v.class = 'charge'), 0)::integer as charged,
			coalesce(sum(v.amount) filter (where v.class = 'gift'), 0)::integer as gifted
		from months m
		left join moves v on v.month = m.month
		group by m.month
	),
	now_held as (
		select count(*)::integer as n
		from public.tokens t
		where t.currency = _currency and t.scholar is not null
	)
	select
		m.month,
		m.minted,
		m.welcomed,
		m.paid_out,
		m.charged,
		m.gifted,
		-- Walk back from what scholars hold now, undoing every later month's net inflow.
		((select n from now_held) - coalesce(sum(m.welcomed + m.paid_out - m.charged) over (
			order by m.month desc rows between unbounded preceding and 1 preceding
		), 0))::integer
	from monthly m
	order by m.month;
$$;

alter function public.currency_flows (uuid, integer) OWNER to "postgres";

-- currency_reserves: for each currency venue, what its reserve holds against what it owes.
--
--   owed                 compensation for approved, unfinished, undeclined assignments on
--                        submissions still under review: what the reserve will be asked for
--   paid_out_90d         everything that left the reserve in the last 90 days
--   charged_90d          what scholars paid into it in the last 90 days
--   pending_mints        proposed mints into it awaiting a minter, and their token count
create or replace function public.currency_reserves (_currency uuid) returns table (
	venue uuid,
	title text,
	path text,
	reserve integer,
	owed integer,
	paid_out_90d integer,
	charged_90d integer,
	pending_mints integer,
	pending_mint_tokens integer
) language sql stable security definer
set
	search_path='' as $$
	select
		v.id,
		coalesce(nullif(btrim(v.short_title), ''), v.title),
		coalesce(v.slug, v.id::text),
		(
			select count(*)::integer from public.tokens t
			where t.currency = _currency and t.venue = v.id
		),
		(
			select coalesce(sum(c.amount), 0)::integer
			from public.assignments a
			join public.submissions s on s.id = a.submission
			join public.compensation c on c.submission_type = s.submission_type and c.role = a.role
			where a.venue = v.id
				and a.approved
				and not a.completed
				-- Redundant with `approved` (a declined row is never approved, per
				-- assignments_decline_only_bids_check), but states the intent.
				and a.declined_at is null
				and s.status = 'reviewing'
				and c.amount is not null
		),
		(
			select coalesce(sum(t.amount), 0)::integer from public.transactions t
			where t.currency = _currency and t.from_venue = v.id and t.status = 'approved'
				and t.created_at > now() - interval '90 days'
		),
		(
			select coalesce(sum(t.amount), 0)::integer from public.transactions t
			where t.currency = _currency and t.to_venue = v.id and t.from_scholar is not null
				and t.status = 'approved' and t.created_at > now() - interval '90 days'
		),
		(
			select count(*)::integer from public.transactions t
			where t.currency = _currency and t.to_venue = v.id and t.status = 'proposed'
				and t.from_scholar is null and t.from_venue is null
		),
		(
			select coalesce(sum(t.amount), 0)::integer from public.transactions t
			where t.currency = _currency and t.to_venue = v.id and t.status = 'proposed'
				and t.from_scholar is null and t.from_venue is null
		)
	from public.venues v
	where v.id in (select private.currency_venues (_currency))
	order by 2;
$$;

alter function public.currency_reserves (uuid) OWNER to "postgres";

-- currency_reciprocity: whether active scholars earn by reviewing what they spend on
-- submitting. Earned is payouts, welcome grants excluded; spent is charges; both all-time.
-- Within one unit (one token when no venue charges) counts as balanced. Null below the
-- privacy floor.
create or replace function public.currency_reciprocity (_currency uuid) returns jsonb language sql stable security definer
set
	search_path='' as $$
	with
	active as materialized (
		select a as scholar from private.currency_active_scholars (_currency) a
	),
	-- One pass over the ledger, totalled per scholar, rather than a scan per active scholar:
	-- the earlier shape was active scholars times transactions, which at a large community's
	-- scale is a hundred million comparisons per page load.
	totals as (
		select
			x.scholar,
			sum(t.amount) filter (where x.side = 'to' and x.class = 'payout') as earned,
			sum(t.amount) filter (where x.side = 'from' and x.class = 'charge') as spent
		from public.transactions t
		cross join lateral (
			select private.flow_class (t.from_scholar, t.from_venue, t.to_scholar, t.purpose) as class
		) c
		cross join lateral (
			values (t.to_scholar, 'to', c.class), (t.from_scholar, 'from', c.class)
		) x (scholar, side, class)
		where t.currency = _currency
			and t.status = 'approved'
			and x.scholar is not null
		group by x.scholar
	),
	per as (
		select a.scholar, coalesce(t.earned, 0) as earned, coalesce(t.spent, 0) as spent
		from active a
		left join totals t on t.scholar = a.scholar
	),
	tolerance as (
		select coalesce(private.currency_unit (_currency), 1) as u
	)
	select case
		when (select count(*) from active) < private.currency_privacy_floor () then null
		else (
			select jsonb_build_object(
				'neither', count(*) filter (where p.earned = 0 and p.spent = 0),
				'only_earned', count(*) filter (where p.earned > 0 and p.spent = 0),
				'earned_more', count(*) filter (where p.spent > 0 and p.earned - p.spent > t.u),
				'balanced', count(*) filter (where p.earned > 0 and p.spent > 0 and abs(p.earned - p.spent) <= t.u),
				'spent_more', count(*) filter (where p.earned > 0 and p.spent - p.earned > t.u),
				'only_spent', count(*) filter (where p.earned = 0 and p.spent > 0)
			)
			from per p cross join tolerance t
		)
	end;
$$;

alter function public.currency_reciprocity (uuid) OWNER to "postgres";

-- Explicitly revoked from anon, not merely un-granted: Supabase's default privileges hand
-- anon EXECUTE on every function created in `public`. See definer_grants.sql.
revoke
execute on function public.currency_health (uuid),
public.currency_flows (uuid, integer),
public.currency_reserves (uuid),
public.currency_reciprocity (uuid)
from
	public,
	anon;

grant
execute on function public.currency_health (uuid),
public.currency_flows (uuid, integer),
public.currency_reserves (uuid),
public.currency_reciprocity (uuid) to authenticated,
service_role;

--------------------------------------
-- The monthly minter digest (the `currency-digest-monthly` cron, through `remind`).
--
-- currency_digest_candidates: one row per (currency, minter) not yet sent this month's
-- digest, carrying everything the email summarises. The `remind` function works out the
-- alerts from these with supabase/functions/_shared/currencyHealth.ts -- the same code the
-- currency page uses -- and queues each through queue_currency_digest. Only currencies with
-- a venue that takes payment: a payment-free venue's hidden currency has nothing to report.
create or replace function public.currency_digest_candidates () returns table (
	currency uuid,
	name text,
	scholar uuid,
	target_min integer,
	target_max integer,
	health jsonb,
	flows jsonb,
	reserves jsonb
) language sql stable security definer
set
	search_path='' as $$
	-- Each currency's figures once, then a row per minter, rather than recomputed per minter.
	-- Four months of flows: the digest is sent on the 1st, so the newest is the month just
	-- begun, which digestArgs drops to report the three that have finished.
	with per_currency as materialized (
		select
			c.id,
			c.name,
			c.minters,
			c.target_min,
			c.target_max,
			public.currency_health (c.id) as health,
			(select jsonb_agg(to_jsonb(f) order by f.month) from public.currency_flows (c.id, 4) f) as flows,
			(select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) from public.currency_reserves (c.id) r) as reserves
		from public.currencies c
		where exists (select 1 from private.currency_venues (c.id))
			and exists (
				select 1
				from unnest(c.minters) m (scholar)
				where not exists (
					select 1 from public.currency_digests d
					where d.currency = c.id and d.scholar = m.scholar
						and d.month = date_trunc('month', now())::date
				)
			)
	)
	select c.id, c.name, m.scholar, c.target_min, c.target_max, c.health, c.flows, c.reserves
	from per_currency c
	cross join lateral unnest(c.minters) m (scholar)
	join public.scholars s on s.id = m.scholar and s.email is not null
	where not exists (
			select 1 from public.currency_digests d
			where d.currency = c.id and d.scholar = m.scholar
				and d.month = date_trunc('month', now())::date
		)
		and public.notification_allowed (m.scholar, 'CurrencyDigest')
	order by c.id, m.scholar;
$$;

alter function public.currency_digest_candidates () OWNER to "postgres";

-- queue_currency_digest: send one minter this month's digest for one currency, at most once.
-- Like queue_bidding_digest it accepts no address, subject or body: the recipient is resolved
-- here, re-checked as still a minter with an address who has not silenced the digest, and the
-- body is rendered from the CurrencyDigest template at send time. The check and the stamp
-- share a per-(currency, scholar) lock so overlapping runs cannot both send. Returns the
-- number of emails queued, 0 or 1.
create or replace function public.queue_currency_digest (_currency uuid, _scholar uuid, _args text[]) returns integer language plpgsql security definer
set
	search_path='' as $$
declare
	_month date := date_trunc('month', now())::date;
	_count integer;
begin
	perform pg_advisory_xact_lock(hashtextextended('currency_digest:' || _currency::text || ':' || _scholar::text, 0));

	if exists (
		select 1 from public.currency_digests d
		where d.currency = _currency and d.scholar = _scholar and d.month = _month
	) then
		return 0;
	end if;

	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'CurrencyDigest', s.id, null, null, s.email, null, null, to_jsonb(_args)
	from public.scholars s
	join public.currencies c on c.id = _currency and s.id = any (c.minters)
	where s.id = _scholar
		and s.email is not null
		and public.notification_allowed (s.id, 'CurrencyDigest');
	get diagnostics _count = row_count;

	if _count > 0 then
		insert into public.currency_digests (currency, scholar, month) values (_currency, _scholar, _month);
	end if;

	return _count;
end;
$$;

alter function public.queue_currency_digest (uuid, uuid, text[]) OWNER to "postgres";

revoke
execute on function public.currency_digest_candidates (),
public.queue_currency_digest (uuid, uuid, text[])
from
	public,
	anon,
	authenticated;

grant
execute on function public.currency_digest_candidates (),
public.queue_currency_digest (uuid, uuid, text[]) to service_role;

--------------------------------------
-- Largest holders, and asking them to give tokens back (#70)
--
-- Hoarding is the scarcity the minters can most directly do something about: ask scholars who
-- hold far more than they will spend to give some back, to a venue's reserve or to colleagues
-- who need them. That needs knowing who they are, which the minters may already know (#109:
-- a currency's minters can see any balance in it), and a way to ask that replies to the
-- minter, not to the stewards.
--
-- One row per request, so the 90-day limit can be checked and the minters can see who was
-- already asked. Service role only, like the digest stamps.
create table if not exists public.token_return_requests (
	id uuid default gen_random_uuid() not null,
	currency uuid not null,
	scholar uuid not null,
	requested_by uuid,
	requested_at timestamp with time zone default now() not null
);

alter table public.token_return_requests OWNER to "postgres";

alter table only public.token_return_requests
add constraint "token_return_requests_pkey" primary key (id);

alter table only public.token_return_requests
add constraint "token_return_requests_currency_fkey" foreign KEY (currency) references public.currencies (id) on delete cascade;

alter table only public.token_return_requests
add constraint "token_return_requests_scholar_fkey" foreign KEY (scholar) references public.scholars (id) on delete cascade;

alter table only public.token_return_requests
add constraint "token_return_requests_requested_by_fkey" foreign KEY (requested_by) references public.scholars (id) on delete set null;

create index token_return_requests_lookup on public.token_return_requests using btree (currency, scholar, requested_at);

alter table public.token_return_requests ENABLE row LEVEL SECURITY;

revoke all on table public.token_return_requests
from
	anon,
	authenticated;

grant all on table public.token_return_requests to "service_role";

-- currency_largest_holders: the scholars holding the most of a currency, for its minters.
-- Raises for anyone else, rather than returning nothing, because the page only asks on a
-- minter's behalf and a silent empty list would hide a broken check. `last_activity` is their
-- latest approved transaction in the currency; `active` is whether they volunteer at one of
-- its paying venues; `erased` whether their account was erased; `requested_at` when a minter
-- last asked them to give tokens back.
create or replace function public.currency_largest_holders (_currency uuid, _limit integer default 10) returns table (
	scholar uuid,
	name text,
	balance integer,
	last_activity timestamp with time zone,
	active boolean,
	erased boolean,
	requested_at timestamp with time zone
) language plpgsql stable security definer
set
	search_path='' as $$
begin
	if not public.isminter((select auth.uid()), _currency) then
		raise exception 'Only this currency''s minters can see its largest holders';
	end if;

	return query
	with held as (
		select t.scholar, count(*)::integer as n
		from public.tokens t
		where t.currency = _currency and t.scholar is not null
		group by t.scholar
		order by count(*) desc, t.scholar
		limit greatest(least(_limit, 50), 1)
	)
	select
		h.scholar,
		coalesce(nullif(btrim(s.name), ''), ''),
		h.n,
		(
			select max(x.created_at) from public.transactions x
			where x.currency = _currency and x.status = 'approved'
				and (x.from_scholar = h.scholar or x.to_scholar = h.scholar)
		),
		h.scholar in (select a from private.currency_active_scholars (_currency) a),
		exists (
			select 1 from public.erasures e
			where e.subject = h.scholar and e.completed_at is not null
		),
		(
			select max(r.requested_at) from public.token_return_requests r
			where r.currency = _currency and r.scholar = h.scholar
		)
	from held h
	join public.scholars s on s.id = h.scholar
	order by h.n desc, h.scholar;
end;
$$;

alter function public.currency_largest_holders (uuid, integer) OWNER to "postgres";

-- request_token_return: a minter asks one holder to give tokens back. A request, never a
-- claim: nothing moves unless the holder chooses to give. Like a call for bids it is a person
-- writing, so it replies to that person and refuses a minter with no verified address; the
-- minter's note is bounded the same way. At most one request per holder per currency every 90
-- days, so it cannot become pressure. Returns the number of emails queued, 0 or 1: 0 when
-- they were asked recently, or have no verified address to receive it at.
create or replace function public.request_token_return (
	_currency uuid,
	_scholar uuid,
	_note text default ''
) returns integer language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_minter_name text;
	_minter_email text;
	_currency_name text;
	_balance integer;
	_count integer;
begin
	if not public.isminter(_caller, _currency) then
		raise exception 'Only this currency''s minters can ask holders to give tokens back';
	end if;
	if _scholar = _caller then
		raise exception 'You cannot ask yourself to give tokens back';
	end if;
	if char_length(coalesce(_note, '')) > 1000 then
		raise exception 'A note must be at most 1000 characters';
	end if;
	if exists (select 1 from public.erasures e where e.subject = _scholar and e.completed_at is not null) then
		raise exception 'This account was erased';
	end if;

	select coalesce(nullif(btrim(s.name), ''), 'A minter'), s.email
	into _minter_name, _minter_email
	from public.scholars s where s.id = _caller;
	if _minter_email is null then
		raise exception 'A request replies to you, so it needs a verified contact address'
			using hint = 'unverified';
	end if;

	select count(*)::integer into _balance
	from public.tokens t where t.currency = _currency and t.scholar = _scholar;
	if _balance = 0 then
		raise exception 'This scholar holds none of this currency';
	end if;

	select c.name into _currency_name from public.currencies c where c.id = _currency;

	perform pg_advisory_xact_lock(hashtextextended('token_return:' || _currency::text || ':' || _scholar::text, 0));

	-- ReturnRequestDays in currencyHealth.ts mirrors this, so the button can say why it is off.
	if exists (
		select 1 from public.token_return_requests r
		where r.currency = _currency and r.scholar = _scholar
			and r.requested_at > now() - interval '90 days'
	) then
		return 0;
	end if;

	insert into public.emails (event, scholar, sender, venue, email, reply_to, subject, message, args)
	select 'TokenReturnRequest', s.id, _caller, null, s.email, _minter_email, null, null,
		to_jsonb(array[_minter_name, _currency_name, _balance::text, s.id::text, btrim(coalesce(_note, ''))])
	from public.scholars s
	where s.id = _scholar and s.email is not null;
	get diagnostics _count = row_count;

	if _count > 0 then
		insert into public.token_return_requests (currency, scholar, requested_by)
		values (_currency, _scholar, _caller);
	end if;

	return _count;
end;
$$;

alter function public.request_token_return (uuid, uuid, text) OWNER to "postgres";

revoke
execute on function public.currency_largest_holders (uuid, integer),
public.request_token_return (uuid, uuid, text)
from
	public,
	anon;

grant
execute on function public.currency_largest_holders (uuid, integer),
public.request_token_return (uuid, uuid, text) to authenticated,
service_role;

-- mint_tokens now refuses more than 20 tokens (RR029); see supabase/schemas/tokens.sql.
create or replace function public.mint_tokens (
	_currency uuid,
	_amount integer,
	_to_venue uuid,
	_purpose text
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_token_ids uuid[];
	_txn_id uuid;
begin
	-- Identify and require an authenticated caller.
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	-- A mint must create a positive number of tokens.
	if _amount is null or _amount <= 0 then
		raise exception 'Mint amount must be positive';
	end if;
	-- And at most 20. Minting is the largest single write the platform makes (one row and one
	-- ledger entry per token), and DESIGN.md bounds mint sizes for that reason; the mint form
	-- offers 1-20 (MintMaximum in currencyHealth.ts). Shortfall and bulk-import mints, which
	-- approve_transaction performs, are not capped: they pay for work already owed.
	if _amount > 20 then
		raise exception 'A mint can create at most 20 tokens' using errcode = 'RR029';
	end if;
	-- Only a minter of this currency may create its tokens (tokens INSERT policy).
	if not public.isminter(_caller, _currency) then
		raise exception 'Only currency minters can mint tokens';
	end if;

	-- Attribute the mint to the transaction it belongs to. The id is generated up
	-- front because the tokens are written before the transaction row exists, and
	-- the token_events trigger reads app.txn at the moment of the write.
	_txn_id := gen_random_uuid();
	perform set_config('app.txn', _txn_id::text, true);

	-- Create the tokens, owned by the destination venue, and capture their ids.
	with inserted as (
		insert into public.tokens (currency, venue, scholar)
		select _currency, _to_venue, null from generate_series(1, _amount)
		returning id
	)
	select array_agg(id) into _token_ids from inserted;

	-- Record the matching approved mint transaction (no source, to the venue).
	insert into public.transactions (
		id, creator, from_scholar, from_venue, to_scholar, to_venue,
		tokens, currency, purpose, status
	) values (
		_txn_id, _caller, null, null, null, _to_venue,
		_token_ids, _currency, _purpose, 'approved'
	);

	-- Clear it, so a later token write in this same database transaction that is
	-- NOT part of this mint is recorded as unattributed rather than borrowing this
	-- transaction's id. That is what keeps "txn is null" a trustworthy alarm.
	perform set_config('app.txn', '', true);

	-- Hand the new token ids and transaction id back to the caller.
	return jsonb_build_object('token_ids', to_jsonb(_token_ids), 'transaction_id', _txn_id);
end;
$function$;

-- Re-revoked: create or replace re-grants anon EXECUTE under Supabase's default privileges.
revoke
execute on function public.mint_tokens (uuid, integer, uuid, text)
from
	public,
	anon;

grant
execute on function public.mint_tokens (uuid, integer, uuid, text) to authenticated;

-- Notification preference seeds, regenerated by node scripts/notification-seeds.js for CurrencyDigest.
insert into public.notification_preferences (key, default_on) values
	('AvailabilityReminder', true),
	('BiddingDigest', true),
	('CallForBids', true),
	('CompensationChanged', true),
	('CompensationRequested', true),
	('ConflictDeclared', false),
	('CurrencyDigest', true),
	('InviteAccepted', true),
	('NewBid', true),
	('NewVolunteer', true),
	('ProposalSupported', true),
	('SubmissionClaimed', true),
	('SubmissionDone', true),
	('SubmissionsNeedEditors', true),
	('SubmissionsReady', true),
	('ThanksPendingReview', true),
	('ThanksReceived', true),
	('ThanksShared', true),
	('TokensMinted', false),
	('TokensReceived', true),
	('TransactionApproved', true),
	('TransactionsPending', true),
	('UnmatchedNameJoined', true),
	('VenueApproved', true),
	('VenueDeactivated', true),
	('VolunteerPaused', false)
on conflict (key) do update set default_on = excluded.default_on;

insert into public.optional_emails (event, preference) values
	('AvailabilityReminder', 'AvailabilityReminder'),
	('BiddingDigest', 'BiddingDigest'),
	('CallForBids', 'CallForBids'),
	('CompensationChanged', 'CompensationChanged'),
	('CompensationPending', 'CompensationRequested'),
	('CompensationRequested', 'CompensationRequested'),
	('CompensationRequestedToAdmins', 'CompensationRequested'),
	('CompensationRequestedToEditors', 'CompensationRequested'),
	('ConflictDeclared', 'ConflictDeclared'),
	('CurrencyDigest', 'CurrencyDigest'),
	('InviteAccepted', 'InviteAccepted'),
	('InviteDeclined', 'InviteAccepted'),
	('NewBid', 'NewBid'),
	('NewVolunteer', 'NewVolunteer'),
	('ProposalDeclined', 'VenueApproved'),
	('ProposalSupported', 'ProposalSupported'),
	('SubmissionClaimed', 'SubmissionClaimed'),
	('SubmissionDone', 'SubmissionDone'),
	('SubmissionNeedsEditor', 'SubmissionsNeedEditors'),
	('SubmissionsNeedEditors', 'SubmissionsNeedEditors'),
	('SubmissionsReady', 'SubmissionsReady'),
	('ThanksPendingReview', 'ThanksPendingReview'),
	('ThanksReceived', 'ThanksReceived'),
	('ThanksShared', 'ThanksShared'),
	('TokensMinted', 'TokensMinted'),
	('TokensReceived', 'TokensReceived'),
	('TransactionApproved', 'TransactionApproved'),
	('TransactionsPending', 'TransactionsPending'),
	('UnmatchedNameJoined', 'UnmatchedNameJoined'),
	('VenueApproved', 'VenueApproved'),
	('VenueDeactivated', 'VenueDeactivated'),
	('VenueReactivated', 'VenueDeactivated'),
	('VolunteerPaused', 'VolunteerPaused'),
	('VolunteerResumed', 'VolunteerPaused')
on conflict (event) do update set preference = excluded.preference;

delete from public.optional_emails where event not in ('AvailabilityReminder', 'BiddingDigest', 'CallForBids', 'CompensationChanged', 'CompensationPending', 'CompensationRequested', 'CompensationRequestedToAdmins', 'CompensationRequestedToEditors', 'ConflictDeclared', 'CurrencyDigest', 'InviteAccepted', 'InviteDeclined', 'NewBid', 'NewVolunteer', 'ProposalDeclined', 'ProposalSupported', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionNeedsEditor', 'SubmissionsNeedEditors', 'SubmissionsReady', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionsPending', 'UnmatchedNameJoined', 'VenueApproved', 'VenueDeactivated', 'VenueReactivated', 'VolunteerPaused', 'VolunteerResumed');
delete from public.notification_preferences where key not in ('AvailabilityReminder', 'BiddingDigest', 'CallForBids', 'CompensationChanged', 'CompensationRequested', 'ConflictDeclared', 'CurrencyDigest', 'InviteAccepted', 'NewBid', 'NewVolunteer', 'ProposalSupported', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionsNeedEditors', 'SubmissionsReady', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionsPending', 'UnmatchedNameJoined', 'VenueApproved', 'VenueDeactivated', 'VolunteerPaused');

-- On the first of each month, hourly from 13:00 to 16:00 UTC. One run reaches every minter (there
-- are few, and remind spaces its sends under Resend's rate limit); the later runs are retries for
-- a run that failed, and send nothing to anyone already stamped in currency_digests.
do $$
begin
  if exists (select 1 from cron.job where jobname = 'currency-digest-monthly') then
    perform cron.unschedule('currency-digest-monthly');
  end if;
end $$;

select
	cron.schedule (
		'currency-digest-monthly',
		'0 13-16 1 * *',
		$$
    select
      net.http_post(
        url:=replace(private.get_secret('supabase_url'), '127.0.0.1', 'host.docker.internal') || '/functions/v1/remind',
        headers:=jsonb_build_object(
            'Content-Type', 'application/json',
            'apikey', private.get_secret('secret_key')
        )::jsonb,
        body:=jsonb_build_object('job', 'currency-digest'),
        timeout_milliseconds:=145000
       );
    $$
	);
