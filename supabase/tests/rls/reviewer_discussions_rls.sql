-- The discussion among a paper's reviewers who have submitted, and its editors (#59, #297): when it
-- opens, who is in it, and that nobody learns who someone is, or that it exists, who shouldn't. See
-- schemas/paper_messages.sql and paper_discussions.sql.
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
select tests.create_scholar('dc_steward@test.local', true) as steward \gset
select tests.create_scholar('dc_admin@test.local') as admin \gset
select tests.create_scholar('dc_authoradmin@test.local') as authoradmin \gset
select tests.create_scholar('dc_editor@test.local') as editor \gset
select tests.create_scholar('dc_ae@test.local') as ae \gset
select tests.create_scholar('dc_author@test.local') as author \gset
select tests.create_scholar('dc_writer@test.local') as writer \gset
select tests.create_scholar('dc_second@test.local') as second \gset
select tests.create_scholar('dc_idle@test.local') as idle \gset
select tests.create_scholar('dc_outsider@test.local') as outsider \gset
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
set hosting_enabled = true, manuscript_id_pattern = 'DC-{year}-{number}', hosts_reviews = true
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

create function pg_temp.settle () returns void language plpgsql as $$
begin
	set constraints all immediate;
	set constraints all deferred;
end;
$$;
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
	set constraints all immediate;
	set constraints all deferred;
	perform tests.clear_authentication();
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
create function pg_temp.told_args (_event text) returns text language sql security definer as $$
	select coalesce(string_agg(args::text, '; ' order by id), '') from public.emails where event = _event
$$;
-- A review by someone newly assigned, submitted
create function pg_temp.reviewed (_paper uuid, _who uuid, _role uuid, _q uuid) returns uuid language plpgsql as $$
declare
	_id uuid;
begin
	perform tests.clear_authentication();
	perform pg_temp.seat(_paper, _who, _role);
	perform tests.authenticate_as(_who);
	select public.start_review(a.id) into _id from public.assignments a where a.submission = _paper and a.scholar = _who;
	perform public.save_review(_id, 1, jsonb_build_object(_q, 'Version one'));
	perform public.submit_review(_id, 2);
	perform pg_temp.settle();
	perform tests.clear_authentication();
	return _id;
end;
$$;
create function pg_temp.accept (_review uuid, _version integer) returns text language sql as $$
	select format('select public.accept_review(%L, %s, ''{role} {title}'', ''Mint {shortfall}'') ->> ''status''', _review, _version)
$$;
create function pg_temp.improve (_review uuid, _version integer, _message text default 'Say more', _days integer default 7) returns text language sql as $$
	select format('select public.return_review(%L, %s, %L, now() + make_interval(days => %s))', _review, _version, _message, _days)
$$;
create function pg_temp.withhold (_review uuid, _version integer, _pay boolean, _reason text default 'Not usable') returns text language sql as $$
	select format('select public.withhold_review(%L, %s, %L, ''p'', ''Mint {shortfall}'', %L) ->> ''status''', _review, _version, _reason, _pay)
$$;
-- How a review stands, to whoever asks
create function pg_temp.stands (_paper uuid, _review uuid) returns text language sql as $$
	select format($q$select concat_ws('|', outcome, message, paid) from public.paper_reviews(%L) where id = %L$q$, _paper, _review)
$$;
create function pg_temp.seat_of (_review uuid) returns text language sql security definer as $$
	select concat_ws('|', a.approved, a.completed, a.compensation_requested_at is not null)
	from public.reviews r join public.assignments a on a.id = r.assignment where r.id = _review
$$;
create function pg_temp.balance (_who uuid) returns integer language sql security definer as $$
	select count(*)::integer from public.tokens where scholar = _who
$$;
create function pg_temp.assignment_of (_review uuid) returns uuid language sql security definer as $$
	select assignment from public.reviews where id = _review
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

-- Another reviewer's review, as someone reads it: who, answers, and everything that isn't theirs to know
create function pg_temp.sees (_paper uuid, _review uuid) returns text language sql as $$
	select format($q$select concat_ws('|',
		case when whole then 'whole' end, coalesce(scholar::text, 'no name'), case when hidden then 'hidden' else 'told' end,
		(select string_agg(a ->> 'answer', '+') from jsonb_array_elements(answers) a),
		case when partial then 'more for editors' end, assignment, outcome, message, paid, decided_at,
		case when conflicted then 'conflicted' end)
		from public.paper_reviews(%L) where id = %L$q$, _paper, _review)
