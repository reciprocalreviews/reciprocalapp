-- Open a submitted paper's files, and add new versions of them (#59, #292).

-- When an assignment was approved, which decides the versions its holder may open.
alter table public.assignments add column approved_at timestamp with time zone default null;

-- approved_at is this trigger's alone: whatever a client sends for it is replaced.
create or replace function public.stamp_assignment_approval () returns trigger language plpgsql security invoker
set
	search_path='' as $$
begin
	if not new.approved then
		new.approved_at := null;
	elsif tg_op = 'UPDATE' and old.approved then
		new.approved_at := old.approved_at;
	else
		new.approved_at := now();
	end if;
	return new;
end;
$$;

alter function public.stamp_assignment_approval () OWNER to "postgres";

revoke
execute on function public.stamp_assignment_approval ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger stamp_assignment_approval
before insert or update on public.assignments for each row
execute function public.stamp_assignment_approval ();

alter table public.submissions add column new_files_allowed boolean not null default false;

create type public.paper_files_status as enum('open', 'locked', 'allowed', 'closed');

alter type public.paper_files_status OWNER to "postgres";

-- A version is given when an upload is found good, so only finished ones have to differ.
alter table public.submission_files drop constraint submission_files_version_unique;

create unique index submission_files_version_index on public.submission_files using btree (submission, kind, version)
where
	state='ready';

