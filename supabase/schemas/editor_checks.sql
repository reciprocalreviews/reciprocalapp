--------------------------------------
-- Schema
--
-- What an editor does with a paper reviewed here before anyone is asked to review it (#59, #295):
-- check it against the venue's list, and pass it or return it to its authors with a letter. They
-- correct it and send it back, as the same paper, at no further charge.
--
-- submission_checks and submission_letters are deliberately NOT audited (audit_log.sql) and NOT
-- published to supabase_realtime: a letter is between a paper's editors and its authors.
create table if not exists public.venue_check_items (
	id uuid default gen_random_uuid() not null primary key,
	venueid uuid not null references public.venues (id) on delete cascade,
	-- What to check, such as whether the paper is anonymous
	item text not null constraint venue_check_items_item_check check (char_length(btrim(item)) between 1 and 500),
	-- The presentation order; lower rank is shown first
	rank integer not null constraint venue_check_items_rank_check check (rank>=0),
	created_at timestamp with time zone default now() not null,
	constraint venue_check_items_venue_rank_unique unique (venueid, rank)
);

-- Where a paper's check stands. A paper without a row has not been touched since it was submitted.
create table if not exists public.submission_checks (
	submission uuid not null primary key references public.submissions (id) on delete cascade,
	-- The items an editor has ticked. One deleted since is ignored.
	ticked uuid[] not null default '{}'::uuid[],
	checked_at timestamp with time zone default null,
	checker uuid default null references public.scholars (id) on delete set null,
	-- Counts the authors' saves while the paper is returned, so that two of them can't overwrite
	-- each other
	revision integer not null default 1
);

create index submission_checks_checker_index on public.submission_checks using btree (checker);

create type public.submission_letter_kind as enum('returned', 'rejected');

alter type public.submission_letter_kind OWNER to "postgres";

create table if not exists public.submission_letters (
	id uuid default gen_random_uuid() not null primary key,
	submission uuid not null references public.submissions (id) on delete cascade,
	kind public.submission_letter_kind not null,
	-- What the venue called the decision, if it was one
	name text default null,
	-- Markdown
	body text not null constraint submission_letters_body_check check (char_length(btrim(body)) between 1 and 20000),
	-- Which editor wrote it, for the other editors. Authors are not told.
	writer uuid default null references public.scholars (id) on delete set null,
	created_at timestamp with time zone not null default now()
);

create index submission_letters_submission_index on public.submission_letters using btree (submission);

create index submission_letters_writer_index on public.submission_letters using btree (writer);

--------------------------------------
-- Security
alter table public.venue_check_items OWNER to postgres;

alter table public.submission_checks OWNER to postgres;

alter table public.submission_letters OWNER to postgres;

alter table public.venue_check_items ENABLE row LEVEL SECURITY;

alter table public.submission_checks ENABLE row LEVEL SECURITY;

alter table public.submission_letters ENABLE row LEVEL SECURITY;

revoke all on table public.venue_check_items
from
	anon,
	authenticated,
	service_role;

-- Read and written only through the functions below.
revoke all on table public.submission_checks
from
	anon,
	authenticated,
	service_role;

revoke all on table public.submission_letters
from
	anon,
	authenticated,
	service_role;

grant
select
,
	insert,
	delete on table public.venue_check_items to authenticated;

grant
update (item, rank) on table public.venue_check_items to authenticated;

-- Not everyone: what a venue looks for before review is its editors' business.
create policy "admins and editors can view check items" on public.venue_check_items for
select
	to authenticated using (
		public.isAdmin (venueid)
		or public.isPriorityZero (venueid)
	);

create policy "only admins can create check items" on public.venue_check_items for INSERT to authenticated
with
	check (public.isAdmin (venueid));

create policy "only admins can update check items" on public.venue_check_items
for update
	to authenticated using (public.isAdmin (venueid));

create policy "only admins can delete check items" on public.venue_check_items for DELETE to authenticated using (public.isAdmin (venueid));

alter publication supabase_realtime
add table venue_check_items;

--------------------------------------
-- Reading
-- Where a paper's check stands. Its editors see everything; its authors see only the revision,
-- which their corrections are saved against. No row for anyone else.
create or replace function public.paper_check (_submission uuid) returns table (
	revision integer,
	ticked uuid[],
	checked_at timestamp with time zone,
	checker uuid
) language sql security definer stable
set
	search_path='' as $$
	select coalesce(c.revision, 1),
		case when e.edits then coalesce(c.ticked, '{}') end,
		case when e.edits then c.checked_at end,
		case when e.edits then c.checker end
	from public.submissions s
	cross join (select public._edits_submission(_submission) as edits) e
	left join public.submission_checks c on c.submission = s.id
	where s.id = _submission and s.hosted and (e.edits or public.isAuthor(_submission));
$$;

alter function public.paper_check (uuid) OWNER to "postgres";

revoke
execute on function public.paper_check (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_check (uuid) to authenticated;

-- The letters about a paper, latest first, for its authors and the people editing it. Only the
-- latter learn who wrote one.
create or replace function public.paper_letters (_submission uuid) returns table (
	id uuid,
	kind public.submission_letter_kind,
	name text,
	body text,
	writer uuid,
	created_at timestamp with time zone
) language sql security definer stable
set
	search_path='' as $$
	select l.id, l.kind, l.name, l.body, case when e.edits then l.writer end, l.created_at
	from public.submission_letters l
	cross join (select public._edits_submission(_submission) as edits) e
	where l.submission = _submission and (e.edits or public.isAuthor(_submission))
	order by l.created_at desc;
$$;

alter function public.paper_letters (uuid) OWNER to "postgres";

revoke
execute on function public.paper_letters (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_letters (uuid) to authenticated;

--------------------------------------
-- Checking
-- _paper_at_stage: lock a paper that is at one of these stages, or refuse (RR070).
create or replace function public._paper_at_stage (
	_submission uuid,
	_stages public.submission_stage[]
) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	perform from public.submissions s
	where s.id = _submission and s.hosted and s.stage = any (_stages) and s.status = 'reviewing'
	for update;
	if not found then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
end;
$$;

alter function public._paper_at_stage (uuid, public.submission_stage[]) OWNER to "postgres";

revoke
execute on function public._paper_at_stage (uuid, public.submission_stage[])
from
	public,
	anon,
	authenticated,
	service_role;

-- Tick or untick one item. One at a time, so that two editors checking a paper don't undo each
-- other.
create or replace function public.tick_check_item (_submission uuid, _item uuid, _ticked boolean) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if not public._edits_submission(_submission) then
		raise exception 'Only a paper''s editors can check it' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['submitted']::public.submission_stage[]);
	if not exists (
		select from public.venue_check_items i
		join public.submissions s on s.venue = i.venueid
		where i.id = _item and s.id = _submission
	) then
		raise exception 'That is not on this venue''s list' using errcode = 'RR070';
	end if;
	insert into public.submission_checks as c (submission, ticked)
	values (_submission, case when _ticked then array[_item] else '{}'::uuid[] end)
	on conflict (submission) do update
	set ticked = array_remove(c.ticked, _item) || excluded.ticked;
end;
$$;

alter function public.tick_check_item (uuid, uuid, boolean) OWNER to "postgres";

revoke
execute on function public.tick_check_item (uuid, uuid, boolean)
from
	public,
	anon,
	service_role;

grant
execute on function public.tick_check_item (uuid, uuid, boolean) to authenticated;

-- pass_check: people can be asked to review the paper from here on. Items left unticked don't stop
-- it; the page asks about them.
create or replace function public.pass_check (_submission uuid) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if not public._edits_submission(_submission) then
		raise exception 'Only a paper''s editors can check it' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['submitted']::public.submission_stage[]);
	update public.submissions set stage = 'checked' where id = _submission;
	insert into public.submission_checks (submission, checked_at, checker)
	values (_submission, now(), (select auth.uid()))
	on conflict (submission) do update
	set checked_at = excluded.checked_at, checker = excluded.checker;
end;
$$;

alter function public.pass_check (uuid) OWNER to "postgres";

revoke
execute on function public.pass_check (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.pass_check (uuid) to authenticated;

-- return_submission: send a paper back to its authors with a letter saying what to correct. It
-- closes to volunteers and has to be checked again. Refused once anyone below the top role is
-- assigned (RR071), because by then it needs a decision.
create or replace function public.return_submission (
	_submission uuid,
	_letter text,
	_messages jsonb default null
) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if not public._edits_submission(_submission) then
		raise exception 'Only a paper''s editors can return it' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['submitted', 'checked']::public.submission_stage[]);
	-- An approval in progress finishes first, and counts; a later one is refused.
	perform from public.assignments a where a.submission = _submission order by a.id for update;
	if exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.approved and r.priority > 0
	) then
		raise exception 'Someone is already assigned to this paper' using errcode = 'RR071';
	end if;
	if coalesce(btrim(_letter, E' \t\n\r'), '') = '' or char_length(btrim(_letter, E' \t\n\r')) > 20000 then
		raise exception 'Returning a paper needs a letter to its authors' using errcode = 'RR051';
	end if;

	insert into public.submission_letters (submission, kind, body, writer)
	values (_submission, 'returned', btrim(_letter, E' \t\n\r'), (select auth.uid()));
	update public.submissions set stage = 'returned', offers_closed = true where id = _submission;
	update public.submission_checks set checked_at = null, checker = null where submission = _submission;
	perform public._use_messages(_messages, array['PaperReturned'], (select auth.uid()));
	perform public._tell_authors(_submission, 'PaperReturned', null, '');
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function public.return_submission (uuid, text, jsonb) OWNER to "postgres";

