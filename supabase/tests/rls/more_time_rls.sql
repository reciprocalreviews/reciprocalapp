-- More time and what needs attention (#59, #295): only whoever is assigned asks for more time, only
-- whoever assigns their role answers or changes a date, nobody else sees either; each flag goes up
-- and comes down when it should; and a paper reviewed here can't be found by guessing its ID.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select no_plan();

select tests.clear_authentication();
alter table public.emails disable trigger send_on_email_insert;
do $$
begin
	if not exists (select 1 from vault.secrets where name = 'site_url') then
		perform vault.create_secret('http://localhost:5173', 'site_url');
	end if;
end $$;
select tests.create_scholar('mt_steward@test.local', true) as steward \gset
select tests.create_scholar('mt_admin@test.local') as admin \gset
select tests.create_scholar('mt_recused@test.local') as recused \gset
select tests.create_scholar('mt_editor@test.local') as editor \gset
select tests.create_scholar('mt_author@test.local') as author \gset
select tests.create_scholar('mt_coauthor@test.local') as coauthor \gset
select tests.create_scholar('mt_reviewer@test.local') as reviewer \gset
select tests.create_scholar('mt_second@test.local') as second \gset
select tests.create_scholar('mt_friend@test.local') as friend \gset
select tests.create_scholar('mt_outsider@test.local') as outsider \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'recused']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as rev \gset
update public.roles set approver = :'top', name = 'Reviewer' where id = :'rev';
select tests.create_volunteer(:'editor', :'top');
select tests.create_submission_type(:'ven', 0) as stype \gset
update public.venues
set hosting_enabled = true, manuscript_id_pattern = 'CM-{year}-{number}', hosts_reviews = true, reviewing_policies = 'Be kind.'
where id = :'ven';
insert into public.compensation (submission_type, role, amount) values (:'stype', :'top', 0);
insert into public.venue_file_kinds (venueid, name, formats, required, audience, rank)
values (:'ven', 'Manuscript', '{pdf}', false, 'assigned', 0) returning id as kind \gset

create function pg_temp.paper (_title text, _ven uuid, _type uuid, _a uuid, _b uuid, _editor uuid) returns uuid language plpgsql as $$
declare
	_draft uuid;
	_paper uuid;
begin
	insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people)
	values (_ven, _a, _type, _title, 'The abstract.', jsonb_build_array(
		jsonb_build_object('scholar', _a, 'payment', 0), jsonb_build_object('scholar', _b, 'payment', 0),
		jsonb_build_object('name', 'Elsa Where', 'email', 'Elsa@else.example')
	)) returning id into _draft;
	perform tests.authenticate_as(_a);
	_paper := public.submit_draft(_draft, 1) ->> 'submission_id';
	perform tests.authenticate_as(_editor);
	perform public.pass_check(_paper);
	perform tests.clear_authentication();
	return _paper;
end;
$$;
create function pg_temp.ask (_paper uuid, _role uuid, _email text, _name text default 'Una Known') returns text language sql as $$
	select format('select public.invite_by_email(%L, %L, %L, %L, now() + interval ''28 days'')', _paper, _role, _name, _email)
$$;
-- The secret in the latest link sent to an address
create function pg_temp.link (_email text, _event text default 'ReviewInvitedByEmail') returns text language sql security definer as $$
	select regexp_replace(e.args ->> 3, '^.*/invitation/', '')
	from public.emails e join public.review_invitation_links l on l.email_id = e.id
	where e.event = _event and e.email = _email order by l.created_at desc, l.id limit 1
$$;
create function pg_temp.sent (_event text) returns text language sql security definer as $$
	select coalesce(string_agg(email, ',' order by email), '') from public.emails where event = _event
$$;
create function pg_temp.answer (_token text, _answer text, _note text default '') returns text language sql as $$
	select public.answer_emailed_invitation(_token, _answer::public.review_invitation_status, _note) ->> 'state'
$$;
create function pg_temp.seat (_paper uuid, _who uuid) returns text language sql security definer as $$
	select string_agg(approved || ':' || (confirmed_at is not null) || ':' || round(extract(epoch from due_at - now()) / 86400), ',')
	from public.assignments where submission = _paper and scholar = _who