$$;
create function pg_temp.answered (_paper uuid, _who uuid, _role uuid, _answers jsonb) returns uuid language plpgsql as $$
declare
	_id uuid;
begin
	perform tests.clear_authentication();
	perform pg_temp.seat(_paper, _who, _role);
	perform tests.authenticate_as(_who);
	select public.start_review(a.id) into _id from public.assignments a where a.submission = _paper and a.scholar = _who;
	perform public.save_review(_id, 1, _answers);
	perform public.submit_review(_id, 2);
	perform pg_temp.settle();
	perform tests.clear_authentication();
	return _id;
end;
$$;
create function pg_temp.label_of (_paper uuid, _who uuid) returns text language sql security definer as $$
	select label_set || ' ' || item from public.reviewer_labels where submission = _paper and scholar = _who
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

create function pg_temp.kinds (_paper uuid) returns text language sql as $$
	select format($q$select string_agg(c.kind || ':' || c.side, ',' order by c.kind) from public.my_conversations(%L) c$q$, _paper)
$$;
create function pg_temp.signed (_c uuid) returns text language sql as $$
	select format($q$select string_agg(concat_ws(':', case when m.mine then 'mine' when m.writer is null then 'hidden' else 'named' end, m.side, m.role_name), ' / ') from public.conversation_messages(%L) m$q$, _c)
$$;
create function pg_temp.post (_c uuid, _body text) returns text language sql as $$
	select format('select case when public.post_message(%L, %L) is not null then ''sent'' end', _c, _body)
$$;
create function pg_temp.message (_body text) returns uuid language sql security definer as $$
	select id from public.paper_messages where body = _body
$$;
create function pg_temp.unread (_c uuid, _paper uuid) returns text language sql as $$
	select format('select unread from public.my_conversations(%L) where id = %L', _paper, _c)
$$;
create function pg_temp.age (_by interval) returns void language sql security definer as $$
	update public.paper_messages set created_at = created_at - _by;
	update public.paper_message_reads set read_to = read_to - _by, told_to = told_to - _by;
$$;
create function pg_temp.convo (_paper uuid) returns uuid language sql security definer as $$
	select id from public.paper_conversations where submission = _paper and kind = 'reviewers'
$$;
create function pg_temp.part (_paper uuid) returns text language sql as $$
	select format('select side::text from public.my_conversations(%L) where kind = ''reviewers''', _paper)
$$;
create function pg_temp.said (_c uuid) returns text language sql as $$
	select format($q$select string_agg(m.body, ' / ') from public.conversation_messages(%L) m$q$, _c)
$$;
create function pg_temp.state (_paper uuid) returns text language sql as $$
	select format('select public.discussion_state(%L)', _paper)
$$;
create function pg_temp.told () returns text language sql security definer as $$
	select coalesce(string_agg(event || ':' || split_part(split_part(email, '@', 1), '_', 2), ',' order by event, email), '')
	from public.emails where event in ('MessageAmongReviewers', 'DiscussionOpened')
$$;
create function pg_temp.tell () returns text language plpgsql security definer as $$
begin
	delete from public.emails where event in ('MessageAmongReviewers', 'DiscussionOpened');
	perform pg_temp.age('6 minutes');
	perform private.tell_conversations();
	return pg_temp.told();
end;
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

