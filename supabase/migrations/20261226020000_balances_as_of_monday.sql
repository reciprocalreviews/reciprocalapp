-- Balances as of Monday.
--
-- A live balance moves the moment its holder is paid, so anyone who could watch other
-- people's balances could tell who was paid for reviewing a submission when it closed.
--
-- * public.balance_snapshots holds what each scholar held of each currency at 00:00 UTC
--   on the most recent Monday, replaced weekly by public.take_balance_snapshot from the
--   token ledger.
-- * public.scholar_balances returns the caller's own balance live and everyone else's
--   from the snapshot. public.currency_largest_holders reads the snapshot too.
-- * public.can_see_balances narrows to a currency's minters and the people who assign
--   work at a venue that pays in it. It was every active volunteer at such a venue.

create table if not exists public.balance_snapshots (
	currency uuid not null,
	scholar uuid not null,
	count integer not null,
	-- The instant the balances are as of: 00:00 UTC on a Monday, except in seeded
	-- development data.
	taken_at timestamp with time zone not null,
	constraint balance_snapshots_pkey primary key (currency, scholar)
);

alter table public.balance_snapshots OWNER to "postgres";

alter table only public.balance_snapshots
add constraint "balance_snapshots_currency_fkey" foreign KEY (currency) references public.currencies (id) on delete cascade;

alter table only public.balance_snapshots
add constraint "balance_snapshots_scholar_fkey" foreign KEY (scholar) references public.scholars (id) on delete cascade;

alter table public.balance_snapshots ENABLE row LEVEL SECURITY;

revoke all on table public.balance_snapshots
from
	anon,
	authenticated;

grant all on table public.balance_snapshots to "service_role";

create or replace function public.take_balance_snapshot (_at timestamp with time zone default null) returns integer language plpgsql security definer
set
	search_path='' as $$
declare
	_as_of timestamp with time zone := coalesce(
		_at,
		date_trunc('week', now() at time zone 'utc') at time zone 'utc'
	);
	_count integer;
begin
	delete from public.balance_snapshots where true;

	insert into public.balance_snapshots (currency, scholar, count, taken_at)
	select t.currency, t.scholar, count(*)::integer, _as_of
	from public.tokens_as_of(_as_of) t
	-- A scholar erased or a currency retired since then has nothing to show.
	join public.scholars s on s.id = t.scholar
	join public.currencies c on c.id = t.currency
	where t.scholar is not null
	group by t.currency, t.scholar;

	get diagnostics _count = row_count;
	return _count;
end;
$$;

alter function public.take_balance_snapshot (timestamp with time zone) owner to "postgres";

revoke execute on function public.take_balance_snapshot (timestamp with time zone) from public, anon, authenticated;

grant execute on function public.take_balance_snapshot (timestamp with time zone) to service_role;

create or replace function public.can_see_balances (_currency uuid) returns boolean language plpgsql stable security definer
set
	search_path='' as $function$
begin
	return
		-- Minters answer for the currency's supply.
		public.isminter((select auth.uid()), _currency)
		-- Venue admins, who need not be volunteers anywhere.
		or exists (
			select 1 from public.venues ve
			where ve.currency = _currency
				and (select auth.uid()) = any (ve.admins)
		)
		-- Whoever assigns work at a venue that pays in it: an accepted, still-active
		-- volunteer in its top role or a role that approves another.
		or exists (
			select 1
			from public.volunteers v
			join public.roles held on held.id = v.roleid
			join public.venues ve on ve.id = held.venueid
			where v.scholarid = (select auth.uid())
				and v.accepted = 'accepted'
				and v.active
				and ve.currency = _currency
				and (
					held.priority = 0
					or exists (select 1 from public.roles r where r.approver = held.id)
				)
		)
		-- Or someone seated in such a role on a submission still open, who may be
		-- approving without a volunteer record.
		or exists (
			select 1
			from public.assignments a
			join public.roles held on held.id = a.role
			join public.venues ve on ve.id = a.venue
			where a.scholar = (select auth.uid())
				and a.approved
				and not a.completed
				and ve.currency = _currency
				and (
					held.priority = 0
					or exists (select 1 from public.roles r where r.approver = held.id)
				)
		);
end;
$function$;

create or replace function public.scholar_balances (_currency uuid, _scholars uuid[]) returns table (scholar uuid, count bigint) language sql stable security definer
set
	search_path='' as $function$
	-- Your own balance is always yours to see, as it stands now.
	select t.scholar, count(*)
	from public.tokens t
	where t.currency = _currency
		and t.scholar = (select auth.uid())
		and t.scholar = any (_scholars)
	group by t.scholar
	union all
	-- Everyone else's, as of the snapshot, for the currency's assigning audience.
	-- Constant for the call, so it is evaluated once and not once per row.
	select b.scholar, b.count::bigint
	from public.balance_snapshots b
	where b.currency = _currency
		and b.scholar = any (_scholars)
		and b.scholar is distinct from (select auth.uid())
		and public.can_see_balances(_currency);
$function$;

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
		select b.scholar, b.count as n, b.taken_at
		from public.balance_snapshots b
		where b.currency = _currency
		order by b.count desc, b.scholar
		limit greatest(least(_limit, 50), 1)
	)
	select
		h.scholar,
		coalesce(nullif(btrim(s.name), ''), ''),
		h.n,
		(
			select max(x.created_at) from public.transactions x
			where x.currency = _currency and x.status = 'approved'
				and x.created_at <= h.taken_at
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

-- Mondays at 00:05 UTC. The function reads the ledger as of 00:00, so the five minutes
-- are slack for the job, not part of the answer.
select
	cron.schedule ('balance-snapshot', '5 0 * * 1', $$select public.take_balance_snapshot()$$);

-- And once now, so there is a snapshot to read from the moment this is deployed: what
-- everyone held at the start of this week.
select
	public.take_balance_snapshot ();