$$;
create function pg_temp.listed (_paper uuid) returns text language sql as $$
	select coalesce(string_agg(concat_ws(':', status, nullif(name, ''), email, nullif(note, ''), case when scholar is not null then 'account' end), ',' order by name, email), '')
	from public.paper_invitations(_paper)
$$;
create function pg_temp.as_ (_who uuid, _sql text) returns text language plpgsql as $$
declare
	_out text;
begin
	if _who is null then perform tests.authenticate_as_anon(); else perform tests.authenticate_as(_who); end if;
	execute _sql into _out;
	return coalesce(_out, 'nothing');
exception when others then return sqlstate;
end;
$$;
create function pg_temp.msg (_template text, _subject text default 'One-off', _body text default 'Just for you, {paper}.') returns jsonb language sql as $$
	select jsonb_build_object(_template, jsonb_build_object('subject', _subject, 'body', _body))
$$;
-- The subject each email of an event went out with, and who wrote it
create function pg_temp.worded (_event text) returns text language sql security definer as $$
	select coalesce(string_agg(e.email || '=' || coalesce(e.wording ->> 'subject', 'ours') || coalesce('/' || w.email, ''), ',' order by e.email, e.time_sent, e.wording ->> 'subject'), '')
	from public.emails e
	left join public.email_authors a on a.email = e.id
	left join public.scholars w on w.id = a.scholar
	where e.event = _event
$$;
create function pg_temp.invited (_paper uuid, _email text) returns uuid language sql security definer as $$
	select i.id from public.review_invitations i left join public.scholars s on s.id = i.scholar
	where i.submission = _paper and coalesce(i.email, s.email) = _email order by i.created_at desc limit 1
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

select pg_temp.paper('First', :'ven', :'stype', :'author', :'coauthor', :'editor') as p1 \gset
select pg_temp.paper('Second', :'ven', :'stype', :'author', :'coauthor', :'editor') as p2 \gset
select pg_temp.paper('Third', :'ven', :'stype', :'author', :'coauthor', :'editor') as p3 \gset
delete from public.emails;

create function pg_temp.seated (_paper uuid, _who uuid) returns uuid language sql security definer as $$
	select id from public.assignments where submission = _paper and scholar = _who and approved
$$;
create function pg_temp.due (_assignment uuid) returns integer language sql security definer as $$
	select round(extract(epoch from due_at - now()) / 86400)::integer from public.assignments where id = _assignment
$$;
create function pg_temp.ask_more (_assignment uuid, _days integer, _why text default 'Travelling') returns text language sql as $$
	select format('select public.request_extension(%L, now() + make_interval(days => %s), %L)', _assignment, _days, _why)
$$;
create function pg_temp.requests (_paper uuid) returns text language sql as $$
	select coalesce(string_agg(status || ':' || reason || ':' || round(extract(epoch from due_at - now()) / 86400), ','), '')
	from public.paper_extensions(_paper)
$$;
create function pg_temp.needs (_paper uuid, _venue uuid) returns text language sql as $$
	select coalesce(string_agg(concat_ws(':', need, role_name, count), ','), '')
	from public.papers_needing_attention(_venue) where submission = _paper
$$;
create function pg_temp.request_of (_assignment uuid) returns uuid language sql security definer as $$
	select id from public.extension_requests where assignment = _assignment order by created_at desc limit 1
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

