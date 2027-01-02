-- Reminding reviewers about their reviews, telling editors about late ones, and which are ready to
-- answer (#296). See schemas/review_reminders.sql and schemas/attention.sql.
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
select tests.create_scholar('rr_steward@test.local', true) as steward \gset
select tests.create_scholar('rr_admin@test.local') as admin \gset
select tests.create_scholar('rr_authoradmin@test.local') as authoradmin \gset
select tests.create_scholar('rr_editor@test.local') as editor \gset
select tests.create_scholar('rr_ae@test.local') as ae \gset
select tests.create_scholar('rr_author@test.local') as author \gset
select tests.create_scholar('rr_writer@test.local') as writer \gset
select tests.create_scholar('rr_second@test.local') as second \gset
select tests.create_scholar('rr_idle@test.local') as idle \gset
select tests.create_scholar('rr_outsider@test.local') as outsider \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'authoradmin']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as aes \gset
select tests.create_role(:'ven', 2) as rev \gset
update public.roles set approver = :'top', name = 'Associate Editor' where id = :'aes';
update public.roles set approver = :'aes', name = 'Reviewer' where id = :'rev';
select tests.create_volunteer(:'editor', :'top');
select tests.create_submission_type(:'ven', 0) as stype \gset
select tests.create_submission_type(:'ven', 0) as other_type \gset
update public.venues
set hosting_enabled = true, manuscript_id_pattern = 'RR-{year}-{number}', hosts_reviews = true
where id = :'ven';
insert into public.compensation (submission_type, role, amount) values (:'stype', :'top', 0), (:'stype', :'aes', 0), (:'stype', :'rev', 10);
insert into public.review_questions (venueid, roleid, kind, prompt, word_limit, audience, rank)
values (:'ven', :'rev', 'text', 'Strengths?', 5, 'authors', 0) returning id as q_text \gset
insert into public.review_questions (venueid, roleid, kind, prompt, options, required, audience, rank)
values (:'ven', :'rev', 'scale', 'Methods?', '{Unsound,Questionable,Sound}', false, 'reviewers', 1) returning id as q_scale \gset
insert into public.review_questions (venueid, roleid, kind, prompt, required, audience, rank)
values (:'ven', :'rev', 'text', 'Editors only?', false, 'editors', 2) returning id as q_secret \gset
insert into public.review_questions (venueid, roleid, kind, prompt, submission_types, rank)
values (:'ven', :'rev', 'text', 'About another type', array[:'other_type']::uuid[], 3);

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
create function pg_temp.seat (_paper uuid, _who uuid, _role uuid, _confirmed boolean default true) returns uuid language sql security definer as $$
	insert into public.assignments (venue, submission, scholar, role, approved, confirmed_at, due_at)
	select s.venue, _paper, _who, _role, true, case when _confirmed then now() end, now() + interval '10 days'
	from public.submissions s where s.id = _paper returning id
$$;
create function pg_temp.review_of (_paper uuid, _who uuid) returns uuid language sql security definer as $$
	select id from public.reviews where submission = _paper and scholar = _who
$$;
create function pg_temp.save (_review uuid, _revision integer, _answers jsonb) returns text language sql as $$
	select format('select revision from public.save_review(%L, %s, %L)', _review, _revision, _answers)
$$;
create function pg_temp.submit (_review uuid, _revision integer) returns text language sql as $$
	select format('select public.submit_review(%L, %s)', _review, _revision)
$$;
-- What someone reads of a paper's submitted reviews: the answers of each
create function pg_temp.reads (_paper uuid) returns text language sql as $$
	select format($q$select string_agg((select string_agg(a ->> 'answer', '|') from jsonb_array_elements(r.answers) a), ' / ') from public.paper_reviews(%L) r$q$, _paper)
$$;
create function pg_temp.told (_event text) returns text language sql security definer as $$
	select coalesce(string_agg(email, ',' order by email), '') from public.emails where event = _event
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