revoke
execute on function public.return_submission (uuid, text, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.return_submission (uuid, text, jsonb) to authenticated;

--------------------------------------
-- Correcting
-- save_corrections: any author's changes to a returned paper. Everything but who wrote it, which an
-- editor approves (author_changes.sql), and its type, which set its price. Files are added as new
-- versions. Takes the revision the author was looking at, and returns the next.
create or replace function public.save_corrections (
	_submission uuid,
	_revision integer,
	_title text,
	_abstract text,
	_expertise text,
	_note text,
	_answers jsonb
) returns integer language plpgsql security definer
set
	search_path='' as $$
declare
	_current integer;
begin
	if not public.isAuthor(_submission) then
		raise exception 'Only a paper''s authors can correct it' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['returned']::public.submission_stage[]);
	insert into public.submission_checks (submission) values (_submission) on conflict (submission) do nothing;
	select c.revision into _current from public.submission_checks c where c.submission = _submission;
	if _current is distinct from _revision then
		raise exception 'This paper was changed somewhere else' using errcode = 'RR050';
	end if;
	if coalesce(btrim(_title, E' \t\n\r'), '') = '' or coalesce(btrim(_abstract, E' \t\n\r'), '') = '' then
		raise exception 'A submission needs a title and an abstract' using errcode = 'RR051';
	end if;

	update public.submissions
	set title = btrim(_title), abstract = btrim(_abstract),
		expertise = nullif(btrim(_expertise), ''), note = nullif(btrim(_note), '')
	where id = _submission;
	-- Answers to questions the venue has since deleted stay as they were given.
	delete from public.submission_answers w
	using public.submission_questions q
	where w.submission = _submission and q.id = w.question;
	perform public._save_answers(_submission, coalesce(_answers, '{}'::jsonb));
	update public.submission_checks set revision = _current + 1 where submission = _submission;
	return _current + 1;
