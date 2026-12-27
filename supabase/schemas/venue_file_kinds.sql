--------------------------------------
-- Schema
--
-- The files a venue that reviews papers here (#59) takes from its authors: the manuscript, and
-- whatever else it asks for, such as a supplement or a title page.
--
-- The formats are a closed list. Nothing a browser would run, such as a web page or an SVG, and
-- no office format that can carry macros.
create type public.file_format as enum(
	'pdf',
	'docx',
	'odt',
	'xlsx',
	'csv',
	'txt',
	'png',
	'jpg',
	'zip'
);

alter type public.file_format OWNER to "postgres";

create table if not exists public.venue_file_kinds (
	id uuid default gen_random_uuid() not null primary key,
	venueid uuid not null references public.venues (id) on delete cascade,
	-- What authors and reviewers call it, and part of the name it downloads under
	name text not null constraint venue_file_kinds_name_check check (char_length(btrim(name)) between 1 and 100),
	-- What to put in it, for authors
	guidance text not null default '' constraint venue_file_kinds_guidance_check check (char_length(guidance)<=1000),
	formats public.file_format[] not null constraint venue_file_kinds_formats_check check (
		cardinality(formats)>0
		and array_position(formats, null) is null
	),
	-- The largest file it takes, in megabytes
	max_mb integer not null default 50 constraint venue_file_kinds_max_mb_check check (max_mb between 1 and 50),
	-- Whether a paper can be submitted without one
	required boolean not null default false,
	-- Who can open it, as for the answers to a venue's questions
	audience public.submission_question_audience not null default 'editors',
	-- The presentation order; lower rank is shown first
	rank integer not null constraint venue_file_kinds_rank_check check (rank>=0),
	created_at timestamp with time zone default now() not null,
	-- No longer asked for, but kept because papers have files of this kind
	retired boolean not null default false
);

create unique index venue_file_kinds_venue_rank_index on public.venue_file_kinds using btree (venueid, rank)
where
	not retired;

-- Two kinds of the same name would download under the same name.
create unique index venue_file_kinds_name_index on public.venue_file_kinds using btree (venueid, lower(btrim(name)))
where
	not retired;

--------------------------------------
-- Security
alter table public.venue_file_kinds OWNER to postgres;

alter table public.venue_file_kinds ENABLE row LEVEL SECURITY;

revoke all on table public.venue_file_kinds
from
	anon,
	authenticated,
	service_role;

grant
select
,
	insert on table public.venue_file_kinds to authenticated;

-- Not venueid, which would move a kind to another venue.
grant
update (
	name,
	guidance,
	formats,
	max_mb,
	required,
	audience,
	rank
) on table public.venue_file_kinds to authenticated;

create policy "authenticated scholars can view file kinds" on public.venue_file_kinds for
select
	to authenticated using (true);

create policy "only admins can create file kinds" on public.venue_file_kinds for INSERT to authenticated
with
	check (public.isAdmin (venueid));

create policy "only admins can update file kinds" on public.venue_file_kinds
for update
	to authenticated using (public.isAdmin (venueid));

alter publication supabase_realtime
add table venue_file_kinds;

-- Stop asking for a kind. Drafts lose their file of it. One that papers have is retired, so that
-- their files keep a name and an audience.
create or replace function public.remove_file_kind (_kind uuid) returns void language plpgsql security definer
set
	search_path='' as $function$
declare
	_venue uuid;
begin
	select venueid into _venue from public.venue_file_kinds where id = _kind for update;
	if not found or not public.isAdmin(_venue) then
		raise exception 'Only this venue''s admins can change the files it takes' using errcode = 'RR006';
	end if;
	delete from public.submission_files where kind = _kind and draft is not null;
	if exists (select from public.submission_files where kind = _kind) then
		update public.venue_file_kinds set retired = true where id = _kind;
	else
		delete from public.venue_file_kinds where id = _kind;
	end if;
end;
$function$;

alter function public.remove_file_kind (uuid) OWNER to "postgres";

revoke
execute on function public.remove_file_kind (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.remove_file_kind (uuid) to authenticated;