insert into public.tokens (venue, currency) select :'ven', :'cur' from generate_series(1, 35);
-- Time stands still in a test, so this moves an assignment along: when its due date was set and is.
create function pg_temp.age (_seat uuid, _set_days_ago numeric, _due_in_days numeric) returns void language plpgsql security definer as $$
begin
	-- A table can't be altered while triggers on it wait for the transaction to end (paper_discussions.sql).
	set constraints all immediate;
	set constraints all deferred;
	alter table public.assignments disable trigger start_review_reminders;
	update public.assignments set due_at = now() + _due_in_days * interval '1 day' where id = _seat;
	alter table public.assignments enable trigger start_review_reminders;
	update public.review_reminders set since = now() - _set_days_ago * interval '1 day' where assignment = _seat;
end;
$$;
-- Run the job, and say what it sent.
create function pg_temp.run () returns text language plpgsql security definer as $$
declare
	_sent text;
begin
	delete from public.emails;
	perform private.remind_reviewers();
	select coalesce(string_agg(event || ':' || split_part(email, '@', 1), ',' order by event, email), 'nothing') into _sent from public.emails;
	return _sent;
end;
$$;
create function pg_temp.listed (_paper uuid) returns text language sql as $$
	select coalesce(string_agg(concat_ws(':', split_part(s.email, '@', 1), r.kind, case when r.off then 'off' end, r.message ->> 'subject',
		case when r.sent_at is not null then 'sent' else coalesce(round(extract(epoch from r.remind_at - now()) / 86400, 1)::text, 'gone') end), ',' order by s.email, r.kind), '')
	from public.paper_reminders(_paper) r
	join public.assignments a on a.id = r.assignment join public.scholars s on s.id = a.scholar
$$;
create function pg_temp.set_ (_seat uuid, _kind text, _send boolean, _message jsonb default null) returns text language sql as $$
	select format('select public.set_review_reminder(%L, %L, %L, %L)', _seat, _kind, _send, _message)
$$;
create function pg_temp.needs (_paper uuid, _venue uuid) returns text language sql as $$
	select coalesce(string_agg(concat_ws(':', need, role_name, count), ','), '')
	from public.papers_needing_attention(_venue) where submission = _paper
$$;
create function pg_temp.kinds (_seat uuid) returns integer language sql security definer as $$
	select count(*)::integer from public.review_reminders where assignment = _seat
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