end;
$$;

alter function public.save_corrections (uuid, integer, text, text, text, text, jsonb) OWNER to "postgres";

revoke
execute on function public.save_corrections (uuid, integer, text, text, text, text, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.save_corrections (uuid, integer, text, text, text, text, jsonb) to authenticated;

-- send_back: return a corrected paper to its editor, who checks it again. Needs what submitting it
-- did (_check_complete).
create or replace function public.send_back (_submission uuid, _revision integer) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if not public.isAuthor(_submission) then
		raise exception 'Only a paper''s authors can send it back' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['returned']::public.submission_stage[]);
	if coalesce((select c.revision from public.submission_checks c where c.submission = _submission), 1) <> _revision then
		raise exception 'This paper was changed somewhere else' using errcode = 'RR050';
	end if;
	perform public._check_complete(
		(select s.venue from public.submissions s where s.id = _submission),
		(select coalesce(jsonb_object_agg(w.question, w.answer), '{}'::jsonb)
			from public.submission_answers w where w.submission = _submission and w.question is not null),
		null, _submission
	);
	update public.submissions set stage = 'submitted' where id = _submission;
	perform public._tell_handlers(_submission, 'PaperSentBack');
end;
$$;

alter function public.send_back (uuid, integer) OWNER to "postgres";

revoke
execute on function public.send_back (uuid, integer)
from
	public,
	anon,
	service_role;

grant
execute on function public.send_back (uuid, integer) to authenticated;

--------------------------------------
-- Rejecting without review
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
	_mint_purpose_template text,
	_messages jsonb default null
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

	insert into public.submission_letters (submission, kind, name, body, writer)
	values (
		_submission, 'rejected',
		(select btrim(d.name) from public.venue_decisions d where d.venueid = _v.id and d.outcome = 'desk_reject'),
		btrim(_letter, E' \t\n\r'), _caller
	);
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
	perform public._use_messages(_messages, array['PaperRejected'], (select auth.uid()));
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
	perform public._use_messages(null, '{}', null);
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

alter function public.reject_submission (
	uuid,
	text,
	public.desk_reject_refund,
	text,
	text,
	jsonb
) OWNER to "postgres";

revoke
execute on function public.reject_submission (
	uuid,
	text,
	public.desk_reject_refund,
	text,
	text,
	jsonb
)
from
	public,
	anon,
	service_role;

grant
execute on function public.reject_submission (
	uuid,
	text,
	public.desk_reject_refund,
	text,
	text,
	jsonb
) to authenticated;
