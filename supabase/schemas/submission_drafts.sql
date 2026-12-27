--------------------------------------
-- Schema
--
-- A paper being written up for submission to a venue that reviews papers here (#59). Nobody but
-- the person writing it can read it: not the venue's admins, not a steward, not the co-authors.
--
-- A table of its own rather than a stage of public.submissions, so that no query over
-- submissions can return one by mistake.
--
-- Deliberately NOT audited (audit_log.sql) and NOT published to supabase_realtime. The audit
-- log keeps whole rows forever, and a draft must be deletable; a change feed would carry
-- every autosave.
create table if not exists public.submission_drafts (
	id uuid default gen_random_uuid() not null primary key,
	venue uuid not null references public.venues (id) on delete cascade,
	creator uuid not null references public.scholars (id) on delete cascade,
	submission_type uuid default null references public.submission_types (id) on delete set null,
	-- The creator's own earlier paper here that this one revises
	previous uuid default null references public.submissions (id) on delete set null,
	title text not null default '' constraint submission_drafts_title_check check (char_length(title)<=1000),
	-- The same bound as submissions.abstract
	abstract text not null default '' constraint submission_drafts_abstract_check check (char_length(abstract)<=10000),
	expertise text not null default '' constraint submission_drafts_expertise_check check (char_length(expertise)<=1000),
	note text not null default '' constraint submission_drafts_note_check check (char_length(note)<=5000),
	-- Answers to the venue's questions so far: {question id: text}. Unchecked against the
	-- questions, which can change under a draft; submitting is what checks them.
	answers jsonb not null default '{}'::jsonb constraint submission_drafts_answers_check check (
		jsonb_typeof(answers)='object'
		and octet_length(answers::text)<=200000
	),
	-- The authors so far, in order: [{scholar, name, email, affiliation, payment}], where someone
	-- without an account has no scholar. Unchecked like the answers, until submitting.
	people jsonb not null default '[]'::jsonb constraint submission_drafts_people_check check (
		jsonb_typeof(people)='array'
		and octet_length(people::text)<=200000
	),
	-- Counts saves, so that one made from a stale copy is refused rather than overwriting.
	revision integer not null default 1,
	created_at timestamp with time zone not null default now(),
	updated_at timestamp with time zone not null default now()
);

create index submission_drafts_creator_index on public.submission_drafts using btree (creator, venue);

--------------------------------------
-- Security
alter table public.submission_drafts OWNER to postgres;

alter table public.submission_drafts ENABLE row LEVEL SECURITY;

-- Starting and saving go through the functions below. service_role is given nothing: no job
-- has any business reading a draft.
revoke all on table public.submission_drafts
from
	anon,
	authenticated,
	service_role;

grant
select
,
	delete on table public.submission_drafts to authenticated;

create policy "only its creator can view a draft" on public.submission_drafts for
select
	to authenticated using (
		creator=(
			select
				auth.uid ()
		)
	);

create policy "only its creator can delete a draft" on public.submission_drafts for DELETE to authenticated using (
	creator=(
		select
			auth.uid ()
	)
);

--------------------------------------
-- Functions
-- create_submission_draft: start a paper at a venue that reviews papers here.
create or replace function public.create_submission_draft (_venue uuid) returns uuid language plpgsql security definer
set
	search_path='' as $function$
declare
	_caller uuid := (select auth.uid());
	_id uuid;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if public.isVenueInactive(_venue) then
		raise exception 'This venue is inactive' using errcode = 'RR028';
	end if;
	if not exists (select from public.venues where id = _venue and hosts_reviews) then
		raise exception 'This venue does not review papers here' using errcode = 'RR047';
	end if;
	-- Enough for anyone writing papers, and a limit on what a script can fill the table with.
	perform pg_advisory_xact_lock(hashtextextended('submission_drafts' || _caller::text, 0));
	if (select count(*) from public.submission_drafts where creator = _caller and venue = _venue) >= 20 then
		raise exception 'Too many drafts at this venue' using errcode = 'RR048';
	end if;
	insert into public.submission_drafts (venue, creator)
	values (_venue, _caller)
	returning id into _id;
	return _id;
end;
$function$;

alter function public.create_submission_draft (uuid) OWNER to "postgres";

revoke
execute on function public.create_submission_draft (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.create_submission_draft (uuid) to authenticated;

-- save_submission_draft: replace a draft's contents, given the revision they were edited from.
-- Works whatever has become of the venue, so that nobody loses what they are typing.
create or replace function public.save_submission_draft (
	_draft uuid,
	_revision integer,
	_title text,
	_abstract text,
	_expertise text,
	_note text,
	_answers jsonb,
	_submission_type uuid default null,
	_previous uuid default null,
	-- Null leaves the authors as they were
	_people jsonb default null
) returns table (
	revision integer,
	updated_at timestamp with time zone
) language plpgsql security definer
set
	search_path='' as $function$
declare
	_caller uuid := (select auth.uid());
	_row public.submission_drafts;
begin
	-- One answer for a draft that is gone and one that is somebody else's.
	select * into _row from public.submission_drafts d
	where d.id = _draft and d.creator = _caller
	for update;
	if not found then
		raise exception 'Draft not found' using errcode = 'RR049';
	end if;
	if _row.revision <> _revision then
		raise exception 'This draft was changed somewhere else' using errcode = 'RR050';
	end if;
	if _submission_type is not null and not exists (
		select from public.submission_types t where t.id = _submission_type and t.venue = _row.venue
	) then
		raise exception 'That submission type is not this venue''s';
	end if;
	if _previous is not null and not exists (
		select from public.submissions s
		where s.id = _previous and s.venue = _row.venue and _caller = any (s.authors)
	) then
		raise exception 'That is not an earlier submission of yours here';
	end if;
	return query
	update public.submission_drafts d
	set
		title = _title,
		abstract = _abstract,
		expertise = _expertise,
		note = _note,
		answers = _answers,
		people = coalesce(_people, d.people),
		submission_type = _submission_type,
		previous = _previous,
		revision = d.revision + 1,
		updated_at = now()
	where d.id = _draft
	returning d.revision, d.updated_at;
end;
$function$;

alter function public.save_submission_draft (
	uuid,
	integer,
	text,
	text,
	text,
	text,
	jsonb,
	uuid,
	uuid,
	jsonb
) OWNER to "postgres";

revoke
execute on function public.save_submission_draft (
	uuid,
	integer,
	text,
	text,
	text,
	text,
	jsonb,
	uuid,
	uuid,
	jsonb
)
from
	public,
	anon,
	service_role;

grant
execute on function public.save_submission_draft (
	uuid,
	integer,
	text,
	text,
	text,
	text,
	jsonb,
	uuid,
	uuid,
	jsonb
) to authenticated;
