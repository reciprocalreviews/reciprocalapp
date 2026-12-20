-- Ledger groundwork for currency exchange and merger (#34, #35).
--
-- Nothing here converts or merges anything. It makes the ledger able to survive the
-- first token that is ever destroyed, and closes the direct-write paths that an
-- agreement between minters would otherwise be decoration on top of:
--
--   1. A burned token is gone, not ownerless (tokens_as_of), and a recorded burn is
--      not a dangling reference (reconcile_ledger, _backfill_shortfall_mints). An
--      UNrecorded burn is now an alarm.
--   2. transactions.exchange marks the two halves of a conversion or merger, and
--      check_to lets the destroying half have no destination. The health figures
--      class those rows by it instead of by shape.
--   3. currencies gains merging / merged_into / merged_at, and everything that mints
--      or moves tokens refuses a currency that is being merged or has been.
--   4. Lock-downs: minters may update only a currency's name, description, minters and
--      target; exchanges are written only by definer functions; a venue's currency
--      cannot be changed by its admins; mint_tokens refuses a venue on another currency.

--------------------------------------
-- currencies
alter table public.currencies
add column merging boolean default false not null,
add column merged_into uuid,
add column merged_at timestamp with time zone;

alter table public.currencies
add constraint currencies_merged_check check (
	(merged_into is null)=(merged_at is null)
	and merged_into is distinct from id
);

alter table only public.currencies
add constraint currencies_merged_into_fkey foreign key (merged_into) references public.currencies (id);

revoke
update on public.currencies
from
	authenticated,
	anon;

grant
update (name, description, minters, target_min, target_max) on public.currencies to authenticated;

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
-- exchanges: written only by definer functions
drop policy "only minters can create exchanges" on public.exchanges;

drop policy "only minters can update exchanges" on public.exchanges;

drop policy "only minters can delete exchanges" on public.exchanges;

create policy "exchanges are only created by definer rpcs" on public.exchanges for INSERT to authenticated
with
	check (false);

create policy "exchanges are only updated by definer rpcs" on public.exchanges
for update
	to authenticated using (false);

create policy "exchanges cannot be deleted" on public.exchanges for DELETE to authenticated using (false);

revoke insert,
update,
delete on public.exchanges
from
	authenticated,
	anon;

--------------------------------------
-- venues: the currency is fixed

create or replace function public.venue_currency_is_fixed () RETURNS trigger LANGUAGE plpgsql
set
	"search_path" to '' as $$
begin
	if new.currency is distinct from old.currency
		and coalesce(current_setting('app.merger', true), '') <> 'on' then
		raise exception 'A venue''s currency changes only when its currency is merged into another'
			using errcode = 'RR037';
	end if;
	return new;
end;
$$;

alter function public.venue_currency_is_fixed () OWNER to postgres;

create trigger venue_currency_is_fixed
before update of currency on public.venues for each row
execute function public.venue_currency_is_fixed ();

--------------------------------------
-- transactions: the halves of a conversion or merger
alter table public.transactions
add column exchange uuid;

alter table only public.transactions
add constraint transactions_exchange_fkey foreign KEY (exchange) references public.exchanges (id);

alter table public.transactions
drop constraint check_to;

alter table public.transactions
add constraint check_to check (
	num_nonnulls (to_scholar, to_venue)=1
	or (
		exchange is not null
		and num_nonnulls (to_scholar, to_venue)=0
		and num_nonnulls (from_scholar, from_venue)=1
	)
);

create index transactions_exchange_index on public.transactions using btree (exchange, created_at desc)
where
	exchange is not null;

--------------------------------------
-- The token log

create or replace function public.log_token_event () returns trigger language plpgsql security definer
set
	search_path='' as $$
declare
	_txn uuid := nullif(current_setting('app.txn', true), '')::uuid;
	_actor uuid := auth.uid();
begin
	if tg_op = 'INSERT' then
		insert into public.token_events (token, op, currency, scholar, venue, prev_scholar, prev_venue, txn, actor)
		values (new.id, 'mint', new.currency, new.scholar, new.venue, null, null, _txn, _actor);
		return new;
	elsif tg_op = 'DELETE' then
		-- No client can reach this: the DELETE policy denies everyone and the
		-- privilege is revoked. Converting tokens to another currency and merging
		-- currencies (#34, #35) destroy tokens through definer functions, which set
		-- app.txn to the transaction that records the burn; a burn with no txn is
		-- as much an alarm as a move with none (see reconcile_ledger check 1).
		insert into public.token_events (token, op, currency, scholar, venue, prev_scholar, prev_venue, txn, actor)
		values (old.id, 'burn', old.currency, null, null, old.scholar, old.venue, _txn, _actor);
		return old;
	else
		insert into public.token_events (token, op, currency, scholar, venue, prev_scholar, prev_venue, txn, actor)
		values (new.id, 'move', new.currency, new.scholar, new.venue, old.scholar, old.venue, _txn, _actor);
		return new;
	end if;
end;
$$;

create or replace function public.tokens_as_of (_at timestamptz default clock_timestamp()) returns table (
	token uuid,
	currency uuid,
	scholar uuid,
	venue uuid
) language sql stable security definer
set
	search_path='' as $$
	select s.token, s.currency, s.scholar, s.venue
	from (
		select distinct on (e.token) e.token, e.currency, e.scholar, e.venue, e.op
		from public.token_events e
		where e.at <= _at
		order by e.token, e.seq desc
	) s
	where s.op <> 'burn';
$$;

-- `create or replace` re-opens EXECUTE through Supabase's default privileges.
revoke
execute on function public.tokens_as_of (timestamptz)
from
	public,
	anon,
	authenticated;

grant
execute on function public.tokens_as_of (timestamptz) to service_role;

--------------------------------------
-- Minting, moving, approving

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
	-- Not into a currency that is being merged, or has been (RR035, RR034).
	perform public._require_live_currency(_currency);
	-- And only into a venue that uses this currency. Nothing checked this, so a minter
	-- could fill any venue's reserve with tokens that venue can neither spend nor
	-- charge -- and, once currencies can be merged, re-mint a retired one into a venue
	-- that has moved on.
	if not exists (
		select 1 from public.venues v where v.id = _to_venue and v.currency = _currency
	) then
		raise exception 'This venue does not use this currency' using errcode = 'RR036';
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

revoke
execute on function public.mint_tokens (uuid, integer, uuid, text)
from
	public,
	anon;

grant
execute on function public.mint_tokens (uuid, integer, uuid, text) to authenticated;

create or replace function public._move_tokens (
	_currency uuid,
	_from_scholar uuid,
	_from_venue uuid,
	_to_scholar uuid,
	_to_venue uuid,
	_amount integer,
	_shortfall_message text default 'Insufficient tokens',
	_mint_shortfall boolean default false,
	-- Who to credit the shortfall mint to. A parameter rather than auth.uid():
	-- transactions.creator is NOT NULL with an FK to scholars, and auth.uid() is
	-- null for pg_cron, a recovery script, or any service_role path -- which would
	-- turn "no session" into a constraint violation deep inside a token move.
	-- Callers that mint already know whose act caused it.
	_mint_creator uuid default null,
	_mint_purpose text default null
) returns uuid[] language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_ids uuid[];
	_short integer;
	_moved integer;
	_minted uuid[];
	_mint_txn uuid;
	_caller_txn text;
begin
	-- Nothing to move is not an error; several callers compute the amount.
	if _amount is null or _amount <= 0 then
		return '{}'::uuid[];
	end if;
	if num_nonnulls(_from_scholar, _from_venue) <> 1 then
		raise exception '_move_tokens requires exactly one source';
	end if;
	if num_nonnulls(_to_scholar, _to_venue) <> 1 then
		raise exception '_move_tokens requires exactly one destination';
	end if;
	-- Nothing moves in a currency that is being merged or has been (RR035, RR034).
	-- Here rather than in each caller, so that every payment, charge, gift, welcome
	-- grant and refund is covered by the one function they all go through.
	perform public._require_live_currency(_currency);

	-- Two branches rather than one OR'd predicate. The single-query form needs
	-- `(_from_scholar is not null and scholar = _from_scholar) or (...)`, where one
	-- side of each conjunct is a plpgsql variable -- which the planner cannot
	-- reduce to a single index scan, so it BitmapOrs or scans and never reaches
	-- the composite indexes above. The caller always knows which case it is.
	--
	-- And NO `order by id`, which every one of these six call sites used to carry.
	-- Tokens are fungible -- the comment at the old complete_assignment site said
	-- so outright, "order is stable but arbitrary" -- so the ordering pinned
	-- nothing anyone could observe, and it cost two things. It made concurrent
	-- draws contend for exactly the same lowest ids, and it talked the planner out
	-- of these indexes: with `order by id limit N` it walks tokens_pkey instead,
	-- betting it will hit N matching rows almost immediately. That bet is exactly
	-- backwards here, because this function always drains the lowest ids first, so
	-- a reserve accumulates high-id tokens and the pkey walk has to pass every
	-- token already spent. Measured on a 500,000-token fixture: 35ms with the
	-- ordering, 0.05ms without.
	if _from_scholar is not null then
		select array_agg(id) into _ids from (
			select id from public.tokens
			where scholar = _from_scholar and currency = _currency
			limit _amount
			for update skip locked
		) sub;
	else
		select array_agg(id) into _ids from (
			select id from public.tokens
			where venue = _from_venue and currency = _currency
			limit _amount
			for update skip locked
		) sub;
	end if;
	_ids := coalesce(_ids, '{}'::uuid[]);

	-- Callers whose contract is "grant this much" rather than "spend what is
	-- held" cover the difference by minting into the source venue. Rows this
	-- transaction just inserted are invisible to everyone else, so they need no
	-- lock and cannot be contended.
	--
	-- Creating a token CREDITS the reserve, and a credit with no transaction
	-- behind it is exactly what reconcile_ledger's conservation check reports:
	-- the venue's `expected` balance stays short by every token ever minted here,
	-- permanently, because the caller only ever records the debit that follows.
	-- Attributing the mint through app.txn is NOT the same thing -- that says
	-- which transaction TOUCHED the token, not that anybody was CREDITED for its
	-- creation. The two were conflated until 2026-08-30, when the nightly check
	-- reported a venue whose own history no longer added up to its reserve.
	-- So mint the way mint_tokens does: id first, attribute, insert, record.
	--
	-- No minter check, deliberately. _move_tokens performs no authorization of
	-- its own -- that is its contract, and the one definer_grants.sql is built
	-- around -- and the welcome grant settles immediately precisely because the
	-- amount is standing venue policy rather than a decision someone makes.
	_short := _amount - cardinality(_ids);
	if _short > 0 and _mint_shortfall and _from_venue is not null then
		if _mint_creator is null then
			raise exception
				'_move_tokens cannot mint a shortfall with nobody to credit the mint to';
		end if;

		-- The MINT is its own transaction; the move below is still the caller's.
		-- Saved and restored rather than cleared, so the UPDATE at the end of this
		-- function still files under the transfer that asked for it. coalesce,
		-- because current_setting returns NULL when the GUC was never set, and
		-- set_config(NULL) resets the setting rather than blanking it.
		_caller_txn := coalesce(current_setting('app.txn', true), '');
		_mint_txn := gen_random_uuid();
		perform set_config('app.txn', _mint_txn::text, true);

		with inserted as (
			insert into public.tokens (currency, venue, scholar)
			select _currency, _from_venue, null from generate_series(1, _short)
			returning id
		)
		select array_agg(id) into _minted from inserted;

		insert into public.transactions (
			id, creator, from_scholar, from_venue, to_scholar, to_venue,
			tokens, currency, purpose, status
		) values (
			_mint_txn, _mint_creator, null, null, null, _from_venue,
			_minted, _currency,
			coalesce(_mint_purpose, 'Minted into the reserve'), 'approved'
		);

		perform set_config('app.txn', _caller_txn, true);

		_ids := _ids || _minted;
		_short := 0;
	end if;

	if _short > 0 then
		raise exception '%', _shortfall_message using errcode = 'RR003';
	end if;

	-- Re-assert ownership in the UPDATE itself. The lock above makes this
	-- redundant today, and that is the point: it is what keeps a future caller
	-- that reaches these rows by some other route from moving tokens the source
	-- no longer holds. A mismatch means the premise of this move was false, so
	-- fail rather than write.
	if _from_scholar is not null then
		update public.tokens set scholar = _to_scholar, venue = _to_venue
		where id = any(_ids) and scholar = _from_scholar and currency = _currency;
	else
		update public.tokens set scholar = _to_scholar, venue = _to_venue
		where id = any(_ids) and venue = _from_venue and currency = _currency;
	end if;
	get diagnostics _moved = row_count;
	if _moved <> cardinality(_ids) then
		raise exception '%', _shortfall_message using errcode = 'RR003';
	end if;

	return _ids;
end;
$function$;

revoke
execute on function public._move_tokens (
	uuid,
	uuid,
	uuid,
	uuid,
	uuid,
	integer,
	text,
	boolean,
	uuid,
	text
)
from
	public,
	anon,
	authenticated;

create or replace function public.approve_transaction (_transaction_id uuid) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_txn public.transactions;
	_from uuid;
	_to uuid;
	_spending_own boolean;
	_null_count integer;
	_needed integer;
	_token_ids uuid[];
	_mint_txn uuid;
	_minted uuid[];
begin
	-- Identify and require an authenticated caller.
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	-- Load the transaction; it must exist and still be awaiting approval.
	select * into _txn from public.transactions where id = _transaction_id;
	if not found then
		raise exception 'Transaction not found';
	end if;
	-- RR001 lets the app show the specific "already approved" message.
	if _txn.status <> 'proposed' then
		raise exception 'Transaction is not proposed' using errcode = 'RR001';
	end if;
	-- Nothing is approved in a currency that is being merged or has been (RR035,
	-- RR034). The transfer branch would be stopped by _move_tokens anyway; the mint
	-- branch creates tokens directly, and would otherwise bring a retired currency
	-- back to life.
	perform public._require_live_currency(_txn.currency);

	-- The pure mint and the transfer below belong to this one transaction, so
	-- attribute once here. Cleared before each return so a later write in the same
	-- database transaction cannot inherit it. The shortfall mint in Branch B is the
	-- exception: it is its own transaction and sets app.txn to its own id, then
	-- restores this one for the move that follows.
	perform set_config('app.txn', _transaction_id::text, true);

	-- Collapse the from/to scholar-or-venue pairs into single endpoints; every
	-- transaction has a recipient.
	_from := coalesce(_txn.from_scholar, _txn.from_venue);
	_to := coalesce(_txn.to_scholar, _txn.to_venue);
	if _to is null then
		raise exception 'Transaction has no recipient';
	end if;

	-- No-self-enrichment: spending one's own balance is unrestricted; otherwise
	-- the approver may not be the recipient or an admin of the recipient venue.
	-- RR002 lets the app show the specific self-dealing message.
	--
	-- A pure mint (`_from` is null) into a venue you administer is exempt: a small
	-- community's organizer may be its only minter, and the platform now discloses
	-- that arrangement on the venue page rather than forbidding it. Moving tokens
	-- that already exist into a venue you run is a different act and still refused.
	_spending_own := (_txn.from_scholar is not null and _txn.from_scholar = _caller);
	if not _spending_own then
		if _txn.to_scholar is not null and _txn.to_scholar = _caller then
			raise exception 'You cannot approve a transaction that pays you' using errcode = 'RR002';
		end if;
		if _from is not null and _txn.to_venue is not null and public.isAdmin(_txn.to_venue) then
			raise exception 'You cannot approve a transaction that pays a venue you administer' using errcode = 'RR002';
		end if;
	end if;

	-- How many of the listed tokens are placeholders (not yet real tokens)?
	_null_count := (
		select count(*) from unnest(_txn.tokens) t
		where t = '00000000-0000-0000-0000-000000000000'::uuid
	);

	-- Branch A: pure mint — no source, all placeholders, a venue recipient.
	if _from is null then
		if _txn.to_venue is null then
			raise exception 'A mint transaction must target a venue';
		end if;
		if _null_count = 0 or _null_count <> cardinality(_txn.tokens) then
			raise exception 'A mint transaction must contain only placeholder tokens';
		end if;
		-- Only a minter may bring new tokens into existence.
		if not public.isminter(_caller, _txn.currency) then
			raise exception 'Only currency minters can approve a mint';
		end if;
		-- Mint the tokens straight into the recipient venue and capture their ids.
		with inserted as (
			insert into public.tokens (currency, venue, scholar)
			select _txn.currency, _txn.to_venue, null from generate_series(1, _null_count)
			returning id
		)
		select array_agg(id) into _token_ids from inserted;

		-- Finalize the transaction with the real token ids.
		update public.transactions set status = 'approved', tokens = _token_ids where id = _transaction_id;
		perform set_config('app.txn', '', true);
		return jsonb_build_object('transaction_id', _transaction_id, 'token_ids', to_jsonb(_token_ids));
	end if;

	-- Branch B: transfer. Authorize moving the source's tokens.
	if _txn.from_scholar is not null then
		-- A scholar's own balance: only that scholar may approve the spend.
		if _caller <> _txn.from_scholar then
			raise exception 'You can only approve transfers of your own tokens';
		end if;
	else
		-- A venue's reserve: a venue admin or a currency minter may approve
		-- (mirrors the transactions UPDATE policy).
		if not (public.isAdmin(_txn.from_venue) or public.isminter(_caller, _txn.currency)) then
			raise exception 'You are not authorized to approve this transaction';
		end if;
	end if;

	-- If the venue source is short real tokens, mint the placeholders into its
	-- reserve first. Minting requires a minter (tokens INSERT policy).
	--
	-- Recorded as its own approved mint transaction crediting the reserve, for the
	-- reason _move_tokens now gives: the transfer below records only the debit, so
	-- minting without a counter-entry leaves the venue permanently holding more
	-- than its own history accounts for. This drifted even when the reserve was
	-- NOT short, because the mint is sized by _null_count -- the placeholders the
	-- proposal carried -- rather than by whatever the reserve turned out to lack.
	--
	-- NOT delegated to _move_tokens(_mint_shortfall => true), which looks like the
	-- DRY move and is a security regression: the isminter gate and the amount are
	-- both pinned to _null_count here, whereas _move_tokens would size the mint by
	-- the actual shortfall at approval time. A reserve drained between proposal and
	-- approval would then turn a case that correctly raises RR003 into one minter
	-- approval authorizing an unbounded mint. Two mint sites, both correct.
	if _null_count > 0 and _txn.from_venue is not null then
		if not public.isminter(_caller, _txn.currency) then
			raise exception 'Only currency minters can mint the tokens this transaction requires';
		end if;

		_mint_txn := gen_random_uuid();
		perform set_config('app.txn', _mint_txn::text, true);

		with inserted as (
			insert into public.tokens (currency, venue, scholar)
			select _txn.currency, _txn.from_venue, null from generate_series(1, _null_count)
			returning id
		)
		select array_agg(id) into _minted from inserted;

		insert into public.transactions (
			id, creator, from_scholar, from_venue, to_scholar, to_venue,
			tokens, currency, purpose, status
		) values (
			_mint_txn, _caller, null, null, null, _txn.from_venue,
			_minted, _txn.currency,
			'Minted to complete an approved transfer', 'approved'
		);

		-- Back to the transaction being approved: the move below is its movement.
		perform set_config('app.txn', _transaction_id::text, true);
	end if;

	-- Take as many of the source's tokens as the transaction calls for, under
	-- lock, and move them to the recipient. Rolls back any mint above if the
	-- source cannot cover it.
	_needed := cardinality(_txn.tokens);
	_token_ids := public._move_tokens(
		_txn.currency, _txn.from_scholar, _txn.from_venue,
		_txn.to_scholar, _txn.to_venue,
		_needed, 'Insufficient tokens to complete the transfer'
	);

	-- Finalize the transaction with the tokens that actually moved.
	update public.transactions set status = 'approved', tokens = _token_ids where id = _transaction_id;

	perform set_config('app.txn', '', true);
	return jsonb_build_object('transaction_id', _transaction_id, 'token_ids', to_jsonb(_token_ids));
end;
$function$;

revoke
execute on function public.approve_transaction (uuid)
from
	public,
	anon;

grant
execute on function public.approve_transaction (uuid) to authenticated;

create or replace function public._backfill_shortfall_mints () returns integer language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_bad integer;
	_n integer;
begin
	-- Refuse rather than guess. A mint that landed on a scholar, or one tied to a
	-- transfer that was never approved, is a shape this repair has no evidence for;
	-- and backfilling a token that is gone or has changed currency would trade a
	-- conservation violation for a dangling_token_refs one, which is not a repair.
	select count(*) into _bad
	from public.token_events e
	join public.transactions x on x.id = e.txn
	left join public.tokens t on t.id = e.token
	where e.op = 'mint'
		and (x.from_scholar is not null or x.from_venue is not null)
		and (
			e.venue is null
			or x.status <> 'approved'
			or t.currency <> e.currency
			-- Gone with no burn recorded. A token that was later converted or merged
			-- away (#34, #35) is not a shape to refuse: its mint still happened and
			-- still wants crediting, and the burn accounts for where it went.
			or (
				t.id is null
				and not exists (
					select 1 from public.token_events b
					where b.token = e.token and b.op = 'burn'
				)
			)
		);
	if _bad > 0 then
		raise exception
			'% shortfall mint(s) are not in the shape this repair understands; investigate before backfilling', _bad;
	end if;

	-- One approved mint transaction per (transfer, reserve), crediting the reserve
	-- with the tokens that were minted into it.
	--
	-- created_at is deliberately NOT backdated. These rows are being written today
	-- and transactions.seq says so regardless, so a backdated created_at would only
	-- make the two disagree -- and a definite order the platform assigns is exactly
	-- what seq is for. The original date goes in the purpose instead, where it is
	-- honest and readable. Recording a missing entry is not the same as inventing
	-- one that was there all along.
	--
	-- creator is the creator of the transfer that caused the mint: already known to
	-- satisfy the FK, and the person accountable for the act. NOT token_events.actor,
	-- which has no FK and is nulled by erasure, so it can name a row that is gone.
	with shortfall as (
		select e.txn as transfer_txn, e.venue as reserve, e.currency as cur,
			x.creator as creator, x.purpose as purpose, x.created_at as created_at,
			array_agg(e.token order by e.seq) as tokens
		from public.token_events e
		join public.transactions x on x.id = e.txn
		where e.op = 'mint'
			and (x.from_scholar is not null or x.from_venue is not null)
		group by 1, 2, 3, 4, 5, 6
	),
	written as (
		insert into public.transactions (
			id, creator, from_scholar, from_venue, to_scholar, to_venue,
			tokens, currency, purpose, status
		)
		select
			-- Deterministic, so a second run is a no-op rather than a second credit.
			md5('shortfall-mint-backfill:' || s.transfer_txn::text || ':' || s.reserve::text)::uuid,
			s.creator, null, null, null, s.reserve,
			s.tokens, s.cur,
			format('Minted %s to cover %s (recorded retroactively)',
				to_char(s.created_at at time zone 'utc', 'YYYY-MM-DD'), s.purpose),
			'approved'
		from shortfall s
		on conflict (id) do nothing
		returning 1
	)
	select count(*) into _n from written;

	raise notice 'backfilled % shortfall mint transaction(s)', _n;
	return _n;
end;
$function$;

revoke
execute on function public._backfill_shortfall_mints ()
from
	public,
	anon,
	authenticated;

--------------------------------------
-- Currency health: class conversions by their exchange, not their shape
--
-- flow_class gains an argument and currency_flows two columns, neither of which
-- `create or replace` can do, so both are dropped first. currency_reserves and
-- currency_reciprocity are recreated because they call flow_class or must leave
-- merged reserves out of what a venue paid.
drop function public.currency_flows (uuid, integer);

drop function private.flow_class (uuid, uuid, uuid, text);

create or replace function private.flow_class (
	_from_scholar uuid,
	_from_venue uuid,
	_to_scholar uuid,
	_purpose text,
	_exchange uuid
) returns text language sql immutable
set
	search_path='' as $$
	select case
		when _exchange is not null then
			case
				when _from_scholar is not null then 'converted_out'
				when _to_scholar is not null then 'converted_in'
				else 'converted_reserve'
			end
		when _from_scholar is null and _from_venue is null then 'mint'
		when _from_venue is not null and _to_scholar is not null then
			case when _purpose like 'Welcome tokens for %' then 'welcome' else 'payout' end
		when _from_scholar is not null and _to_scholar is null then 'charge'
		when _from_scholar is not null then 'gift'
		else 'transfer'
	end;
$$;

alter function private.flow_class (uuid, uuid, uuid, text, uuid) OWNER to "postgres";

revoke
execute on function private.flow_class (uuid, uuid, uuid, text, uuid)
from
	public,
	anon,
	authenticated;

create or replace function public.currency_flows (_currency uuid, _months integer default 12) returns table (
	month date,
	minted integer,
	welcomed integer,
	paid_out integer,
	charged integer,
	gifted integer,
	circulating_end integer,
	converted_in integer,
	converted_out integer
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
			private.flow_class (t.from_scholar, t.from_venue, t.to_scholar, t.purpose, t.exchange) as class,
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
			coalesce(sum(v.amount) filter (where v.class = 'gift'), 0)::integer as gifted,
			coalesce(sum(v.amount) filter (where v.class = 'converted_in'), 0)::integer as converted_in,
			coalesce(sum(v.amount) filter (where v.class = 'converted_out'), 0)::integer as converted_out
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
		((select n from now_held) - coalesce(sum(
			m.welcomed + m.paid_out - m.charged + m.converted_in - m.converted_out
		) over (
			order by m.month desc rows between unbounded preceding and 1 preceding
		), 0))::integer,
		m.converted_in,
		m.converted_out
	from monthly m
	order by m.month;
$$;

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
			select coalesce(sum(public._assignment_pay(a.id)), 0)::integer
			from public.assignments a
			join public.submissions s on s.id = a.submission
			where a.venue = v.id
				and a.approved
				and not a.completed
				-- Redundant with `approved` (a declined row is never approved, per
				-- assignments_decline_only_offers_check), but states the intent.
				and a.declined_at is null
				and s.status = 'reviewing'
		),
		(
			select coalesce(sum(t.amount), 0)::integer from public.transactions t
			where t.currency = _currency and t.from_venue = v.id and t.status = 'approved'
				-- Not a reserve replaced in a merger: that left for nobody.
				and t.exchange is null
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
			select private.flow_class (t.from_scholar, t.from_venue, t.to_scholar, t.purpose, t.exchange) as class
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

alter function public.currency_flows (uuid, integer) OWNER to "postgres";

revoke
execute on function public.currency_flows (uuid, integer),
public.currency_reserves (uuid),
public.currency_reciprocity (uuid)
from
	public,
	anon;

grant
execute on function public.currency_flows (uuid, integer),
public.currency_reserves (uuid),
public.currency_reciprocity (uuid) to authenticated,
service_role;

--------------------------------------
-- Reconciliation

create or replace function public.reconcile_ledger (_since timestamptz default null) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_started timestamptz := clock_timestamp();
	_duration integer;
	_unattributed int;
	_unattributed_mints int;
	_replay int;
	_chain int;
	_placeholder int;
	_dangling int;
	_conservation jsonb;
	_conservation_n int := 0;
	_orphans int;
	_orphan_accounts int;
	_result jsonb;
	_ok boolean;
begin
	-- 1. Value that MOVED with no transaction explaining it. The single most
	-- important number here: in a healthy system it is zero, and anything else is
	-- an application bug, a migration that touched tokens directly, or someone with
	-- privileged access moving balances by hand.
	--
	-- A BURN with no transaction counts here too. Tokens are destroyed only by
	-- converting them to another currency or merging currencies (#34, #35), and
	-- both record the burn as a transaction; one that does not is value removed
	-- with no account of it. seed.sql never deletes tokens, so unlike mints this
	-- needs no advisory exemption.
	select count(*) into _unattributed
	from public.token_events
	where op in ('move', 'burn') and txn is null;

	-- Tokens CREATED with no transaction explaining them. In production this is
	-- counterfeiting and should be zero. It is reported rather than failing the
	-- run, because supabase/seed.sql inserts tokens directly — every development
	-- and CI database legitimately has hundreds of these, and a check that is
	-- always red is a check nobody reads.
	select count(*) into _unattributed_mints
	from public.token_events
	where op = 'mint' and txn is null;

	-- 2. Does replaying the log still reproduce the tokens table exactly? If this
	-- drifts, either a write escaped the trigger or the log has been tampered with.
	-- Bounded by _since to the tokens that actually MOVED in the window. Replaying
	-- the whole log means a distinct-on over every event ever recorded, which is
	-- the single most expensive thing this function does; restricting it to
	-- recently-moved tokens asks the question that matters ("did anything that
	-- moved lately end up inconsistent?") at a cost that does not grow with age.
	select count(*) into _replay
	from public.tokens t
	full outer join public.tokens_as_of() a on a.token = t.id
	where (
			_since is null
			or coalesce(t.id, a.token) in (
				select e.token from public.token_events e where e.at >= _since
			)
		)
		and (
			t.id is null
			or a.token is null
			or (t.scholar, t.venue, t.currency) is distinct from (a.scholar, a.venue, a.currency)
		);

	-- 3. Each event's "previous owner" must match the prior event for that token.
	-- A break means a change happened that the trigger did not see — which a plain
	-- state comparison cannot detect, because the end state may still look right.
	-- Bounded the same way. The window function still needs each token's events in
	-- order, so the filter is on the TOKEN having moved in the window rather than
	-- on the individual event -- otherwise the first event inside the window would
	-- lose the predecessor it has to be compared against.
	select count(*) into _chain
	from (
		select
			e.prev_scholar, e.prev_venue,
			lag(e.scholar) over w as prior_scholar,
			lag(e.venue) over w as prior_venue,
			lag(e.seq) over w as prior_seq
		from public.token_events e
		where _since is null
			or e.token in (select e2.token from public.token_events e2 where e2.at >= _since)
		window w as (partition by e.token order by e.seq)
	) s
	where prior_seq is not null
		and (prev_scholar, prev_venue) is distinct from (prior_scholar, prior_venue);

	-- 4. An approved transaction still carrying placeholder UUIDs never had its
	-- tokens assigned — the amount is recorded but the movement is fiction.
	select count(*) into _placeholder
	from public.transactions
	where status = 'approved'
		and (
			'00000000-0000-0000-0000-000000000000'::uuid = any (tokens)
			or cardinality(tokens) = 0
		);

	-- 5. Every token an approved transaction cites must exist, in that currency,
	-- or have been burned in it. A burned token's history is still true: the mint
	-- that created it, every move, and the burn itself all go on citing an id that
	-- is no longer in `tokens`, and the burn event is what says that is deliberate.
	-- A token that is simply gone, with no burn in the log, is the corruption.
	-- Bounded by transaction age. Unnesting every approved transaction's token
	-- array materializes one row per token ever moved, so this is the check whose
	-- cost is literally the platform's lifetime volume.
	select count(*) into _dangling
	from public.transactions x
	cross join lateral unnest(x.tokens) as tok(id)
	left join public.tokens t on t.id = tok.id
	where x.status = 'approved'
		and (_since is null or x.created_at >= _since)
		and tok.id <> '00000000-0000-0000-0000-000000000000'::uuid
		and (
			t.currency <> x.currency
			or (
				t.id is null
				and not exists (
					select 1 from public.token_events b
					where b.token = tok.id and b.op = 'burn' and b.currency = x.currency
				)
			)
		);

	-- 6. Conservation: for each holder and currency, the balance implied by
	-- approved transactions must equal the tokens actually held.
	--
	-- Only meaningful once every movement is attributed. Tokens written directly —
	-- as supabase/seed.sql does, and as any hand-repair would — exist with no
	-- transaction to account for them, so this would report drift that check 1 has
	-- already explained. Skipped rather than reported as a false violation.
	if _unattributed = 0 and _unattributed_mints = 0 then
		select coalesce(jsonb_agg(to_jsonb(v)), '[]'::jsonb), count(*)
		into _conservation, _conservation_n
		from public.conservation_violations() v;
	else
		_conservation := to_jsonb('skipped: unattributed token provenance present'::text);
	end if;

	-- 7. A proposal with no supporters is the signature of proposeVenue crashing
	-- between its two client-side writes — the proposal exists and the record of
	-- who proposed it does not.
	select count(*) into _orphans
	from public.proposals p
	where not exists (select 1 from public.supporters s where s.proposalid = p.id);

	-- 8. An account with no scholar row. A scholar row is created once, by the
	-- on_auth_user_created trigger, and never again — so an account that misses it is
	-- permanently unusable: the session is valid, but the app reads its signed-in
	-- scholar from this table and finds nothing, so the person is rendered as anonymous
	-- with no way to recover. It happened in production, to a real scholar, and nothing
	-- here noticed. ensure_scholar now repairs it on their next load; this is what says
	-- it needed repairing, which matters because the likeliest cause is the trigger
	-- itself going missing — and that trigger lives on auth.users, outside the schema
	-- set the drift guard compares.
	select count(*) into _orphan_accounts
	from auth.users u
	where not exists (select 1 from public.scholars s where s.id = u.id);

	-- `ok` covers only what must hold in EVERY environment. The advisory block
	-- below is real signal in production but expected to be non-zero anywhere
	-- seeded by supabase/seed.sql, and folding it into `ok` would make local and CI
	-- runs permanently red — which is how a monitoring check becomes wallpaper.
	--
	-- orphan_accounts is NOT advisory, and can afford not to be: seed.sql inserts
	-- auth.users rows and only ever UPDATEs public.scholars, so it already depends on
	-- the trigger to create them. A seeded database with no trigger is a broken one,
	-- and going red is the correct response to it.
	_ok := _unattributed = 0
		and _replay = 0
		and _chain = 0
		and _placeholder = 0
		and _dangling = 0
		and _orphan_accounts = 0
		and _conservation_n = 0;

	_result := jsonb_build_object(
		'ok', _ok,
		'invariants', jsonb_build_object(
			'unattributed_moves', _unattributed,
			'replay_mismatches', _replay,
			'chain_breaks', _chain,
			'placeholders_in_approved', _placeholder,
			'dangling_token_refs', _dangling,
			'conservation_violations', _conservation,
			'orphan_accounts', _orphan_accounts
		),
		-- Watch these on production, where both should be zero.
		'advisory', jsonb_build_object(
			'unattributed_mints', _unattributed_mints,
			'orphan_proposals', _orphans
		)
	);

	_duration := (extract(epoch from clock_timestamp() - _started) * 1000)::integer;
	_result := jsonb_set(_result, '{window}', case when _since is null
		then to_jsonb('all history'::text) else to_jsonb(_since) end);
	_result := jsonb_set(_result, '{duration_ms}', to_jsonb(_duration));

	insert into public.reconciliations (ok, result, duration_ms) values (_ok, _result, _duration);

	-- A check nobody is told about is wallpaper. On failure this goes three ways:
	-- the reconciliations table for history, the Postgres log for anyone looking at
	-- the project, and email to the stewards so it reaches a person.
	--
	-- Inserted directly rather than through queue_email: that RPC resolves
	-- recipients from a caller's scholar ids and is built for the authenticated
	-- request path, whereas this runs from pg_cron with no caller at all. The
	-- INSERT is available here because this function is SECURITY DEFINER and owned
	-- by postgres; the revoke that closed the open-relay hole applies to
	-- authenticated and anon.
	--
	-- One row to the shared steward inbox rather than one per steward. The old
	-- per-steward fan-out required a VERIFIED contact address, which meant the
	-- check that reports the ledger is broken could itself reach nobody — the
	-- worst possible thing to be conditional. The alias always resolves.
	if not _ok then
		raise warning 'reconcile_ledger found violations: %', _result;

		insert into public.emails (event, email, scholar, args)
		values (
			'ReconciliationFailed',
			public.steward_inbox(),
			null,
			jsonb_build_array(
				to_char(now() at time zone 'utc', 'YYYY-MM-DD HH24:MI') || ' UTC',
				-- A compact summary rather than raw JSON: the recipient needs to know
				-- which checks failed and how badly, not to parse a payload.
				concat_ws(', ',
					nullif('unattributed moves or burns: ' || _unattributed, 'unattributed moves or burns: 0'),
					nullif('replay mismatches: ' || _replay, 'replay mismatches: 0'),
					nullif('chain breaks: ' || _chain, 'chain breaks: 0'),
					nullif('approved transactions holding placeholders: ' || _placeholder, 'approved transactions holding placeholders: 0'),
					nullif('dangling token references: ' || _dangling, 'dangling token references: 0'),
					nullif('conservation violations: ' || _conservation_n, 'conservation violations: 0'),
					nullif('accounts with no scholar row: ' || _orphan_accounts, 'accounts with no scholar row: 0')
				)
			)
		);
	end if;

	return _result;
end;
$$;

revoke
execute on function public.reconcile_ledger (timestamptz)
from
	public,
	anon,
	authenticated;

grant
execute on function public.reconcile_ledger (timestamptz) to service_role;
