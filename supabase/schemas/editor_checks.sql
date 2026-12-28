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
	body text,
	writer uuid,
	created_at timestamp with time zone
) language sql security definer stable
set
	search_path='' as $$
	select l.id, l.kind, l.body, case when e.edits then l.writer end, l.created_at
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
create or replace function public.return_submission (_submission uuid, _letter text) returns void language plpgsql security definer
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
	perform public._tell_authors(_submission, 'PaperReturned', null, '');
end;
$$;

alter function public.return_submission (uuid, text) OWNER to "postgres";

revoke
execute on function public.return_submission (uuid, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.return_submission (uuid, text) to authenticated;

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
