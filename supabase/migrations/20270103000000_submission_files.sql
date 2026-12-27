-- Authors upload the files a venue takes, to a private bucket (#59, #292).

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
	'submission-files', 'submission-files', false, 52428800,
	array[
		'application/pdf',
		'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
		'application/vnd.oasis.opendocument.text',
		'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
		'text/csv', 'text/plain', 'image/png', 'image/jpeg', 'application/zip'
	]
);

--------------------------------------
-- A kind that papers have is retired rather than deleted.
alter table public.venue_file_kinds add column retired boolean not null default false;

alter table public.venue_file_kinds drop constraint venue_file_kinds_venue_rank_unique;

create unique index venue_file_kinds_venue_rank_index on public.venue_file_kinds using btree (venueid, rank)
where
	not retired;

drop index public.venue_file_kinds_name_index;

create unique index venue_file_kinds_name_index on public.venue_file_kinds using btree (venueid, lower(btrim(name)))
where
	not retired;

drop policy "only admins can delete file kinds" on public.venue_file_kinds;

revoke delete on table public.venue_file_kinds
from
	authenticated;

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
		if not exists (select from public.venue_file_kinds where venueid = _venue and not retired) then
			insert into public.venue_file_kinds (venueid, name, formats, required, audience, rank)
			values (_venue, 'Manuscript', '{pdf}', true, 'assigned', 0);
		end if;
	end if;
	update public.venues set hosts_reviews = _hosts where id = _venue;
end;
$function$;

--------------------------------------
-- Submitting a paper takes its files with it.
create or replace function public.submit_draft (_draft uuid, _revision integer) returns jsonb language plpgsql security definer
set
	search_path='' as $function$
declare
	_caller uuid := (select auth.uid());
	_d public.submission_drafts;
	_v public.venues;
	_cost integer;
	_authors uuid[];
	_payments integer[];
	_externalid text;
	_transactions uuid[];
	_submission uuid;
