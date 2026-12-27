-- Accessible versions of a paper's PDFs, and asking for one without saying who asked (#59, #293).

create type public.accessibility_request_state as enum('open', 'added', 'closed');

alter type public.accessibility_request_state OWNER to "postgres";

alter table public.submission_files add column alternative boolean default false not null;

drop index public.submission_files_version_index;

create unique index submission_files_version_index on public.submission_files using btree (submission, kind, alternative, version)
where
	state='ready';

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

alter table public.accessibility_requests OWNER to postgres;

alter table public.accessibility_requests ENABLE row LEVEL SECURITY;

revoke all on table public.accessibility_requests
from
	anon,
	authenticated,
	service_role;

-- These take or return more than they did, which can't be changed in place.
drop function public._takes_file (public.venue_file_kinds, public.file_format, bigint);

drop function public._add_file (uuid, uuid, uuid, uuid, text, bigint);

drop function public.start_file_upload (uuid, uuid, text, bigint);

drop function public.start_version_upload (uuid, uuid, text, bigint);

drop function public.draft_files (uuid);

drop function public.paper_files (uuid);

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

-- Whether a paper's files can be added to now. Once they lock, only the accessible version that
-- somebody has asked for can be.
create or replace function public._takes_new_file (_submission uuid, _kind uuid, _alternative boolean) returns boolean language sql security definer stable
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

-- submit_draft: turn a draft into a paper under review. Everything the draft left unchecked is
-- checked here, the paper is numbered, the authors are charged, its editor is assigned, and the
-- draft is deleted: all of it or none of it.
--
-- Takes the revision the author was looking at, so what they submit is what they saw.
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
			select from public.submission_files f where f.draft = _draft and f.kind = k.id and f.state = 'ready' and not f.alternative
		)
	) or exists (
		select from public.submission_files f
		join public.venue_file_kinds k on k.id = f.kind
		where f.draft = _draft and f.state = 'ready' and not public._takes_file(k, f.format, f.size, f.alternative)
	) then
		raise exception 'The venue needs files that it takes' using errcode = 'RR051';
	end if;
	if _v.pdf_reports = 'acknowledge' and exists (
		select from public.submission_files f
		where f.draft = _draft and f.state = 'ready' and f.format = 'pdf' and f.acknowledged_at is null
	) then
		raise exception 'The reports on the PDFs have not been read' using errcode = 'RR067';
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

alter function public.submit_draft (uuid, integer) OWNER to "postgres";

revoke
execute on function public.submit_draft (uuid, integer)
from
	public,
	anon,
	service_role;

grant
execute on function public.submit_draft (uuid, integer) to authenticated;
