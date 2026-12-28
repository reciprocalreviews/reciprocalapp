-- Rejecting a paper without review, with a refund that leaves its editor's pay (#59, #295).

-- What authors get back when a paper is rejected without review (#295): what they paid, less what
-- its editor is paid for checking it; all of it; or nothing.
create type public.desk_reject_refund as enum('partial', 'full', 'none');

alter type public.desk_reject_refund OWNER to "postgres";

alter table public.venues
add column desk_reject_refund public.desk_reject_refund default 'partial' not null;

grant
update (desk_reject_refund) on table public.venues to authenticated;

-- Replaced by one that can keep part of what was paid.
drop function public._refund_authors (uuid, uuid, text, text, boolean);

-- _refund_authors: give a submission's authors back what they paid for it, less `_keep` tokens the
-- venue keeps (_kept_shares), each approved charge as a transaction of its own, and decline each
-- charge still awaiting approval. Returns what each author charged gets back, by scholar. Raises
-- RR003 when the reserve cannot cover it.
--
-- Without _pay the refunds are only proposed, for an admin of the venue to approve once its
-- reserve can cover them. They list the tokens that were paid, though approving one moves
-- whichever tokens the reserve has: placeholders would ask for new ones to be minted.
--
-- The caller has authorized this and holds the submission's lock.
create or replace function public._refund_authors (
	_submission uuid,
	_by uuid,
	_purpose text,
	_reason text,
	_pay boolean,
	_keep integer
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_s public.submissions;
	_t public.transactions;
	_txn_id uuid;
	_token_ids uuid[];
	_currency uuid;
	_amount integer;
	_kept jsonb;
	_refunded jsonb := '{}'::jsonb;
begin
	select * into _s from public.submissions where id = _submission;
	select coalesce(jsonb_object_agg(k.transaction, k.kept), '{}'::jsonb) into _kept
	from public._kept_shares(_submission, _keep) k;
	for _t in
		select * from public.transactions t
		-- Only an author's own payment to this venue is returned.
		where t.id = any(_s.transactions) and t.status <> 'declined' and t.from_scholar = any(_s.authors)
		order by t.created_at
		for update
	loop
		_amount := 0;
		if _t.status = 'approved' and _t.to_venue = _s.venue and _t.amount > 0 then
			-- In the charge's currency, or in the one that replaced it if that was merged since
			-- (#35), at the merger's ratio.
			_currency := public._live_currency(_t.currency);
			_amount := public._live_amount(_t.currency, _t.amount) - (_kept ->> _t.id::text)::integer;
			if _amount > 0 then
				_txn_id := gen_random_uuid();
				if _pay then
					perform set_config('app.txn', _txn_id::text, true);
					_token_ids := public._move_tokens(
						_currency, null, _s.venue, _t.from_scholar, null,
						_amount, 'The venue''s reserve cannot cover this refund'
					);
				else
					_token_ids := array_fill(_t.tokens[1], array[_amount]);
				end if;
				insert into public.transactions (
					id, creator, from_scholar, from_venue, to_scholar, to_venue,
					tokens, currency, purpose, status, submission
				) values (
					_txn_id, _by, null, _s.venue, _t.from_scholar, null, _token_ids, _currency, _purpose,
					case when _pay then 'approved'::public.transaction_status else 'proposed' end, _submission
				);
				perform set_config('app.txn', '', true);
			end if;
		elsif _t.status = 'proposed' then
			update public.transactions
			set status = 'declined', decliner = _by, decline_reason = _reason
			where id = _t.id;
		else
			continue;
		end if;
		_refunded := jsonb_set(
			_refunded, array[_t.from_scholar::text],
			to_jsonb(coalesce((_refunded ->> _t.from_scholar::text)::integer, 0) + _amount)
		);
	end loop;
	return _refunded;
end;
$$;

alter function public._refund_authors (uuid, uuid, text, text, boolean, integer) OWNER to "postgres";

revoke
execute on function public._refund_authors (uuid, uuid, text, text, boolean, integer)
from
	public,
	anon,
	authenticated,
	service_role;

-- refund_submissions: take submissions out of RR and give their authors back what they paid.
--
-- For submissions that should never have been here -- a special issue that settled on not
-- charging after some authors had paid, say. delete_submissions refuses anything charged, and
-- an editor sending tokens back by hand from the Transactions page left the submission still
-- charged and the transfer tied to nothing. Here each approved charge is returned from the
-- venue's reserve to its author as a transaction of its own, each charge still awaiting
-- approval is declined, every author charged is told, and the submission is deleted as
-- delete_submissions deletes it.
--
-- Own verdicts:
--   paid      someone has been paid for work on it; those tokens have left the reserve
--   withdrawn its authors withdrew it, which settled its payments
--   rejected  an editor rejected it, which settled them too
--   short     the reserve cannot cover its refunds, so nothing about it changed
--   refunded  returned and gone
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
	_verdict text;
	_rows jsonb := '[]'::jsonb;
	_path text;
	_purpose text;
	_refunded jsonb;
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
		elsif _s.stage = 'rejected' then
			-- reject_submission has already returned its payments, or settled that they stay.
			_verdict := 'rejected';
		elsif exists (
			select 1 from public.assignments a where a.submission = _id and a.completed
		) then
			_verdict := 'paid';
		elsif _s.stage = 'withdrawn' then
			-- Likewise withdraw_submission.
			_verdict := 'withdrawn';
		else
			_purpose := replace(
				replace(_purpose_template, '{title}', coalesce(nullif(btrim(_s.title), ''), _s.externalid)),
				'{id}', _s.externalid
			);
			-- Each submission settles in a subtransaction of its own, so that one the reserve
			-- cannot cover (RR003) is undone alone and marked short, and the rest carry on.
			begin
				-- Who to tell, and how much each got back.
				_refunded := public._refund_authors(
					_id, _caller, _purpose, 'The submission was withdrawn and its payments returned.', true, 0
				);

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

		_rows := _rows || jsonb_build_object(
			'submission', _id,
			'externalid', case when _verdict <> 'missing' then _s.externalid end,
			'verdict', _verdict
		);
	end loop;

	return jsonb_build_object('rows', _rows);
end;
$$;

-- set_submissions_open_to_volunteers: open or close it to volunteers on many submissions under review.
-- The per-submission set_submission_open_to_volunteers admits whoever may answer volunteers for
-- each; this admits the venue's admins and top-role holders for any of them.
--
-- Own verdicts:
--   done      no longer under review, so volunteering is moot
--   updated   volunteering is now as asked
create or replace function public.set_submissions_open_to_volunteers (_venue uuid, _submissions uuid[], _open boolean) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := public._authorize_bulk_submissions(_venue);
	_id uuid;
	_s public.submissions;
	_verdict text;
	_rows jsonb := '[]'::jsonb;
begin
	if _submissions is null or cardinality(_submissions) = 0 then
		raise exception 'No submissions provided';
	end if;

	for _id in select distinct x from unnest(_submissions) as x
	loop
		select * into _s from public.submissions where id = _id and venue = _venue for update;
		if not found then
			_verdict := 'missing';
		elsif _s.status = 'done' then
			_verdict := 'done';
		elsif _caller = any(_s.authors) or public.isConflicted(_s.id) then
			_verdict := 'recused';
		elsif _open and _s.stage = 'withdrawn' then
			_verdict := 'withdrawn';
		elsif _open and _s.stage = 'rejected' then
			_verdict := 'rejected';
		elsif _open and _s.offers_closed and public._awaiting_payment(_id) then
			_verdict := 'unpaid';
		elsif _open and _s.offers_closed and public._awaiting_check(_id) then
			_verdict := 'unchecked';
		else
			update public.submissions set offers_closed = not _open where id = _id;
			_verdict := 'updated';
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

-- withdraw_submission: any of its authors takes a paper reviewed here out of review (#59, #291).
-- The record stays. Charges nobody has paid are declined, and nobody new is assigned
-- (review_waits_for_payment).
--
-- If nobody but its editor had been assigned, no work was done: what was paid goes back, the
-- editor's seat is released unpaid, and the paper is done. A reserve that cannot cover the refunds
-- leaves them proposed, for an admin to approve, rather than keeping the paper in review.
--
-- Otherwise the venue keeps the tokens to pay the people who did the work, and the paper stays
-- open until its editor closes it out.
--
-- Returns what became of what was paid: 'returned', 'waiting', 'kept' or, when nothing was,
-- 'none'. That tells an author whether anyone had been assigned, and never who or how many.
create or replace function public.withdraw_submission (_submission uuid) returns text language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_s public.submissions;
	_v public.venues;
	_path text;
	_work boolean;
	_paid jsonb;
	_total integer;
	_tokens text;
	_purpose text;
	_reason text := 'The submission was withdrawn.';
	_withdrawer text;
begin
	if not public.isAuthor(_submission) then
		raise exception 'Only a paper''s authors can withdraw it' using errcode = '42501';
	end if;
	select * into _s from public.submissions where id = _submission for update;
	if not _s.hosted or _s.stage not in ('submitted', 'returned', 'checked') or _s.status <> 'reviewing' then
		raise exception 'This paper can no longer be withdrawn' using errcode = 'RR058';
	end if;
	select * into _v from public.venues where id = _s.venue;
	_path := coalesce(_v.slug, _v.id::text);
	_withdrawer := coalesce((select nullif(btrim(c.name), '') from public.scholars c where c.id = _caller), 'A co-author');

	-- An approval in progress finishes first, and counts; a later one is refused. A charge being
	-- paid is likewise either refunded or refused.
	perform from public.assignments a where a.submission = _submission order by a.id for update;
	perform from public.transactions t where t.id = any (_s.transactions) order by t.id for update;
	_work := exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and (a.completed or (a.approved and r.priority > 0))
	);
	select coalesce(jsonb_object_agg(t.from_scholar, public._live_amount(t.currency, t.amount)), '{}'::jsonb),
		coalesce(sum(t.amount), 0)
	into _paid, _total
	from public.transactions t
	where t.id = any (_s.transactions) and t.status = 'approved' and t.amount > 0;

	update public.submissions set stage = 'withdrawn', offers_closed = true where id = _submission;
	update public.author_change_requests
	set status = 'cancelled', decided_at = now()
	where submission = _submission and status = 'proposed';

	if _work then
		update public.transactions
		set status = 'declined', decliner = _caller, decline_reason = _reason
		where id = any (_s.transactions) and status = 'proposed';
		_tokens := 'kept';
		perform public._tell_handlers(_submission, 'WithdrawalToClose');
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select distinct on (sc.id) 'WithdrawnAssignment', sc.id, null::uuid, _v.id, sc.email, null, null,
			jsonb_build_array(_s.title, _v.title, _path, _submission::text)
		from public.assignments a
		join public.roles r on r.id = a.role
		join public.scholars sc on sc.id = a.scholar
		where a.submission = _submission and a.approved and r.priority > 0 and sc.email is not null
			and not public._is_recused(_submission, a.scholar);
	else
		_purpose := 'Refund for withdrawn submission ' || _s.externalid;
		begin
			perform public._refund_authors(_submission, _caller, _purpose, _reason, true, 0);
			_tokens := 'returned';
		exception when sqlstate 'RR003' then
			perform public._refund_authors(_submission, _caller, _purpose, _reason, false, 0);
			_tokens := 'waiting';
			insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
			select 'RefundNeedsApproval', sc.id, null, _v.id, sc.email, null, null,
				jsonb_build_array(_s.externalid, _v.title, _path)
			from public.scholars sc
			where sc.id = any (_v.admins) and sc.email is not null;
		end;
		-- Before the seat goes, so that it is the editor who is told.
		perform public._tell_handlers(_submission, 'WithdrawalClosed');
		delete from public.assignments a
		using public.roles r
		where a.submission = _submission and r.id = a.role and r.priority = 0 and a.approved;
		update public.submissions set status = 'done', completed_at = now() where id = _submission;
	end if;
	if _total = 0 then
		_tokens := 'none';
	end if;

	-- The other authors, with or without accounts, and what became of what each one paid.
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'SubmissionWithdrawn', sc.id, null, _v.id, coalesce(sc.email, p.email), null, null,
		jsonb_build_array(
			_s.title, _v.title, _withdrawer, _path,
			case when sc.id is null then '' else _submission::text end,
			case when _tokens = 'returned' then coalesce(_paid ->> sc.id::text, '') else '' end,
			case when _tokens = 'waiting' then coalesce(_paid ->> sc.id::text, '') else '' end,
			case when _tokens = 'kept' then coalesce(_paid ->> sc.id::text, '') else '' end
		)
	from public.submission_people p
	left join public.scholars sc on sc.id = p.scholar
	where p.submission = _submission
		and p.scholar is distinct from _caller
		and p.disowned_at is null
		and coalesce(sc.email, p.email) is not null;

	return _tokens;
end;
$$;

-- Whether the caller may open a file. A draft's is its writer's alone, like the draft. A submitted
-- paper's authors and the people editing it may open every version. Everyone else assigned may
-- open a kind meant for them, until the paper is withdrawn: the version that was current when they
-- were assigned, and any since.
create or replace function public._can_open_file (_file public.submission_files) returns boolean language sql security definer stable
set
	search_path='' as $$
	select _file.state = 'ready' and case
		when _file.draft is not null then exists (
			select from public.submission_drafts d
			where d.id = _file.draft and d.creator = (select auth.uid())
		)
		else public.isAuthor(_file.submission)
			or public._edits_submission(_file.submission)
			or exists (
				select from public.submissions s
				join public.venue_file_kinds k on k.id = _file.kind
				cross join public._assigned_since(s.id) as since
				where s.id = _file.submission and s.stage not in ('withdrawn', 'rejected') and k.audience = 'assigned'
					and since is not null
					and not exists (
						select from public.submission_files later
						where later.submission = _file.submission and later.kind = _file.kind
							and later.alternative = _file.alternative
							and later.state = 'ready' and later.version > _file.version
							and later.ready_at <= since
					)
			)
	end;
$$;

--
-- propose_thanks: an author submits a thank-you note for a done submission.
-- Inserts the note (proposed, or approved when the venue has vetting off), or
-- revises a previously declined note. Returns the id, resolved status, and venue
-- so the app layer can render and queue the right notification.
create or replace function public.propose_thanks (_submission uuid, _message text) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_venue uuid;
	_status public.submission_status;
	_vet boolean;
	_id uuid;
	_new_status public.thanks_status;
	_existing_id uuid;
	_existing_status public.thanks_status;
begin
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	-- The submission must exist, be done, and have the caller as an author.
	select venue, status into _venue, _status from public.submissions where id = _submission;
	if _venue is null then
		raise exception 'Submission not found';
	end if;
	if _status <> 'done' then
		raise exception 'You can only thank reviewers after the submission is done';
	end if;
	if exists (select from public.submissions where id = _submission and stage = 'withdrawn') then
		raise exception 'A withdrawn submission has no review to give thanks for' using errcode = 'RR056';
	end if;
	if exists (select from public.submissions where id = _submission and stage = 'rejected') then
		raise exception 'A paper rejected without review has no review to give thanks for' using errcode = 'RR074';
	end if;
	if not public.isAuthor(_submission) then
		raise exception 'Only an author of the submission can thank its reviewers';
	end if;

	-- Note content must be non-empty and bounded (mirrors the table constraint).
	if _message is null or char_length(btrim(_message)) = 0 then
		raise exception 'A thank-you note cannot be empty';
	end if;
	if char_length(_message) > 1000 then
		raise exception 'A thank-you note must be at most 1000 characters';
	end if;

	-- Does this venue vet notes before sharing them?
	select vet_thanks into _vet from public.venues where id = _venue;

	-- One note per author per submission. A pending or already-shared note can't
	-- be replaced; a previously declined note may be revised and resubmitted.
	select id, status into _existing_id, _existing_status
	from public.thanks where submission = _submission and author = _caller;

	if _existing_id is not null then
		if _existing_status <> 'declined' then
			raise exception 'You have already sent thanks for this submission';
		end if;
		update public.thanks
			set message = _message,
				status = case when _vet then 'proposed'::public.thanks_status else 'approved'::public.thanks_status end,
				approver = null,
				decline_reason = null,
				created_at = now()
			where id = _existing_id
			returning id, status into _id, _new_status;
	else
		insert into public.thanks (submission, venue, author, message, status)
		values (
			_submission, _venue, _caller, _message,
			case when _vet then 'proposed'::public.thanks_status else 'approved'::public.thanks_status end
		)
		returning id, status into _id, _new_status;
	end if;

	return jsonb_build_object(
		'thanks_id', _id, 'status', _new_status, 'venue', _venue, 'submission', _submission
	);
end;
$function$;

-- While a paper waits, nobody but its editor is assigned and it is not opened to volunteers. The
-- same goes for one its authors withdrew or an editor rejected, until its editor closes it out, and for one reviewed
-- here until an editor has checked it (editor_checks.sql).
-- Triggers rather than a check in each function, because a dozen of them seat people.
create or replace function public.review_waits_for_payment () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
begin
	if tg_table_name = 'submissions' then
		if new.stage = 'withdrawn' then
			raise exception 'The authors withdrew this submission' using errcode = 'RR056';
		end if;
		if new.stage = 'rejected' then
			raise exception 'An editor rejected this submission' using errcode = 'RR074';
		end if;
		if public._awaiting_payment(new.id) then
			raise exception 'This submission is waiting for its authors to pay' using errcode = 'RR052';
		end if;
		if public._awaiting_check(new.id) then
			raise exception 'An editor has not checked this submission' using errcode = 'RR072';
		end if;
	elsif (select r.priority from public.roles r where r.id = new.role) = 0 then
		return new;
	elsif exists (
		select from public.submissions s
		where s.id = new.submission and s.stage = 'withdrawn' and s.status = 'reviewing'
	) then
		raise exception 'The authors withdrew this submission' using errcode = 'RR056';
	elsif exists (
		select from public.submissions s
		where s.id = new.submission and s.stage = 'rejected' and s.status = 'reviewing'
	) then
		raise exception 'An editor rejected this submission' using errcode = 'RR074';
	elsif public._awaiting_payment(new.submission) then
		raise exception 'This submission is waiting for its authors to pay' using errcode = 'RR052';
	elsif public._awaiting_check(new.submission) then
		raise exception 'An editor has not checked this submission' using errcode = 'RR072';
	end if;
	return new;
end;
$$;

drop policy "authors can propose thanks on done submissions" on public.thanks;

create policy "authors can propose thanks on done submissions" on public.thanks for INSERT to authenticated
with
	check (
		(
			author=(
				select
					auth.uid () as uid
			)
			and public.isAuthor (submission)
			and status='proposed'::public.thanks_status
			and exists (
				select
					1
				from
					public.submissions s
				where
					s.id=submission
					and s.status='done'::public.submission_status
					and coalesce(s.stage not in ('withdrawn', 'rejected'), true)
			)
		)
	);

-- _kept_shares: how much of each payment for a submission the venue keeps when it keeps `_keep`
-- tokens altogether, or everything if that is more than was paid. Each author bears it in
-- proportion to what they paid. Tokens do not divide, so those left over go one each to the
-- shares rounded down furthest, and to whoever is listed first among equals. Also used by _refund_authors (submissions.sql); it is here because
-- _live_amount has to exist first.
create or replace function public._kept_shares (_submission uuid, _keep integer) returns table (
	transaction uuid,
	scholar uuid,
	paid integer,
	kept integer
) language sql security definer stable
set
	search_path='' as $$
	with paid as (
		-- Only an author's own payment to this venue, in the currency's live equivalent.
		select t.id, t.from_scholar, public._live_amount(t.currency, t.amount)::bigint as amount,
			array_position(s.transactions, t.id) as place
		from public.submissions s
		join public.transactions t on t.id = any (s.transactions)
		where s.id = _submission and t.status = 'approved' and t.to_venue = s.venue and t.amount > 0
			and t.from_scholar = any (s.authors)
	), total as (
		-- Whole numbers throughout: sum() is numeric, and dividing it would keep the fraction.
		select sum(p.amount)::bigint as amount, least(greatest(_keep, 0), sum(p.amount))::bigint as keep from paid p
	), shares as (
		select p.*, (t.keep * p.amount) / t.amount as whole,
			row_number() over (order by (t.keep * p.amount) % t.amount desc, p.place) as turn,
			t.keep - (sum((t.keep * p.amount) / t.amount) over ())::bigint as left_over
		from paid p cross join total t
	)
	select h.id, h.from_scholar, h.amount::integer,
		(h.whole + case when h.turn <= h.left_over then 1 else 0 end)::integer
	from shares h
	order by h.place;
$$;

alter function public._kept_shares (uuid, integer) OWNER to "postgres";

revoke
execute on function public._kept_shares (uuid, integer)
from
	public,
	anon,
	authenticated,
	service_role;

-- What a paper's editors are paid for it altogether, already or still to be.
create or replace function public._editors_pay (_submission uuid) returns integer language sql security definer stable
set
	search_path='' as $$
	select coalesce(sum(public._assignment_pay(a.id)), 0)::integer
	from public.assignments a
	join public.roles r on r.id = a.role
	where a.submission = _submission and a.approved and r.priority = 0;
$$;

alter function public._editors_pay (uuid) OWNER to "postgres";

revoke
execute on function public._editors_pay (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- What rejecting a paper now would do with its tokens, for the editor deciding: what each author
-- paid and how much of it the venue keeps for a partial refund, and what each editor still to be
-- paid gets, which is null when the venue hasn't set their pay. Someone who may not know the
-- authors gets the sums without the names.
create or replace function public.rejection_quote (_submission uuid) returns table (
	scholar uuid,
	is_editor boolean,
	amount integer,
	kept integer
) language sql security definer stable
set
	search_path='' as $$
	-- Authors in the paper's order, then its editors.
	select q.scholar, q.is_editor, q.amount, q.kept
	from (
		select case when public.can_see_submission_authors(_submission) then k.scholar end as scholar,
			false as is_editor, k.paid as amount, k.kept, k.place
		from public._kept_shares(_submission, public._editors_pay(_submission))
			with ordinality as k (transaction, scholar, paid, kept, place)
		where public._edits_submission(_submission)
		union all
		select a.scholar, true, public._assignment_pay(a.id), null, null
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.approved and not a.completed and r.priority = 0
			and public._edits_submission(_submission)
	) q
	order by q.is_editor, q.place;
$$;

alter function public.rejection_quote (uuid) OWNER to "postgres";

revoke
execute on function public.rejection_quote (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.rejection_quote (uuid) to authenticated;

-- An editor turns a paper down before anyone reviews it. In one step this sends their letter,
-- refunds the authors as `_refund` says, pays the paper's editor and marks it done. It is allowed
-- until someone below the top role is assigned, including while its authors have it to correct.
--
-- `tokens` in the result says what became of what was paid: `returned` in whole or part, `waiting`
-- for an admin to approve because the reserve is short, `kept`, or `none` was paid. The rest is
-- what _finish_submission returned, or a status of `waiting` when it wasn't called: refunds come
-- before the editor's pay, so while they wait the paper stays open for its editor to mark done.
create or replace function public.reject_submission (
	_submission uuid,
	_letter text,
	_refund public.desk_reject_refund,
	_payment_purpose_template text,
	_mint_purpose_template text
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_s public.submissions;
	_v public.venues;
	_keep integer;
	_paid jsonb;
	_back jsonb;
	_tokens text;
	_purpose text;
	_reason text := 'The submission was rejected without review.';
	_result jsonb;
begin
	if not public._edits_submission(_submission) then
		raise exception 'Only a paper''s editors can reject it' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['submitted', 'returned', 'checked']::public.submission_stage[]);
	select * into _s from public.submissions where id = _submission;
	select * into _v from public.venues where id = _s.venue;
	-- Locked, so an assignment or a payment under way either counts or is refused.
	perform from public.assignments a where a.submission = _submission order by a.id for update;
	perform from public.transactions t where t.id = any (_s.transactions) order by t.id for update;
	if exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and (a.approved or a.completed) and r.priority > 0
	) then
		raise exception 'Someone is already assigned to this paper' using errcode = 'RR071';
	end if;
	if coalesce(btrim(_letter, E' \t\n\r'), '') = '' or char_length(btrim(_letter, E' \t\n\r')) > 20000 then
		raise exception 'Rejecting a paper needs a letter to its authors' using errcode = 'RR051';
	end if;
	if exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.approved and not a.completed and r.priority = 0
			and public._assignment_pay(a.id) is null
	) then
		raise exception 'The venue has not set what this paper''s editor is paid' using errcode = 'RR073';
	end if;

	_keep := case coalesce(_refund, _v.desk_reject_refund)
		when 'full' then 0
		when 'none' then 2147483647
		else public._editors_pay(_submission)
	end;
	select coalesce(jsonb_object_agg(k.scholar, k.paid), '{}'::jsonb) into _paid
	from (select x.scholar, sum(x.paid) as paid from public._kept_shares(_submission, _keep) x group by x.scholar) k;

	insert into public.submission_letters (submission, kind, body, writer)
	values (_submission, 'rejected', btrim(_letter, E' \t\n\r'), _caller);
	update public.submissions set stage = 'rejected', offers_closed = true where id = _submission;
	update public.author_change_requests
	set status = 'cancelled', decided_at = now()
	where submission = _submission and status = 'proposed';

	_purpose := 'Refund for rejected submission ' || _s.externalid;
	begin
		_back := public._refund_authors(_submission, _caller, _purpose, _reason, true, _keep);
		_tokens := 'returned';
	exception when sqlstate 'RR003' then
		perform set_config('app.txn', '', true);
		_back := public._refund_authors(_submission, _caller, _purpose, _reason, false, _keep);
		_tokens := 'waiting';
	end;
	if _paid = '{}'::jsonb then
		_tokens := 'none';
	elsif not exists (select from jsonb_each_text(_back) b where b.value::integer > 0) then
		_tokens := 'kept';
	end if;

	if _tokens = 'waiting' then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select 'RefundNeedsApproval', sc.id, null, _v.id, sc.email, null, null,
			jsonb_build_array(_s.externalid, _v.title, coalesce(_v.slug, _v.id::text))
		from public.scholars sc
		where sc.id = any (_v.admins) and sc.email is not null
			and (sc.id = any (_s.authors) or not public._is_recused(_submission, sc.id));
	end if;
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'PaperRejected', sc.id, null, _v.id, sc.email, null, null,
		jsonb_build_array(
			_s.title, _v.title, coalesce(_v.slug, _v.id::text), _submission::text,
			case when _tokens = 'returned' then coalesce(nullif(_back ->> sc.id::text, '0'), '') else '' end,
			case when _tokens = 'waiting' then coalesce(nullif(_back ->> sc.id::text, '0'), '') else '' end,
			coalesce(nullif(((_paid ->> sc.id::text)::integer - (_back ->> sc.id::text)::integer)::text, '0'), '')
		)
	from public.scholars sc
	where sc.id = any (_s.authors) and sc.email is not null;
	-- Whoever was handling it, when someone else rejected it.
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select distinct on (sc.id) 'PaperRejectedByOther', sc.id, null::uuid, _v.id, sc.email, null, null,
		jsonb_build_array(_s.title, _v.title, coalesce(_v.slug, _v.id::text), _submission::text)
	from public.assignments a
	join public.roles r on r.id = a.role
	join public.scholars sc on sc.id = a.scholar
	where a.submission = _submission and a.approved and r.priority = 0 and a.scholar <> _caller
		and sc.email is not null and not public._is_recused(_submission, a.scholar);

	if _tokens = 'waiting' and exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.approved and not a.completed and r.priority = 0
			and public._assignment_pay(a.id) > 0
	) then
		_result := jsonb_build_object('status', 'waiting');
	else
		_result := public._finish_submission(_submission, _caller, _payment_purpose_template, _mint_purpose_template);
	end if;
	return _result || jsonb_build_object('tokens', _tokens);
end;
$$;

alter function public.reject_submission (uuid, text, public.desk_reject_refund, text, text) OWNER to "postgres";

revoke
execute on function public.reject_submission (uuid, text, public.desk_reject_refund, text, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.reject_submission (uuid, text, public.desk_reject_refund, text, text) to authenticated;