begin
	if _caller is null then
		raise exception 'Authentication required' using errcode = '42501';
	end if;
	select * into _d from public.submission_drafts where id = _draft and creator = _caller for update;
	if not found then
		raise exception 'Draft not found' using errcode = 'RR049';
	end if;
	if _d.revision <> _revision then
		raise exception 'This draft was changed somewhere else' using errcode = 'RR050';
	end if;

	select * into _v from public.venues where id = _d.venue;
	if public.isVenueInactive(_v.id) then
		raise exception 'This venue is inactive' using errcode = 'RR028';
	end if;
	if not _v.hosts_reviews then
		raise exception 'This venue does not review papers here' using errcode = 'RR047';
	end if;

	select submission_cost into _cost
	from public.submission_types where id = _d.submission_type and venue = _v.id;
	if _cost is null or btrim(_d.title) = '' or btrim(_d.abstract) = '' then
		raise exception 'A submission needs a type, a title and an abstract' using errcode = 'RR051';
	end if;
	if _d.previous is not null and not exists (
		select from public.submissions s
		where s.id = _d.previous and s.venue = _v.id and _caller = any (s.authors)
	) then
		raise exception 'That is not an earlier submission of yours here' using errcode = 'RR051';
	end if;

	-- Everyone without an account is emailed, at an address the submitter typed, so the list is
	-- bounded.
	if jsonb_array_length(_d.people) > 100 then
		raise exception 'A paper lists at most 100 authors' using errcode = 'RR051';
	end if;

	-- Who wrote it, and who pays. Only someone with an account can be charged.
	if exists (
		select from jsonb_to_recordset(_d.people) as p (scholar uuid, name text, email text, affiliation text, payment integer)
		where p.scholar is null and (
			coalesce(btrim(p.name), '') = ''
			or char_length(p.name) > 200
			or char_length(p.affiliation) > 300
			or char_length(p.email) > 320
			or coalesce(btrim(p.email), '') !~ '^[^@\s,]+@[^@\s,]+\.[^@\s,]+$'
		)
	) then
		raise exception 'An author without an account needs a name and an email address' using errcode = 'RR051';
	end if;
	if exists (
		select from jsonb_to_recordset(_d.people) as p (scholar uuid, email text)
		group by coalesce(p.scholar::text, lower(btrim(p.email)))
		having count(*) > 1
	) then
		raise exception 'A submission cannot list the same author more than once' using errcode = 'RR008';
	end if;
	if exists (
		select from jsonb_to_recordset(_d.people) as p (scholar uuid, payment integer)
		where p.payment < 0 or (p.scholar is null and coalesce(p.payment, 0) <> 0)
	) then
		raise exception 'Only an author with an account can pay' using errcode = 'RR007';
	end if;
	select array_agg(p.scholar order by p.ordinality), array_agg(coalesce(p.payment, 0) order by p.ordinality)
	into _authors, _payments
	from rows from (jsonb_to_recordset(_d.people) as (scholar uuid, payment integer)) with ordinality as p
	where p.scholar is not null;
	if _authors is null or not (_caller = any (_authors)) then
		raise exception 'Only one of its authors can submit a paper' using errcode = 'RR009';
	end if;
	if (select sum(x) from unnest(_payments) x) <> _cost then
		raise exception 'Author payments must add up to the submission cost of %', _cost using errcode = 'RR007';
	end if;

	-- A choice whose options have changed since it was answered needs answering again.
	if exists (
		select from public.submission_questions q
		where q.venueid = _v.id and q.required and not public._is_answer(q, _d.answers ->> q.id::text)
	) then
		raise exception 'The venue''s questions need answers' using errcode = 'RR051';
	end if;

	-- An upload that has not finished is not a file yet. What the venue takes may have changed
	-- since one was uploaded.
	if exists (
		select from public.venue_file_kinds k
		where k.venueid = _v.id and k.required and not k.retired and not exists (
			select from public.submission_files f where f.draft = _draft and f.kind = k.id and f.state = 'ready'
		)
	) or exists (
		select from public.submission_files f
		join public.venue_file_kinds k on k.id = f.kind
		where f.draft = _draft and f.state = 'ready' and not public._takes_file(k, f.format, f.size)
	) then
		raise exception 'The venue needs files that it takes' using errcode = 'RR051';
	end if;

	_externalid := public._next_manuscript_id(_v.id, _d.previous);
	_transactions := public._charge_authors(
		_caller, _v.id, _v.currency, _authors, _payments, 'Payment for submission ' || _externalid
	);

	-- Closed to volunteers, so that nobody reads the abstract before an editor has seen it.
	insert into public.submissions (
		venue, externalid, previousid, previous, submission_type,
		authors, payments, transactions, title, abstract, expertise, note,
		hosted, stage, submitter, offers_closed
	) values (
		_v.id, _externalid, (select s.externalid from public.submissions s where s.id = _d.previous),
		_d.previous, _d.submission_type, _authors, _payments, _transactions, btrim(_d.title),
		btrim(_d.abstract), nullif(btrim(_d.expertise), ''), nullif(btrim(_d.note), ''),
		true, 'submitted', _caller, true
	) returning id into _submission;
	update public.transactions set submission = _submission where id = any (_transactions);

	insert into public.submission_people (submission, position, scholar, name, email, affiliation)
	select _submission, p.ordinality, p.scholar,
		case when p.scholar is null then btrim(p.name) else '' end,
		case when p.scholar is null then lower(btrim(p.email)) end,
		case when p.scholar is null then coalesce(btrim(p.affiliation), '') else '' end
	from rows from (
		jsonb_to_recordset(_d.people) as (scholar uuid, name text, email text, affiliation text)
	) with ordinality as p;

	perform public._invite_author(p.id)
	from public.submission_people p
	where p.submission = _submission and p.scholar is null;

	insert into public.submission_answers (submission, question, kind, prompt, answer, audience, rank)
	select _submission, q.id, q.kind, q.prompt, _d.answers ->> q.id::text, q.audience, q.rank
	from public.submission_questions q
	where q.venueid = _v.id and public._is_answer(q, _d.answers ->> q.id::text);

	update public.submission_files set submission = _submission, draft = null
	where draft = _draft and state = 'ready';
	-- Any upload still under way goes with the draft.
	delete from public.submission_drafts where id = _draft;

	return jsonb_build_object(
		'submission_id', _submission,
		'externalid', _externalid,
		'editor', public._seat_editor(_submission)
	);
end;
$function$;

--------------------------------------
-- Erasure and export cover files.
create or replace function public.forget_scholar (_scholar uuid) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_placeholder text := 'erased-' || _scholar || '@invalid';
	_emails int;
	_copied int;
	_audit int;
	_old_email text;
	-- How many ORCID mirror rows went with them. Always 0 or 1; reported because the
	-- receipt is what an erasure request is answered with.
	_orcid integer := 0;