update public.roles set people_needed = 0 where venueid = :'ven';
select pg_temp.paper('First', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p1 \gset
select pg_temp.paper('Second', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p2 \gset
select pg_temp.paper('Third', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p3 \gset
select tests.clear_authentication();
select pg_temp.seat(:'p1', :'ae', :'aes') as ae_seat \gset
select pg_temp.seat(:'p1', :'writer', :'rev') as seat \gset

-- When each goes
select is(pg_temp.kinds(:'seat'), 3, 'someone given a date has reminders lined up');
select is(pg_temp.as_(:'ae', format('select pg_temp.listed(%L)', :'p1')), 'rr_writer:due_soon:7.0,rr_writer:overdue:11.0', 'three days before, and a day after');
select tests.clear_authentication();
select is(public._review_remind_at('due_soon', now(), now() + interval '4 days'), now() + interval '2 days', 'or halfway, for someone given less than six days');
select is(pg_temp.run(), 'nothing', 'nothing goes early');
select pg_temp.age(:'seat', 7, 3);
select is(pg_temp.run(), 'ReviewDueSoon:rr_writer', 'the first goes to the reviewer three days before');
select is((select args ->> 3 from public.emails), to_char((now() + interval '3 days') at time zone 'UTC', 'FMMonth FMDD, YYYY'), 'with the date it is due');
select is(pg_temp.run(), 'nothing', 'and goes once');
select is(pg_temp.as_(:'ae', format('select pg_temp.listed(%L)', :'p1')), 'rr_writer:due_soon:sent,rr_writer:overdue:4.0', 'which the page can say');
select tests.clear_authentication();
select pg_temp.age(:'seat', 11, -0.9);
select is(pg_temp.run(), 'nothing', 'nothing goes within a day of the due date');
select pg_temp.age(:'seat', 11, -1);
select is(pg_temp.run(), 'ReviewOverdue:rr_writer,ReviewOverdueToEditors:rr_editor', 'a day late, the reviewer is reminded and the editor told');
select is((select count(*)::integer from public.emails where event = 'ReviewOverdueToEditors' and args::text like '%writer%'), 0, 'without a name');
select is(pg_temp.run(), 'nothing', 'once');
select ok((select approved from public.assignments where id = :'seat'), 'and nobody is taken off the paper');

-- Changing the date starts again
select pg_temp.as_(:'ae', format('select public.set_due_date(%L, now() + interval ''10 days'')', :'seat'));
select is(pg_temp.as_(:'ae', format('select pg_temp.listed(%L)', :'p1')), 'rr_writer:due_soon:7.0,rr_writer:overdue:11.0', 'a new date starts both again');
select tests.clear_authentication();
update public.assignments set confirmed_at = now(), due_at = due_at where id = :'seat';
select pg_temp.age(:'seat', 7, 3);
select is(pg_temp.run(), 'ReviewDueSoon:rr_writer', 'which are sent again');
update public.assignments set due_at = due_at, approved = true where id = :'seat';
select ok((select sent_at is not null from public.review_reminders where assignment = :'seat' and kind = 'due_soon'), 'saving the same date does not start them again');

-- Asking for more time
select pg_temp.as_(:'ae', format('select public.set_due_date(%L, now() + interval ''10 days'')', :'seat'));
select pg_temp.as_(:'writer', format('select public.request_extension(%L, now() + interval ''30 days'')', :'seat'));
select tests.clear_authentication();
select pg_temp.age(:'seat', 12, -2);
select is(pg_temp.run(), 'nothing', 'nothing goes while a request for more time waits');
select pg_temp.as_(:'ae', format('select public.decline_extension(%L)', (select id from public.extension_requests where status = 'open')));
select tests.clear_authentication();
select is(pg_temp.run(), 'ReviewOverdue:rr_writer,ReviewOverdueToEditors:rr_editor', 'it goes once that is declined, without the one for before the date');
select is(pg_temp.as_(:'ae', format('select pg_temp.listed(%L)', :'p1')), 'rr_writer:due_soon:gone,rr_writer:overdue:sent', 'that one is gone');
select is(pg_temp.as_(:'ae', pg_temp.set_(:'seat', 'due_soon', false)), 'RR084', 'and too late to change');
select is(pg_temp.as_(:'ae', pg_temp.set_(:'seat', 'overdue', false)), 'RR084', 'as is one that was sent');

-- Who sees and changes them
select pg_temp.as_(:'ae', format('select public.set_due_date(%L, now() + interval ''10 days'')', :'seat'));
select is(pg_temp.as_(who::uuid, format('select pg_temp.listed(%L)', :'p1')), said, 'reminders seen by ' || name)
from (values (:'writer', '', 'the reviewer'), (:'author', '', 'an author'), (:'authoradmin', '', 'an admin who wrote it'),
	(:'outsider', '', 'anyone else'), (:'editor', 'rr_writer:due_soon:7.0,rr_writer:overdue:11.0', 'the editor'),
	(:'admin', 'rr_writer:due_soon:7.0,rr_writer:overdue:11.0', 'an admin')) as t (who, said, name);
select is(pg_temp.as_(null, format('select count(*)::text from public.paper_reminders(%L)', :'p1')), '42501', 'nor by anyone signed out');
select is(pg_temp.as_(who::uuid, pg_temp.set_(:'seat', 'due_soon', false)), '42501', 'not turned off by ' || name)
from (values (:'writer', 'the reviewer'), (:'author', 'an author'), (:'authoradmin', 'an admin who wrote it'), (:'outsider', 'anyone else'), (null, 'someone signed out')) as t (who, name);
select is(pg_temp.as_(:'ae', pg_temp.set_(:'seat', 'editors', false)), '42501', 'the one to editors cannot be turned off');
select is(pg_temp.as_(:'editor', 'select off::text from public.review_reminders'), '42501', 'nobody reads the table');
select tests.clear_authentication();
select is((select count(*)::integer from pg_proc p join pg_namespace n on n.oid = p.pronamespace
	where p.proname in ('remind_reviewers', '_review_outstanding', '_review_remind_at', 'start_review_reminders')
		and (has_function_privilege('authenticated', p.oid, 'execute') or has_function_privilege('anon', p.oid, 'execute'))), 0, 'nor runs what is behind them');

-- Changing them
select is(pg_temp.as_(:'ae', pg_temp.set_(:'seat', 'due_soon', false)), '', 'one is turned off');
select is(pg_temp.as_(:'ae', pg_temp.set_(:'seat', 'overdue', true, '{"subject": "Hello?", "body": "Any news on {paper}?"}')), '', 'and the other reworded');
select tests.clear_authentication();
select pg_temp.age(:'seat', 8, 2);
select is(pg_temp.run(), 'nothing', 'the one turned off is not sent');
select pg_temp.as_(:'ae', format('select public.set_due_date(%L, now() + interval ''10 days'')', :'seat'));
select is(pg_temp.as_(:'ae', format('select pg_temp.listed(%L)', :'p1')), 'rr_writer:due_soon:off:7.0,rr_writer:overdue:Hello?:11.0', 'a new date keeps both choices');
select tests.clear_authentication();
select pg_temp.age(:'seat', 12, -2);
select is(pg_temp.run(), 'ReviewOverdue:rr_writer,ReviewOverdueToEditors:rr_editor', 'the reworded one goes');
select is((select wording ->> 'subject' from public.emails where event = 'ReviewOverdue'), 'Hello?', 'as it was written');
select is((select s.email from public.email_authors w join public.scholars s on s.id = w.scholar join public.emails e on e.id = w.email where e.event = 'ReviewOverdue'), 'rr_ae@test.local', 'and by whom');
select is((select wording from public.emails where event = 'ReviewOverdueToEditors'), null, 'while the editor''s keeps the usual words');
select pg_temp.as_(:'ae', format('select public.set_due_date(%L, now() + interval ''10 days'')', :'seat'));
select is(pg_temp.as_(:'ae', format('select pg_temp.listed(%L)', :'p1')), 'rr_writer:due_soon:off:7.0,rr_writer:overdue:11.0', 'words that were sent are not used again');
select is(pg_temp.as_(:'ae', pg_temp.set_(:'seat', 'due_soon', true)), '', 'one can be turned back on');

-- Submitting
select tests.authenticate_as(:'writer');
select public.start_review(:'seat') as review \gset
select is(pg_temp.as_(:'ae', format('select pg_temp.listed(%L)', :'p1')), 'rr_writer:due_soon:7.0,rr_writer:overdue:11.0', 'starting a review changes nothing editors see');
select pg_temp.as_(:'writer', pg_temp.save(:'review', 1, jsonb_build_object(:'q_text', 'Fine')));
select is(pg_temp.as_(:'ae', format('select pg_temp.needs(%L, null)', :'p1')), '', 'nothing needs them yet');
select is(pg_temp.as_(:'writer', pg_temp.submit(:'review', 2)), '1', 'it is submitted');
select is(pg_temp.as_(:'ae', format('select pg_temp.listed(%L)', :'p1')), '', 'which leaves no reminders');
select is(pg_temp.as_(:'ae', pg_temp.set_(:'seat', 'overdue', false)), 'RR084', 'or any to change');
select tests.clear_authentication();
select pg_temp.age(:'seat', 12, -2);
select is(pg_temp.run(), 'nothing', 'a submitted review is not late');
select is(pg_temp.as_(:'ae', format('select pg_temp.needs(%L, null)', :'p1')), 'to_answer:Reviewer:1', 'it is ready to answer, and not past due');
select is(pg_temp.as_(:'editor', format('select pg_temp.needs(%L, %L)', :'p1', :'ven')), 'to_decide:1,to_answer:Reviewer:1', 'which the editor sees too, and that they can decide');
select is(pg_temp.as_(:'authoradmin', format('select pg_temp.needs(%L, %L)', :'p1', :'ven')), '', 'an admin who wrote it does not');
select is(pg_temp.as_(:'writer', format('select pg_temp.needs(%L, %L)', :'p1', :'ven')), '', 'nor does its writer');

-- Asked to improve it
select is(pg_temp.as_(:'ae', format('select public.return_review(%L, 1, ''Say more.'', now() + interval ''10 days'')', :'review')), '', 'it is sent back');
select is(pg_temp.as_(:'ae', format('select pg_temp.needs(%L, null)', :'p1')), '', 'so there is nothing to answer');
select is(pg_temp.as_(:'ae', format('select pg_temp.listed(%L)', :'p1')), 'rr_writer:due_soon:7.0,rr_writer:overdue:11.0', 'and its new date has reminders');
select tests.clear_authentication();
select pg_temp.age(:'seat', 12, -2);
select is(pg_temp.run(), 'ReviewOverdue:rr_writer,ReviewOverdueToEditors:rr_editor', 'which are sent if it is late again');

-- Who is left alone
select pg_temp.seat(:'p2', :'ae', :'aes') as ae_seat2 \gset
select pg_temp.seat(:'p2', :'writer', :'rev') as w2 \gset
select pg_temp.seat(:'p2', :'second', :'rev') as s2 \gset
select pg_temp.seat(:'p2', :'idle', :'rev') as i2 \gset
select pg_temp.age(s::uuid, 12, -2) from unnest(array[:'ae_seat2', :'w2', :'s2', :'i2']) s;
insert into public.conflicts (submissionid, scholarid) values (:'p2', :'idle');
select is(pg_temp.run(), 'ReviewOverdue:rr_second,ReviewOverdue:rr_writer,ReviewOverdueToEditors:rr_editor', 'editors get one email for reviews late together; not someone with a conflict, or a role with no form');
update public.review_reminders set sent_at = null;
update public.submissions set stage = 'withdrawn' where id = :'p2';
update public.assignments set approved = false where submission = :'p1' and scholar = :'writer';
select is(pg_temp.run(), 'nothing', 'nor about a paper that left review, or to someone taken off one');

-- Told: whoever invited them
select pg_temp.seat(:'p3', :'ae', :'aes') as ae_seat3 \gset
select tests.create_volunteer(:'second', :'rev');
select pg_temp.as_(:'ae', format('select public.invite_to_review(%L, %L, %L, now() + interval ''10 days'')', :'p3', :'rev', :'second')) as invitation \gset
select is(pg_temp.as_(:'second', format('select public.answer_invitation(%L, ''accepted'', '''')', :'invitation')) <> '42501', true, 'someone accepts');
select tests.clear_authentication();
select id as s3 from public.assignments where submission = :'p3' and scholar = :'second' \gset
select is(pg_temp.kinds(:'s3'), 3, 'which lines up their reminders');
select pg_temp.age(:'s3', 12, -2);
select is(pg_temp.run(), 'ReviewOverdue:rr_second,ReviewOverdueToEditors:rr_ae', 'whoever invited them is told');

-- Reviewed elsewhere
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as elsewhere \gset
select pg_temp.seat(:'elsewhere', :'writer', :'rev') as w4 \gset
select is(pg_temp.kinds(:'w4'), 0, 'a paper reviewed elsewhere has none');
select is((select count(*)::integer from cron.job where jobname = 'remind-reviewers' and active), 1, 'the job is scheduled');

-- Erasing
select pg_temp.as_(:'ae', format('select public.set_due_date(%L, now() + interval ''10 days'')', :'s3'));
select pg_temp.as_(:'ae', pg_temp.set_(:'s3', 'overdue', true, '{"subject": "Dear Second", "body": "Any news?"}'));
select tests.clear_authentication();
select public.forget_scholar(:'ae');
select is((select writer from public.review_reminders where assignment = :'s3' and kind = 'overdue'), null, 'erasing an editor removes that they wrote it');
select public.forget_scholar(:'second');
select is((select message from public.review_reminders where assignment = :'s3' and kind = 'overdue'), null, 'and erasing a reviewer, what was written to them');

select * from finish();

rollback;
