-- Conversations about a paper reviewed here (#59, #297): who can read, write, count and be emailed
-- about each, and that nobody else learns that it exists. See schemas/paper_messages.sql. The
-- conversation with a paper's authors is in author_messages_rls.sql.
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
select tests.create_scholar('pm_steward@test.local', true) as steward \gset
select tests.create_scholar('pm_admin@test.local') as admin \gset
select tests.create_scholar('pm_authoradmin@test.local') as authoradmin \gset
select tests.create_scholar('pm_editor@test.local') as editor \gset
select tests.create_scholar('pm_unseated@test.local') as unseated \gset
select tests.create_scholar('pm_ae@test.local') as ae \gset
select tests.create_scholar('pm_author@test.local') as author \gset
select tests.create_scholar('pm_reviewer@test.local') as reviewer \gset
select tests.create_scholar('pm_second@test.local') as second \gset
select tests.create_scholar('pm_idle@test.local') as idle \gset
select tests.create_scholar('pm_outsider@test.local') as outsider \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'authoradmin']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as aes \gset
select tests.create_role(:'ven', 2) as rev \gset
update public.roles set name = 'Editor' where id = :'top';
update public.roles set approver = :'top', name = 'Associate Editor' where id = :'aes';
update public.roles set approver = :'aes', name = 'Reviewer' where id = :'rev';
select tests.create_volunteer(:'editor', :'top');
select tests.create_submission_type(:'ven', 0) as stype \gset
update public.venues
set hosting_enabled = true, manuscript_id_pattern = 'PM-{year}-{number}', hosts_reviews = true
where id = :'ven';
insert into public.compensation (submission_type, role, amount) values (:'stype', :'top', 0), (:'stype', :'aes', 0), (:'stype', :'rev', 10);
insert into public.review_questions (venueid, roleid, kind, prompt, audience, rank)
values (:'ven', :'rev', 'text', 'Strengths?', 'authors', 0) returning id as q \gset

create function pg_temp.paper (_title text, _ven uuid, _type uuid, _a uuid, _b uuid, _editor uuid) returns uuid language plpgsql as $$
declare
	_draft uuid;
	_paper uuid;