begin
	if _scholar is null then
		raise exception 'forget_scholar requires a scholar id';
	end if;

	-- Captured BEFORE the scholars row below is scrubbed. Mail where this scholar was
	-- merely copied, or was the person replies went to, is reachable only by address:
	-- emails.cc and emails.reply_to hold addresses, and neither is matched by the
	-- scholar/sender scrub further down.
	select email into _old_email from public.scholars where id = _scholar;

	-- The identity behind the account. The row stays so the foreign keys hold, but
	-- nothing in it points at a person any more, and the credentials are destroyed
	-- so the account cannot be used again.
	update auth.users
	set
		email = _placeholder,
		phone = null,
		encrypted_password = null,
		raw_user_meta_data = '{}'::jsonb,
		raw_app_meta_data = '{}'::jsonb,
		confirmation_token = '',
		recovery_token = '',
		email_change = ''
	where id = _scholar;

	-- ORCID is the login identity; `status` is free text the scholar wrote about
	-- themselves and can name anyone.
	update public.scholars
	set
		name = null,
		email = null,
		orcid = null,
		-- Erasure destroys the identity, so it must destroy the privilege with it. A
		-- tombstone that is still a steward appears on the public /about list as
		-- "anonymous", still satisfies isSteward(), and would satisfy set_steward's
		-- last-steward guard on behalf of a uuid nobody can sign into — letting the
		-- last real steward be demoted while nobody is left who can act.
		steward = false,
		-- Emptied rather than nulled: `status` is NOT NULL. It is free text the
		-- scholar wrote about themselves and can name anyone, so it has to go.
		status = '',
		-- The same holds for what they said they can evaluate.
		topics = '',
		methods = '',
		available = false
	where id = _scholar;

	-- What they wrote when offering to review: free text, like the status, about a paper.
	-- The offers themselves stay, as the rest of their assignments do.
	delete from public.offer_expertise e using public.assignments a
	where e.assignment = a.id and a.scholar = _scholar;

	-- Papers they had begun and not submitted. Nobody else has ever seen them.
	delete from public.submission_drafts where creator = _scholar;

	-- Files on submitted papers stay for their other authors, but not who sent them or what they
	-- called them, which is often their name. Nor what they opened.
	update public.submission_files set uploader = null, original_name = '' where uploader = _scholar;
	update public.file_downloads set scholar = null where scholar = _scholar;

	-- Invitations to link this account, or sent to their address. The messages are attributed to
	-- nobody and hold a working link, so the pass over emails below would miss them.
	update public.emails
	set
		email = _placeholder,
		args = '[]'::jsonb
	where event in ('AuthorInvited', 'SubmissionWithdrawn', 'AuthorRemoved') and scholar is null and (
		lower(email) = lower(_old_email)
		or id in (
			select i.email_id from public.author_invitations i
			join public.submission_people p on p.id = i.person
			where p.scholar = _scholar
		)
	);
	delete from public.author_invitations i using public.submission_people p
	where p.id = i.person and (p.scholar = _scholar or lower(p.email) = lower(_old_email));

	-- Requests to change a paper's authors keep the list before and after: their entry in each goes,
	-- and so does the reason they wrote for any of their own.
	update public.author_change_requests r
	set
		previous = public._without_contact(r.previous, _scholar, _old_email),
		people = public._without_contact(r.people, _scholar, _old_email),
		reason = case when r.proposer = _scholar then '' else r.reason end
	where r.proposer = _scholar
		or r.previous <> public._without_contact(r.previous, _scholar, _old_email)
		or r.people <> public._without_contact(r.people, _scholar, _old_email);

	-- Where someone listed them as an author by address, before or without an account. The entry
	-- stays, blank, so that the other authors keep their order.
	if _old_email is not null then
		update public.submission_people
		set name = '', email = null, affiliation = ''
		where lower(email) = lower(_old_email);

		update public.submission_drafts d
		set people = (
			select coalesce(jsonb_agg(p.value order by p.ordinality), '[]'::jsonb)
			from jsonb_array_elements(d.people) with ordinality as p
			where lower(coalesce(p.value ->> 'email', '')) <> lower(_old_email)
		)
		where position(lower(_old_email) in lower(d.people::text)) > 0;
	end if;

	-- The verification email itself. It is attributed to NOBODY — null scholar, null sender,
	-- so that no branch of the emails SELECT policy matches it and the requester cannot read
	-- the token back out of `args` — which means the redaction pass below, keyed on exactly
	-- those two columns, has never touched it. An erased scholar's unverified candidate
	-- address therefore survived in `email`, and the raw verification URL in `args`,
	-- indefinitely. email_verifications.email_id is what makes it findable (#27).
	--
	-- Runs BEFORE the delete below, because it reads the row being deleted.
	update public.emails
	set
		email = _placeholder,
		args = '[]'::jsonb
	where
		id in (
			select email_id from public.email_verifications
			where scholar = _scholar and email_id is not null
		);

	-- A pending verification holds an address that was never even confirmed.
	delete from public.email_verifications where scholar = _scholar;

	-- The ORCID mirror: a cached copy of their name's worth of public record --
	-- affiliation, keywords, recent publications. A hard DELETE rather than a scrub,
	-- and the one table here that gets one, because it is DERIVED: nothing references
	-- it and it can be rebuilt by re-fetching, so there is no reason to keep a husk.
	--
	-- The foreign key is ON DELETE CASCADE and that is NOT enough on its own. Erasure
	-- anonymises the scholar row in place rather than deleting it, so no cascade ever
	-- fires -- the same reason email_verifications is deleted by hand above.
	--
	-- The scholars UPDATE below nulls `orcid`, which is what stops the row coming back:
	-- claim_orcid_refresh skips a scholar with no iD, and the edge function re-reads the
	-- iD before writing, so a batch claimed moments before this runs writes nothing.
	with dropped as (
		delete from public.orcid_profiles where scholar = _scholar returning 1
	) select count(*) into _orcid from dropped;

	-- Queued and sent mail carries the address and, in `args`, rendered values that
	-- can include their name. The row stays as evidence that a message was sent;
	-- its contents do not.
	update public.emails
	set
		email = _placeholder,
		subject = null,
		message = null,
		args = '[]'::jsonb,
		-- Mail addressed TO this scholar may also have copied others and named a third
		-- party as its reply address. Neither belongs to the erased scholar, but both are
		-- contents of a message whose contents are being destroyed.
		cc = null,
		reply_to = null
	where scholar = _scholar or sender = _scholar;
	get diagnostics _emails = row_count;

	-- Mail about SOMEBODY ELSE that merely copied this scholar, or that replied to them.
	-- The rest of the row belongs to other people and stays; only this scholar's address
	-- leaves it. Without this pass an erased address survived indefinitely in notices about
	-- other scholars — the exact thing erasure exists to prevent.
	if _old_email is not null then
		update public.emails
		set
			cc = nullif(array_remove(cc, _old_email), '{}'::text[]),
			-- One address, or several joined by commas (venue_reply_to): the others stay.
			reply_to = nullif(array_to_string(array(
				select u.address
				from unnest(string_to_array(reply_to, ', ')) with ordinality as u (address, position)
				where lower(u.address) <> lower(_old_email)
				order by u.position
			), ', '), '')
		where (cc is not null and _old_email = any (cc))
			or lower(_old_email) = any (string_to_array(lower(reply_to), ', '));
		get diagnostics _copied = row_count;

		-- A venue may have named their address as one of its own. With none left, its replies go
		-- back to its first admin.
		update public.venues
		set reply_emails = array(
			select u.address
			from unnest(reply_emails) with ordinality as u (address, position)
			where lower(u.address) <> lower(_old_email)
			order by u.position
		)
		where lower(_old_email) = any (string_to_array(lower(array_to_string(reply_emails, ',')), ','));
	else
		_copied := 0;
	end if;

	-- audit_log keeps WHOLE rows, so every edit this scholar's profile ever
	-- received contains their name and address. Scrub the payloads and the actor,
	-- leaving which table changed and when — the append-only guard permits exactly
	-- this much and nothing more.
	perform set_config('app.erasure', 'on', true);

	update public.audit_log
	set
		before = case when before is not null then '{}'::jsonb end,
		after = case when after is not null then '{}'::jsonb end
	where tbl = 'scholars' and row_id = _scholar;
	get diagnostics _audit = row_count;

	update public.audit_log set actor = null where actor = _scholar;

	-- token_events.actor is the only field here that names a person; the ownership
	-- columns are left untouched, because the ledger is reconstructed from them.
	update public.token_events set actor = null where actor = _scholar;

	perform set_config('app.erasure', '', true);

	insert into public.erasures (subject, completed_at)
	values (_scholar, now())
	on conflict (subject) do update set completed_at = now();

	return jsonb_build_object(
		'scholar', _scholar,
		'emails_scrubbed', _emails,
		-- Reported separately from emails_scrubbed: these rows were not scrubbed, only
		-- de-addressed, and the receipt should not imply that mail about other people was
		-- emptied out.
		'emails_uncopied', _copied,
		'audit_payloads_scrubbed', _audit,
		'orcid_profile_deleted', _orcid
	);
end;
$$;

create or replace function public.export_scholar_data (_scholar uuid default null) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_target uuid := coalesce(_scholar, _caller);
	_target_email text;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if _target <> _caller and not public.isSteward() then
		raise exception 'You can only export your own data' using errcode = 'RR006';
	end if;

	-- Resolved once rather than per row: emails.cc holds addresses, not ids.
	select email into _target_email from public.scholars s where s.id = _target;

	return jsonb_build_object(
		'exported_at', now(),
		'scholar', (select to_jsonb(s) from public.scholars s where s.id = _target),
		'volunteering', (select coalesce(jsonb_agg(to_jsonb(v)), '[]'::jsonb) from public.volunteers v where v.scholarid = _target),
		'submissions', (select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) from public.submissions x where _target = any (x.authors)),
		-- Only their writer may read drafts, so an export a steward runs for someone gets null.
		'submission_drafts', case when _target = _caller then
			(select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) from public.submission_drafts d where d.creator = _target) end,
		'submission_files', (select coalesce(jsonb_agg(to_jsonb(f)), '[]'::jsonb) from public.submission_files f
			where f.uploader = _target and (f.draft is null or _target = _caller)),
		'file_downloads', (select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb) from public.file_downloads l
			where l.scholar = _target),
		-- Their own entry on each paper, not their co-authors' addresses.
		'authorship', (select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) from public.submission_people p
			where p.scholar = _target or lower(p.email) = lower(_target_email)),
		'submission_answers', (select coalesce(jsonb_agg(to_jsonb(w)), '[]'::jsonb)
			from public.submission_answers w join public.submissions x on x.id = w.submission where _target = any (x.authors)),
		-- Not the author lists, which hold their co-authors' addresses.
		'author_change_requests', (select coalesce(jsonb_agg(to_jsonb(q) - 'people' - 'previous' - 'decider'), '[]'::jsonb)
			from public.author_change_requests q where q.proposer = _target),
		'assignments', (select coalesce(jsonb_agg(to_jsonb(a)), '[]'::jsonb) from public.assignments a where a.scholar = _target),
		-- What they said they could evaluate when offering, kept apart from the assignment.
		'offer_expertise', (select coalesce(jsonb_agg(to_jsonb(e)), '[]'::jsonb)
			from public.offer_expertise e join public.assignments a on a.id = e.assignment where a.scholar = _target),
		'conflicts', (select coalesce(jsonb_agg(to_jsonb(c)), '[]'::jsonb) from public.conflicts c where c.scholarid = _target),
		'supported_proposals', (select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) from public.supporters p where p.scholarid = _target),
		'thanks_written', (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.thanks t where t.author = _target),
		'transactions', (select coalesce(jsonb_agg(to_jsonb(t) order by t.seq), '[]'::jsonb) from public.transactions t
			where t.creator = _target or t.from_scholar = _target or t.to_scholar = _target),
		'tokens_held', (select coalesce(jsonb_object_agg(currency, n), '{}'::jsonb)
			from (select currency, count(*) as n from public.tokens where scholar = _target group by currency) c),
		-- The ledger makes this possible for the first time: before token_events
		-- there was no record of where a scholar's tokens had been.
		'token_history', (select coalesce(jsonb_agg(to_jsonb(e) order by e.seq), '[]'::jsonb)
			from public.token_events e where e.scholar = _target or e.prev_scholar = _target),
		-- Addressed to them, or copied on it. `m.scholar` names only the To recipient, so
		-- before the cc branch a scholar's own export said nothing about notices they
		-- actually received. SECURITY DEFINER, so this scan is not limited by the emails
		-- SELECT policy — which is what lets it report mail the scholar received but cannot
		-- read the row for. Still only the event and the time: the export says what
		-- arrived, not what it said.
		'emails_received', (select coalesce(jsonb_agg(jsonb_build_object('event', m.event, 'time_sent', m.time_sent)), '[]'::jsonb)
			from public.emails m
			where m.scholar = _target
				or (_target_email is not null and m.cc is not null and _target_email = any (m.cc))),
		-- Which notices they have silenced. Small, but it is a preference they set, and so
		-- part of what the platform holds about them.
		'notification_settings', (select coalesce(jsonb_agg(to_jsonb(n)), '[]'::jsonb)
			from public.notification_settings n where n.scholar = _target),
		-- The ORCID mirror. Arguably redundant -- it is a copy of their own public ORCID
		-- record, which they can get from ORCID -- but the promise is everything the
		-- platform holds about them, the platform holds this, and an export that quietly
		-- omitted a section their profile page displays would be a broken promise found
		-- by whoever compared the two.
		'orcid_profile', (select to_jsonb(p) from public.orcid_profiles p where p.scholar = _target)
	);
end;
$$;

--------------------------------------
-- Hourly, at a minute no other job uses.
select
	cron.schedule ('sweep-files', '23 * * * *', $$select private.sweep_files()$$);
