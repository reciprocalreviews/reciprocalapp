--------------------------------------
-- Schema
--
-- The files authors send with a paper reviewed here (#59). The files themselves are in a private
-- storage bucket, named by the id of their row here, so that neither a link nor a listing of the
-- bucket says whose they are. No policy opens the bucket, so nobody reaches a file with their own
-- session: the `files` edge function signs a short-lived link, once a function below has agreed.
--
-- Deliberately NOT audited (audit_log.sql) and NOT published to supabase_realtime: a file's
-- original name often names its authors, and the change log is permanent.
create type public.file_state as enum('pending', 'ready');

alter type public.file_state OWNER to "postgres";

-- Whether a submitted paper's authors can add files to it: nobody but its editor is assigned yet;
-- somebody is, so they can't; an editor has let them send one more; or the paper is out of review.
create type public.paper_files_status as enum('open', 'locked', 'allowed', 'closed');

alter type public.paper_files_status OWNER to "postgres";

-- Whether a request for an accessible version is waiting, got one, or was closed without.
create type public.accessibility_request_state as enum('open', 'added', 'closed');

alter type public.accessibility_request_state OWNER to "postgres";

create table if not exists public.submission_files (
	-- Also the file's name in storage
	id uuid default gen_random_uuid() not null primary key,
	-- What it belongs to: a draft, and then the paper the draft becomes
	draft uuid default null references public.submission_drafts (id) on delete cascade,
	submission uuid default null references public.submissions (id) on delete cascade,
	kind uuid not null references public.venue_file_kinds (id),
	-- Whether it is an accessible version of the PDF of that kind, for people who can't read the
	-- PDF. It has versions of its own, and the PDF's audience.
	alternative boolean not null default false,
	-- Counts up as authors replace a submitted file. A draft keeps only its latest. Given when an
	-- upload is found good, so that one given up on leaves no gap.
	version integer not null default 1 constraint submission_files_version_check check (version>0),
	original_name text not null constraint submission_files_original_name_check check (char_length(original_name)<=300),
	size bigint not null constraint submission_files_size_check check (size>0),
	format public.file_format not null,
	-- Pending until the server has read the file and found it to be what it says
	state public.file_state not null default 'pending',
	-- The SHA-256 of its contents, which a restored backup is compared with
	sha256 text default null,
	uploader uuid default null references public.scholars (id) on delete set null,
	created_at timestamp with time zone not null default now(),
	ready_at timestamp with time zone default null,
	-- When its author said they had read the report on it. A new file is a new row, so it starts again.
	acknowledged_at timestamp with time zone default null,
	constraint submission_files_owner_check check (num_nonnulls (draft, submission)=1),
	constraint submission_files_ready_check check (
		state='pending'
		or (
			sha256 is not null
			and ready_at is not null
		)
	)
);

create unique index submission_files_version_index on public.submission_files using btree (submission, kind, alternative, version)
where
	state='ready';

create index submission_files_draft_index on public.submission_files using btree (draft);

create index submission_files_kind_index on public.submission_files using btree (kind);

create index submission_files_uploader_index on public.submission_files using btree (uploader);

-- Who opened which file, and when, to trace a leak.
create table if not exists public.file_downloads (
	id uuid default gen_random_uuid() not null primary key,
	file uuid not null references public.submission_files (id) on delete cascade,
	scholar uuid default null references public.scholars (id) on delete set null,
	at timestamp with time zone not null default now()
);

create index file_downloads_file_index on public.file_downloads using btree (file);

create index file_downloads_scholar_index on public.file_downloads using btree (scholar);

-- Files whose row is gone. Deleting a row does not delete the file, so this is what is left to
-- remove from storage, and afterwards the record that keeps a restored backup from bringing it
-- back. It says nothing about whose file it was.
create table if not exists public.deleted_files (
	id uuid not null primary key,
	deleted_at timestamp with time zone not null default now(),
	-- When its upload link stops working. Until then the link could put the file back.
	removable_at timestamp with time zone not null,
	removed_at timestamp with time zone default null
);

-- Requests from people assigned to a paper for an accessible version of one of its PDFs. It
-- deliberately does not record who asked, and nothing may: not a column, a log or an email's
-- sender. Asking says something about a person's disability to people who may work out who they are.
create table if not exists public.accessibility_requests (
	id uuid default gen_random_uuid() not null primary key,
	submission uuid not null references public.submissions (id) on delete cascade,
	kind uuid not null references public.venue_file_kinds (id),
	state public.accessibility_request_state not null default 'open',
	created_at timestamp with time zone not null default now(),
	closed_at timestamp with time zone default null,
	constraint accessibility_requests_closed_check check ((state='open')=(closed_at is null))
);

create unique index accessibility_requests_open_index on public.accessibility_requests using btree (submission)
where
	state='open';

create index accessibility_requests_submission_index on public.accessibility_requests using btree (submission);

create index accessibility_requests_kind_index on public.accessibility_requests using btree (kind);

create index deleted_files_waiting_index on public.deleted_files using btree (removable_at)
where
	removed_at is null;

--------------------------------------
-- Security
alter table public.submission_files OWNER to postgres;

alter table public.file_downloads OWNER to postgres;

alter table public.deleted_files OWNER to postgres;

alter table public.accessibility_requests OWNER to postgres;

alter table public.submission_files ENABLE row LEVEL SECURITY;

alter table public.file_downloads ENABLE row LEVEL SECURITY;

alter table public.deleted_files ENABLE row LEVEL SECURITY;

alter table public.accessibility_requests ENABLE row LEVEL SECURITY;

revoke all on table public.submission_files,
public.file_downloads,
public.deleted_files,
public.accessibility_requests
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Deletion
create or replace function public.remember_deleted_file () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	-- Upload links last two hours.
	insert into public.deleted_files (id, removable_at)
	values (old.id, greatest(now(), old.created_at + interval '3 hours'))
	on conflict (id) do nothing;
	return old;
end;
$$;

alter function public.remember_deleted_file () OWNER to "postgres";

revoke
execute on function public.remember_deleted_file ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger remember_deleted_file
after delete on public.submission_files for each row
execute function public.remember_deleted_file ();

-- Give up on uploads that never finished, and ask the edge function to remove whatever is due.
-- What it could not remove is asked for again next time. Run by the `sweep-files` cron job.
create or replace function private.sweep_files () returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_key text := btrim(coalesce(private.get_secret('secret_key'), ''));
	_url text := btrim(coalesce(private.get_secret('supabase_url'), ''));
	_due uuid[];
begin
	delete from public.submission_files
	where state = 'pending' and created_at < now() - interval '1 day';

	select array_agg(d.id) into _due
	from (
		select id from public.deleted_files
		where removed_at is null and removable_at <= now()
		order by removable_at
		limit 500
	) d;
	if _due is null then
		return;
	end if;
	if _key = '' or _url = '' then
		raise warning 'sweep_files: the supabase_url or secret_key vault secret is not set, so % files wait', cardinality(_due);
		return;
	end if;
	begin
		perform net.http_post(
			url := replace(_url, '127.0.0.1', 'host.docker.internal') || '/functions/v1/files',
			headers := jsonb_build_object('Content-Type', 'application/json', 'apikey', _key),
			body := jsonb_build_object('action', 'remove', 'files', _due)
		);
	exception when others then
		raise warning 'sweep_files: could not ask for files to be removed: % (%)', sqlerrm, sqlstate;
	end;
end;
$$;

alter function private.sweep_files () OWNER to "postgres";

revoke
execute on function private.sweep_files ()
from
	public,
	anon,
	authenticated,
	service_role;

-- The edge function's answer: these are gone from storage.
create or replace function public.files_removed (_files uuid[]) returns void language sql security definer
set
	search_path='' as $$
	update public.deleted_files set removed_at = now()
	where id = any (_files) and removed_at is null;
$$;

alter function public.files_removed (uuid[]) OWNER to "postgres";

revoke
execute on function public.files_removed (uuid[])
from
	public,
	anon,
	authenticated;

grant
execute on function public.files_removed (uuid[]) to service_role;

--------------------------------------
-- Uploading
-- Whether a kind takes a file like this one. An accessible version comes in whichever format suits
-- it, not only the kind's, and can still be added to a paper after the venue stops asking for it.
create or replace function public._takes_file (
	_kind public.venue_file_kinds,
	_format public.file_format,
	_size bigint,
	_alternative boolean
) returns boolean language sql immutable
set
	search_path='' as $$
	select case
		when _alternative then _format in ('pdf', 'docx', 'odt', 'txt')
		else not _kind.retired and _format = any (_kind.formats)
	end and _size between 1 and _kind.max_mb * 1048576::bigint;
$$;

alter function public._takes_file (
	public.venue_file_kinds,
	public.file_format,
	bigint,
	boolean
) OWNER to "postgres";

revoke
execute on function public._takes_file (
	public.venue_file_kinds,
	public.file_format,
	bigint,
	boolean
)
from
	public,
	anon,
	authenticated,
	service_role;

-- Whether a draft or a submitted paper has a PDF of a kind, which an accessible version goes with.
create or replace function public._has_pdf (_draft uuid, _submission uuid, _kind uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.submission_files f
		where (f.draft = _draft or f.submission = _submission) and f.kind = _kind
			and not f.alternative and f.state = 'ready' and f.format = 'pdf'
	);
$$;

alter function public._has_pdf (uuid, uuid, uuid) OWNER to "postgres";

revoke
execute on function public._has_pdf (uuid, uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- Make room for a file in a draft or a submitted paper, which the caller has been found able to
-- add to, returning the id to upload it under.
create or replace function public._add_file (
	_draft uuid,
	_submission uuid,
	_venue uuid,
	_kind uuid,
	_name text,
	_size bigint,
	_alternative boolean
) returns uuid language plpgsql security definer
set
	search_path='' as $function$
declare
	_caller uuid := (select auth.uid());
	_row public.venue_file_kinds;
	_ending text := lower(substring(_name from '\.([^.]+)$'));
	_format public.file_format;
	_id uuid;
begin
	_ending := case _ending when 'jpeg' then 'jpg' else _ending end;
	select f into _format from unnest(enum_range(null::public.file_format)) f where f::text = _ending;
	select * into _row from public.venue_file_kinds where id = _kind and venueid = _venue;
	if not found or _format is null or not public._takes_file(_row, _format, _size, _alternative) then
		raise exception 'The venue does not take that file' using errcode = 'RR060';
	end if;
	if _alternative and not public._has_pdf(_draft, _submission, _kind) then
		raise exception 'There is no PDF for this to be a version of' using errcode = 'RR060';
	end if;
	perform pg_advisory_xact_lock(hashtextextended('submission_files' || _caller::text, 0));
	if (select count(*) from public.submission_files where uploader = _caller and state = 'pending') >= 30 then
		raise exception 'Too many unfinished uploads' using errcode = 'RR061';
	end if;
	insert into public.submission_files (draft, submission, kind, alternative, original_name, size, format, uploader)
	values (_draft, _submission, _kind, _alternative, right(_name, 300), _size, _format, _caller)
	returning id into _id;
	return _id;
end;
$function$;

alter function public._add_file (uuid, uuid, uuid, uuid, text, bigint, boolean) OWNER to "postgres";

revoke
execute on function public._add_file (uuid, uuid, uuid, uuid, text, bigint, boolean)
from
	public,
	anon,
	authenticated,
	service_role;

-- Start a file for the caller's draft. The edge function calls this as the caller, then signs the
-- link; on its own it uploads nothing.
create or replace function public.start_file_upload (
	_draft uuid,
	_kind uuid,
	_name text,
	_size bigint,
	_alternative boolean default false
) returns uuid language plpgsql security definer
set
	search_path='' as $function$
declare
	_venue uuid;
begin
	select venue into _venue from public.submission_drafts where id = _draft and creator = (select auth.uid());
	if not found then
		raise exception 'Draft not found' using errcode = 'RR049';
	end if;
	return public._add_file(_draft, null, _venue, _kind, _name, _size, _alternative);
end;
$function$;

alter function public.start_file_upload (uuid, uuid, text, bigint, boolean) OWNER to "postgres";

revoke
execute on function public.start_file_upload (uuid, uuid, text, bigint, boolean)
from
	public,
	anon,
	service_role;

grant
execute on function public.start_file_upload (uuid, uuid, text, bigint, boolean) to authenticated;

create or replace function public._files_status (_submission uuid) returns public.paper_files_status language sql security definer stable
set
	search_path='' as $$
	select case
		when not s.hosted or s.stage not in ('submitted', 'returned', 'checked') or s.status <> 'reviewing' then 'closed'
		when not exists (
			select from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = s.id and a.approved and r.priority > 0
		) then 'open'
		when s.new_files_allowed then 'allowed'
		else 'locked'
	end::public.paper_files_status
	from public.submissions s
	where s.id = _submission;
$$;

alter function public._files_status (uuid) OWNER to "postgres";

revoke
execute on function public._files_status (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- For the paper's authors and the people editing it. Null for anyone else, since it says whether
-- anyone has been assigned.
create or replace function public.files_status (_submission uuid) returns public.paper_files_status language sql security definer stable
set
	search_path='' as $$
	select public._files_status(_submission)
	where public.isAuthor(_submission) or public._edits_submission(_submission);
$$;

alter function public.files_status (uuid) OWNER to "postgres";

revoke
execute on function public.files_status (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.files_status (uuid) to authenticated;

-- Whether a paper's files can be added to now. Once they lock, only the accessible version that
-- somebody has asked for can be.
create or replace function public._takes_new_file (
	_submission uuid,
	_kind uuid,
	_alternative boolean
) returns boolean language sql security definer stable
set
	search_path='' as $$
	select case public._files_status(_submission)
		when 'open' then true
		when 'allowed' then true
		when 'locked' then _alternative and exists (
			select from public.accessibility_requests r
			where r.submission = _submission and r.kind = _kind and r.state = 'open'
		)
		else false
	end;
$$;

alter function public._takes_new_file (uuid, uuid, boolean) OWNER to "postgres";

revoke
execute on function public._takes_new_file (uuid, uuid, boolean)
from
	public,
	anon,
	authenticated,
	service_role;

-- Start a new version of a submitted paper's file, or one it was submitted without.
create or replace function public.start_version_upload (
	_submission uuid,
	_kind uuid,
	_name text,
	_size bigint,
	_alternative boolean default false
) returns uuid language plpgsql security definer
set
	search_path='' as $function$
begin
	if not public.isAuthor(_submission) then
		raise exception 'Only a paper''s authors can add to its files' using errcode = '42501';
	end if;
	if not public._takes_new_file(_submission, _kind, _alternative) then
		raise exception 'This paper''s files are locked' using errcode = 'RR063';
	end if;
	if (
		select count(*) from public.submission_files
		where submission = _submission and kind = _kind and alternative = _alternative and state = 'ready'
	) >= 20 then
		raise exception 'This file has as many versions as it can' using errcode = 'RR064';
	end if;
	return public._add_file(
		null, _submission, (select venue from public.submissions where id = _submission), _kind, _name, _size, _alternative
	);
end;
$function$;

alter function public.start_version_upload (uuid, uuid, text, bigint, boolean) OWNER to "postgres";

revoke
execute on function public.start_version_upload (uuid, uuid, text, bigint, boolean)
from
	public,
	anon,
	service_role;

grant
execute on function public.start_version_upload (uuid, uuid, text, bigint, boolean) to authenticated;

-- Let a paper's authors send one new file although a reviewer is assigned, or stop letting them.
create or replace function public.allow_new_files (
	_submission uuid,
	_allow boolean,
	_messages jsonb default null
) returns void language plpgsql security definer
set
	search_path='' as $function$
begin
	if not public._edits_submission(_submission) then
		raise exception 'Only a paper''s editors can unlock its files' using errcode = '42501';
	end if;
	perform from public.submissions where id = _submission for update;
	-- Nothing to do if it is already so, or if its files are not locked in the first place.
	if public._files_status(_submission) <> (case when _allow then 'locked' else 'allowed' end)::public.paper_files_status then
		return;
	end if;
	update public.submissions set new_files_allowed = _allow where id = _submission;
	if _allow then
	perform public._use_messages(_messages, array['NewFilesAllowed'], (select auth.uid()));
		perform public._tell_authors(_submission, 'NewFilesAllowed', null, '');
	perform public._use_messages(null, '{}', null);
	end if;
end;
$function$;

alter function public.allow_new_files (uuid, boolean, jsonb) OWNER to "postgres";

revoke
execute on function public.allow_new_files (uuid, boolean, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.allow_new_files (uuid, boolean, jsonb) to authenticated;

-- What the caller's unfinished upload said it would be, for the edge function to compare with
-- what arrived.
create or replace function public.check_file_upload (_file uuid) returns table (format public.file_format, size bigint) language plpgsql security definer stable
set
	search_path='' as $function$
begin
	return query
	select f.format, f.size
	from public.submission_files f
	where f.id = _file and f.uploader = (select auth.uid()) and f.state = 'pending';
	if not found then
		raise exception 'File not found' using errcode = 'RR062';
	end if;
end;
$function$;

alter function public.check_file_upload (uuid) OWNER to "postgres";

revoke
execute on function public.check_file_upload (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.check_file_upload (uuid) to authenticated;

-- The edge function found the file to be what it said. In a draft it takes the place of the last.
-- In a submitted paper it is the next version: the files lock again, and everyone who can open it
-- is told. An accessible version answers a request for one, and otherwise counts as the new file
-- an editor allowed.
create or replace function public.finish_file_upload (_file uuid, _sha256 text) returns void language plpgsql security definer
set
	search_path='' as $function$
declare
	_row public.submission_files;
	_version integer := 1;
	_event text := 'NewFileVersion';
	_answers boolean := false;
begin
	-- One at a time per draft or paper, so that two uploads of a kind can't both stay or share a
	-- version, and a draft isn't submitted halfway through this.
	perform from public.submission_drafts d join public.submission_files f on f.draft = d.id
	where f.id = _file
	for update of d;
	perform from public.submissions s join public.submission_files f on f.submission = s.id
	where f.id = _file
	for update of s;
	select * into _row from public.submission_files where id = _file and state = 'pending' for update;
	if not found then
		raise exception 'File not found' using errcode = 'RR062';
	end if;
	if _row.submission is not null then
		-- Someone may have been assigned, or the paper withdrawn, while the file was on its way.
		if not public._takes_new_file(_row.submission, _row.kind, _row.alternative) or not exists (
			select from public.submissions s where s.id = _row.submission and _row.uploader = any (s.authors)
		) then
			raise exception 'This paper''s files are locked' using errcode = 'RR063';
		end if;
		select coalesce(max(version), 0) + 1 into _version
		from public.submission_files
		where submission = _row.submission and kind = _row.kind and alternative = _row.alternative and state = 'ready';
		if _version > 20 then
			raise exception 'This file has as many versions as it can' using errcode = 'RR064';
		end if;
	end if;
	-- The PDF may have been removed while this was on its way.
	if _row.alternative and not public._has_pdf(_row.draft, _row.submission, _row.kind) then
		raise exception 'There is no PDF for this to be a version of' using errcode = 'RR060';
	end if;
	update public.submission_files
	set state = 'ready', sha256 = _sha256, ready_at = now(), version = _version
	where id = _file;
	if _row.submission is null then
		delete from public.submission_files
		where draft = _row.draft and kind = _row.kind and state = 'ready' and id <> _file
			-- An accessible version stays while there is a PDF.
			and (alternative = _row.alternative or (alternative and _row.format <> 'pdf'));
		return;
	end if;

	if _row.alternative then
		_event := 'AccessibleVersionAdded';
		update public.accessibility_requests set state = 'added', closed_at = now()
		where submission = _row.submission and kind = _row.kind and state = 'open';
		_answers := found;
	end if;
	if not _answers then
		update public.submissions set new_files_allowed = false where id = _row.submission and new_files_allowed;
	end if;
	-- Everyone, so that being told doesn't say who asked for an accessible version.
	perform public._tell_handlers(_row.submission, _event);
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select distinct on (sc.id) _event, sc.id, null::uuid, v.id, sc.email, null, null,
		jsonb_build_array(s.title, v.title, coalesce(v.slug, v.id::text), s.id::text)
	from public.assignments a
	join public.roles r on r.id = a.role
	join public.scholars sc on sc.id = a.scholar
	join public.submissions s on s.id = a.submission
	join public.venues v on v.id = s.venue
	join public.venue_file_kinds k on k.id = _row.kind
	where a.submission = _row.submission and a.approved and r.priority > 0 and k.audience = 'assigned'
		and sc.email is not null and not public._is_recused(_row.submission, a.scholar);
end;
$function$;

alter function public.finish_file_upload (uuid, text) OWNER to "postgres";

revoke
execute on function public.finish_file_upload (uuid, text)
from
	public,
	anon,
	authenticated;

grant
execute on function public.finish_file_upload (uuid, text) to service_role;

-- Or found that it was not.
create or replace function public.reject_file_upload (_file uuid) returns void language sql security definer
set
	search_path='' as $$
	delete from public.submission_files where id = _file and state = 'pending';
$$;

alter function public.reject_file_upload (uuid) OWNER to "postgres";

revoke
execute on function public.reject_file_upload (uuid)
from
	public,
	anon,
	authenticated;

grant
execute on function public.reject_file_upload (uuid) to service_role;

--------------------------------------
-- Drafts' files
create or replace function public.draft_files (_draft uuid) returns table (
	id uuid,
	kind uuid,
	alternative boolean,
	original_name text,
	size bigint,
	format public.file_format,
	ready_at timestamp with time zone,
	acknowledged boolean
) language sql security definer stable
set
	search_path='' as $$
	select f.id, f.kind, f.alternative, f.original_name, f.size, f.format, f.ready_at, f.acknowledged_at is not null
	from public.submission_files f
	join public.submission_drafts d on d.id = f.draft
	where d.id = _draft and d.creator = (select auth.uid()) and f.state = 'ready';
$$;

alter function public.draft_files (uuid) OWNER to "postgres";

revoke
execute on function public.draft_files (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.draft_files (uuid) to authenticated;

-- An accessible version goes with the PDF it is a version of.
create or replace function public.remove_draft_file (_file uuid) returns void language plpgsql security definer
set
	search_path='' as $function$
declare
	_row public.submission_files;
begin
	delete from public.submission_files f using public.submission_drafts d
	where f.id = _file and f.state = 'ready' and d.id = f.draft and d.creator = (select auth.uid())
	returning f.* into _row;
	if not found then
		raise exception 'File not found' using errcode = 'RR062';
	end if;
	if not _row.alternative then
		delete from public.submission_files
		where draft = _row.draft and kind = _row.kind and alternative and state = 'ready';
	end if;
end;
$function$;

alter function public.remove_draft_file (uuid) OWNER to "postgres";

revoke
execute on function public.remove_draft_file (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.remove_draft_file (uuid) to authenticated;

-- Say whether the caller has read the report on a PDF in their draft. The report is made in their
-- browser and can't be checked here, so this asks nothing about what it found.
create or replace function public.acknowledge_report (_file uuid, _read boolean) returns void language plpgsql security definer
set
	search_path='' as $function$
begin
	update public.submission_files f
	set acknowledged_at = case when _read then coalesce(f.acknowledged_at, now()) end
	from public.submission_drafts d
	where f.id = _file and f.state = 'ready' and f.format = 'pdf'
		and d.id = f.draft and d.creator = (select auth.uid());
	if not found then
		raise exception 'File not found' using errcode = 'RR062';
	end if;
end;
$function$;

alter function public.acknowledge_report (uuid, boolean) OWNER to "postgres";

revoke
execute on function public.acknowledge_report (uuid, boolean)
from
	public,
	anon,
	service_role;

grant
execute on function public.acknowledge_report (uuid, boolean) to authenticated;

--------------------------------------
-- Opening
-- When the caller was assigned to a paper, or null if they aren't or are recused from it.
create or replace function public._assigned_since (_submission uuid) returns timestamp with time zone language sql security definer stable
set
	search_path='' as $$
	select min(coalesce(a.approved_at, a.created_at))
	from public.assignments a
	join public.roles r on r.id = a.role
	where a.submission = _submission and a.scholar = (select auth.uid()) and a.approved
		-- The top role is assigned without being asked.
		and (a.confirmed_at is not null or r.priority = 0)
		and not public.is_recused(_submission);
$$;

alter function public._assigned_since (uuid) OWNER to "postgres";

revoke
execute on function public._assigned_since (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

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

alter function public._can_open_file (public.submission_files) OWNER to "postgres";

revoke
execute on function public._can_open_file (public.submission_files)
from
	public,
	anon,
	authenticated,
	service_role;

-- What a file is called when it is saved. A submitted paper's says which paper, file and version
-- it is and not what its author called it, which often names them.
create or replace function public._file_name (_file public.submission_files) returns text language sql security definer stable
set
	search_path='' as $$
	select case
		when _file.draft is not null then _file.original_name
		else (
			select concat_ws(
				'-',
				nullif(btrim(regexp_replace(s.externalid, '[^[:alnum:]._]+', '-', 'g'), '-.'), ''),
				coalesce(nullif(btrim(left(regexp_replace(lower(k.name), '[^[:alnum:]]+', '-', 'g'), 60), '-'), ''), 'file'),
				case when _file.alternative then 'accessible' end,
				'v' || _file.version
			) || '.' || _file.format
			from public.submissions s, public.venue_file_kinds k
			where s.id = _file.submission and k.id = _file.kind
		)
	end;
$$;

alter function public._file_name (public.submission_files) OWNER to "postgres";

revoke
execute on function public._file_name (public.submission_files)
from
	public,
	anon,
	authenticated,
	service_role;

-- A submitted paper's files that the caller may open, by kind, its PDF or other file before any
-- accessible version, latest first. What the
-- author called one is only for those who may know who the authors are.
create or replace function public.paper_files (_submission uuid) returns table (
	id uuid,
	kind uuid,
	kind_name text,
	audience public.submission_question_audience,
	alternative boolean,
	version integer,
	name text,
	original_name text,
	size bigint,
	format public.file_format,
	ready_at timestamp with time zone,
	-- Whether it arrived after the caller was assigned
	since_assigned boolean
) language sql security definer stable
set
	search_path='' as $$
	select f.id, k.id, k.name, k.audience, f.alternative, f.version, public._file_name(f),
		case when public.can_see_submission_authors(_submission) then nullif(f.original_name, '') end,
		f.size, f.format, f.ready_at,
		coalesce(f.ready_at > public._assigned_since(_submission), false)
	from public.submission_files f
	join public.venue_file_kinds k on k.id = f.kind
	where f.submission = _submission and public._can_open_file(f)
	order by k.retired, k.rank, k.id, f.alternative, f.version desc;
$$;

alter function public.paper_files (uuid) OWNER to "postgres";

revoke
execute on function public.paper_files (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_files (uuid) to authenticated;

-- Agree to the caller opening a file, and log it, in one step, so that no link is signed for a
-- download the log does not have. Returns the name it saves under.
create or replace function public.open_file (_file uuid) returns table (name text) language plpgsql security definer
set
	search_path='' as $function$
declare
	_row public.submission_files;
begin
	select * into _row from public.submission_files where id = _file;
	-- The same answer for a file that is not there and one that is not theirs.
	if not found or not public._can_open_file(_row) then
		raise exception 'File not found' using errcode = 'RR062';
	end if;
	insert into public.file_downloads (file, scholar) values (_file, (select auth.uid()));
	return query select public._file_name(_row);
end;
$function$;

alter function public.open_file (uuid) OWNER to "postgres";

revoke
execute on function public.open_file (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.open_file (uuid) to authenticated;

-- Who opened a paper's files, latest first, for a steward tracing a leak. It names the paper's
-- reviewers, so not for one who wrote it, has a conflict with it, or is reviewing it.
create or replace function public.file_download_log (_venue uuid, _manuscript text) returns table (
	id uuid,
	file text,
	scholar uuid,
	at timestamp with time zone
) language plpgsql security definer stable
set
	search_path='' as $function$
declare
	_submission uuid;
begin
	if not public.isSteward() then
		raise exception 'Only stewards can see who opened files' using errcode = '42501';
	end if;
	select s.id into _submission
	from public.submissions s
	where s.venue = _venue and s.hosted and lower(s.externalid) = lower(btrim(_manuscript));
	if not found then
		raise exception 'No paper here has that ID' using errcode = 'RR065';
	end if;
	if public.is_recused(_submission) or exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.scholar = (select auth.uid()) and a.approved and r.priority > 0
	) then
		raise exception 'Another steward has to look this up' using errcode = 'RR066';
	end if;
	return query
	select d.id, public._file_name(f), d.scholar, d.at
	from public.file_downloads d
	join public.submission_files f on f.id = d.file
	where f.submission = _submission
	order by d.at desc, d.id;
end;
$function$;

alter function public.file_download_log (uuid, text) OWNER to "postgres";

revoke
execute on function public.file_download_log (uuid, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.file_download_log (uuid, text) to authenticated;

--------------------------------------
-- Asking for an accessible version
-- Ask a paper's authors and editor for a version of a PDF that the caller can read. Only for someone
-- assigned to it who can open the PDF. Nothing kept or sent says who asked, including that an
-- editor who asked is emailed like any other.
create or replace function public.request_accessible_version (_submission uuid, _kind uuid) returns void language plpgsql security definer
set
	search_path='' as $function$
begin
	if public._assigned_since(_submission) is null or not exists (
		select from public.submission_files f
		where f.submission = _submission and f.kind = _kind and f.format = 'pdf' and not f.alternative
			and public._can_open_file(f)
	) then
		raise exception 'File not found' using errcode = 'RR062';
	end if;
	if public._files_status(_submission) = 'closed' then
		raise exception 'This paper is no longer under review' using errcode = 'RR068';
	end if;
	insert into public.accessibility_requests (submission, kind) values (_submission, _kind)
	on conflict do nothing;
	if not found then
		raise exception 'Someone has already asked' using errcode = 'RR069';
	end if;
	perform public._tell_authors(_submission, 'AccessibleVersionRequested', null, '');
	perform public._tell_handlers(_submission, 'AccessibleVersionRequested');
end;
$function$;

alter function public.request_accessible_version (uuid, uuid) OWNER to "postgres";

revoke
execute on function public.request_accessible_version (uuid, uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.request_accessible_version (uuid, uuid) to authenticated;

-- Close a paper's open request without an accessible version.
create or replace function public.close_accessibility_request (_submission uuid) returns void language plpgsql security definer
set
	search_path='' as $function$
begin
	if not public._edits_submission(_submission) then
		raise exception 'Only a paper''s editors can close a request' using errcode = '42501';
	end if;
	update public.accessibility_requests set state = 'closed', closed_at = now()
	where submission = _submission and state = 'open';
end;
$function$;

alter function public.close_accessibility_request (uuid) OWNER to "postgres";

revoke
execute on function public.close_accessibility_request (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.close_accessibility_request (uuid) to authenticated;

-- The latest request about a paper under review, for its authors, the people editing it, and
-- anyone assigned who can open what was asked about. Dated only by the day, since the time could
-- point to who was at work then.
create or replace function public.accessibility_request (_submission uuid) returns table (
	kind uuid,
	state public.accessibility_request_state,
	asked_on date
) language sql security definer stable
set
	search_path='' as $$
	select r.kind, r.state, r.created_at::date
	from public.accessibility_requests r
	where r.submission = _submission and public._files_status(_submission) <> 'closed'
		and (
			public.isAuthor(_submission)
			or public._edits_submission(_submission)
			or exists (
				select from public.submission_files f
				where f.submission = _submission and f.kind = r.kind and public._can_open_file(f)
			)
		)
	order by r.state = 'open' desc, r.closed_at desc
	limit 1;
$$;

alter function public.accessibility_request (uuid) OWNER to "postgres";

revoke
execute on function public.accessibility_request (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.accessibility_request (uuid) to authenticated;