begin
	insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people)
	values (_ven, _a, _type, _title, 'The abstract.', jsonb_build_array(
		jsonb_build_object('scholar', _a, 'payment', 0), jsonb_build_object('scholar', _b, 'payment', 0)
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
create function pg_temp.convo (_paper uuid, _who uuid) returns uuid language sql security definer as $$
	select id from public.paper_conversations where submission = _paper and reviewer is not distinct from _who and kind <> 'authors'
$$;
create function pg_temp.kinds (_paper uuid) returns text language sql as $$
	select format($q$select string_agg(c.kind || ':' || c.side, ',' order by c.kind) from public.my_conversations(%L) c where c.kind <> 'authors'$q$, _paper)
$$;
create function pg_temp.reads (_c uuid) returns text language sql as $$
	select format($q$select string_agg(m.body, ' / ') from public.conversation_messages(%L) m$q$, _c)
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
create function pg_temp.told () returns text language sql security definer as $$
	select coalesce(string_agg(event || ':' || split_part(split_part(email, '@', 1), '_', 2), ',' order by event, email), '')
	from public.emails where event like 'Message%'
$$;
-- Let everything waiting go out, and say who was emailed about it
create function pg_temp.tell () returns text language plpgsql security definer as $$
begin
	delete from public.emails where event like 'Message%';
	perform pg_temp.age('6 minutes');
	perform private.tell_conversations();
	return pg_temp.told();
end;
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

select pg_temp.paper('Talked about', :'ven', :'stype', :'author', :'authoradmin', :'editor') as paper \gset
select tests.create_volunteer(:'unseated', :'top');
select pg_temp.seat(:'paper', :'ae', :'aes');
select pg_temp.seat(:'paper', :'reviewer', :'rev');
select pg_temp.seat(:'paper', :'second', :'rev');
select pg_temp.seat(:'paper', :'idle', :'rev', false);
select pg_temp.convo(:'paper', null) as editors \gset
select pg_temp.convo(:'paper', :'reviewer') as private \gset
select pg_temp.convo(:'paper', :'second') as other \gset
select pg_temp.convo(:'paper', :'idle') as unconfirmed \gset

select is((select count(*)::int from public.paper_conversations where submission = :'paper' and kind <> 'authors'), 4,
	'a paper has one conversation for its editors and one for each reviewer, but none for an Associate Editor');

-- Who is in each.
select is(pg_temp.as_(:'editor', pg_temp.kinds(:'paper')), 'editors:editor,private:editor,private:editor', 'an editor has all of them that can be used');
select is(pg_temp.as_(:'admin', pg_temp.kinds(:'paper')), 'editors:editor,private:editor,private:editor', 'so does an admin');
select is(pg_temp.as_(:'ae', pg_temp.kinds(:'paper')), 'editors:editor,private:editor,private:editor', 'so does whoever assigns reviewers');
select is(pg_temp.as_(:'reviewer', pg_temp.kinds(:'paper')), 'private:reviewer', 'a reviewer has only their own');
select is(pg_temp.as_(:'idle', pg_temp.kinds(:'paper')), 'nothing', 'and nothing until they confirm they have no conflict');
select is(pg_temp.as_(:'author', pg_temp.kinds(:'paper')), 'nothing', 'an author has none');
select is(pg_temp.as_(:'authoradmin', pg_temp.kinds(:'paper')), 'nothing', 'nor does an admin who wrote the paper');
select is(pg_temp.as_(:'unseated', pg_temp.kinds(:'paper')), 'nothing', 'nor does an editor of the venue who is not on the paper');
select is(pg_temp.as_(:'steward', pg_temp.kinds(:'paper')), 'nothing', 'nor does a steward');
select is(pg_temp.as_(:'outsider', pg_temp.kinds(:'paper')), 'nothing', 'nor does anyone else');
select is(pg_temp.as_(null, pg_temp.kinds(:'paper')), '42501', 'nobody signed out can ask');

-- Writing.
select is(pg_temp.as_(:'editor', pg_temp.post(:'editors', 'Shall we invite a third?')), 'sent', 'an editor writes to the others');
select is(pg_temp.as_(:'ae', pg_temp.post(:'private', 'Could you look at the methods?')), 'sent', 'an Associate Editor writes to a reviewer');
select is(pg_temp.as_(:'reviewer', pg_temp.post(:'private', 'I will.')), 'sent', 'who replies');
select is(pg_temp.as_(:'admin', pg_temp.post(:'private', 'Thank you.')), 'sent', 'an admin can write there too');
select is(pg_temp.as_(who, pg_temp.post(c, 'Let me in')), 'RR096', format('%s cannot write in the %s conversation', name, which))
from (values
	(:'reviewer'::uuid, 'a reviewer', :'editors'::uuid, 'editors'), (:'second', 'another reviewer', :'private', 'private'),
	(:'idle', 'an unconfirmed reviewer', :'unconfirmed', 'private'), (:'author', 'an author', :'editors', 'editors'),
	(:'author', 'an author', :'private', 'private'), (:'authoradmin', 'an admin who is an author', :'editors', 'editors'),
	(:'authoradmin', 'an admin who is an author', :'private', 'private'), (:'unseated', 'an unseated editor', :'editors', 'editors'),
	(:'unseated', 'an unseated editor', :'private', 'private'), (:'steward', 'a steward', :'private', 'private'),
	(:'outsider', 'an outsider', :'editors', 'editors'), (:'outsider', 'an outsider', gen_random_uuid(), 'missing')
) t (who, name, c, which);
select is(pg_temp.as_(null, pg_temp.post(:'editors', 'Let me in')), '42501', 'nobody signed out can write');
select is(pg_temp.as_(:'editor', pg_temp.post(:'unconfirmed', 'Hello?')), 'RR097', 'nobody writes to a reviewer who has not confirmed');
select is(pg_temp.as_(:'editor', pg_temp.post(:'editors', '   ')), '23514', 'a message says something');

-- Reading.
select is(pg_temp.as_(:'ae', pg_temp.reads(:'editors')), 'Shall we invite a third?', 'editors read each other');
select is(pg_temp.as_(:'reviewer', pg_temp.reads(:'private')), 'Could you look at the methods? / I will. / Thank you.', 'a reviewer reads their conversation');
select is(pg_temp.as_(who, pg_temp.reads(c)), 'nothing', format('%s reads nothing in the %s conversation', name, which))
from (values
	(:'reviewer'::uuid, 'a reviewer', :'editors'::uuid, 'editors'), (:'second', 'another reviewer', :'private', 'private'),
	(:'second', 'another reviewer', :'editors', 'editors'), (:'idle', 'an unconfirmed reviewer', :'editors', 'editors'),
	(:'author', 'an author', :'editors', 'editors'), (:'author', 'an author', :'private', 'private'),
	(:'authoradmin', 'an admin who is an author', :'editors', 'editors'), (:'authoradmin', 'an admin who is an author', :'private', 'private'),
	(:'unseated', 'an unseated editor', :'editors', 'editors'), (:'unseated', 'an unseated editor', :'private', 'private'),
	(:'steward', 'a steward', :'editors', 'editors'), (:'outsider', 'an outsider', :'private', 'private')
) t (who, name, c, which);
select is(pg_temp.as_(null, pg_temp.reads(:'editors')), '42501', 'nobody signed out reads anything');
select is(pg_temp.as_(:'reviewer', format('select count(*) from public.%I', t)), '42501', format('nobody reads %s directly', t))
from unnest(array['paper_conversations', 'paper_messages', 'paper_message_reads']) t;
select is(pg_temp.as_(:'editor', format('select count(*) from public.%I', t)), '42501', format('not even an editor reads %s directly', t))
from unnest(array['paper_conversations', 'paper_messages', 'paper_message_reads']) t;
select is(pg_temp.as_(:'editor', format('select public.%s', f)), '42501', format('nobody can call %s', f))
from unnest(array[
	format('_in_conversation(%L, %L)', :'private', :'reviewer'), format('_told_about(%L)', :'private'),
	format('_unread_messages(%L, %L)', :'private', :'reviewer'), format('_handles_paper(%L, %L, null)', :'paper', :'ae'),
	format('_reviewer_in(%L, %L)', :'private', :'reviewer'), format('_conversation_open(%L)', :'private')
]) f;

-- How each is signed.
select is(pg_temp.as_(:'reviewer', pg_temp.signed(:'private')), 'hidden:editor:Associate Editor / mine:reviewer:Reviewer / hidden:editor',
	'a reviewer knows editors only by their role, and an admin has none');
select is(pg_temp.as_(:'editor', pg_temp.signed(:'private')), 'named:editor:Associate Editor / named:reviewer:Reviewer / named:editor',
	'editors know who wrote everything');
select isnt(pg_temp.as_(:'editor', format('select label_item from public.my_conversations(%L) where id = %L', :'paper', :'private')), 'nothing',
	'and the label the reviewer goes by');

-- What is unread.
select is(pg_temp.as_(:'reviewer', pg_temp.unread(:'private', :'paper')), '2', 'what others wrote is unread');
select is(pg_temp.as_(:'editor', pg_temp.unread(:'private', :'paper')), '3', 'for each person');
select pg_temp.as_(:'reviewer', format('select public.mark_read(%L)', pg_temp.message('Could you look at the methods?')));
select is(pg_temp.as_(:'reviewer', pg_temp.unread(:'private', :'paper')), '1', 'reading up to a message leaves the later ones');
select pg_temp.as_(:'reviewer', format('select public.mark_read(%L)', pg_temp.message('Thank you.')));
select pg_temp.as_(:'reviewer', format('select public.mark_read(%L)', pg_temp.message('I will.')));
select is(pg_temp.as_(:'reviewer', pg_temp.unread(:'private', :'paper')), '0', 'and reading an earlier one again changes nothing');
select is(pg_temp.as_(:'editor', pg_temp.unread(:'private', :'paper')), '3', 'or anything for anyone else');
select pg_temp.as_(:'second', format('select public.mark_read(%L)', pg_temp.message('Thank you.')));
select is((select count(*)::int from public.paper_message_reads where scholar = :'second'), 0, 'nobody marks a conversation they are not in');
select is(pg_temp.as_(:'editor', $$select string_agg(need || count, ',') from public.papers_needing_attention(null) where need = 'unread'$$), 'unread3', 'unread messages are a task for a seated editor');
select is(pg_temp.as_(:'reviewer', $$select string_agg(need || count, ',') from public.papers_needing_attention(null)$$), 'nothing', 'and not for someone who has read them');
select is(pg_temp.as_(:'second', $$select string_agg(need || count, ',') from public.papers_needing_attention(null)$$), 'nothing', 'or for a reviewer in another conversation');
select is(pg_temp.as_(:'authoradmin', format($$select string_agg(need || count, ',') from public.papers_needing_attention(%L)$$, :'ven')), 'nothing', 'nor for an admin who wrote the paper');

-- Who is emailed: once, until they have read it.
select tests.clear_authentication();
select private.tell_conversations();
select is(pg_temp.told(), '', 'nobody is emailed at once');
select is(pg_temp.tell(), 'MessageAmongEditors:ae,MessageFromReviewer:admin,MessageFromReviewer:ae,MessageFromReviewer:editor',
	'after five minutes, those who have not read it are: not its writer, not the reviewer who read it, and an admin only where they wrote, while the paper has an editor');
select is((select args ->> 4 from public.emails where event = 'MessageAmongEditors'), :'editors', 'with a link to the conversation');
select is((select count(*)::int from public.emails where event like 'Message%' and (sender is not null or args::text like '%methods%')), 0, 'and not who wrote, or what');
select is(pg_temp.tell(), '', 'nobody is told twice about the same message');
select is(pg_temp.as_(:'reviewer', pg_temp.post(:'private', 'Another thought')), 'sent', 'a reviewer writes again');
select is(pg_temp.tell(), '', 'and those who have not read the last are not told again');
select pg_temp.as_(:'editor', format('select public.mark_read(%L)', pg_temp.message('Another thought')));
select is(pg_temp.as_(:'reviewer', pg_temp.post(:'private', 'And one more')), 'sent', 'and again');
select is(pg_temp.tell(), 'MessageFromReviewer:editor', 'someone who had read it all is');
select is(pg_temp.as_(:'editor', pg_temp.post(:'other', 'Never mind')), 'sent', 'an editor writes to someone else');
select pg_temp.as_(:'editor', format('select public.withdraw_message(%L)', pg_temp.message('Never mind')));
select is(pg_temp.tell(), '', 'nobody is emailed about a message withdrawn at once');
select is(pg_temp.as_(:'editor', pg_temp.post(:'other', 'Withdrawn later')), 'sent', 'an editor writes');
select is(pg_temp.tell(), 'MessageToReviewer:second', 'the reviewer is told');
select pg_temp.as_(:'editor', format('select public.withdraw_message(%L)', pg_temp.message('Withdrawn later')));
select is(pg_temp.as_(:'editor', pg_temp.post(:'other', 'A real one')), 'sent', 'and withdraws it, and writes again');
select is(pg_temp.tell(), 'MessageToReviewer:second', 'the reviewer is told of the new one');
select tests.clear_authentication();
insert into public.notification_settings (scholar, event, enabled) values (:'ae', 'MessageAmongEditors', false);
select throws_ok(format($$insert into public.notification_settings (scholar, event, enabled) values (%L, 'MessageToReviewer', false)$$, :'second'), '23503', null, 'nobody can turn off emails about a private message');
select pg_temp.as_(:'ae', format('select public.mark_read(%L)', pg_temp.message('Shall we invite a third?')));
select pg_temp.as_(:'second', format('select public.mark_read(%L)', pg_temp.message('A real one')));
select pg_temp.as_(:'editor', pg_temp.post(:'editors', 'Quiet'));
select pg_temp.as_(:'editor', pg_temp.post(:'other', 'Loud'));
select is(pg_temp.tell(), 'MessageToReviewer:second', 'emails among editors can be turned off, and those to a reviewer cannot');

-- Whoever invited a reviewer answers for them.
select tests.clear_authentication();
insert into public.review_invitations (submission, role, scholar, inviter, status, reply_by, due_at)
values (:'paper', :'rev', :'second', :'ae', 'accepted', now() + interval '1 day', now() + interval '10 days');
select is((select string_agg(split_part(s.email, '@', 1), ',' order by s.email) from public._told_about(:'other') t join public.scholars s on s.id = t.scholar),
	'pm_ae,pm_editor,pm_second', 'whoever invited the reviewer is told, and an editor who wrote there');
select is((select string_agg(split_part(s.email, '@', 1), ',' order by s.email) from public._told_about(:'editors') t join public.scholars s on s.id = t.scholar),
	'pm_ae,pm_editor', 'the seated editors are told about their own');
select pg_temp.paper('Nobody edits', :'ven', :'stype', :'author', :'authoradmin', :'admin') as orphan \gset
delete from public.assignments where submission = :'orphan';
select is((select string_agg(split_part(s.email, '@', 1), ',') from public._told_about(pg_temp.convo(:'orphan', null)) t join public.scholars s on s.id = t.scholar),
	'pm_admin', 'an admin is when the paper has no editor, but never one who wrote it');

-- Editing and withdrawing.
select is(pg_temp.as_(:'reviewer', pg_temp.post(:'private', 'A typpo')), 'sent', 'a reviewer writes');
select is(pg_temp.as_(:'editor', format('select public.edit_message(%L, ''Mine now'')', pg_temp.message('A typpo'))), 'RR096', 'nobody edits what someone else wrote');
select is(pg_temp.as_(:'editor', format('select public.withdraw_message(%L)', pg_temp.message('A typpo'))), 'RR096', 'or withdraws it');
select pg_temp.as_(:'reviewer', format('select public.edit_message(%L, ''A typpo'')', pg_temp.message('A typpo')));
select is((select edited_at from public.paper_messages where body = 'A typpo'), null, 'saving the same words is not an edit');
select pg_temp.message('A typpo') as typo \gset
select is(pg_temp.as_(:'reviewer', format('select public.edit_message(%L, ''A typo'')::text', :'typo')), '', 'they can edit it');
select is(pg_temp.as_(:'editor', format('select body || (edited_at is not null) from public.conversation_messages(%L) where id = %L', :'private', :'typo')), 'A typotrue', 'and it says it was edited');
select tests.clear_authentication();
select pg_temp.age('16 minutes');
select is(pg_temp.as_(:'reviewer', format('select public.edit_message(%L, ''Too late'')', :'typo')), 'RR098', 'for 15 minutes');
select is(pg_temp.as_(:'reviewer', format('select editable from public.conversation_messages(%L) where id = %L', :'private', :'typo')), 'false', 'and the page knows');
select is(pg_temp.as_(:'reviewer', format('select public.withdraw_message(%L)::text', :'typo')), '', 'they can still withdraw it');
select is(pg_temp.as_(:'reviewer', format('select body || withdrawn from public.conversation_messages(%L) where id = %L', :'private', :'typo')), 'A typotrue', 'and read it themselves');
select is(pg_temp.as_(:'editor', format('select body || withdrawn from public.conversation_messages(%L) where id = %L', :'private', :'typo')), 'A typotrue', 'as can the editors');
select pg_temp.as_(:'editor', format('select public.withdraw_message(%L)', pg_temp.message('Loud')));
select is(pg_temp.as_(:'second', format('select string_agg(case when withdrawn then ''['' || body || '']'' else body end, '','') from public.conversation_messages(%L)', :'other')),
	'[],[],A real one,[]', 'a reviewer sees that an editor withdrew something, but not what it said');

-- Leaving, and being taken off.
select tests.clear_authentication();
insert into public.conflicts (submissionid, scholarid, reason) values (:'paper', :'ae', 'Colleagues');
select is(pg_temp.as_(:'ae', pg_temp.kinds(:'paper')), 'nothing', 'an Associate Editor who declares a conflict loses every conversation');
select is(pg_temp.as_(:'ae', pg_temp.reads(:'private')), 'nothing', 'even one they wrote in');
select is(pg_temp.as_(:'ae', format('select public.withdraw_message(%L)', pg_temp.message('Could you look at the methods?'))), 'RR096', 'and can change nothing there');
select tests.clear_authentication();
select is((select count(*)::int from public._told_about(:'private') where scholar = :'ae'), 0, 'and is not emailed');
insert into public.conflicts (submissionid, scholarid, reason) values (:'paper', :'admin', 'Relatives');
select is(pg_temp.as_(:'admin', pg_temp.kinds(:'paper')), 'nothing', 'nor does an admin with a conflict have any');

-- A reviewer who finds a conflict after all, while they are still assigned.
select tests.clear_authentication();
select pg_temp.seat(:'paper', :'outsider', :'rev');
select is(pg_temp.as_(:'outsider', pg_temp.kinds(:'paper')), 'private:reviewer', 'a new reviewer has a conversation');
insert into public.conflicts (submissionid, scholarid, reason) values (:'paper', :'outsider', 'Colleagues');
select is(pg_temp.as_(:'outsider', pg_temp.kinds(:'paper')), 'nothing', 'and loses it on declaring a conflict');

-- Someone whose review was withheld without pay is no longer assigned.
select tests.authenticate_as(:'second');
select public.start_review(a.id) as review from public.assignments a where a.submission = :'paper' and a.scholar = :'second' \gset
select public.save_review(:'review', 1, jsonb_build_object(:'q', 'Rude'));
select public.submit_review(:'review', 2);
select is(pg_temp.as_(:'editor', format('select public.withhold_review(%L, 1, ''Rude'', ''p'', ''Mint {shortfall}'', false) ->> ''status''', :'review')), 'recorded', 'a review is withheld');
select is(pg_temp.as_(:'second', pg_temp.post(:'other', 'May I ask why?')), 'sent', 'its writer can still ask the editors about it');
select tests.clear_authentication();
delete from public.assignments where submission = :'paper' and scholar = :'reviewer';
select is(pg_temp.as_(:'reviewer', pg_temp.reads(:'private')), 'nothing', 'someone taken off the paper reads nothing more');
select is(pg_temp.as_(:'reviewer', pg_temp.post(:'private', 'Wait')), 'RR096', 'and writes nothing more');
select is(pg_temp.as_(:'editor', pg_temp.post(:'private', 'Are you there?')), 'RR097', 'editors cannot write to them');
select isnt(pg_temp.as_(:'editor', pg_temp.reads(:'private')), 'nothing', 'but keep what was said');
select tests.clear_authentication();
select is((select count(*)::int from public._told_about(:'private') where scholar = :'reviewer'), 0, 'and they are not emailed');

-- When the paper leaves review.
update public.submissions set stage = 'rejected' where id = :'paper';
select is(pg_temp.as_(:'editor', pg_temp.post(:'editors', 'After all')), 'RR097', 'a rejected paper''s conversations take no messages');
select isnt(pg_temp.as_(:'editor', pg_temp.reads(:'editors')), 'nothing', 'but can be read');
select isnt(pg_temp.as_(:'second', pg_temp.reads(:'other')), 'nothing', 'by a reviewer too');

-- Erasing and exporting.
select is(pg_temp.as_(:'second', format($$select jsonb_array_length(public.export_scholar_data(%L) -> 'paper_messages')$$, :'second')), '1', 'an export has what someone wrote, and not what they were told');
select tests.clear_authentication();
select tests.authenticate_as(:'steward');
select tests.clear_authentication();
update public.paper_messages set writer = null where writer = :'second';
update public.paper_conversations set reviewer = null where reviewer = :'second';
select is(pg_temp.as_(:'editor', format('select reviewer::text from public.my_conversations(%L) where id = %L', :'paper', :'other')), 'nothing', 'a conversation outlasts its reviewer''s account');
select isnt(pg_temp.as_(:'editor', format('select label_item::text from public.my_conversations(%L) where id = %L', :'paper', :'other')), 'nothing', 'under their label');

select tests.clear_authentication();
select * from finish();
rollback;
