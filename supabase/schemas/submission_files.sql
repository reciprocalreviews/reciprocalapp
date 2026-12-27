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

create table if not exists public.submission_files (
	-- Also the file's name in storage
	id uuid default gen_random_uuid() not null primary key,
	-- What it belongs to: a draft, and then the paper the draft becomes
	draft uuid default null references public.submission_drafts (id) on delete cascade,
	submission uuid default null references public.submissions (id) on delete cascade,
	kind uuid not null references public.venue_file_kinds (id),
	-- Counts up as authors replace a submitted file. A draft keeps only its latest.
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
	constraint submission_files_owner_check check (num_nonnulls (draft, submission)=1),
	constraint submission_files_ready_check check (
		state='pending'
		or (
			sha256 is not null
			and ready_at is not null
		)
	),
	constraint submission_files_version_unique unique (submission, kind, version)
);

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

create index deleted_files_waiting_index on public.deleted_files using btree (removable_at)
where
	removed_at is null;

--------------------------------------
-- Security
alter table public.submission_files OWNER to postgres;

alter table public.file_downloads OWNER to postgres;

alter table public.deleted_files OWNER to postgres;

alter table public.submission_files ENABLE row LEVEL SECURITY;

alter table public.file_downloads ENABLE row LEVEL SECURITY;

alter table public.deleted_files ENABLE row LEVEL SECURITY;

revoke all on table public.submission_files,
public.file_downloads,
public.deleted_files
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
-- Whether a kind takes a file like this one.
create or replace function public._takes_file (
	_kind public.venue_file_kinds,
	_format public.file_format,
	_size bigint
) returns boolean language sql immutable
set
	search_path='' as $$
	select not _kind.retired and _format = any (_kind.formats) and _size between 1 and _kind.max_mb * 1048576::bigint;
$$;

alter function public._takes_file (
	public.venue_file_kinds,
	public.file_format,
	bigint
) OWNER to "postgres";

revoke
execute on function public._takes_file (
	public.venue_file_kinds,
	public.file_format,
	bigint
)
from
	public,
	anon,
	authenticated,
	service_role;

-- Make room for a file in the caller's draft, returning the id to upload it under. The edge
-- function calls this as the caller, then signs the link; on its own it uploads nothing.
create or replace function public.start_file_upload (_draft uuid, _kind uuid, _name text, _size bigint) returns uuid language plpgsql security definer
set
	search_path='' as $function$
declare
	_caller uuid := (select auth.uid());
	_venue uuid;
	_row public.venue_file_kinds;
	_ending text := lower(substring(_name from '\.([^.]+)$'));
	_format public.file_format;
	_id uuid;
begin
	select venue into _venue from public.submission_drafts where id = _draft and creator = _caller;
	if not found then
		raise exception 'Draft not found' using errcode = 'RR049';
	end if;
	_ending := case _ending when 'jpeg' then 'jpg' else _ending end;
	select f into _format from unnest(enum_range(null::public.file_format)) f where f::text = _ending;
	select * into _row from public.venue_file_kinds where id = _kind and venueid = _venue;
	if not found or _format is null or not public._takes_file(_row, _format, _size) then
		raise exception 'The venue does not take that file' using errcode = 'RR060';
	end if;
	perform pg_advisory_xact_lock(hashtextextended('submission_files' || _caller::text, 0));
	if (select count(*) from public.submission_files where uploader = _caller and state = 'pending') >= 30 then
		raise exception 'Too many unfinished uploads' using errcode = 'RR061';
	end if;
	insert into public.submission_files (draft, kind, original_name, size, format, uploader)
	values (_draft, _kind, right(_name, 300), _size, _format, _caller)
	returning id into _id;
	return _id;
end;
$function$;

alter function public.start_file_upload (uuid, uuid, text, bigint) OWNER to "postgres";

revoke
execute on function public.start_file_upload (uuid, uuid, text, bigint)
from
	public,
	anon,
	service_role;

grant
execute on function public.start_file_upload (uuid, uuid, text, bigint) to authenticated;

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

-- The edge function found the file to be what it said. It takes the place of the draft's last.
create or replace function public.finish_file_upload (_file uuid, _sha256 text) returns void language plpgsql security definer
set
	search_path='' as $function$
declare
	_row public.submission_files;
begin
	-- One at a time per draft, so that two uploads of a kind can't both stay, and a paper isn't
	-- submitted halfway through this.
	perform from public.submission_drafts d join public.submission_files f on f.draft = d.id
	where f.id = _file
	for update of d;
	update public.submission_files
	set state = 'ready', sha256 = _sha256, ready_at = now()
	where id = _file and state = 'pending'
	returning * into _row;
	if not found then
		raise exception 'File not found' using errcode = 'RR062';
	end if;
	delete from public.submission_files
	where draft = _row.draft and kind = _row.kind and state = 'ready' and id <> _file;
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
	original_name text,
	size bigint,
	format public.file_format,
	ready_at timestamp with time zone
) language sql security definer stable
set
	search_path='' as $$
	select f.id, f.kind, f.original_name, f.size, f.format, f.ready_at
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

create or replace function public.remove_draft_file (_file uuid) returns void language plpgsql security definer
set
	search_path='' as $function$
begin
	delete from public.submission_files f using public.submission_drafts d
	where f.id = _file and f.state = 'ready' and d.id = f.draft and d.creator = (select auth.uid());
	if not found then
		raise exception 'File not found' using errcode = 'RR062';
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

--------------------------------------
-- Opening
-- Whether the caller may open a file. A draft's is its writer's alone, like the draft.
create or replace function public._can_open_file (_file public.submission_files) returns boolean language sql security definer stable
set
	search_path='' as $$
	select _file.state = 'ready' and exists (
		select from public.submission_drafts d
		where d.id = _file.draft and d.creator = (select auth.uid())
	);
$$;

alter function public._can_open_file (public.submission_files) OWNER to "postgres";

revoke
execute on function public._can_open_file (public.submission_files)
from
	public,
	anon,
	authenticated,
	service_role;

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
	return query select _row.original_name;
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
