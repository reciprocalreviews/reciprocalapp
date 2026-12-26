--------------------------------------
-- Schema
create type public."transaction_status" as enum('proposed', 'approved', 'declined');

alter type public."transaction_status" OWNER to "postgres";

-- Backs transactions.seq. Declared before the table so the column default can
-- reference it; `owned by` is attached after the table exists.
create sequence if not exists public.transactions_seq_seq;

-- A table of transactions, recording a history of token transfers
create table if not exists public.transactions (
	-- The unique ID of the transaction
	id uuid default gen_random_uuid() not null,
	-- When the transaction was created
	created_at timestamp with time zone default now() not null,
	-- The scholar who created the transaction
	creator uuid not null,
	-- The scholar is giving the tokens
	from_scholar uuid,
	-- The venue giving the tokens
	from_venue uuid,
	-- The scholar who received the tokens,
	to_scholar uuid,
	-- The venue that received the tokens,
	to_venue uuid,
	-- An array of token ids moved in the transaction. If the null UUID, then tokens haven't been determined yet.
	tokens uuid[] not null,
	-- How many tokens moved. Generated, not stored independently, so it cannot
	-- disagree with the array it summarizes -- including across the rewrite from
	-- placeholder UUIDs to real ids on approval, which changes the contents and
	-- never the length.
	--
	-- It exists so the transaction lists can stop selecting `tokens` at all. The
	-- array is one UUID per token moved, so a page of twenty transactions from a
	-- venue that mints in bulk detoasts and ships tens of thousands of UUIDs to
	-- render a column that only ever showed their count.
	amount integer generated always as (cardinality(tokens)) stored not null,
	-- The currency the amount is in
	currency uuid not null,
	-- The purpose of the transaction, containing any information necessary for
	-- approval of the transaction by the from source.
	purpose text not null,
	-- The status of the transaction
	status public.transaction_status not null,
	-- The scholar who declined the transaction (null when status != 'declined').
	decliner uuid,
	-- The reason the decliner gave when declining (null when status != 'declined').
	decline_reason text,
	-- A monotonic ordering column. `created_at` defaults to now(), which is
	-- transaction START time, so every row a single function writes shares a
	-- timestamp exactly — create_submission inserts one charge per author that
	-- way. Without a tiebreaker, paginating with ORDER BY created_at + OFFSET can
	-- return a row twice and skip another. Not client-settable: the INSERT and
	-- UPDATE column allowlists below omit it.
	seq bigint not null default nextval('public.transactions_seq_seq'),
	-- The exchange rate or merger (public.exchanges) this row is one half of, when
	-- tokens were converted to another currency (#34) or a currency was merged into
	-- another (#35). Each is a pair of rows: one with a source and NO destination,
	-- recording the tokens destroyed in the first currency, and one with no source,
	-- recording the tokens created in the second. Null for everything else.
	--
	-- A column rather than a shape to be inferred, because the shapes are already
	-- taken: "no source" is a mint, and the health figures read "scholar to nobody"
	-- as a charge. Not client-settable: the INSERT allowlist below omits it, which is
	-- also what keeps a client from recording a burn that destroyed nothing.
	exchange uuid,
	-- The submission this charged for or paid for work on, when it is about one. It
	-- decides who a payment is hidden from (transaction_hidden below). Written only by
	-- the functions that charge and pay, and not client-settable: the INSERT and UPDATE
	-- allowlists below omit it. Its foreign key is declared in submissions.sql, which
	-- loads after this file.
	submission uuid,
	-- Require that there is either a scholar or venue source but not both
	constraint check_from check ((num_nonnulls (from_scholar, from_venue)<=1)),
	-- Require exactly one destination -- except for the half of a conversion or merger
	-- that destroys tokens, which has a source and nowhere for them to go.
	constraint check_to check (
		num_nonnulls (to_scholar, to_venue)=1
		or (
			exchange is not null
			and num_nonnulls (to_scholar, to_venue)=0
			and num_nonnulls (from_scholar, from_venue)=1
		)
	)
);

alter table public.transactions OWNER to "postgres";

grant all on table public.transactions to "anon";

grant all on table public.transactions to "authenticated";

grant all on table public.transactions to "service_role";

-- A transaction is an immutable record of history. Only its status, the
-- accompanying decline fields, and `tokens` (the null-UUID placeholder until the
-- tokens are assigned on approval) may change after creation. `grant all` above
-- confers a TABLE-level UPDATE that a column-level revoke cannot subtract, so
-- remove the table-level UPDATE and re-grant only the mutable columns.
revoke
update on public.transactions
from
	authenticated;

grant
update (status, tokens, decliner, decline_reason) on public.transactions to authenticated;

-- The same reasoning applies to INSERT: `grant all` confers it on every column,
-- which let a client supply its own `id` or backdate `created_at`. A caller may
-- propose a transaction, but may not choose its identity or its place in history.
revoke insert on public.transactions
from
	authenticated;

grant insert (
	creator,
	from_scholar,
	from_venue,
	to_scholar,
	to_venue,
	tokens,
	currency,
	purpose,
	status
) on public.transactions to authenticated;

-- Make a decided transaction actually immutable, and make its amount unforgeable.
--
-- The column grants already lock the identity columns: `creator`, `created_at`,
-- `from_*`, `to_*`, `currency`, `purpose`, `seq` and `id` cannot be written by a
-- client at all. What they cannot express is a rule that depends on the row's
-- CURRENT state, and two such rules matter here.
--
-- 1. TERMINALITY. `status`, `tokens`, `decliner` and `decline_reason` are
--    writable because a proposed transaction has to become approved or declined.
--    Nothing stopped that happening twice. An approved transfer — tokens already
--    moved, recorded in token_events — could be flipped to `declined` afterwards,
--    leaving the ledger saying value moved and the transaction saying it was
--    refused. It also made approve-vs-decline a race with two winners: the app's
--    decline path reads the row, then updates on `id` alone, so an approval
--    landing in between is simply overwritten.
--
-- 2. AMOUNT PRESERVATION. `transactions` has no amount column; the amount IS
--    cardinality(tokens). Since `tokens` is writable, the amount was writable —
--    a proposed row carrying N placeholder UUIDs could be approved with a
--    different number of real ones, and the transaction would then describe a
--    transfer that never happened at that size. Every legitimate path already
--    preserves cardinality: approve_transaction sizes its work from
--    cardinality(_txn.tokens), and create_submission and transfer_tokens fill
--    exactly as many ids as they reserved. This makes that a rule rather than a
--    habit.
--
-- A trigger rather than a policy or a grant, because both of those decide by WHO
-- is asking; this decides by what the row already is, and must apply equally to
-- the SECURITY DEFINER RPCs and to anyone at a psql prompt.
--
-- A restore is unaffected: data loads with session_replication_role = replica,
-- which suppresses user triggers, so historical rows arrive without being judged
-- against rules they predate. That is the same mechanism the append-only logs
-- rely on (see RECOVERY.md § Restoring, step 5).
create or replace function public.transactions_immutable () returns trigger language plpgsql
set
	search_path='' as $$
begin
	-- Once decided, a transaction is a record of something that happened.
	if old.status <> 'proposed' then
		if (new.status, new.tokens, new.decliner, new.decline_reason)
			is distinct from
			(old.status, old.tokens, old.decliner, old.decline_reason) then
			raise exception 'This transaction was already % and cannot be changed', old.status
				using errcode = 'RR005';
		end if;
	end if;

	-- The token count is the amount. It may be filled in, never resized. The one
	-- exception is a transaction still awaiting approval when its currency is merged
	-- into another (#35): _finish_merger re-prices it at the merger's ratio, and sets
	-- app.merger for the length of that statement. A client cannot set a GUC.
	if cardinality(new.tokens) is distinct from cardinality(old.tokens)
		and not (
			old.status = 'proposed' and new.status = 'proposed'
			and coalesce(current_setting('app.merger', true), '') = 'on'
		) then
		raise exception 'A transaction cannot change how many tokens it moves (% to %)',
			cardinality(old.tokens), cardinality(new.tokens)
			using errcode = 'RR005';
	end if;

	return new;
end;
$$;

alter function public.transactions_immutable () OWNER to "postgres";

create or replace trigger transactions_immutable_check
before update on public.transactions for each row
execute function public.transactions_immutable ();

-- Whether a payment is hidden from the caller: it paid for work on a submission the
-- caller is recused from -- one they wrote, or declared a conflict with -- and went to
-- someone who is not one of its authors. A payment names its recipient, so to a minter
-- or venue admin who wrote the submission it names their reviewer. The charge its authors
-- paid and any refund to them stay visible: those are the caller's own business.
--
-- Only the minter and venue-admin branches of the SELECT policy ask this. The creator,
-- giver and receiver branches are the transaction's own parties.
--
-- plpgsql rather than sql so the body is not resolved at creation: public.submissions and
-- public.is_recused are declared after this file.
create or replace function public.transaction_hidden (_submission uuid, _to_scholar uuid) returns boolean language plpgsql security definer STABLE
set
	search_path to '' as $$
begin
	return _submission is not null
		and _to_scholar is not null
		and public.is_recused(_submission)
		and not exists (
			select 1 from public.submissions s
			where s.id = _submission and _to_scholar = any (s.authors)
		);
end;
$$;

alter function public.transaction_hidden (uuid, uuid) OWNER to "postgres";

revoke
execute on function public.transaction_hidden (uuid, uuid)
from
	public,
	anon;

grant
execute on function public.transaction_hidden (uuid, uuid) to authenticated;

-- History is never deleted. See the DELETE policy below.
revoke delete on public.transactions
from
	authenticated,
	anon;

-- anon is never a writer here. No policy admits it, so RLS already denies these,
-- but holding the privilege means a future policy written `to public` would
-- silently open a write path for unauthenticated callers.
revoke insert,
update on public.transactions
from
	anon;

alter sequence public.transactions_seq_seq owned by public.transactions.seq;

-- A column DEFAULT calling nextval() needs USAGE on the sequence for the
-- INSERTing role, or every client-side insert fails with "permission denied for
-- sequence". anon is omitted: its INSERT was revoked above.
grant usage on sequence public.transactions_seq_seq to authenticated,
service_role;

alter table only public.transactions
add constraint transactions_pkey primary key (id);

alter table only public.transactions
add constraint transactions_seq_key unique (seq);

--------------------------------------
-- Indexes
-- Chosen from the predicates the application and the remind edge function
-- actually issue. Before these, every transaction list was a sequential scan
-- plus a sort.
--
-- currency + status + created_at covers getCurrencyTransactions' filter AND its
-- whole sort, so an ordered Index Scan can satisfy the ORDER BY with no Sort
-- node; seq makes the pagination stable. Status is in the list because the query
-- sorts proposed transactions to the front whatever their date — see the comment
-- on the three list methods in SupabaseCRUD. On a near-empty table the planner
-- still prefers a bitmap scan plus a sort, which is correct at that size — check
-- the ordered path with `set enable_bitmapscan = off` before concluding the index
-- is unused.
create index transactions_currency_status_created_index on public.transactions using btree (currency, status, created_at desc, seq desc);

-- The scholar and venue lists filter `from_x = $1 OR to_x = $1`, satisfied as a
-- BitmapOr over these, and then sort — a bitmap scan destroys index order, so
-- they cannot be covered the way the currency list is without duplicating a
-- composite across all four from/to columns. Partial because the from/to columns
-- are mutually exclusive by CHECK, so roughly half the table is null in each.
create index transactions_from_scholar_index on public.transactions using btree (from_scholar)
where
	from_scholar is not null;

create index transactions_to_scholar_index on public.transactions using btree (to_scholar)
where
	to_scholar is not null;

create index transactions_from_venue_index on public.transactions using btree (from_venue)
where
	from_venue is not null;

create index transactions_to_venue_index on public.transactions using btree (to_venue)
where
	to_venue is not null;

alter table only public.transactions
add constraint transactions_creator_fkey foreign KEY (creator) references public.scholars (id);

alter table only public.transactions
add constraint transactions_currency_fkey foreign KEY (currency) references public.currencies (id);

alter table only public.transactions
add constraint transactions_exchange_fkey foreign KEY (exchange) references public.exchanges (id);

-- "How much has been converted at this rate lately", and both halves of one conversion.
-- Partial: almost every transaction is an ordinary payment with no exchange.
create index transactions_exchange_index on public.transactions using btree (exchange, created_at desc)
where
	exchange is not null;

alter table only public.transactions
add constraint transactions_from_scholar_fkey foreign KEY (from_scholar) references public.scholars (id);

alter table only public.transactions
add constraint transactions_from_venue_fkey foreign KEY (from_venue) references public.venues (id);

alter table only public.transactions
add constraint transactions_to_scholar_fkey foreign KEY (to_scholar) references public.scholars (id);

alter table only public.transactions
add constraint transactions_to_venue_fkey foreign KEY (to_venue) references public.venues (id);

alter table only public.transactions
add constraint transactions_decliner_fkey foreign KEY (decliner) references public.scholars (id);

--------------------------------------
-- Security
alter table public.transactions ENABLE row LEVEL SECURITY;

create policy "transactions are only visible to minters and those involved" on public.transactions for
select
	to authenticated using (
		(
			-- The transaction's creator
			(
				(
					select
						auth.uid () as uid
				)=creator
			)
			-- Scholars giving can see their transactions
			or (
				(
					select
						auth.uid () as uid
				)=from_scholar
			)
			-- Scholars receiving can see their transactions
			or (
				(
					select
						auth.uid () as uid
				)=to_scholar
			)
			-- Minters can see all transactions, except a payment for work on a
			-- submission they are recused from
			or (
				(
					select
						auth.uid () as uid
				)=any (
					(
						select
							currencies.minters
						from
							currencies
						where
							(currencies.id=transactions.currency)
					)::uuid[]
				)
				and not public.transaction_hidden (submission, to_scholar)
			)
			-- Giving venue admins can see the venue's transactions given, with the
			-- same exception
			or (
				(from_venue is not null)
				and not public.transaction_hidden (submission, to_scholar)
				and (
					(
						select
							auth.uid () as uid
					)=any (
						(
							select
								venues.admins
							from
								venues
							where
								(venues.id=transactions.from_venue)
						)::uuid[]
					)
				)
			)
			-- Receiving venues can see the venue's transactions received
			or (
				(to_venue is not null)
				and (
					(
						select
							auth.uid () as uid
					)=any (
						(
							select
								venues.admins
							from
								public.venues
							where
								(venues.id=transactions.to_venue)
						)::uuid[]
					)
				)
			)
		)
	);

create policy "only owners can transfer their tokens if approved" on public.transactions for INSERT to authenticated
with
	check (
		(
			-- Transactions can be proposed by anyone.
			(status='proposed'::transaction_status)
			or (
				(status='approved'::transaction_status)
				and (
					-- No-self-enrichment (DESIGN.md L388). Spending one's own
					-- balance is not enrichment — no recipient restriction.
					(
						(from_scholar is not null)
						and (
							(
								select
									auth.uid () as uid
							)=from_scholar
						)
					)
					-- Moving someone else's tokens (venue reserve or mint):
					-- the approver must not be the recipient or a venue they
					-- admin, since that would be self-enrichment.
					or (
						(
							(
								(from_venue is not null)
								and (
									(
										select
											auth.uid () as uid
									)=any (
										(
											select
												venues.admins
											from
												venues
											where
												(venues.id=transactions.from_venue)
										)::uuid[]
									)
								)
							)
							or (
								from_scholar is null
								and from_venue is null
							)
						)
						and (
							to_scholar is null
							or (
								select
									auth.uid () as uid
							)<>to_scholar
						)
						and (
							to_venue is null
							or not (
								(
									select
										auth.uid () as uid
								)=any (
									(
										select
											venues.admins
										from
											public.venues
										where
											(venues.id=transactions.to_venue)
									)::uuid[]
								)
							)
						)
					)
				)
			)
		)
	);

create policy "only the giver and minters can update transactions" on public.transactions
for update
	to authenticated using (
		(
			-- Givers can update their transactions
			(
				(
					select
						auth.uid () as uid
				)=from_scholar
			)
			-- Minters can update transactions
			or (
				(
					select
						auth.uid () as uid
				)=any (
					(
						select
							currencies.minters
						from
							public.currencies
						where
							(currencies.id=transactions.currency)
					)::uuid[]
				)
			)
			-- Giving venue admins can update the venue's transactions given
			or (
				(from_venue is not null)
				and (
					(
						select
							auth.uid () as uid
					)=any (
						(
							select
								venues.admins
							from
								public.venues
							where
								(venues.id=transactions.from_venue)
						)::uuid[]
					)
				)
			)
		)
	)
with
	check (
		-- Post-update: the updater must still be a giver, minter, or from-venue admin.
		-- Mirrors the using clause so adding `with check` does not widen post-update behavior
		-- (Postgres would otherwise stop reusing using as the post-update check).
		(
			(
				(
					select
						auth.uid () as uid
				)=from_scholar
			)
			or (
				(
					select
						auth.uid () as uid
				)=any (
					(
						select
							currencies.minters
						from
							public.currencies
						where
							(currencies.id=transactions.currency)
					)::uuid[]
				)
			)
			or (
				(from_venue is not null)
				and (
					(
						select
							auth.uid () as uid
					)=any (
						(
							select
								venues.admins
							from
								public.venues
							where
								(venues.id=transactions.from_venue)
						)::uuid[]
					)
				)
			)
		)
		-- No-self-enrichment (DESIGN.md L388). On approval: spending one's
		-- own balance (from_scholar = auth.uid()) imposes no recipient
		-- restriction; otherwise the approver must not be the recipient or
		-- a venue they admin (which would enrich them from someone else's
		-- tokens). Other status transitions (e.g. flipping to `declined`)
		-- are not restricted by this check.
		and (
			status<>'approved'::transaction_status
			or (
				(from_scholar is not null)
				and (
					(
						select
							auth.uid () as uid
					)=from_scholar
				)
			)
			or (
				(
					to_scholar is null
					or (
						select
							auth.uid () as uid
					)<>to_scholar
				)
				and (
					to_venue is null
					or not (
						(
							select
								auth.uid () as uid
						)=any (
							(
								select
									venues.admins
								from
									public.venues
								where
									(venues.id=transactions.to_venue)
							)::uuid[]
						)
					)
				)
			)
		)
	);

-- A transaction is the durable record that value moved. Nobody deletes one --
-- not the giver, not a venue admin, not a currency minter. This policy's USING
-- clause previously matched the currency's minters, which meant its name said
-- one thing and its body did the opposite: a minter could permanently erase
-- approved transfer history while the tokens those rows described stayed put,
-- leaving the tokens with no explanation of how they got where they are.
create policy "transactions cannot be deleted" on public.transactions for DELETE to authenticated using (false);

--------------------------------------
-- RPCs (defined in migration 20260608000000_atomic_crud.sql)
-- transfer_tokens: move _amount tokens of _currency from one entity to another
-- and finalize an existing proposed transaction or record a new approved one,
-- atomically. SECURITY DEFINER, re-implementing the tokens UPDATE policy (owner
-- scholar, or venue admin / priority-0) and the transactions no-self-enrichment
-- rule. Entity ids are pre-resolved; kinds are 'venueid' or 'scholarid'.
create or replace function public.transfer_tokens (
	_currency uuid,
	_from uuid,
	_from_kind text,
	_to uuid,
	_to_kind text,
	_amount integer,
	_purpose text,
	_transaction uuid
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_from_scholar uuid;
	_from_venue uuid;
	_to_scholar uuid;
	_to_venue uuid;
	_token_ids uuid[];
	_txn_id uuid;
begin
	-- Identify and require an authenticated caller.
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	-- A transfer must move a positive number of tokens.
	if _amount is null or _amount <= 0 then
		raise exception 'Transfer amount must be positive';
	end if;

	-- Sort the pre-resolved from/to ids into the scholar vs venue slots.
	if _from_kind = 'venueid' then _from_venue := _from; else _from_scholar := _from; end if;
	if _to_kind = 'venueid' then _to_venue := _to; else _to_scholar := _to; end if;

	-- Authorize the move and forbid self-enrichment.
	if _from_scholar is not null then
		-- Spending one's own balance: only the owner may, and there is no
		-- restriction on who receives it.
		if _caller <> _from_scholar then
			raise exception 'You can only transfer your own tokens';
		end if;
	else
		-- Moving a venue's tokens: only its admins or a priority-0 role holder may.
		if not (public.isAdmin(_from_venue) or public.isPriorityZero(_from_venue)) then
			raise exception 'You are not authorized to transfer this venue''s tokens';
		end if;
		-- And the mover must not be the recipient (or an admin of a recipient
		-- venue) — that would be paying themselves from the reserve.
		if _to_scholar is not null and _to_scholar = _caller then
			raise exception 'You cannot transfer tokens to yourself';
		end if;
		if _to_venue is not null and public.isAdmin(_to_venue) then
			raise exception 'You cannot transfer tokens to a venue you administer';
		end if;
	end if;

	-- Attribute the movement to its transaction. coalesce because finalizing a
	-- proposed transfer reuses that transaction's id, while a fresh transfer needs
	-- one generated up front: the tokens move before its row is written. Set
	-- before the move, not after, because the token_events trigger reads app.txn
	-- at the moment of each write.
	_txn_id := coalesce(_transaction, gen_random_uuid());
	perform set_config('app.txn', _txn_id::text, true);

	-- Take exactly _amount of the source's tokens under lock and reassign them to
	-- the destination. RR003 lets the app show the specific "insufficient tokens"
	-- message (see SupabaseCRUD.rpcErrorKey).
	_token_ids := public._move_tokens(
		_currency, _from_scholar, _from_venue, _to_scholar, _to_venue,
		_amount, 'Insufficient tokens to transfer'
	);

	if _transaction is not null then
		-- Finalizing a previously proposed transfer: flip it to approved and
		-- record which tokens actually moved.
		update public.transactions set status = 'approved', tokens = _token_ids where id = _transaction;
		_txn_id := _transaction;
	else
		-- A fresh transfer (e.g. a gift): record a new approved transaction.
		insert into public.transactions (
			id, creator, from_scholar, from_venue, to_scholar, to_venue,
			tokens, currency, purpose, status
		) values (
			_txn_id, _caller, _from_scholar, _from_venue, _to_scholar, _to_venue,
			_token_ids, _currency, _purpose, 'approved'
		);
	end if;

	perform set_config('app.txn', '', true);

	-- Return the transaction id and the tokens that moved.
	return jsonb_build_object('transaction_id', _txn_id, 'token_ids', to_jsonb(_token_ids));
end;
$function$;

revoke
execute on function public.transfer_tokens (uuid, uuid, text, uuid, text, integer, text, uuid)
from
	public;

grant
execute on function public.transfer_tokens (uuid, uuid, text, uuid, text, integer, text, uuid) to authenticated;

-- approve_transaction: approve a proposed transaction, minting and/or moving
-- tokens and flipping status to 'approved', atomically. SECURITY DEFINER,
-- re-implementing the transactions UPDATE policy (giver scholar, venue admin, or
-- minter), the no-self-enrichment rule (which exempts pure mints, see below), and
-- the tokens INSERT policy (minting requires a minter). Three branches: pure mint;
-- scholar transfer; venue transfer (minting placeholder tokens first when the
-- reserve lacks them).
--
-- Its mints are deliberately not held to mint_tokens' 20-token cap (RR029): a
-- shortfall or bulk-import mint is sized by work already owed, and refusing it would
-- leave reviewers unpaid.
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
	public;

grant
execute on function public.approve_transaction (uuid) to authenticated;

--------------------------------------
-- Repairing the mints that were never recorded
--
-- Before 20260902000000, the two shortfall-mint paths created tokens in a venue's
-- reserve and recorded only the transfer that carried them out, so those venues
-- hold tokens their own history does not account for. This writes the missing
-- credit, and nothing else.
--
-- The evidence is in token_events and is unambiguous: a mint event whose txn is a
-- TRANSFER rather than a mint is exactly a shortfall mint. mint_tokens and
-- approve_transaction's Branch A both point their mint events at a transaction
-- with no source at all, so there are no false positives.
--
-- A function rather than a bare `do` block in the migration, because a restore
-- from a backup predating the repair brings the drift back and will NOT re-run the
-- migration -- RECOVERY.md can then simply call this, with no second copy of the
-- SQL to drift out of step. Underscore-prefixed, so definer_grants.sql's
-- owner-only assertion already covers it.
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

alter function public._backfill_shortfall_mints () OWNER to "postgres";

revoke
execute on function public._backfill_shortfall_mints ()
from
	public,
	anon,
	authenticated;

alter publication supabase_realtime
add table transactions;
