--------------------------------------
-- Schema
--
-- Changes to who wrote a paper after it was submitted (#59, #291). An author proposes a new list
-- with a reason, and an editor approves or declines it. Each row keeps the list before and after,
-- so together they are the log of every change an editor allowed.
create type public.author_change_status as enum('proposed', 'approved', 'declined', 'cancelled');

alter type public.author_change_status OWNER to "postgres";

-- Not audited (audit_log.sql) or published to supabase_realtime, like submission_people: the lists
-- hold contact details, which must be deletable.
create table if not exists public.author_change_requests (
	id uuid default gen_random_uuid() not null primary key,
	submission uuid not null references public.submissions (id) on delete cascade,
	-- An author, or the editor who removed someone who says they did not write it
	proposer uuid default null references public.scholars (id) on delete set null,
	reason text not null default '' constraint author_change_requests_reason_check check (char_length(reason)<=2000),
	-- Everyone listed, in order: { id, scholar, name, email, affiliation }, where id is their row
	-- in submission_people, which someone the request adds has only once it is approved.
	previous jsonb not null,
	people jsonb not null,
	status public.author_change_status not null default 'proposed',
	decider uuid default null references public.scholars (id) on delete set null,
	response text not null default '' constraint author_change_requests_response_check check (char_length(response)<=2000),
	created_at timestamptz not null default now(),
	decided_at timestamptz default null
);

-- One at a time, so that an editor never weighs a change against another that is still open.
create unique index author_change_requests_open_index on public.author_change_requests using btree (submission)
where
	status='proposed';

create index author_change_requests_submission_index on public.author_change_requests using btree (submission, created_at);

create index author_change_requests_proposer_index on public.author_change_requests using btree (proposer);

create index author_change_requests_decider_index on public.author_change_requests using btree (decider);

alter table public.author_change_requests OWNER to postgres;

alter table public.author_change_requests ENABLE row LEVEL SECURITY;

-- Reached only through the functions below.
revoke all on table public.author_change_requests
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Lists
-- _author_list: a paper's authors now, as a request records them.
create or replace function public._author_list (_submission uuid) returns jsonb language sql security definer stable
set
	search_path='' as $$
	select coalesce(jsonb_agg(jsonb_build_object(
		'id', p.id, 'scholar', p.scholar, 'name', p.name, 'email', p.email, 'affiliation', p.affiliation
	) order by p.position), '[]'::jsonb)
	from public.submission_people p
	where p.submission = _submission;
$$;

alter function public._author_list (uuid) OWNER to "postgres";

revoke
execute on function public._author_list (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- _without_contact: a recorded list with one person's details blanked, for erasure. They are known
-- by address, by account, or by the entry their account was later linked to.
create or replace function public._without_contact (_people jsonb, _scholar uuid, _email text) returns jsonb language sql security definer stable
set
	search_path='' as $$
	select coalesce(jsonb_agg(
		case when lower(p.value ->> 'email') = lower(_email)
			or p.value ->> 'scholar' = _scholar::text
			or exists (
				select from public.submission_people e
				where e.scholar = _scholar and e.id::text = p.value ->> 'id'
			)
		then p.value || jsonb_build_object('name', '', 'email', null, 'affiliation', '')
		else p.value end
		order by p.ordinality
	), '[]'::jsonb)
	from jsonb_array_elements(_people) with ordinality as p;
$$;

alter function public._without_contact (jsonb, uuid, text) OWNER to "postgres";

revoke
execute on function public._without_contact (jsonb, uuid, text)
from
	public,
	anon,
	authenticated,
	service_role;

-- _checked_authors: a proposed list, matched to who is listed now and checked by the rules
-- submit_draft applies. Run when it is proposed and again when it is approved, because someone may
-- have linked their account in between: whoever they were listed as is now that account.
--
-- Payments never move, so nobody who was charged can be left out.
create or replace function public._checked_authors (_submission uuid, _people jsonb) returns jsonb language plpgsql security definer stable
set
	search_path='' as $$
declare
	_list jsonb;
begin
	if jsonb_typeof(_people) is distinct from 'array' or jsonb_array_length(_people) not between 1 and 100 then
		raise exception 'A paper lists between 1 and 100 authors' using errcode = 'RR051';
	end if;

	-- An entry is an account's by its scholar, and anyone else's by its row.
	select jsonb_agg(jsonb_build_object(
		'id', p.id,
		'scholar', coalesce(p.scholar, x.scholar),
		'name', case when coalesce(p.scholar, x.scholar) is null then coalesce(btrim(x.name), '') else '' end,
		'email', case when coalesce(p.scholar, x.scholar) is null then nullif(lower(btrim(x.email)), '') end,
		'affiliation', case when coalesce(p.scholar, x.scholar) is null then coalesce(btrim(x.affiliation), '') else '' end
	) order by x.ordinality)
	into _list
	from rows from (
		jsonb_to_recordset(_people) as (id uuid, scholar uuid, name text, email text, affiliation text)
	) with ordinality as x
	left join public.submission_people p on p.submission = _submission
		and case when x.scholar is null then p.id = x.id else p.scholar = x.scholar end;

	-- Someone whose details were erased stays as they are.
	if exists (
		select from jsonb_to_recordset(_list) as n (id uuid, scholar uuid, name text, email text, affiliation text)
		left join public.submission_people p on p.id = n.id
		where n.scholar is null
			and (n.name, n.email, n.affiliation) is distinct from (p.name, p.email, p.affiliation)
			and (
				n.name = ''
				or char_length(n.name) > 200
				or char_length(n.affiliation) > 300
				or char_length(n.email) > 320
				or coalesce(n.email, '') !~ '^[^@\s,]+@[^@\s,]+\.[^@\s,]+$'
			)
	) then
		raise exception 'An author without an account needs a name and an email address' using errcode = 'RR051';
	end if;
	if exists (
		select from jsonb_to_recordset(_list) as n (id uuid, scholar uuid, email text)
		group by coalesce(n.scholar::text, n.email, n.id::text)
		having count(*) > 1
	) then
		raise exception 'A submission cannot list the same author more than once' using errcode = 'RR008';
	end if;
	if not exists (select from jsonb_to_recordset(_list) as n (scholar uuid) where n.scholar is not null) then
		raise exception 'A paper needs an author with an account' using errcode = 'RR051';
	end if;
	if exists (
		select from public.submissions s, unnest(s.authors, s.payments) as a (scholar, payment)
		where s.id = _submission and a.payment > 0 and not exists (
			select from jsonb_to_recordset(_list) as n (scholar uuid) where n.scholar = a.scholar
		)
	) then
		raise exception 'An author who was charged for a paper stays on it' using errcode = 'RR057';
	end if;
	return _list;
end;
$$;

alter function public._checked_authors (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public._checked_authors (uuid, jsonb)
from
	public,
	anon,
	authenticated,
	service_role;

-- _apply_authors: make a checked list the paper's authors, and tell whoever it adds or removes.
-- Someone whose address changed is treated as somebody new: their old links stop working, and the
-- new address is emailed one. The caller has authorized this and holds the submission's lock.
create or replace function public._apply_authors (_submission uuid, _people jsonb, _proposer uuid) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_s public.submissions;
	_v public.venues;
	_n record;
	_p public.submission_people;
	_person uuid;
	_added uuid[];
	_scholar uuid;
begin
	select * into _s from public.submissions where id = _submission;
	select * into _v from public.venues where id = _s.venue;

	-- Anyone who said they did not write it knows already.
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'AuthorRemoved', sc.id, null, _v.id, coalesce(sc.email, p.email), null, null,
		jsonb_build_array(_s.title, _v.title)
	from public.submission_people p
	left join public.scholars sc on sc.id = p.scholar
	where p.submission = _submission
		and p.disowned_at is null
		and coalesce(sc.email, p.email) is not null
		and not exists (select from jsonb_to_recordset(_people) as n (id uuid) where n.id = p.id);
	delete from public.submission_people p
	where p.submission = _submission
		and not exists (select from jsonb_to_recordset(_people) as n (id uuid) where n.id = p.id);

	-- Out of the way of the positions about to be given: a list has at most 100.
	update public.submission_people set position = position + 1000 where submission = _submission;
	for _n in
		select x.*
		from rows from (
			jsonb_to_recordset(_people) as (id uuid, scholar uuid, name text, email text, affiliation text)
		) with ordinality as x (id, scholar, name, email, affiliation, place)
		order by x.place
	loop
		if _n.id is null then
			insert into public.submission_people (submission, position, scholar, name, email, affiliation)
			values (_submission, _n.place, _n.scholar, _n.name, _n.email, _n.affiliation)
			returning id into _person;
			if _n.scholar is null then
				perform public._invite_author(_person);
			end if;
		else
			select * into _p from public.submission_people where id = _n.id;
			update public.submission_people
			set position = _n.place, name = _n.name, email = _n.email, affiliation = _n.affiliation
			where id = _n.id;
			if _n.scholar is null and _n.email is distinct from _p.email then
				delete from public.author_invitations where person = _n.id;
				update public.submission_people set disowned_at = null where id = _n.id;
				perform public._invite_author(_n.id);
			end if;
		end if;
	end loop;

	-- The authors with accounts, whose charges keep their place beside them.
	select array_agg(n.scholar) into _added
	from jsonb_to_recordset(_people) as n (scholar uuid)
	where n.scholar is not null and not (n.scholar = any (_s.authors));
	_added := coalesce(_added, '{}');
	perform set_config('app.linking_author', 'on', true);
	update public.submissions s
	set (authors, payments, transactions) = (
		select
			coalesce(array_agg(a.scholar order by a.place), '{}') || _added,
			coalesce(array_agg(a.payment order by a.place), '{}') || array_fill(0, array[cardinality(_added)]),
			coalesce(array_agg(a.charge order by a.place), '{}')
				|| array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[cardinality(_added)])
		from unnest(_s.authors, _s.payments, _s.transactions) with ordinality as a (scholar, payment, charge, place)
		where a.scholar in (select n.scholar from jsonb_to_recordset(_people) as n (scholar uuid))
	)
	where s.id = _submission;
	perform set_config('app.linking_author', '', true);

	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'AuthorListed', sc.id, null, _v.id, sc.email, null, null,
		jsonb_build_array(
			_s.title, _v.title, coalesce(_v.slug, _v.id::text), _s.id::text,
			coalesce((select nullif(btrim(c.name), '') from public.scholars c where c.id = _proposer), 'One of its authors'),
			'', ''
		)
	from public.scholars sc
	where sc.id = any (_added) and sc.email is not null;
	foreach _scholar in array _added loop
		perform public._stop_handling(_submission, _scholar);
	end loop;
end;
$$;

alter function public._apply_authors (uuid, jsonb, uuid) OWNER to "postgres";

revoke
execute on function public._apply_authors (uuid, jsonb, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- _tell_authors: email a paper's authors who have accounts, except one. Attributed to nobody.
create or replace function public._tell_authors (
	_submission uuid,
	_event text,
	_except uuid,
	_name text
) returns void language sql security definer
set
	search_path='' as $$
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select _event, sc.id, null, v.id, sc.email, null, null,
		jsonb_build_array(s.title, v.title, coalesce(v.slug, v.id::text), s.id::text, _name)
	from public.submissions s
	join public.venues v on v.id = s.venue
	join public.scholars sc on sc.id = any (s.authors)
	where s.id = _submission and sc.id is distinct from _except and sc.email is not null;
$$;

alter function public._tell_authors (uuid, text, uuid, text) OWNER to "postgres";

revoke
execute on function public._tell_authors (uuid, text, uuid, text)
from
	public,
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Reading
-- What was proposed for a paper and what came of it, for its authors and the people editing it. An
-- author is not told who decided, or who removed someone, since either names an editor.
create or replace function public.author_changes_for (_submission uuid) returns table (
	id uuid,
	proposer uuid,
	reason text,
	previous jsonb,
	people jsonb,
	status public.author_change_status,
	response text,
	created_at timestamptz,
	decided_at timestamptz
) language sql security definer stable
set
	search_path='' as $$
	select r.id,
		case when public._edits_submission(_submission) or exists (
			select from jsonb_to_recordset(r.previous) as p (scholar uuid) where p.scholar = r.proposer
		) then r.proposer end,
		r.reason, r.previous, r.people, r.status, r.response, r.created_at, r.decided_at
	from public.author_change_requests r
	where r.submission = _submission
		and (public.isAuthor(_submission) or public._edits_submission(_submission))
	order by r.created_at desc;
$$;

alter function public.author_changes_for (uuid) OWNER to "postgres";

revoke
execute on function public.author_changes_for (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.author_changes_for (uuid) to authenticated;

--------------------------------------
-- Proposing and deciding
-- _open_paper: lock a paper whose authors can still change, or refuse (RR058).
create or replace function public._open_paper (_submission uuid) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	perform from public.submissions s
	where s.id = _submission and s.hosted and s.stage in ('submitted', 'returned', 'checked') and s.status = 'reviewing'
	for update;
	if not found then
		raise exception 'The authors of this paper can no longer change' using errcode = 'RR058';
	end if;
end;
$$;

alter function public._open_paper (uuid) OWNER to "postgres";

revoke
execute on function public._open_paper (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

create or replace function public.propose_author_change (_submission uuid, _people jsonb, _reason text) returns uuid language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_previous jsonb;
	_list jsonb;
	_id uuid;
begin
	if not public.isAuthor(_submission) then
		raise exception 'Only a paper''s authors can propose a change to them' using errcode = '42501';
	end if;
	perform public._open_paper(_submission);
	if coalesce(btrim(_reason), '') = '' then
		raise exception 'A change to a paper''s authors needs a reason' using errcode = 'RR051';
	end if;
	if exists (
		select from public.author_change_requests r where r.submission = _submission and r.status = 'proposed'
	) then
		raise exception 'Another change is waiting for the editor' using errcode = 'RR059';
	end if;
	_previous := public._author_list(_submission);
	_list := public._checked_authors(_submission, _people);
	if _list = _previous then
		raise exception 'This is who is already listed' using errcode = 'RR051';
	end if;

	insert into public.author_change_requests (submission, proposer, reason, previous, people)
	values (_submission, _caller, btrim(_reason), _previous, _list)
	returning id into _id;
	perform public._tell_handlers(_submission, 'AuthorChangeRequested');
	-- So that a co-author can object before it is decided.
	perform public._tell_authors(
		_submission, 'AuthorChangeProposed', _caller,
		coalesce((select nullif(btrim(c.name), '') from public.scholars c where c.id = _caller), 'A co-author')
	);
	return _id;
end;
$$;

alter function public.propose_author_change (uuid, jsonb, text) OWNER to "postgres";

revoke
execute on function public.propose_author_change (uuid, jsonb, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.propose_author_change (uuid, jsonb, text) to authenticated;

-- cancel_author_change: any of the paper's authors can take back an open request, which is how one
-- objects to it.
create or replace function public.cancel_author_change (_request uuid) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	update public.author_change_requests r
	set status = 'cancelled', decided_at = now()
	where r.id = _request and r.status = 'proposed' and public.isAuthor(r.submission);
	if not found then
		raise exception 'There is no open request of yours here' using errcode = 'RR058';
	end if;
end;
$$;

alter function public.cancel_author_change (uuid) OWNER to "postgres";

revoke
execute on function public.cancel_author_change (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.cancel_author_change (uuid) to authenticated;

-- decide_author_change: an editor of the paper approves or declines a request. Never someone it
-- would make an author.
create or replace function public.decide_author_change (
	_request uuid,
	_approve boolean,
	_response text,
	_messages jsonb default null
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_submission uuid;
	_r public.author_change_requests;
	_list jsonb;
begin
	select r.submission into _submission from public.author_change_requests r where r.id = _request;
	if _submission is null or not public._edits_submission(_submission) then
		raise exception 'Only an editor of this paper can decide this' using errcode = '42501';
	end if;
	-- The paper before the request, as every other change to either takes them.
	perform public._open_paper(_submission);
	select * into _r from public.author_change_requests where id = _request for update;
	if _r.status <> 'proposed' then
		raise exception 'This request was already settled' using errcode = 'RR058';
	end if;
	if exists (select from jsonb_to_recordset(_r.people) as n (scholar uuid) where n.scholar = _caller) then
		raise exception 'This request would make you an author, so another editor must decide it' using errcode = '42501';
	end if;

	perform public._use_messages(_messages, array['AuthorChangeApproved','AuthorChangeDeclined','AuthorRemoved','AuthorListed','AuthorInvited'], (select auth.uid()));
	if _approve then
		_list := public._checked_authors(_submission, _r.people);
		_r.previous := public._author_list(_submission);
		perform public._apply_authors(_submission, _list, _r.proposer);
		-- As they are now, so that everyone it added is known by their row, which erasure needs.
		_list := public._author_list(_submission);
		perform public._tell_authors(_submission, 'AuthorChangeApproved', null, '');
	else
		perform public._tell_authors(_submission, 'AuthorChangeDeclined', null, '');
	end if;
	perform public._use_messages(null, '{}', null);
	update public.author_change_requests
	set status = case when _approve then 'approved'::public.author_change_status else 'declined' end,
		previous = _r.previous, people = coalesce(_list, _r.people),
		decider = _caller, decided_at = now(), response = coalesce(btrim(_response), '')
	where id = _request;
end;
$$;

alter function public.decide_author_change (uuid, boolean, text, jsonb) OWNER to "postgres";

revoke
execute on function public.decide_author_change (uuid, boolean, text, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.decide_author_change (uuid, boolean, text, jsonb) to authenticated;

-- settle_disowned: an editor answers someone who says they did not write a paper, by removing them,
-- which is logged like any other change, or by keeping them listed.
create or replace function public.settle_disowned (
	_person uuid,
	_remove boolean,
	_messages jsonb default null
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_submission uuid;
	_previous jsonb;
	_list jsonb;
begin
	select p.submission into _submission from public.submission_people p where p.id = _person;
	if _submission is null or not public._edits_submission(_submission) then
		raise exception 'Only an editor of this paper can settle this' using errcode = '42501';
	end if;
	perform public._open_paper(_submission);
	if not exists (select from public.submission_people where id = _person and disowned_at is not null) then
		raise exception 'This was already settled' using errcode = 'RR058';
	end if;
	if not _remove then
		update public.submission_people set disowned_at = null where id = _person;
		return;
	end if;
	_previous := public._author_list(_submission);
	select coalesce(jsonb_agg(p.value order by p.ordinality), '[]'::jsonb) into _list
	from jsonb_array_elements(_previous) with ordinality as p
	where p.value ->> 'id' <> _person::text;
	_list := public._checked_authors(_submission, _list);
	perform public._use_messages(_messages, array['AuthorChangeApproved'], (select auth.uid()));
	perform public._apply_authors(_submission, _list, null);
	insert into public.author_change_requests (submission, proposer, previous, people, status, decider, decided_at)
	values (_submission, _caller, _previous, public._author_list(_submission), 'approved', _caller, now());
	perform public._tell_authors(_submission, 'AuthorChangeApproved', null, '');
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function public.settle_disowned (uuid, boolean, jsonb) OWNER to "postgres";

revoke
execute on function public.settle_disowned (uuid, boolean, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.settle_disowned (uuid, boolean, jsonb) to authenticated;
