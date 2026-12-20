-- Exchange rates between currencies, and converting tokens at them (#34).
--
-- `exchanges` has existed since 2024 and nothing has ever written it: production holds
-- no rows. It is reshaped here rather than replaced, so the audit trigger and
-- transactions.exchange, which already reference it, are left alone.
--
--   - `ratio numeric` becomes `amount_from` / `amount_to`, whole numbers, because a
--     token is indivisible.
--   - `approved` and the create/modify/merge kind become `status` and a rate/merger kind.
--   - The unique indexes on each currency ALONE, which allowed a currency one exchange
--     in each direction ever, become one active rate and one open proposal per pair.
--
-- The functions are in supabase/schemas/exchange_functions.sql.

-- Refuse rather than guess at what an existing row meant.
do $$
begin
	if exists (select 1 from public.exchanges) then
		raise exception 'public.exchanges is not empty; migrate its rows by hand first';
	end if;
end;
$$;

drop index public.from_index;

drop index public.to_index;

alter table public.exchanges
drop column ratio,
drop column approved,
drop column kind;

drop type public.exchange_proposal_kind;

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

alter table public.exchanges
add column kind public.exchange_kind default 'rate' not null,
add column status public.exchange_status default 'proposed' not null,
add column amount_from integer not null,
add column amount_to integer not null,
add column proposer uuid not null,
add column note text default ''::text not null,
add column replaces uuid,
add column decided_at timestamp with time zone,
add column decided_by uuid,
add column decline_reason text,
add column ended_at timestamp with time zone,
add column ended_by uuid,
add column end_reason text,
add column reminded timestamp with time zone;

alter table public.exchanges
add constraint exchanges_currencies_differ check (currency_from<>currency_to),
add constraint exchanges_amounts_check check (
	amount_from between 1 and 100
	and amount_to between 1 and 100
),
add constraint exchanges_note_length check (char_length(note)<=1000);

alter table only public.exchanges
add constraint exchanges_proposer_fkey foreign KEY (proposer) references public.scholars (id);

alter table only public.exchanges
add constraint exchanges_replaces_fkey foreign KEY (replaces) references public.exchanges (id);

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

-- Every current minter of either currency in an exchange: the people who must all
-- approve it, and any one of whom may decline or end it.
create or replace function public._exchange_minters (_exchange uuid) returns setof uuid language sql stable security definer
set
	search_path='' as $$
	select distinct m
	from public.exchanges x
	join public.currencies c on c.id in (x.currency_from, x.currency_to)
	cross join lateral unnest(c.minters) as m
	where x.id = _exchange;
$$;

alter function public._exchange_minters (uuid) OWNER to "postgres";

-- Tell every minter of both currencies, other than whoever acted, what happened to an
-- exchange. One shape of arguments for every event, so the templates differ only in
-- their words:
--   $1 who acted          $2 the currency converted from    $3 the currency converted to
--   $4 amount_from        $5 amount_to                      $6 their note or reason
--   $7 the currency whose exchange page the reader is sent to: one they mint
--
-- Not optional, so no notification_allowed check: each is a decision waiting on the
-- reader, or a change to what their currency can be converted into.
create or replace function public._notify_exchange (
	_exchange uuid,
	_event text,
	_actor uuid,
	_detail text
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_x public.exchanges;
	_from_name text;
	_to_name text;
	_actor_name text;
begin
	select * into _x from public.exchanges where id = _exchange;
	select c.name into _from_name from public.currencies c where c.id = _x.currency_from;
	select c.name into _to_name from public.currencies c where c.id = _x.currency_to;
	select coalesce(nullif(btrim(s.name), ''), 'A minter') into _actor_name
	from public.scholars s where s.id = _actor;

	insert into public.emails (event, scholar, sender, venue, email, args)
	select _event, s.id, _actor, null, s.email,
		to_jsonb(array[
			coalesce(_actor_name, 'A minter'),
			_from_name,
			_to_name,
			_x.amount_from::text,
			_x.amount_to::text,
			btrim(coalesce(_detail, '')),
			(case when public.isminter(s.id, _x.currency_from)
				then _x.currency_from else _x.currency_to end)::text
		])
	from public._exchange_minters(_exchange) m
	join public.scholars s on s.id = m
	where s.email is not null
		and s.id is distinct from _actor;
end;
$$;

alter function public._notify_exchange (uuid, text, uuid, text) OWNER to "postgres";

-- Put a proposal into effect if every current minter of both currencies has approved it.
-- Called after each approval, and whenever a currency's minters change: removing the one
-- minter who had not approved completes it, and adding one reopens the question for
-- them, because the test is always against who mints NOW.
--
-- _actor is whoever's act completed it, for the record and so they are not emailed their
-- own news; null when nobody is signed in.
create or replace function public._settle_exchange (_exchange uuid, _actor uuid) returns boolean language plpgsql security definer
set
	search_path='' as $$
declare
	_x public.exchanges;
begin
	select * into _x from public.exchanges where id = _exchange for update;
	if not found or _x.status <> 'proposed' then
		return false;
	end if;
	if exists (
		select 1 from public._exchange_minters(_exchange) m where m <> all (_x.approvers)
	) then
		return false;
	end if;
	if _x.kind <> 'rate' then
		raise exception 'Mergers are not yet supported';
	end if;

	-- The rate it supersedes stops in the same statement it starts, so there is never a
	-- moment with two rates for one pair, or with none.
	update public.exchanges
	set status = 'replaced', ended_at = now(), ended_by = _actor
	where kind = 'rate' and status = 'active'
		and currency_from = _x.currency_from and currency_to = _x.currency_to;

	update public.exchanges
	set status = 'active', decided_at = now(), decided_by = _actor
	where id = _exchange;

	perform public._notify_exchange(_exchange, 'ExchangeApproved', _actor, _x.note);
	return true;
end;
$$;

alter function public._settle_exchange (uuid, uuid) OWNER to "postgres";

-- Propose a rate: _amount_from tokens of _from buy _amount_to tokens of _to. The caller
-- must mint one of the two, and counts as its first approval. Returns the proposal's id
-- and whether it took effect at once, which it does when the caller is the only minter
-- of both.
--   RR038  a proposal for this pair and direction is already open
create or replace function public.propose_exchange (
	_from uuid,
	_to uuid,
	_amount_from integer,
	_amount_to integer,
	_note text
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_id uuid;
	_active boolean;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if not (public.isminter(_caller, _from) or public.isminter(_caller, _to)) then
		raise exception 'Only a minter of one of the two currencies can propose an exchange rate';
	end if;
	perform public._require_live_currency(_from);
	perform public._require_live_currency(_to);

	begin
		insert into public.exchanges (
			kind, currency_from, currency_to, amount_from, amount_to, proposer, note, approvers, replaces
		) values (
			'rate', _from, _to, _amount_from, _amount_to, _caller, btrim(coalesce(_note, '')),
			array[_caller],
			(
				select x.id from public.exchanges x
				where x.kind = 'rate' and x.status = 'active'
					and x.currency_from = _from and x.currency_to = _to
			)
		)
		returning id into _id;
	exception when unique_violation then
		raise exception 'A proposal for this exchange rate is already open' using errcode = 'RR038';
	end;

	_active := public._settle_exchange(_id, _caller);
	if not _active then
		perform public._notify_exchange(_id, 'ExchangeProposed', _caller, _note);
	end if;
	return jsonb_build_object('id', _id, 'active', _active);
end;
$$;

alter function public.propose_exchange (uuid, uuid, integer, integer, text) OWNER to "postgres";

-- Approve a proposal, as a minter of either currency. Returns whether that completed it.
--   RR039  the proposal is no longer open
create or replace function public.approve_exchange (_exchange uuid) returns boolean language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_x public.exchanges;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	select * into _x from public.exchanges where id = _exchange for update;
	if not found then
		raise exception 'Exchange not found';
	end if;
	if not (public.isminter(_caller, _x.currency_from) or public.isminter(_caller, _x.currency_to)) then
		raise exception 'Only a minter of one of the two currencies can approve this';
	end if;
	if _x.status <> 'proposed' then
		raise exception 'This proposal is no longer open' using errcode = 'RR039';
	end if;
	perform public._require_live_currency(_x.currency_from);
	perform public._require_live_currency(_x.currency_to);

	update public.exchanges
	set approvers = approvers || _caller
	where id = _exchange and _caller <> all (approvers);

	return public._settle_exchange(_exchange, _caller);
end;
$$;

alter function public.approve_exchange (uuid) OWNER to "postgres";

-- Decline a proposal, as a minter of either currency, saying why. It takes everyone to
-- agree, so one refusal settles it; a different rate is a new proposal.
create or replace function public.decline_exchange (_exchange uuid, _reason text) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_x public.exchanges;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	select * into _x from public.exchanges where id = _exchange for update;
	if not found then
		raise exception 'Exchange not found';
	end if;
	if not (public.isminter(_caller, _x.currency_from) or public.isminter(_caller, _x.currency_to)) then
		raise exception 'Only a minter of one of the two currencies can decline this';
	end if;
	if _x.status <> 'proposed' then
		raise exception 'This proposal is no longer open' using errcode = 'RR039';
	end if;
	if btrim(coalesce(_reason, '')) = '' or char_length(_reason) > 1000 then
		raise exception 'Declining needs a reason of at most 1000 characters';
	end if;

	update public.exchanges
	set status = 'declined', decided_at = now(), decided_by = _caller, decline_reason = btrim(_reason)
	where id = _exchange;

	perform public._notify_exchange(_exchange, 'ExchangeDeclined', _caller, _reason);
end;
$$;

alter function public.decline_exchange (uuid, text) OWNER to "postgres";

-- Withdraw one's own proposal before it takes effect.
create or replace function public.withdraw_exchange (_exchange uuid) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_x public.exchanges;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	select * into _x from public.exchanges where id = _exchange for update;
	if not found then
		raise exception 'Exchange not found';
	end if;
	if _x.proposer <> _caller then
		raise exception 'Only whoever proposed this can withdraw it';
	end if;
	if _x.status <> 'proposed' then
		raise exception 'This proposal is no longer open' using errcode = 'RR039';
	end if;

	update public.exchanges
	set status = 'withdrawn', decided_at = now(), decided_by = _caller
	where id = _exchange;

	perform public._notify_exchange(_exchange, 'ExchangeWithdrawn', _caller, '');
end;
$$;

alter function public.withdraw_exchange (uuid) OWNER to "postgres";

-- End an active rate at once, as ONE minter of either currency. Deliberately not
-- unanimous: a rate lets tokens minted in one community be spent in the other, so if
-- one over-mints, the other must be able to close the door without its agreement.
--   RR041  the rate is not active
create or replace function public.end_exchange (_exchange uuid, _reason text) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_x public.exchanges;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	select * into _x from public.exchanges where id = _exchange for update;
	if not found then
		raise exception 'Exchange not found';
	end if;
	if not (public.isminter(_caller, _x.currency_from) or public.isminter(_caller, _x.currency_to)) then
		raise exception 'Only a minter of one of the two currencies can end this rate';
	end if;
	if _x.kind <> 'rate' or _x.status <> 'active' then
		raise exception 'This exchange rate is not active' using errcode = 'RR041';
	end if;
	if char_length(coalesce(_reason, '')) > 1000 then
		raise exception 'A reason must be at most 1000 characters';
	end if;

	update public.exchanges
	set status = 'ended', ended_at = now(), ended_by = _caller, end_reason = btrim(coalesce(_reason, ''))
	where id = _exchange;

	perform public._notify_exchange(_exchange, 'ExchangeEnded', _caller, _reason);
end;
$$;

alter function public.end_exchange (uuid, text) OWNER to "postgres";

-- A change of minters can complete a proposal: see _settle_exchange.
create or replace function public.settle_exchanges_on_minter_change () returns trigger language plpgsql security definer
set
	search_path='' as $$
declare
	_id uuid;
begin
	for _id in
		select x.id from public.exchanges x
		where x.status = 'proposed' and new.id in (x.currency_from, x.currency_to)
	loop
		perform public._settle_exchange(_id, (select auth.uid()));
	end loop;
	return null;
end;
$$;

alter function public.settle_exchanges_on_minter_change () OWNER to "postgres";

create trigger currencies_settle_exchanges
after
update of minters on public.currencies for each row when (old.minters is distinct from new.minters)
execute function public.settle_exchanges_on_minter_change ();

-- Convert the caller's own tokens at an active rate: _bundles times amount_from of the
-- first currency are destroyed, and _bundles times amount_to of the second are created
-- for them. Returns what was given and received.
--
-- Two approved transactions record it, each carrying the exchange: one with the caller
-- as source and no destination, citing the tokens destroyed, and one with no source and
-- the caller as destination, citing the tokens created. So conservation holds in both
-- currencies, holder by holder, and the mint is credited by a source-less transaction
-- of its own, which is what _backfill_shortfall_mints takes a deliberate mint to be.
--
--   RR041  the rate is not active      RR040  more than 100 tokens either way
--   RR003  the caller does not hold enough
create or replace function public.convert_tokens (_exchange uuid, _bundles integer) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_x public.exchanges;
	_give integer;
	_get integer;
	_from_name text;
	_to_name text;
	_purpose text;
	_burn_txn uuid := gen_random_uuid();
	_mint_txn uuid := gen_random_uuid();
	_burned uuid[];
	_minted uuid[];
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	select * into _x from public.exchanges where id = _exchange;
	if not found or _x.kind <> 'rate' or _x.status <> 'active' then
		raise exception 'This exchange rate is not active' using errcode = 'RR041';
	end if;
	if _bundles is null or _bundles < 1 then
		raise exception 'Convert at least one bundle';
	end if;
	perform public._require_live_currency(_x.currency_from);
	perform public._require_live_currency(_x.currency_to);

	-- One row destroyed and one created per token, each with a ledger entry: bounded
	-- for the reason a mint is (RR029).
	_give := _bundles * _x.amount_from;
	_get := _bundles * _x.amount_to;
	if _give > 100 or _get > 100 then
		raise exception 'A conversion can destroy or create at most 100 tokens' using errcode = 'RR040';
	end if;

	-- Lock exactly the tokens to destroy, skipping any a concurrent payment has taken,
	-- as _move_tokens does.
	select array_agg(id) into _burned from (
		select id from public.tokens
		where scholar = _caller and currency = _x.currency_from
		limit _give
		for update skip locked
	) held;
	if coalesce(cardinality(_burned), 0) < _give then
		raise exception 'Insufficient tokens' using errcode = 'RR003';
	end if;

	select c.name into _from_name from public.currencies c where c.id = _x.currency_from;
	select c.name into _to_name from public.currencies c where c.id = _x.currency_to;
	_purpose := format('Converted %s %s to %s %s', _give, _from_name, _get, _to_name);

	-- Destroy, attributed to the burn.
	perform set_config('app.txn', _burn_txn::text, true);
	delete from public.tokens where id = any (_burned) and scholar = _caller;
	insert into public.transactions (
		id, creator, from_scholar, from_venue, to_scholar, to_venue,
		tokens, currency, purpose, status, exchange
	) values (
		_burn_txn, _caller, _caller, null, null, null,
		_burned, _x.currency_from, _purpose, 'approved', _exchange
	);

	-- Create, attributed to the mint.
	perform set_config('app.txn', _mint_txn::text, true);
	with inserted as (
		insert into public.tokens (currency, scholar, venue)
		select _x.currency_to, _caller, null from generate_series(1, _get)
		returning id
	)
	select array_agg(id) into _minted from inserted;
	insert into public.transactions (
		id, creator, from_scholar, from_venue, to_scholar, to_venue,
		tokens, currency, purpose, status, exchange
	) values (
		_mint_txn, _caller, null, null, _caller, null,
		_minted, _x.currency_to, _purpose, 'approved', _exchange
	);

	-- Cleared, so a later token write in this database transaction is not filed here.
	perform set_config('app.txn', '', true);

	return jsonb_build_object('given', _give, 'received', _get);
end;
$$;

alter function public.convert_tokens (uuid, integer) OWNER to "postgres";

-- How many tokens left `_currency`'s side, or arrived, through each of its exchanges in
-- the last 90 days: the tokens destroyed, counted in the currency converted FROM. A sum
-- per agreement and nothing about who converted, which is what lets any signed-in
-- scholar read it while the transactions themselves stay private to their parties.
create or replace function public.exchange_volumes (_currency uuid) returns table (exchange uuid, converted_90d integer) language sql stable security definer
set
	search_path='' as $$
	select x.id, coalesce(sum(t.amount), 0)::integer
	from public.exchanges x
	left join public.transactions t
		on t.exchange = x.id
		and t.status = 'approved'
		and t.to_scholar is null and t.to_venue is null
		and t.created_at > now() - interval '90 days'
	where _currency in (x.currency_from, x.currency_to)
	group by x.id;
$$;

alter function public.exchange_volumes (uuid) OWNER to "postgres";

-- Internal steps are owner-only; the rest are for signed-in scholars, each of which
-- checks who is asking. Revoked explicitly: Supabase's default privileges grant EXECUTE
-- to anon and authenticated on every new function.
revoke
execute on function public._exchange_minters (uuid),
public._notify_exchange (uuid, text, uuid, text),
public._settle_exchange (uuid, uuid),
public.settle_exchanges_on_minter_change ()
from
	public,
	anon,
	authenticated;

revoke
execute on function public.propose_exchange (uuid, uuid, integer, integer, text),
public.approve_exchange (uuid),
public.decline_exchange (uuid, text),
public.withdraw_exchange (uuid),
public.end_exchange (uuid, text),
public.convert_tokens (uuid, integer),
public.exchange_volumes (uuid)
from
	public,
	anon;

grant
execute on function public.propose_exchange (uuid, uuid, integer, integer, text),
public.approve_exchange (uuid),
public.decline_exchange (uuid, text),
public.withdraw_exchange (uuid),
public.end_exchange (uuid, text),
public.convert_tokens (uuid, integer),
public.exchange_volumes (uuid) to authenticated,
service_role;

-- Remind the minters a proposal still waits on. A proposal needs everyone, so one minter
-- who missed the first email holds it open for all the others; this chases only the
-- minters who have not answered, a week after it was proposed and weekly after that.
-- Called by the daily reminder job (supabase/functions/remind), which runs as
-- service_role. Arguments are _notify_exchange's, with the proposer as $1.
create or replace function public.queue_exchange_reminders () returns integer language plpgsql security definer
set
	search_path='' as $$
declare
	_count integer;
begin
	with due as (
		update public.exchanges x
		set reminded = now()
		where x.status = 'proposed'
			and coalesce(x.reminded, x.proposed) <= now() - interval '7 days'
		returning x.*
	)
	insert into public.emails (event, scholar, sender, venue, email, args)
	select 'ExchangePending', s.id, null, null, s.email,
		to_jsonb(array[
			coalesce(nullif(btrim(p.name), ''), 'A minter'),
			f.name,
			t.name,
			x.amount_from::text,
			x.amount_to::text,
			btrim(x.note),
			(case when s.id = any (f.minters) then f.id else t.id end)::text
		])
	from due x
	join public.currencies f on f.id = x.currency_from
	join public.currencies t on t.id = x.currency_to
	left join public.scholars p on p.id = x.proposer
	join public.scholars s on s.id = any (f.minters || t.minters)
	where s.email is not null
		and s.id <> all (x.approvers);

	get diagnostics _count = row_count;
	return _count;
end;
$$;

alter function public.queue_exchange_reminders () OWNER to "postgres";

revoke
execute on function public.queue_exchange_reminders ()
from
	public,
	anon,
	authenticated;

grant
execute on function public.queue_exchange_reminders () to service_role;

-- The exchange page shows who has approved a proposal, and whether a rate is still in
-- effect, to minters who are deciding in different browsers. Rows here are few and
-- change only when a minter acts.
alter publication supabase_realtime
add table exchanges;