select pg_temp.paper('Discussed', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p1 \gset
select jsonb_build_object(:'q_text', 'Fine', :'q_scale', 'Sound', :'q_secret', 'Secret') as full_answers \gset
select tests.create_scholar('dc_third@test.local') as third \gset
select pg_temp.seat(:'p1', :'ae', :'aes');
select pg_temp.seat(:'p1', :'idle', :'rev') as idle_seat \gset

-- ---- Opening as each submits -------------------------------------------------------
select is(pg_temp.as_(:'editor', pg_temp.state(:'p1')), 'waiting', 'before anyone submits, editors know it is waiting');
select is(pg_temp.as_(who, pg_temp.state(:'p1')), 'nothing', format('%s is told nothing of it', name))
from (values (:'idle'::uuid, 'a reviewer'), (:'author', 'an author'), (:'authoradmin', 'an author who is an admin'), (:'outsider', 'an outsider')) t (who, name);
select is(pg_temp.as_(:'editor', format('select public.open_discussion(%L)::text', :'p1')), 'RR099', 'and it can''t be opened early');
select pg_temp.answered(:'p1', :'writer', :'rev', :'full_answers') as r_writer \gset
select pg_temp.convo(:'p1') as c \gset
select isnt(:'c'::uuid, null, 'the first review opens it');
select is(pg_temp.told(), '', 'and nobody needs telling, since its writer is there');
select is(pg_temp.as_(:'idle', format('select count(*) from public.start_review(%L)', :'idle_seat')), '1', 'another reviewer starts theirs');
select is(pg_temp.as_(:'editor', pg_temp.state(:'p1')), 'nothing', 'it is no longer waiting for anything');

-- ---- Who is in it ------------------------------------------------------------------
select is(pg_temp.as_(who, pg_temp.part(:'p1')), side, format('%s: %s', name, side))
from (values
	(:'editor'::uuid, 'the editor', 'editor'), (:'admin', 'an admin', 'editor'), (:'ae', 'an Associate Editor', 'editor'),
	(:'writer', 'a reviewer who submitted', 'reviewer'), (:'idle', 'a reviewer who has not', 'nothing'),
	(:'author', 'an author', 'nothing'), (:'authoradmin', 'an author who is an admin', 'nothing'),
	(:'steward', 'a steward', 'nothing'), (:'outsider', 'an outsider', 'nothing')
) t (who, name, side);
select is(pg_temp.as_(null, pg_temp.part(:'p1')), '42501', 'nobody signed out can ask');
select is(pg_temp.as_(:'writer', pg_temp.post(:'c', 'Are the methods sound?')), 'sent', 'a reviewer writes');
select pg_temp.answered(:'p1', :'second', :'rev', :'full_answers') as r_second \gset
select is(pg_temp.as_(:'second', pg_temp.said(:'c')), 'Are the methods sound?', 'someone who submits later reads what was said');
select is(pg_temp.as_(:'second', pg_temp.post(:'c', 'I think so.')), 'sent', 'and writes');
select is(pg_temp.as_(:'editor', pg_temp.post(:'c', 'Say why?')), 'sent', 'so does the editor');
select is(pg_temp.as_(:'admin', pg_temp.post(:'c', 'Noted.')), 'sent', 'and an admin');
select is(pg_temp.as_(who, pg_temp.said(:'c')), 'nothing', format('%s reads nothing', name))
from (values (:'idle'::uuid, 'a reviewer who has not submitted'), (:'author', 'an author'), (:'authoradmin', 'an author who is an admin'), (:'steward', 'a steward'), (:'outsider', 'an outsider')) t (who, name);
select is(pg_temp.as_(who, pg_temp.post(:'c', 'Let me in')), 'RR096', format('%s cannot write', name))
from (values (:'idle'::uuid, 'a reviewer who has not submitted'), (:'author', 'an author'), (:'authoradmin', 'an author who is an admin'), (:'steward', 'a steward'), (:'outsider', 'an outsider')) t (who, name);
select is(pg_temp.as_(:'idle', $$select string_agg(need, ',') from public.papers_needing_attention(null) where need = 'unread'$$), 'nothing', 'or learns that there is something to read');
select is(pg_temp.as_(:'second', pg_temp.unread(:'c', :'p1')), '3', 'someone in it is told how much is unread');

-- ---- Labels and names ------------------------------------------------------------------
select is(pg_temp.as_(:'writer', pg_temp.signed(:'c')), 'mine:reviewer:Reviewer / hidden:reviewer:Reviewer / hidden:editor:' || (select name from public.roles where id = :'top') || ' / hidden:editor', 'reviewers know nobody by name');
select is(pg_temp.as_(:'editor', format('select string_agg(distinct (writer is null)::text, '','') from public.conversation_messages(%L)', :'c')), 'false', 'editors know everybody');
select is(pg_temp.as_(:'writer', format('select label_set || '' '' || label_item from public.conversation_messages(%L) where body = ''I think so.''', :'c')), pg_temp.label_of(:'p1', :'second'), 'another reviewer''s message has their label');
select is(pg_temp.as_(:'writer', format('select concat_ws('' '', label_set, label_item, role_name, named) from public.my_conversations(%L) where kind = ''reviewers''', :'p1')), pg_temp.label_of(:'p1', :'writer') || ' Reviewer f', 'and they are told what they are called');
update public.venues set reviewers_named = true where id = :'ven';
select is(pg_temp.as_(:'writer', format('select (writer is null)::text from public.conversation_messages(%L) where body = ''I think so.''', :'c')), 'true', 'showing names later doesn''t name someone who wasn''t told');
select is(pg_temp.as_(:'second', pg_temp.post(:'c', 'Still unnamed?')), 'sent', 'who writes again');
select is(pg_temp.as_(:'writer', format('select (writer is null)::text from public.conversation_messages(%L) where body = ''Still unnamed?''', :'c')), 'true', 'and still isn''t named');
select pg_temp.answered(:'p1', :'third', :'rev', :'full_answers') as r_third \gset
select is(pg_temp.as_(:'third', pg_temp.post(:'c', 'I know you see my name.')), 'sent', 'someone told that names show writes');
select is(pg_temp.as_(:'third', format('select named::text from public.my_conversations(%L) where kind = ''reviewers''', :'p1')), 'true', 'and is told so here');
select is(pg_temp.as_(:'writer', format('select (writer = %L)::text from public.conversation_messages(%L) where body like ''I know%%''', :'third', :'c')), 'true', 'and is named');
update public.venues set reviewers_named = false where id = :'ven';
select is(pg_temp.as_(:'writer', format('select (writer is null)::text from public.conversation_messages(%L) where body like ''I know%%''', :'c')), 'true', 'until the venue stops showing names');

-- ---- Hiding ----------------------------------------------------------------------------
select is(pg_temp.as_(who, format('select public.hide_message(%L, true)::text', pg_temp.message('I think so.'))), 'RR096', format('%s can''t hide a message', name))
from (values (:'writer'::uuid, 'another reviewer'), (:'second', 'its writer'), (:'author', 'an author'), (:'outsider', 'an outsider')) t (who, name);
select is(pg_temp.as_(:'ae', format('select public.hide_message(%L, true)::text', pg_temp.message('I think so.'))), '', 'an editor can');
select is(pg_temp.as_(:'writer', format('select ''['' || body || '']'' || hidden from public.conversation_messages(%L) where id = %L', :'c', pg_temp.message('I think so.'))), '[]true', 'other reviewers see that it was, and not what it said');
select is(pg_temp.as_(who, format('select body from public.conversation_messages(%L) where hidden', :'c')), 'I think so.', format('%s still reads it', name))
from (values (:'second'::uuid, 'its writer'), (:'editor', 'an editor')) t (who, name);
select is(pg_temp.as_(:'writer', pg_temp.unread(:'c', :'p1')), '4', 'it isn''t unread for other reviewers');
select is(pg_temp.as_(:'editor', pg_temp.unread(:'c', :'p1')), '5', 'and is for an editor');
select is(pg_temp.as_(:'editor', format('select public.hide_message(%L, false)::text', pg_temp.message('I think so.'))), '', 'an editor can show it again');
select is(pg_temp.as_(:'writer', format('select body from public.conversation_messages(%L) where id = %L', :'c', pg_temp.message('I think so.'))), 'I think so.', 'and it is read');
select is(pg_temp.as_(:'ae', format('select public.hide_message(%L, true)::text', pg_temp.message('Say why?'))), 'RR096', 'what an editor wrote can''t be hidden');
select id as private_c from public.paper_conversations where submission = :'p1' and kind = 'private' and reviewer = :'second' \gset
select pg_temp.as_(:'second', pg_temp.post(:'private_c', 'In private.'));
select is(pg_temp.as_(:'editor', format('select public.hide_message(%L, true)::text', pg_temp.message('In private.'))), 'RR096', 'or anything in another conversation');

-- ---- Emails ----------------------------------------------------------------------------
select is(pg_temp.tell(), 'MessageAmongReviewers:admin,MessageAmongReviewers:ae,MessageAmongReviewers:editor,MessageAmongReviewers:second,MessageAmongReviewers:third,MessageAmongReviewers:writer', 'everyone in it with something to read is emailed');
select is((select count(*)::int from public.emails where event = 'MessageAmongReviewers' and (sender is not null or args::text like '%methods%')), 0, 'without who wrote, or what');
select is(pg_temp.as_(:'writer', pg_temp.post(:'c', 'More.')), 'sent', 'another message');
select is(pg_temp.tell(), '', 'emails nobody again until they read it');
select pg_temp.as_(who, format('select public.mark_read(%L)', pg_temp.message('More.'))) from (values (:'editor'::uuid), (:'second'), (:'ae')) t (who);
insert into public.notification_settings (scholar, event, enabled) values (:'ae', 'MessageAmongReviewers', false);
select pg_temp.as_(:'writer', pg_temp.post(:'c', 'It was me at that talk.'));
select pg_temp.as_(:'editor', format('select public.hide_message(%L, true)::text', pg_temp.message('It was me at that talk.')));
select is(pg_temp.tell(), 'MessageAmongReviewers:editor', 'a hidden message emails only editors, and only those who want it');

-- ---- Revising a review --------------------------------------------------------------------
create function pg_temp.revisions (_c uuid) returns text language sql as $$
	select format($q$select string_agg(concat_ws(':', version, mine, case when writer is null then 'hidden' else 'named' end, label_item is not null), ',') from public.conversation_revisions(%L)$q$, _c)
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;
select is(pg_temp.as_(:'writer', pg_temp.revisions(:'c')), 'nothing', 'no review has been revised');
update public.paper_conversations set created_at = created_at - interval '1 minute' where id = :'c';
select pg_temp.as_(:'second', pg_temp.save(:'r_second', 2, jsonb_build_object(:'q_text', 'Better')));
select is(pg_temp.as_(:'second', pg_temp.submit(:'r_second', 3)), '2', 'one is');
select is(pg_temp.as_(:'writer', pg_temp.revisions(:'c')), '2:f:hidden:t', 'another reviewer is told whose, by label');
select is(pg_temp.as_(:'second', pg_temp.revisions(:'c')), '2:t:named:t', 'its writer that it is theirs');
select is(pg_temp.as_(:'editor', pg_temp.revisions(:'c')), '2:f:named:t', 'and an editor whose it is');
select is(pg_temp.as_(who, pg_temp.revisions(:'c')), 'nothing', format('%s isn''t told', name))
from (values (:'idle'::uuid, 'a reviewer who has not submitted'), (:'author', 'an author'), (:'outsider', 'an outsider')) t (who, name);

-- ---- Leaving it ------------------------------------------------------------------------------
select pg_temp.as_(:'editor', pg_temp.withhold(:'r_third', 1, false));
select is(pg_temp.as_(:'third', pg_temp.part(:'p1')), 'nothing', 'someone whose review is withheld leaves');
select is(pg_temp.as_(:'third', pg_temp.said(:'c')), 'nothing', 'and reads nothing');
select is(pg_temp.as_(:'third', pg_temp.post(:'c', 'But')), 'RR096', 'or writes');
select is((select count(*)::int from public._told_about(:'c') where scholar = :'third'), 0, 'or is emailed');
select is(pg_temp.as_(:'editor', format('select count(*) from public.conversation_messages(%L) where body like ''I know%%''', :'c')), '1', 'what they wrote stays');
select pg_temp.as_(:'editor', pg_temp.improve(:'r_second', 2));
select is(pg_temp.as_(:'second', pg_temp.part(:'p1')), 'reviewer', 'someone asked to improve theirs stays');
insert into public.conflicts (submissionid, scholarid, reason) values (:'p1', :'second', 'Colleagues'), (:'p1', :'admin', 'Relatives');
select is(pg_temp.as_(who, pg_temp.part(:'p1')), 'nothing', format('%s with a conflict leaves', name)) from (values (:'second'::uuid, 'a reviewer'), (:'admin', 'an admin')) t (who, name);

-- ---- Closing ------------------------------------------------------------------------------------
update public.submissions set status = 'done' where id = :'p1';
select is(pg_temp.as_(:'writer', pg_temp.post(:'c', 'Late')), 'RR097', 'it closes when the paper is done');
select isnt(pg_temp.as_(:'writer', pg_temp.said(:'c')), 'nothing', 'and can still be read');
select is(pg_temp.as_(:'editor', format('select public.hide_message(%L, true)::text', pg_temp.message('More.'))), '', 'and hidden from');

-- ---- Once everyone has submitted -----------------------------------------------------------------
select tests.clear_authentication();
update public.venues set discussion_opens = 'complete' where id = :'ven';
select pg_temp.paper('Waits', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p2 \gset
select pg_temp.seat(:'p2', :'idle', :'rev') as idle2 \gset
select pg_temp.answered(:'p2', :'writer', :'rev', :'full_answers') as w2 \gset
select is(pg_temp.convo(:'p2'), null, 'with one outstanding, it waits');
select is(pg_temp.as_(:'editor', pg_temp.state(:'p2')), 'waiting', 'as editors are told');
select is(pg_temp.as_(:'editor', format('select public.open_discussion(%L)::text', :'p2')), 'RR099', 'and can''t hurry');
select pg_temp.tell();
select tests.clear_authentication();
delete from public.assignments where id = :'idle2';
select pg_temp.settle();
select isnt(pg_temp.convo(:'p2'), null, 'it opens when whoever owed one leaves');
select is(pg_temp.told(), 'DiscussionOpened:writer', 'and tells whoever had been waiting');
select pg_temp.paper('Improves', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p3 \gset
select pg_temp.seat(:'p3', :'idle', :'rev') as idle3 \gset
select pg_temp.answered(:'p3', :'writer', :'rev', :'full_answers') as w3 \gset
select pg_temp.as_(:'editor', pg_temp.improve(:'w3', 1));
select tests.clear_authentication();
delete from public.assignments where id = :'idle3';
select pg_temp.settle();
select is(pg_temp.convo(:'p3'), null, 'a review being improved is outstanding too');

select pg_temp.as_(:'writer', pg_temp.save(:'w3', 2, jsonb_build_object(:'q_text', 'Better')));
select is(pg_temp.as_(:'writer', pg_temp.submit(:'w3', 3)), '2', 'it is improved');
select isnt(pg_temp.convo(:'p3'), null, 'and it opens');

-- ---- A paper that closes, taking people off it ---------------------------------------------------------
select pg_temp.paper('Closes', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p4 \gset
select pg_temp.seat(:'p4', :'idle', :'rev') as idle4 \gset
select pg_temp.answered(:'p4', :'writer', :'rev', :'full_answers') as w4 \gset
select tests.clear_authentication();
delete from public.assignments where id = :'idle4';
update public.submissions set status = 'done' where id = :'p4';
select pg_temp.settle();
select is(pg_temp.convo(:'p4'), null, 'closing a paper doesn''t open its discussion');
select pg_temp.paper('Goes', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p5 \gset
select pg_temp.seat(:'p5', :'writer', :'rev');
delete from public.submissions where id = :'p5';
select lives_ok('select pg_temp.settle()', 'and deleting one is no trouble');

-- ---- When an editor says so, or never ---------------------------------------------------------------------
update public.venues set discussion_opens = 'editor' where id = :'ven';
select pg_temp.paper('Asks', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p6 \gset
select pg_temp.seat(:'p6', :'ae', :'aes');
select pg_temp.answered(:'p6', :'writer', :'rev', :'full_answers') as w6 \gset
select pg_temp.answered(:'p6', :'second', :'rev', :'full_answers') as s6 \gset
select is(pg_temp.convo(:'p6'), null, 'it doesn''t open by itself');
select is(pg_temp.as_(:'editor', pg_temp.state(:'p6')), 'ready', 'editors are told that they can open it');
select is(pg_temp.as_(who, format('select public.open_discussion(%L)::text', :'p6')), 'RR099', format('%s can''t', name))
from (values (:'writer'::uuid, 'a reviewer'), (:'author', 'an author'), (:'outsider', 'an outsider')) t (who, name);
select pg_temp.tell();
select is(pg_temp.as_(:'ae', format('select public.open_discussion(%L)::text', :'p6')), '', 'an editor can');
select is(pg_temp.told(), 'DiscussionOpened:second,DiscussionOpened:writer', 'and every reviewer in it is told, once');
select is(pg_temp.as_(:'ae', format('select public.open_discussion(%L)::text', :'p6')), 'RR099', 'not twice');
select pg_temp.as_(:'editor', pg_temp.withhold(:'s6', 1, true));
select is((select (assignment is not null)::text from public.reviews where id = :'s6'), 'true', 'someone paid for a withheld review is still assigned');
select is(pg_temp.as_(:'second', pg_temp.part(:'p6')), 'nothing', 'and leaves all the same');
select pg_temp.paper('Later apart', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p9 \gset
select pg_temp.answered(:'p9', :'writer', :'rev', :'full_answers') as w9 \gset
update public.venues set reviews_separate = true where id = :'ven';
select is(pg_temp.as_(:'editor', pg_temp.state(:'p9')), 'separate', 'a venue that starts keeping reviews separate opens no more');
update public.venues set reviews_separate = false where id = :'ven';
update public.venues set discussion_opens = 'never' where id = :'ven';
select is(pg_temp.as_(:'writer', pg_temp.part(:'p6')), 'reviewer', 'once open, it stays open');
select pg_temp.paper('Never', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p7 \gset
select pg_temp.answered(:'p7', :'writer', :'rev', :'full_answers') as w7 \gset
select is(pg_temp.convo(:'p7'), null, 'a venue can have none');
select is(pg_temp.as_(:'editor', format('select public.open_discussion(%L)::text', :'p7')), 'RR099', 'even if an editor asks');

-- ---- Reviews kept separate -----------------------------------------------------------------------------------
update public.venues set discussion_opens = 'submitted', reviews_separate = true where id = :'ven';
select pg_temp.paper('Apart', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p8 \gset
select pg_temp.answered(:'p8', :'writer', :'rev', :'full_answers') as w8 \gset
select is(pg_temp.convo(:'p8'), null, 'it can''t open where reviews are kept separate');
select is(pg_temp.as_(:'editor', pg_temp.state(:'p8')), 'separate', 'as editors are told');
update public.venues set reviews_separate = false where id = :'ven';
select pg_temp.answered(:'p8', :'second', :'rev', :'full_answers') as s8 \gset
select is(pg_temp.convo(:'p8'), null, 'or where one of its reviewers was told they would be');
select is(pg_temp.as_(:'editor', format('select public.open_discussion(%L)::text', :'p8')), 'RR099', 'even if an editor asks');
select pg_temp.answered(:'p7', :'second', :'rev', :'full_answers') as s7 \gset
select isnt(pg_temp.convo(:'p7'), null, 'others open');
update public.venues set reviews_separate = true where id = :'ven';
select pg_temp.answered(:'p7', :'third', :'rev', :'full_answers') as t7 \gset
select is(pg_temp.as_(:'third', pg_temp.part(:'p7')), 'nothing', 'someone told theirs would be kept separate isn''t brought into one already open');
select is(pg_temp.as_(:'second', pg_temp.part(:'p7')), 'reviewer', 'and it goes on without them');
update public.venues set reviews_separate = false where id = :'ven';
update public.paper_conversations set created_at = created_at - interval '1 minute' where submission = :'p7';
select pg_temp.as_(:'second', pg_temp.save(:'s7', 2, jsonb_build_object(:'q_text', 'Better')));
select pg_temp.as_(:'second', pg_temp.submit(:'s7', 3));
select is(pg_temp.as_(:'writer', pg_temp.revisions(pg_temp.convo(:'p7'))), '2:f:hidden:t', 'those in it see a revised review');
select is(pg_temp.as_(:'third', pg_temp.revisions(pg_temp.convo(:'p7'))), 'nothing', 'and they don''t');
update public.venues set reviews_separate = false where id = :'ven';

-- ---- What nobody can do directly ----------------------------------------------------------------------------
select is(pg_temp.as_(:'editor', format('select public.%s', f)), '42501', format('nobody can call %s', f))
from unnest(array[format('_open_discussion(%L)', :'p8'), format('_discussion_state(%L)', :'p8'), format('_discussant(%L, %L)', :'p8', :'writer'), 'consider_discussion()']) f;
select is(pg_temp.as_(:'admin', format($$with u as (update public.venues set discussion_opens = 'editor' where id = %L returning 1) select count(*) from u$$, :'ven')), '1', 'an admin chooses when discussions open');
select is(pg_temp.as_(:'second', format($$with u as (update public.venues set discussion_opens = 'editor' where id = %L returning 1) select count(*) from u$$, :'ven')), '0', 'and a reviewer doesn''t');

-- ---- Erasing an account ----------------------------------------------------------------------------------------
select tests.clear_authentication();
update public.paper_messages set writer = null where writer = :'writer';
select is(pg_temp.as_(:'editor', format('select distinct label_set || '' '' || label_item from public.conversation_messages(%L) where body = ''More.''', :'c')), pg_temp.label_of(:'p1', :'writer'), 'what someone wrote keeps their label without their name');

select tests.clear_authentication();
select * from finish();
rollback;