-- Make room for a file in a draft or a submitted paper, which the caller has been found able to
-- add to, returning the id to upload it under.
create or replace function public._add_file (
	_draft uuid,
	_submission uuid,
	_venue uuid,
	_kind uuid,
	_name text,
	_size bigint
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
	if not found or _format is null or not public._takes_file(_row, _format, _size) then
		raise exception 'The venue does not take that file' using errcode = 'RR060';
	end if;
	perform pg_advisory_xact_lock(hashtextextended('submission_files' || _caller::text, 0));
	if (select count(*) from public.submission_files where uploader = _caller and state = 'pending') >= 30 then
		raise exception 'Too many unfinished uploads' using errcode = 'RR061';
	end if;
	insert into public.submission_files (draft, submission, kind, original_name, size, format, uploader)
	values (_draft, _submission, _kind, right(_name, 300), _size, _format, _caller)
	returning id into _id;
	return _id;
end;
$function$;

alter function public._add_file (uuid, uuid, uuid, uuid, text, bigint) OWNER to "postgres";

revoke
execute on function public._add_file (uuid, uuid, uuid, uuid, text, bigint)
from
	public,
	anon,
	authenticated,
	service_role;

-- Start a file for the caller's draft. The edge function calls this as the caller, then signs the
-- link; on its own it uploads nothing.
create or replace function public.start_file_upload (_draft uuid, _kind uuid, _name text, _size bigint) returns uuid language plpgsql security definer
set
	search_path='' as $function$
declare
	_venue uuid;
begin
	select venue into _venue from public.submission_drafts where id = _draft and creator = (select auth.uid());
	if not found then
		raise exception 'Draft not found' using errcode = 'RR049';
	end if;
	return public._add_file(_draft, null, _venue, _kind, _name, _size);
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

create or replace function public._files_status (_submission uuid) returns public.paper_files_status language sql security definer stable
set
	search_path='' as $$
	select case
		when not s.hosted or s.stage <> 'submitted' or s.status <> 'reviewing' then 'closed'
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

-- Start a new version of a submitted paper's file, or one it was submitted without.
create or replace function public.start_version_upload (
	_submission uuid,
	_kind uuid,
	_name text,
	_size bigint
) returns uuid language plpgsql security definer
set
	search_path='' as $function$
begin
	if not public.isAuthor(_submission) then
		raise exception 'Only a paper''s authors can add to its files' using errcode = '42501';
	end if;
	if public._files_status(_submission) not in ('open', 'allowed') then
		raise exception 'This paper''s files are locked' using errcode = 'RR063';
	end if;
	if (
		select count(*) from public.submission_files
		where submission = _submission and kind = _kind and state = 'ready'
	) >= 20 then
		raise exception 'This file has as many versions as it can' using errcode = 'RR064';
	end if;
	return public._add_file(
		null, _submission, (select venue from public.submissions where id = _submission), _kind, _name, _size
	);
end;
$function$;

alter function public.start_version_upload (uuid, uuid, text, bigint) OWNER to "postgres";

revoke
execute on function public.start_version_upload (uuid, uuid, text, bigint)
from
	public,
	anon,
	service_role;

grant
execute on function public.start_version_upload (uuid, uuid, text, bigint) to authenticated;

-- Let a paper's authors send one new file although a reviewer is assigned, or stop letting them.
create or replace function public.allow_new_files (_submission uuid, _allow boolean) returns void language plpgsql security definer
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
		perform public._tell_authors(_submission, 'NewFilesAllowed', null, '');
	end if;
end;
$function$;

alter function public.allow_new_files (uuid, boolean) OWNER to "postgres";

revoke
execute on function public.allow_new_files (uuid, boolean)
from
	public,
	anon,
	service_role;

grant
execute on function public.allow_new_files (uuid, boolean) to authenticated;

-- Opening
-- When the caller was assigned to a paper, or null if they aren't or are recused from it.
create or replace function public._assigned_since (_submission uuid) returns timestamp with time zone language sql security definer stable
set
	search_path='' as $$
	select min(coalesce(a.approved_at, a.created_at))
	from public.assignments a
	where a.submission = _submission and a.scholar = (select auth.uid()) and a.approved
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
				where s.id = _file.submission and s.stage <> 'withdrawn' and k.audience = 'assigned'
					and since is not null
					and not exists (
						select from public.submission_files later
						where later.submission = _file.submission and later.kind = _file.kind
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

-- A submitted paper's files that the caller may open, latest first within each kind. What the
-- author called one is only for those who may know who the authors are.
create or replace function public.paper_files (_submission uuid) returns table (
	id uuid,
	kind uuid,
	kind_name text,
	audience public.submission_question_audience,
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
	select f.id, k.id, k.name, k.audience, f.version, public._file_name(f),
		case when public.can_see_submission_authors(_submission) then nullif(f.original_name, '') end,
		f.size, f.format, f.ready_at,
		coalesce(f.ready_at > public._assigned_since(_submission), false)
	from public.submission_files f
	join public.venue_file_kinds k on k.id = f.kind
	where f.submission = _submission and public._can_open_file(f)
	order by k.retired, k.rank, k.id, f.version desc;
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

-- The edge function found the file to be what it said. In a draft it takes the place of the last.
-- In a submitted paper it is the next version: the files lock again, and everyone who can open it
-- is told.
create or replace function public.finish_file_upload (_file uuid, _sha256 text) returns void language plpgsql security definer
set
	search_path='' as $function$
declare
	_row public.submission_files;
	_version integer := 1;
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
		if public._files_status(_row.submission) not in ('open', 'allowed') or not exists (
			select from public.submissions s where s.id = _row.submission and _row.uploader = any (s.authors)
		) then
			raise exception 'This paper''s files are locked' using errcode = 'RR063';
		end if;
		select coalesce(max(version), 0) + 1 into _version
		from public.submission_files
		where submission = _row.submission and kind = _row.kind and state = 'ready';
		if _version > 20 then
			raise exception 'This file has as many versions as it can' using errcode = 'RR064';
		end if;
	end if;
	update public.submission_files
	set state = 'ready', sha256 = _sha256, ready_at = now(), version = _version
	where id = _file;
	if _row.submission is null then
		delete from public.submission_files
		where draft = _row.draft and kind = _row.kind and state = 'ready' and id <> _file;
		return;
	end if;

	update public.submissions set new_files_allowed = false where id = _row.submission and new_files_allowed;
	perform public._tell_handlers(_row.submission, 'NewFileVersion');
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select distinct on (sc.id) 'NewFileVersion', sc.id, null::uuid, v.id, sc.email, null, null,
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
