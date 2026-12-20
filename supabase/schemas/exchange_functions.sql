--------------------------------------
-- Proposing, approving and using exchange rates (#34).
--
-- The table and what it means are in exchanges.sql. These live in a file of their own,
-- loaded after it, because they read tokens, transactions, scholars and emails, which
-- are declared later than the table is.
--
-- Every function here is SECURITY DEFINER: `exchanges` admits no client write at all,
-- and each function re-implements the one rule that matters -- who mints which currency.
--------------------------------------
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
	-- A merger's events are worded by templates of their own: MergerProposed and so on.
	if _x.kind = 'merger' then
		_event := replace(_event, 'Exchange', 'Merger');
	end if;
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
			-- Once merged, the old currency's page is a record; the living one is the other.
			(case when _x.status <> 'merged' and public.isminter(s.id, _x.currency_from)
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

	if _x.kind = 'merger' then
		-- One merger at a time for a currency: a second would be replacing tokens the
		-- first is still creating, or retiring a currency another is merging into.
		if exists (
			select 1 from public.exchanges o
			where o.status = 'merging'
				and (o.currency_from in (_x.currency_from, _x.currency_to)
					or o.currency_to in (_x.currency_from, _x.currency_to))
		) then
			raise exception 'Another merger involving one of these currencies is still under way'
				using errcode = 'RR042';
		end if;
		update public.exchanges
		set status = 'merging', decided_at = now(), decided_by = _actor
		where id = _exchange;
		update public.currencies set merging = true where id = _x.currency_from;
		-- A first batch here, so a small currency is merged by the time the approving
		-- minter's page reloads. The cron job finishes anything larger.
		if public._merge_step(_exchange, 2000) then
			perform public._finish_merger(_exchange);
		end if;
		return true;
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

-- Propose a rate or a merger: _amount_from tokens of _from for _amount_to tokens of _to.
-- The caller must mint one of the two, and counts as its first approval. Returns the
-- proposal's id and whether it took effect at once, which it does when the caller is the
-- only minter of both. The step behind propose_exchange and propose_merger.
--   RR038  a proposal of this kind for this pair and direction is already open
create or replace function public._propose_exchange (
	_kind public.exchange_kind,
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
		raise exception 'Only a minter of one of the two currencies can propose this';
	end if;
	perform public._require_live_currency(_from);
	perform public._require_live_currency(_to);

	begin
		insert into public.exchanges (
			kind, currency_from, currency_to, amount_from, amount_to, proposer, note, approvers, replaces
		) values (
			_kind, _from, _to, _amount_from, _amount_to, _caller, btrim(coalesce(_note, '')),
			array[_caller],
			(
				select x.id from public.exchanges x
				where _kind = 'rate' and x.kind = 'rate' and x.status = 'active'
					and x.currency_from = _from and x.currency_to = _to
			)
		)
		returning id into _id;
	exception when unique_violation then
		raise exception 'A proposal for this is already open' using errcode = 'RR038';
	end;

	_active := public._settle_exchange(_id, _caller);
	if not _active then
		perform public._notify_exchange(_id, 'ExchangeProposed', _caller, _note);
	end if;
	return jsonb_build_object('id', _id, 'active', _active);
end;
$$;

alter function public._propose_exchange (
	public.exchange_kind,
	uuid,
	uuid,
	integer,
	integer,
	text
) OWNER to "postgres";

-- Propose a rate: _amount_from tokens of _from buy _amount_to tokens of _to.
create or replace function public.propose_exchange (
	_from uuid,
	_to uuid,
	_amount_from integer,
	_amount_to integer,
	_note text
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
begin
	return public._propose_exchange('rate', _from, _to, _amount_from, _amount_to, _note);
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
after update of minters on public.currencies for each row when (old.minters is distinct from new.minters)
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
	select case when x.kind = 'merger' then 'MergerPending' else 'ExchangePending' end, s.id, null, null, s.email,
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

--------------------------------------
-- Mergers (#35)
--
-- A merger retires `currency_from` into `currency_to` at amount_from for amount_to. Once
-- every minter of both approves:
--   1. currency_from is frozen (`merging`): nothing mints, moves or converts in it.
--   2. Each holder's tokens, scholars' and venues' reserves alike, are destroyed and
--      replaced in currency_to, in batches (_merge_step), rounding a holder's last odd
--      tokens UP so nobody loses one.
--   3. In one step (_finish_merger): its venues move to currency_to with their prices
--      converted, open transactions are re-priced, its other rates and proposals end,
--      its minters join currency_to's, and it is marked merged for good.
--
-- A small merger finishes inside the approving call. A large one is carried on by the
-- `continue-mergers` cron job, a minute at a time, so no request holds a lock on a
-- quarter of a million rows.
-- An amount in a merged currency, in the currency that replaced it: rounded up, and
-- never turning something into nothing. Zero stays zero, since free stays free.
create or replace function public._rescale (_amount integer, _from integer, _to integer) returns integer language sql immutable
set
	search_path='' as $$
	select case
		when _amount is null or _amount <= 0 then _amount
		else ceil(_amount::numeric * _to / _from)::integer
	end;
$$;

alter function public._rescale (integer, integer, integer) OWNER to "postgres";

-- The currency a currency lives on now: itself, unless it was merged, and then whatever
-- that was merged into, however many times over.
create or replace function public._live_currency (_currency uuid) returns uuid language plpgsql stable security definer
set
	search_path='' as $$
declare
	_c uuid := _currency;
	_next uuid;
	_hops integer := 0;
begin
	loop
		select c.merged_into into _next from public.currencies c where c.id = _c;
		exit when _next is null;
		_c := _next;
		_hops := _hops + 1;
		if _hops > 32 then
			raise exception 'This currency''s mergers form a loop';
		end if;
	end loop;
	return _c;
end;
$$;

alter function public._live_currency (uuid) OWNER to "postgres";

-- What `_amount` tokens of a currency are worth in the currency it lives on now, at the
-- ratio of each merger along the way. Used to refund a charge paid before a merger.
create or replace function public._live_amount (_currency uuid, _amount integer) returns integer language plpgsql stable security definer
set
	search_path='' as $$
declare
	_c uuid := _currency;
	_a integer := _amount;
	_x public.exchanges;
	_hops integer := 0;
begin
	loop
		select x.* into _x
		from public.exchanges x
		where x.kind = 'merger' and x.status = 'merged' and x.currency_from = _c;
		exit when not found;
		_a := public._rescale(_a, _x.amount_from, _x.amount_to);
		_c := _x.currency_to;
		_hops := _hops + 1;
		if _hops > 32 then
			raise exception 'This currency''s mergers form a loop';
		end if;
	end loop;
	return _a;
end;
$$;

alter function public._live_amount (uuid, integer) OWNER to "postgres";

-- Propose that _from be merged into _to, _amount_from of its tokens becoming _amount_to.
-- As propose_exchange, and with the same answer: the proposal's id, and whether it took
-- effect at once.
create or replace function public.propose_merger (
	_from uuid,
	_to uuid,
	_amount_from integer,
	_amount_to integer,
	_note text
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
begin
	return public._propose_exchange('merger', _from, _to, _amount_from, _amount_to, _note);
end;
$$;

alter function public.propose_merger (uuid, uuid, integer, integer, text) OWNER to "postgres";

-- Replace some of a merging currency's tokens, a holder at a time, spending at most
-- about `_budget` token rows destroyed and created. Returns whether none are left.
--
-- A holder with more than the budget allows is taken in whole multiples of amount_from,
-- which convert exactly; only their last tokens, fewer than amount_from, round up. So
-- what a holder ends with is the same however the work was divided, and no table has to
-- remember how far a holder had got: what is left to do is what is left in the currency.
-- Always does at least one bundle, so a small budget still makes progress.
--
-- Each holder's tokens are recorded as conversion is: an approved transaction with no
-- destination for those destroyed, and one with no source for those created, both
-- carrying the exchange. The creator is the proposer, as the person whose act this is.
create or replace function public._merge_step (_exchange uuid, _budget integer) returns boolean language plpgsql security definer
set
	search_path='' as $$
declare
	_x public.exchanges;
	_h record;
	_left integer := greatest(coalesce(_budget, 0), 0);
	_did boolean := false;
	_bundles integer;
	_give integer;
	_get integer;
	_from_name text;
	_to_name text;
	_purpose text;
	_burn_txn uuid;
	_mint_txn uuid;
	_burned uuid[];
	_minted uuid[];
begin
	select * into _x from public.exchanges where id = _exchange for update;
	if not found or _x.kind <> 'merger' or _x.status <> 'merging' then
		return false;
	end if;
	select c.name into _from_name from public.currencies c where c.id = _x.currency_from;
	select c.name into _to_name from public.currencies c where c.id = _x.currency_to;
	_purpose := format(
		'Merged %s into %s at %s for %s', _from_name, _to_name, _x.amount_from, _x.amount_to
	);

	for _h in
		select t.scholar, t.venue, count(*)::integer as held
		from public.tokens t
		where t.currency = _x.currency_from
		group by t.scholar, t.venue
		order by count(*), t.scholar, t.venue
	loop
		_bundles := _left / (_x.amount_from + _x.amount_to);
		if _bundles = 0 then
			exit when _did;
			_bundles := 1;
		end if;
		_give := least(_h.held, _bundles * _x.amount_from);
		_get := case
			when _give = _h.held then public._rescale(_give, _x.amount_from, _x.amount_to)
			else _give / _x.amount_from * _x.amount_to
		end;

		select array_agg(id) into _burned from (
			select id from public.tokens
			where currency = _x.currency_from
				and scholar is not distinct from _h.scholar
				and venue is not distinct from _h.venue
			limit _give
			for update
		) held;

		_burn_txn := gen_random_uuid();
		perform set_config('app.txn', _burn_txn::text, true);
		delete from public.tokens where id = any (_burned);
		insert into public.transactions (
			id, creator, from_scholar, from_venue, to_scholar, to_venue,
			tokens, currency, purpose, status, exchange
		) values (
			_burn_txn, _x.proposer, _h.scholar, _h.venue, null, null,
			_burned, _x.currency_from, _purpose, 'approved', _exchange
		);

		_mint_txn := gen_random_uuid();
		perform set_config('app.txn', _mint_txn::text, true);
		with inserted as (
			insert into public.tokens (currency, scholar, venue)
			select _x.currency_to, _h.scholar, _h.venue from generate_series(1, _get)
			returning id
		)
		select array_agg(id) into _minted from inserted;
		insert into public.transactions (
			id, creator, from_scholar, from_venue, to_scholar, to_venue,
			tokens, currency, purpose, status, exchange
		) values (
			_mint_txn, _x.proposer, null, null, _h.scholar, _h.venue,
			_minted, _x.currency_to, _purpose, 'approved', _exchange
		);

		_did := true;
		_left := _left - _give - _get;
		exit when _left <= 0;
	end loop;

	perform set_config('app.txn', '', true);
	return not exists (select 1 from public.tokens t where t.currency = _x.currency_from);
end;
$$;

alter function public._merge_step (uuid, integer) OWNER to "postgres";

-- The end of a merger, in one transaction, once no token of the old currency is left.
create or replace function public._finish_merger (_exchange uuid) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_x public.exchanges;
	_v record;
	_p record;
	_changes text[];
	_from_name text;
	_to_name text;
	_zero constant uuid := '00000000-0000-0000-0000-000000000000';
begin
	select * into _x from public.exchanges where id = _exchange for update;
	if not found or _x.kind <> 'merger' or _x.status <> 'merging' then
		return;
	end if;
	if exists (select 1 from public.tokens t where t.currency = _x.currency_from) then
		raise exception 'This merger still has tokens to replace';
	end if;
	select c.name into _from_name from public.currencies c where c.id = _x.currency_from;
	select c.name into _to_name from public.currencies c where c.id = _x.currency_to;

	-- What lets a venue change currency (venue_currency_is_fixed) and an open
	-- transaction change size (transactions_immutable), for this transaction only.
	perform set_config('app.merger', 'on', true);

	-- Each venue moves, and what it charges and pays is converted. Its admins are told
	-- every figure that changed, because rounding up can move a price by one.
	for _v in
		select v.id, v.title, coalesce(v.slug, v.id::text) as path, v.admins, v.welcome_amount
		from public.venues v
		where v.currency = _x.currency_from
	loop
		_changes := '{}';
		for _p in
			select st.id, st.name, st.submission_cost as old,
				public._rescale(st.submission_cost, _x.amount_from, _x.amount_to) as new
			from public.submission_types st
			where st.venue = _v.id and st.submission_cost > 0
			order by st.name
		loop
			update public.submission_types set submission_cost = _p.new where id = _p.id;
			-- Only what moved is reported: at 1 for 1, or where rounding gave it back, nothing did.
			continue when _p.new = _p.old;
			_changes := _changes || format('%s costs %s, was %s', _p.name, _p.new, _p.old);
		end loop;
		for _p in
			select c.submission_type, c.role, r.name as role_name, st.name as type_name, c.amount as old,
				public._rescale(c.amount, _x.amount_from, _x.amount_to) as new
			from public.compensation c
			join public.submission_types st on st.id = c.submission_type
			join public.roles r on r.id = c.role
			where st.venue = _v.id and c.amount > 0
			order by st.name, r.name
		loop
			update public.compensation set amount = _p.new
			where submission_type = _p.submission_type and role = _p.role;
			continue when _p.new = _p.old;
			_changes := _changes || format(
				'%s, %s: paid %s, was %s', _p.type_name, _p.role_name, _p.new, _p.old
			);
		end loop;
		if public._rescale(_v.welcome_amount, _x.amount_from, _x.amount_to) <> _v.welcome_amount then
			_changes := _changes || format(
				'New volunteers are welcomed with %s, was %s',
				public._rescale(_v.welcome_amount, _x.amount_from, _x.amount_to), _v.welcome_amount
			);
		end if;
		update public.venues
		set currency = _x.currency_to,
			welcome_amount = public._rescale(welcome_amount, _x.amount_from, _x.amount_to)
		where id = _v.id;

		-- $1 venue  $2 old currency  $3 new currency  $4 amount_from  $5 amount_to
		-- $6 what changed  $7 the venue's path
		insert into public.emails (event, scholar, sender, venue, email, args)
		select 'MergerPrices', s.id, null, _v.id, s.email,
			to_jsonb(array[
				_v.title, _from_name, _to_name, _x.amount_from::text, _x.amount_to::text,
				array_to_string(_changes, '; '), _v.path
			])
		from public.scholars s
		where s.id = any (_v.admins) and s.email is not null;
	end loop;

	-- Transactions still awaiting approval are re-priced, and the submissions whose
	-- unpaid charges they are with them. A decided transaction is history and stays
	-- in the currency it happened in.
	update public.submissions s
	set payments = (
		select array_agg(
			case when t.id is null then p.amount
				else public._rescale(p.amount, _x.amount_from, _x.amount_to) end
			order by p.ord
		)
		from unnest(s.payments, s.transactions) with ordinality as p (amount, txn, ord)
		left join public.transactions t
			on t.id = p.txn and t.status = 'proposed' and t.currency = _x.currency_from
	)
	where exists (
		select 1 from public.transactions t
		where t.id = any (s.transactions) and t.status = 'proposed' and t.currency = _x.currency_from
	);

	update public.transactions t
	set currency = _x.currency_to,
		tokens = array_fill(_zero, array[public._rescale(t.amount, _x.amount_from, _x.amount_to)])
	where t.status = 'proposed' and t.currency = _x.currency_from;

	-- Nothing converts into or out of a currency that no longer exists.
	update public.exchanges o
	set status = 'ended', ended_at = now(), end_reason = format('%s was merged into %s.', _from_name, _to_name)
	where o.id <> _exchange and o.status = 'active'
		and _x.currency_from in (o.currency_from, o.currency_to);
	update public.exchanges o
	set status = 'withdrawn', decided_at = now()
	where o.id <> _exchange and o.status = 'proposed'
		and _x.currency_from in (o.currency_from, o.currency_to);

	update public.exchanges set status = 'merged', ended_at = now() where id = _exchange;
	update public.currencies
	set merging = false, merged_into = _x.currency_to, merged_at = now()
	where id = _x.currency_from;

	-- Its community now lives on the other currency, so its minters mint that.
	update public.currencies c
	set minters = (
		select array_agg(distinct m)
		from unnest(c.minters || (select o.minters from public.currencies o where o.id = _x.currency_from)) as m
	)
	where c.id = _x.currency_to;

	perform set_config('app.merger', '', true);

	-- Every scholar whose balance changed: $1 old currency  $2 new currency
	-- $3 amount_from  $4 amount_to  $5 what they held  $6 what they hold for it now
	-- $7 the new currency's id  $8 their own id
	insert into public.emails (event, scholar, sender, venue, email, args)
	select 'MergerBalance', s.id, null, null, s.email,
		to_jsonb(array[
			_from_name, _to_name, _x.amount_from::text, _x.amount_to::text,
			h.old::text, h.new::text, _x.currency_to::text, s.id::text
		])
	from (
		select coalesce(t.from_scholar, t.to_scholar) as scholar,
			coalesce(sum(t.amount) filter (where t.from_scholar is not null), 0) as old,
			coalesce(sum(t.amount) filter (where t.to_scholar is not null), 0) as new
		from public.transactions t
		where t.exchange = _exchange and coalesce(t.from_scholar, t.to_scholar) is not null
		group by 1
	) h
	join public.scholars s on s.id = h.scholar
	where s.email is not null;

	perform public._notify_exchange(_exchange, 'ExchangeComplete', null, _x.note);
end;
$$;

alter function public._finish_merger (uuid) OWNER to "postgres";

-- Carry on every merger that is under way. Run by the `continue-mergers` cron job each
-- minute; with none under way it reads one index and returns.
create or replace function public.continue_mergers () returns integer language plpgsql security definer
set
	search_path='' as $$
declare
	_id uuid;
	_count integer := 0;
	_done boolean;
	-- The job runs every minute. Working for half of one keeps a large merger moving at
	-- several thousand tokens a second without two runs ever overlapping.
	_deadline timestamptz := clock_timestamp() + interval '30 seconds';
begin
	for _id in select x.id from public.exchanges x where x.kind = 'merger' and x.status = 'merging'
	loop
		loop
			_done := public._merge_step(_id, 20000);
			exit when _done or clock_timestamp() >= _deadline;
		end loop;
		if _done then
			perform public._finish_merger(_id);
		end if;
		_count := _count + 1;
	end loop;
	return _count;
end;
$$;

alter function public.continue_mergers () OWNER to "postgres";

-- What merging _from into _to at this ratio would do, for the minters deciding it:
-- who is affected, what happens to both supplies, every price that would change, and
-- who would mint the surviving currency. Reads only; minters of either currency.
create or replace function public.merger_preview (
	_from uuid,
	_to uuid,
	_amount_from integer,
	_amount_to integer
) returns jsonb language plpgsql stable security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if not (public.isminter(_caller, _from) or public.isminter(_caller, _to)) then
		raise exception 'Only a minter of one of the two currencies can preview a merger';
	end if;
	if _amount_from is null or _amount_to is null
		or _amount_from not between 1 and 100 or _amount_to not between 1 and 100 then
		raise exception 'Each amount must be between 1 and 100';
	end if;

	return jsonb_build_object(
		'holders', (
			select count(distinct t.scholar) from public.tokens t
			where t.currency = _from and t.scholar is not null
		),
		'supply_from', (select count(*) from public.tokens t where t.currency = _from),
		'supply_to', (select count(*) from public.tokens t where t.currency = _to),
		'created', (
			select coalesce(sum(public._rescale(h.held, _amount_from, _amount_to)), 0)
			from (
				select count(*)::integer as held from public.tokens t
				where t.currency = _from group by t.scholar, t.venue
			) h
		),
		'open_transactions', (
			select count(*) from public.transactions t
			where t.status = 'proposed' and t.currency = _from
		),
		'minters', (
			select coalesce(jsonb_agg(distinct m), '[]'::jsonb)
			from public.currencies c cross join lateral unnest(c.minters) as m
			where c.id in (_from, _to)
		),
		'venues', (
			select coalesce(jsonb_agg(jsonb_build_object(
				'id', v.id,
				'title', v.title,
				'prices', (
					select coalesce(jsonb_agg(p.price order by p.ord, p.label), '[]'::jsonb)
					from (
						select 1 as ord, st.name as label, jsonb_build_object(
							'kind', 'cost', 'label', st.name, 'before', st.submission_cost,
							'after', public._rescale(st.submission_cost, _amount_from, _amount_to)
						) as price
						from public.submission_types st
						where st.venue = v.id and st.submission_cost > 0
						union all
						select 2, st.name || r.name, jsonb_build_object(
							'kind', 'pay', 'label', r.name, 'type', st.name, 'before', c.amount,
							'after', public._rescale(c.amount, _amount_from, _amount_to)
						)
						from public.compensation c
						join public.submission_types st on st.id = c.submission_type
						join public.roles r on r.id = c.role
						where st.venue = v.id and c.amount > 0
						union all
						select 3, '', jsonb_build_object(
							'kind', 'welcome', 'label', '', 'before', v.welcome_amount,
							'after', public._rescale(v.welcome_amount, _amount_from, _amount_to)
						)
						where v.welcome_amount > 0
					) p
				)
			) order by v.title), '[]'::jsonb)
			from public.venues v
			where v.currency = _from
		)
	);
end;
$$;

alter function public.merger_preview (uuid, uuid, integer, integer) OWNER to "postgres";

revoke
execute on function public._rescale (integer, integer, integer),
public._live_currency (uuid),
public._live_amount (uuid, integer),
public._propose_exchange (
	public.exchange_kind,
	uuid,
	uuid,
	integer,
	integer,
	text
),
public._merge_step (uuid, integer),
public._finish_merger (uuid),
public.continue_mergers ()
from
	public,
	anon,
	authenticated;

grant
execute on function public.continue_mergers () to service_role;

revoke
execute on function public.propose_merger (uuid, uuid, integer, integer, text),
public.merger_preview (uuid, uuid, integer, integer)
from
	public,
	anon;

grant
execute on function public.propose_merger (uuid, uuid, integer, integer, text),
public.merger_preview (uuid, uuid, integer, integer) to authenticated,
service_role;
