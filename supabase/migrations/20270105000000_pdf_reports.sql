-- What a venue makes of the reports on authors' PDFs, and saying that one was read (#59, #293).

create type public.pdf_report_setting as enum('off', 'advice', 'acknowledge');

alter type public.pdf_report_setting OWNER to "postgres";

alter table public.venues add column pdf_reports public.pdf_report_setting default 'advice' not null;

grant
update (pdf_reports) on public.venues to authenticated;

alter table public.submission_files add column acknowledged_at timestamp with time zone default null;

-- What it returns can't be changed in place.
drop function public.draft_files (uuid);

-- Drafts' files
create or replace function public.draft_files (_draft uuid) returns table (
	id uuid,
	kind uuid,
	original_name text,
	size bigint,
	format public.file_format,
	ready_at timestamp with time zone,
	acknowledged boolean
) language sql security definer stable
set
	search_path='' as $$
	select f.id, f.kind, f.original_name, f.size, f.format, f.ready_at, f.acknowledged_at is not null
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
			select from public.submission_files f where f.draft = _draft and f.kind = k.id and f.state = 'ready'
		)
	) or exists (
		select from public.submission_files f
		join public.venue_file_kinds k on k.id = f.kind
		where f.draft = _draft and f.state = 'ready' and not public._takes_file(k, f.format, f.size)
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
