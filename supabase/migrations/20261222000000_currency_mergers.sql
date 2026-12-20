-- Currency mergers (#35).
--
-- A merger retires one currency into another at a ratio every minter of both agreed to.
-- This adds the proposal (propose_merger), the batched replacement of tokens
-- (_merge_step, continued by the continue-mergers cron job), the single closing step
-- (_finish_merger) that moves venues and converts their prices, and what has to know a
-- currency may have been merged since: refunds, venue approval, and the rule that an
-- open transaction's amount cannot change.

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

create or replace function public.refund_submissions (
	_venue uuid,
	_submissions uuid[],
	_purpose_template text
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := public._authorize_bulk_submissions(_venue);
	_id uuid;
	_s public.submissions;
	_t public.transactions;
	_verdict text;
	_rows jsonb := '[]'::jsonb;
	_short boolean;
	_path text;
	_purpose text;
	_txn_id uuid;
	_token_ids uuid[];
	_refunded jsonb;
	_currency uuid;
	_amount integer;
begin
	if _submissions is null or cardinality(_submissions) = 0 then
		raise exception 'No submissions provided';
	end if;

	select coalesce(v.slug, v.id::text) into _path from public.venues v where v.id = _venue;

	for _id in select distinct x from unnest(_submissions) as x
	loop
		select * into _s from public.submissions where id = _id and venue = _venue for update;
		if not found then
			_verdict := 'missing';
		elsif _caller = any(_s.authors) or public.isConflicted(_s.id) then
			_verdict := 'recused';
		elsif exists (
			select 1 from public.assignments a where a.submission = _id and a.completed
		) then
			_verdict := 'paid';
		else
			-- Can the reserve return every approved charge? Each in its charge's currency, or
			-- in the one that replaced it if that was merged since (#35), at the merger's ratio.
			select exists (
				select 1
				from (
					select public._live_currency(t.currency) as currency,
						sum(public._live_amount(t.currency, t.amount)) as owed
					from public.transactions t
					where t.id = any(_s.transactions) and t.status = 'approved' and t.to_venue = _venue
						and t.from_scholar = any(_s.authors)
					group by 1
				) o
				where o.owed > (
					select count(*) from public.tokens k where k.venue = _venue and k.currency = o.currency
				)
			) into _short;

			if _short then
				_verdict := 'short';
			else
				_purpose := replace(
					replace(_purpose_template, '{title}', coalesce(nullif(btrim(_s.title), ''), _s.externalid)),
					'{id}', _s.externalid
				);
				-- Each submission settles in a subtransaction of its own. The check above counts
				-- the reserve's tokens, but _move_tokens skips tokens another payment has locked,
				-- so it can still come up short (RR003); then only this submission is undone and
				-- marked short, and the rest of the batch carries on.
				begin
					-- Who to tell, and how much each got back.
					_refunded := '{}'::jsonb;

					for _t in
						select * from public.transactions t
						-- Only an author's own payment to this venue is returned.
						where t.id = any(_s.transactions) and t.status <> 'declined' and t.from_scholar = any(_s.authors)
						order by t.created_at
					loop
						if _t.status = 'approved' and _t.to_venue = _venue and _t.amount > 0 then
							_txn_id := gen_random_uuid();
							perform set_config('app.txn', _txn_id::text, true);
							_currency := public._live_currency(_t.currency);
							_amount := public._live_amount(_t.currency, _t.amount);
							_token_ids := public._move_tokens(
								_currency, null, _venue, _t.from_scholar, null,
								_amount, 'The venue''s reserve cannot cover this refund'
							);
							insert into public.transactions (
								id, creator, from_scholar, from_venue, to_scholar, to_venue,
								tokens, currency, purpose, status
							) values (
								_txn_id, _caller, null, _venue, _t.from_scholar, null,
								_token_ids, _currency, _purpose, 'approved'
							);
							perform set_config('app.txn', '', true);
							_refunded := jsonb_set(
								_refunded, array[_t.from_scholar::text],
								to_jsonb(coalesce((_refunded ->> _t.from_scholar::text)::integer, 0) + _amount)
							);
						elsif _t.status = 'proposed' then
							update public.transactions
							set status = 'declined', decliner = _caller,
								decline_reason = 'The submission was withdrawn and its payments returned.'
							where id = _t.id;
							_refunded := jsonb_set(
								_refunded, array[_t.from_scholar::text],
								to_jsonb(coalesce((_refunded ->> _t.from_scholar::text)::integer, 0))
							);
						end if;
					end loop;

					-- Money moved, or a charge they were asked to approve vanished: always told.
					insert into public.emails (event, scholar, sender, venue, email, args)
					select
						'SubmissionRefunded',
						sc.id,
						null,
						_venue,
						sc.email,
						jsonb_build_array(
							coalesce(nullif(btrim(_s.title), ''), 'a submission'),
							_s.externalid,
							r.value,
							_path
						)
					from jsonb_each_text(_refunded) r
					join public.scholars sc on sc.id = r.key::uuid
					where sc.email is not null;

					delete from public.conflicts where submissionid = _id;
					delete from public.submissions where id = _id;
					_verdict := 'refunded';
				exception when sqlstate 'RR003' then
					perform set_config('app.txn', '', true);
					_verdict := 'short';
				end;
			end if;
		end if;

		_rows := _rows || jsonb_build_object(
			'submission', _id,
			'externalid', case when _verdict <> 'missing' then _s.externalid end,
			'verdict', _verdict
		);
	end loop;

	return jsonb_build_object('rows', _rows);
end;
$$;

alter function public.refund_submissions (uuid, uuid[], text) OWNER to "postgres";

revoke
execute on function public.refund_submissions (uuid, uuid[], text)
from
	public,
	anon;

grant
execute on function public.refund_submissions (uuid, uuid[], text) to authenticated;

create or replace function public.approve_venue_proposal (_proposal_id uuid) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_proposal public.proposals;
	_editor_ids uuid[];
	_minter_ids uuid[];
	_currency uuid;
	_venue uuid;
	_role uuid;
	_submission_type uuid;
	_editor uuid;
	_supporter_ids uuid[];
begin
	-- Only an authenticated steward may approve a proposal.
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if not public.isSteward() then
		raise exception 'Only stewards can approve venue proposals';
	end if;

	-- Load the proposal being approved.
	select * into _proposal from public.proposals where id = _proposal_id;
	if not found then
		raise exception 'Proposal not found';
	end if;

	-- Resolve the proposed editor emails to scholar ids, taking whoever has an account
	-- rather than demanding all of them. An editor who has not signed up yet was emailed an
	-- invitation when the proposal was filed and can be added later; requiring them up front
	-- would mean that invitation could only ever reach people who did not need it. At least
	-- one is a hard floor: venues_admins_check forbids a venue with no admins.
	select array_agg(id) into _editor_ids from public.scholars where email = any(_proposal.editors);
	if _editor_ids is null then
		raise exception 'No proposed editors have accounts' using errcode = 'RR014';
	end if;

	-- Determine the venue's currency, creating one if the proposal didn't name
	-- an existing currency to share.
	-- A proposal that named a currency since merged into another gets the living one.
	_currency := public._live_currency(_proposal.currency);
	if _currency is not null then
		perform public._require_live_currency(_currency);
	end if;
	if _currency is null then
		if _proposal.payment_free then
			-- A payment-free venue still needs a (hidden) currency, but no minters
			-- were proposed, so the approving steward holds it.
			_minter_ids := array[_caller];
		else
			-- Whoever has an account mints; if nobody does, the approving steward holds the
			-- currency until the venue names someone. currencies_minters_check requires at
			-- least one, and a community adopting the platform often has not found an
			-- independent minter yet — refusing the venue until it has is the barrier this
			-- replaces. The steward may also be one of the editors above, and so an admin of
			-- this venue: that overlap is permitted, for as long as the venue needs it. The
			-- venue page discloses it to everyone who is neither an admin nor a minter,
			-- which is the safeguard that replaced forbidding it.
			select array_agg(id) into _minter_ids from public.scholars where email = any(_proposal.minters);
			if _minter_ids is null then
				_minter_ids := array[_caller];
			end if;
		end if;
		insert into public.currencies (name, minters)
		values (_proposal.title || ' currency', _minter_ids)
		returning id into _currency;
	end if;

	-- Create the venue with the editors as admins. Paying venues start with a
	-- welcome amount of 10; payment-free venues grant nothing.
	insert into public.venues (title, url, admins, welcome_amount, currency, payment_free)
	values (
		_proposal.title, _proposal.url, _editor_ids,
		case when _proposal.payment_free then 0 else 10 end,
		_currency, _proposal.payment_free
	) returning id into _venue;

	-- Link the proposal to the venue it produced.
	update public.proposals set venue = _venue where id = _proposal_id;

	-- Create the default Editor role for the venue.
	insert into public.roles (venueid, invited, name, description)
	values (
		_venue, true, 'Editor',
		'Triages submissions, assigns meta-reviewers, and makes final decisions on submissions.'
	) returning id into _role;

	-- Enroll every editor as an accepted volunteer in that role.
	foreach _editor in array _editor_ids loop
		insert into public.volunteers (scholarid, roleid, active, accepted, expertise, papers)
		values (_editor, _role, true, 'accepted', '', null);
	end loop;

	-- Create the default submission type (zero cost for payment-free venues). 20 is the
	-- worked example the setup page's token planner suggests (#57): with a token worth about
	-- an hour, an editor's 1, an associate editor's 4 and three reviews at 5.
	insert into public.submission_types (venue, name, description, revision_of, submission_cost)
	values (
		_venue, 'Research Article', 'The default submission type for this venue.', null,
		case when _proposal.payment_free then 0 else 20 end
	) returning id into _submission_type;

	-- Paying venues compensate the Editor role for the default submission type.
	if not _proposal.payment_free then
		insert into public.compensation (submission_type, role, amount, rationale)
		values (
			_submission_type, _role, 1,
			'It takes some time to triage a new submission and make a decision.'
		);
	end if;

	-- Gather the proposal's supporters so the application layer can email them
	-- (alongside the editors) that the venue was approved.
	select array_agg(scholarid) into _supporter_ids from public.supporters where proposalid = _proposal_id;

	-- Return the new venue plus the ids the caller needs for notifications.
	return jsonb_build_object(
		'venue_id', _venue,
		'editor_ids', to_jsonb(_editor_ids),
		'supporter_ids', to_jsonb(coalesce(_supporter_ids, array[]::uuid[])),
		'title', _proposal.title
	);
end;
$function$;

alter function public.approve_venue_proposal (uuid) OWNER to "postgres";

revoke
execute on function public.approve_venue_proposal (uuid)
from
	public,
	anon;

grant
execute on function public.approve_venue_proposal (uuid) to authenticated;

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

alter function public._propose_exchange (public.exchange_kind, uuid, uuid, integer, integer, text) OWNER to "postgres";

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

-- Replacing a function re-opens EXECUTE under Supabase's default privileges, so every
-- revoke travels with its function.
revoke
execute on function public._notify_exchange (uuid, text, uuid, text),
public._settle_exchange (uuid, uuid),
public.queue_exchange_reminders ()
from
	public,
	anon,
	authenticated;

grant
execute on function public.queue_exchange_reminders () to service_role;

revoke
execute on function public.propose_exchange (uuid, uuid, integer, integer, text)
from
	public,
	anon;

grant
execute on function public.propose_exchange (uuid, uuid, integer, integer, text) to authenticated,
service_role;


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
public._propose_exchange (public.exchange_kind, uuid, uuid, integer, integer, text),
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


--------------------------------------
-- Every minute. With no merger under way this reads one small index and returns, so it
-- costs nothing to leave running; a merger of a large currency finishes in minutes.
select
	cron.schedule ('continue-mergers', '* * * * *', $$select public.continue_mergers()$$);
