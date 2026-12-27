-- A venue that reviews papers here says which files it takes from authors (#59, #292).

--------------------------------------
-- Schema
--
-- The files a venue that reviews papers here (#59) takes from its authors: the manuscript, and
-- whatever else it asks for, such as a supplement or a title page.
--
-- The formats are a closed list. Nothing a browser would run, such as a web page or an SVG, and
-- no office format that can carry macros.
create type public.file_format as enum('pdf', 'docx', 'odt', 'xlsx', 'csv', 'txt', 'png', 'jpg', 'zip');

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
	constraint venue_file_kinds_venue_rank_unique unique (venueid, rank)
);

-- Two kinds of the same name would download under the same name.
create unique index venue_file_kinds_name_index on public.venue_file_kinds using btree (venueid, lower(btrim(name)));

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
	insert,
	delete on table public.venue_file_kinds to authenticated;

-- Not venueid, which would move a kind to another venue.
grant
update (name, guidance, formats, max_mb, required, audience, rank) on table public.venue_file_kinds to authenticated;

create policy "authenticated scholars can view file kinds" on public.venue_file_kinds for
select
	to authenticated using (true);

create policy "only admins can create file kinds" on public.venue_file_kinds for INSERT to authenticated
with
	check (public.isAdmin (venueid));

create policy "only admins can update file kinds" on public.venue_file_kinds
for update
	to authenticated using (public.isAdmin (venueid));

create policy "only admins can delete file kinds" on public.venue_file_kinds for DELETE to authenticated using (public.isAdmin (venueid));

alter publication supabase_realtime
add table venue_file_kinds;

create or replace trigger venue_file_kinds_audit
after insert or update or delete on public.venue_file_kinds for each row
execute function public.log_audit_event ();

--------------------------------------
-- Turning hosting on starts with a manuscript, and so do the venues that already have.
create or replace function public.set_venue_hosts_reviews (_venue uuid, _hosts boolean) returns void language plpgsql security definer
set
	search_path='' as $function$
declare
	_row public.venues;
begin
	if not public.isAdmin(_venue) then
		raise exception 'Only this venue''s admins can choose where reviewing happens' using errcode = 'RR006';
	end if;
	select * into _row from public.venues where id = _venue for update;
	if _hosts then
		if not _row.hosting_enabled then
			raise exception 'Hosting is not enabled for this venue' using errcode = 'RR043';
		end if;
		if _row.manuscript_id_pattern is null then
			raise exception 'Hosting needs a manuscript ID pattern' using errcode = 'RR044';
		end if;
		if (select count(*) from public._venue_cover(_venue)) < 2 then
			raise exception 'Hosting needs two people who could each handle a paper the other cannot' using errcode = 'RR045';
		end if;
		-- Reviewing here needs something to review, so a venue that has not said what it takes
		-- starts with a manuscript.
		if not exists (select from public.venue_file_kinds where venueid = _venue) then
			insert into public.venue_file_kinds (venueid, name, formats, required, audience, rank)
			values (_venue, 'Manuscript', '{pdf}', true, 'assigned', 0);
		end if;
	end if;
	update public.venues set hosts_reviews = _hosts where id = _venue;
end;
$function$;

insert into public.venue_file_kinds (venueid, name, formats, required, audience, rank)
select id, 'Manuscript', '{pdf}', true, 'assigned', 0
from public.venues
where hosts_reviews;