-- Someone accepts an invitation to the first paper
select pg_temp.as_(:'editor', format('select public.invite_to_review(%L, %L, %L, now() + interval ''10 days'')', :'p1', :'rev', :'reviewer'));
select pg_temp.as_(:'reviewer', format('select public.answer_invitation(%L, ''accepted'', '''')', pg_temp.invited(:'p1', 'mt_reviewer@test.local')));
select tests.clear_authentication();
delete from public.emails;
select pg_temp.seated(:'p1', :'reviewer') as seat \gset
select pg_temp.seated(:'p1', :'editor') as top_seat \gset
select is(pg_temp.due(:'seat'), 10, 'the reviewer has ten days');

-- Asking
select is(pg_temp.as_(null, pg_temp.ask_more(:'seat', 20)), '42501', 'nobody signed out asks for more time');
select is(pg_temp.as_(:'outsider', pg_temp.ask_more(:'seat', 20)), '42501', 'nor someone else');
select is(pg_temp.as_(:'editor', pg_temp.ask_more(:'seat', 20)), '42501', 'nor the editor for them');
select is(pg_temp.as_(:'author', pg_temp.ask_more(:'seat', 20)), '42501', 'nor an author');
select is(pg_temp.as_(:'editor', pg_temp.ask_more(:'top_seat', 20)), 'RR070', 'the editor''s own seat has no due date');
select is(pg_temp.as_(:'reviewer', pg_temp.ask_more(:'seat', 5)), 'RR085', 'a date before the one they have is refused');
select is(pg_temp.as_(:'reviewer', pg_temp.ask_more(:'seat', -1)), 'RR078', 'as is one that has gone by');
select is(pg_temp.as_(:'reviewer', pg_temp.ask_more(:'seat', 400)), 'RR078', 'or is more than a year off');
select is(pg_temp.as_(:'reviewer', pg_temp.ask_more(:'seat', 20)), '', 'the reviewer asks for more time');
select tests.clear_authentication();
select is(pg_temp.sent('ExtensionRequested'), 'mt_editor@test.local', 'which tells whoever invited them');
select is(pg_temp.due(:'seat'), 10, 'and changes nothing yet');
select is(pg_temp.as_(:'reviewer', pg_temp.ask_more(:'seat', 25, 'Longer trip')), '', 'they can change what they ask for');
select tests.clear_authentication();
select is(pg_temp.sent('ExtensionRequested'), 'mt_editor@test.local', 'without another email');

-- Reading
select is(pg_temp.as_(:'reviewer', format('select pg_temp.requests(%L)', :'p1')), 'open:Longer trip:25', 'whoever asked sees it');
select is(pg_temp.as_(:'editor', format('select pg_temp.requests(%L)', :'p1')), 'open:Longer trip:25', 'as does the editor');
select is(pg_temp.as_(:'admin', format('select pg_temp.requests(%L)', :'p1')), 'open:Longer trip:25', 'and an admin');
select is(pg_temp.as_(:'author', format('select pg_temp.requests(%L)', :'p1')), '', 'an author does not');
select is(pg_temp.as_(:'outsider', format('select pg_temp.requests(%L)', :'p1')), '', 'nor anyone else');
select is(pg_temp.as_(null, format('select pg_temp.requests(%L)', :'p1')), '42501', 'nor anyone signed out');
select is(pg_temp.as_(:'editor', 'select reason from public.extension_requests'), '42501', 'nobody reads the table');
select tests.clear_authentication();
insert into public.conflicts (submissionid, scholarid) values (:'p1', :'recused');
select is(pg_temp.as_(:'recused', format('select pg_temp.requests(%L)', :'p1')), '', 'an admin with a conflict sees no request');
select is(pg_temp.as_(:'recused', format('select pg_temp.needs(%L, %L)', :'p1', :'ven')), '', 'nor what the paper needs');

-- Answering
select tests.clear_authentication();
select pg_temp.request_of(:'seat') as req \gset
select is(pg_temp.as_(:'reviewer', format('select public.decline_extension(%L)', :'req')), '42501', 'they cannot answer it themselves');
select is(pg_temp.as_(:'reviewer', format('select public.set_due_date(%L, now() + interval ''25 days'')', :'seat')), '42501', 'or change their date');
select is(pg_temp.as_(:'recused', format('select public.set_due_date(%L, now() + interval ''25 days'')', :'seat')), '42501', 'nor can an admin with a conflict');
select is(pg_temp.as_(:'author', format('select public.set_due_date(%L, now() + interval ''25 days'')', :'seat')), '42501', 'or an author');
select is(pg_temp.as_(null, format('select public.set_due_date(%L, now() + interval ''25 days'')', :'seat')), '42501', 'or anyone signed out');
select is(pg_temp.as_(:'editor', format('select public.decline_extension(%L, %L)', :'req', pg_temp.msg('DueDateChanged'))), '22023', 'declining sends only its own email');
select is(pg_temp.as_(:'editor', format('select public.decline_extension(%L, %L)', :'req', pg_temp.msg('ExtensionDeclined', 'Sorry'))), '', 'the editor declines, in their own words');
select tests.clear_authentication();
select is(pg_temp.worded('ExtensionDeclined'), 'mt_reviewer@test.local=Sorry/mt_editor@test.local', 'which the reviewer is told');
select is(pg_temp.due(:'seat'), 10, 'and the date stays');
select is(pg_temp.as_(:'reviewer', format('select pg_temp.requests(%L)', :'p1')), 'declined:Longer trip:25', 'the reviewer sees it was declined');
select is(pg_temp.as_(:'editor', format('select public.decline_extension(%L)', :'req')), 'RR070', 'it is answered once');
-- Time stands still in a test
select tests.clear_authentication();
update public.extension_requests set created_at = now() - interval '1 day' where id = :'req';
select is(pg_temp.as_(:'reviewer', pg_temp.ask_more(:'seat', 30, 'Please')), '', 'they can ask again');
select is(pg_temp.as_(:'editor', format('select public.set_due_date(%L, now() - interval ''1 day'')', :'seat')), 'RR078', 'a date gone by is refused');
select is(pg_temp.as_(:'editor', format('select public.set_due_date(%L, now() + interval ''18 days'', %L)', :'seat', pg_temp.msg('DueDateChanged', 'A compromise'))), '', 'the editor gives them less than they asked for');
select tests.clear_authentication();
select is(pg_temp.due(:'seat'), 18, 'the date changes');
select is(pg_temp.worded('DueDateChanged'), 'mt_reviewer@test.local=A compromise/mt_editor@test.local', 'the reviewer is told');
select is((select args ->> 3 from public.emails where event = 'DueDateChanged'), to_char((now() + interval '18 days') at time zone 'UTC', 'FMMonth FMDD, YYYY'), 'with the new date');
select is(pg_temp.as_(:'editor', format('select pg_temp.requests(%L)', :'p1')), '', 'and nothing is left to answer');
select is(pg_temp.as_(:'editor', format('select public.set_due_date(%L, now() + interval ''12 days'')', :'seat')), '', 'a date can be changed unasked, and brought forward');
select tests.authenticate_as(:'reviewer');
update public.assignments set due_at = now() + interval '90 days' where id = :'seat';
select tests.clear_authentication();
select is(pg_temp.due(:'seat'), 12, 'nobody changes it by writing the row');

-- What needs attention
select is(pg_temp.as_(:'editor', format('select pg_temp.needs(%L, %L)', :'p1', :'ven')), '', 'a paper with its reviewer at work needs nothing');
select is(pg_temp.as_(:'editor', format('select pg_temp.needs(%L, %L)', :'p2', :'ven')), 'too_few:Reviewer:1', 'one with nobody asked needs someone');
select tests.clear_authentication();
update public.roles set people_needed = 0 where id = :'rev';
select is(pg_temp.as_(:'editor', format('select pg_temp.needs(%L, %L)', :'p2', :'ven')), '', 'unless the venue says it does not');
select tests.clear_authentication();
update public.roles set people_needed = 2 where id = :'rev';
select is(pg_temp.as_(:'editor', format('select pg_temp.needs(%L, %L)', :'p1', :'ven')), 'too_few:Reviewer:1', 'or needs more, which counts those at work');
select pg_temp.as_(:'editor', format('select public.invite_to_review(%L, %L, %L, now() + interval ''28 days'')', :'p1', :'rev', :'second'));
select is(pg_temp.as_(:'editor', format('select pg_temp.needs(%L, %L)', :'p1', :'ven')), '', 'someone who may still say yes counts');
select tests.clear_authentication();
update public.review_invitations set reply_by = now() - interval '1 day' where submission = :'p1' and scholar = :'second';
select is(pg_temp.as_(:'editor', format('select pg_temp.needs(%L, %L)', :'p1', :'ven')), 'unanswered:Reviewer:1', 'until the date for an answer passes');
select pg_temp.as_(:'reviewer', pg_temp.ask_more(:'seat', 40));
select tests.clear_authentication();
update public.assignments set due_at = now() - interval '1 day' where id = :'seat';
select is(pg_temp.as_(:'editor', format('select pg_temp.needs(%L, %L)', :'p1', :'ven')), 'more_time:Reviewer:1,unanswered:Reviewer:1,past_due:Reviewer:1', 'late work and a request are flagged');
select is(pg_temp.as_(:'editor', format('select pg_temp.needs(%L, null)', :'p1')), 'more_time:Reviewer:1,unanswered:Reviewer:1,past_due:Reviewer:1', 'also among the editor''s tasks');
select is(pg_temp.as_(:'admin', format('select pg_temp.needs(%L, %L)', :'p1', :'ven')), 'more_time:Reviewer:1,unanswered:Reviewer:1,past_due:Reviewer:1', 'an admin sees it at the venue');
select is(pg_temp.as_(:'admin', format('select pg_temp.needs(%L, null)', :'p1')), '', 'but not among their tasks');
select is(pg_temp.as_(:'reviewer', format('select pg_temp.needs(%L, %L)', :'p1', :'ven')), '', 'the reviewer sees none of it');
select is(pg_temp.as_(:'author', format('select pg_temp.needs(%L, %L)', :'p1', :'ven')), '', 'nor does an author');
select is(pg_temp.as_(:'outsider', format('select pg_temp.needs(%L, %L)', :'p1', :'ven')), '', 'nor anyone else');
select is(pg_temp.as_(null, format('select pg_temp.needs(%L, %L)', :'p1', :'ven')), '42501', 'nor anyone signed out');
select is(pg_temp.as_(:'editor', format('select string_agg(state, '','') from public.scholar_tasks() where submission = %L', :'p2')), 'nothing', 'a paper reviewed here is not also listed as unstaffed');

-- Before the check, and while returned
select tests.clear_authentication();
update public.submissions set stage = 'submitted' where id = :'p3';
select is(pg_temp.as_(:'editor', format('select pg_temp.needs(%L, null)', :'p3')), 'check:1', 'an unchecked paper needs only its check');
select pg_temp.as_(:'editor', format('select public.return_submission(%L, ''Please fix the title.'')', :'p3'));
select is(pg_temp.as_(:'editor', format('select pg_temp.needs(%L, %L)', :'p3', :'ven')), 'returned:1', 'a returned one waits for its authors');
select is(pg_temp.as_(:'editor', format('select pg_temp.needs(%L, null)', :'p3')), '', 'which is not a task');

-- Guessing at papers
select tests.clear_authentication();
select externalid as id1 from public.submissions where id = :'p1' \gset
select tests.create_volunteer(:'friend', :'rev');
select is(pg_temp.as_(:'friend', format('select public.request_compensation(%L, %L, %L)', :'ven', :'id1', :'rev')), 'RR020', 'a volunteer who is not assigned is told there is no such paper');
select is(pg_temp.as_(:'friend', format('select public.request_compensation(%L, ''CM-NONE'', %L)', :'ven', :'rev')), 'RR020', 'as for one that does not exist');
select is(pg_temp.as_(:'author', format('select public.request_compensation(%L, %L, %L)', :'ven', :'id1', :'rev')), 'RR020', 'as is an author');
select isnt(pg_temp.as_(:'reviewer', format('select public.request_compensation(%L, %L, %L)', :'ven', :'id1', :'rev')), 'RR020', 'whoever is assigned can still ask');
select tests.clear_authentication();
select ok((select compensation_requested_at is not null from public.assignments where id = :'seat'), 'which is recorded');

-- Erasing
select isnt(pg_temp.as_(:'reviewer', 'select public.export_scholar_data() ->> ''extension_requests'''), '[]', 'someone''s export has what they asked');
select tests.clear_authentication();
select public.forget_scholar(:'reviewer');
select is((select string_agg(reason, '') from public.extension_requests where assignment = :'seat'), '', 'and erasing them clears why');

select * from finish();

rollback;
