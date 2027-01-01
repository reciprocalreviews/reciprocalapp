-- The conversation between a paper's authors and its editors (#59, #297): who can read, write, count and
-- be emailed about it, and that nobody else learns that it exists. See schemas/paper_messages.sql.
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
select tests.create_scholar('am_steward@test.local', true) as steward \gset
select tests.create_scholar('am_admin@test.local') as admin \gset
select tests.create_scholar('am_authoradmin@test.local') as authoradmin \gset
select tests.create_scholar('am_editor@test.local') as editor \gset
select tests.create_scholar('am_unseated@test.local') as unseated \gset
select tests.create_scholar('am_ae@test.local') as ae \gset
select tests.create_scholar('am_author@test.local') as author \gset
select tests.create_scholar('am_reviewer@test.local') as reviewer \gset
select tests.create_scholar('am_second@test.local') as second \gset
select tests.create_scholar('am_idle@test.local') as idle \gset
select tests.create_scholar('am_outsider@test.local') as outsider \gset
select tests.create_scholar('am_coauthor@test.local') as coauthor \gset
select tests.create_scholar('am_seeing@test.local') as seeing \gset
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
	select id from public.paper_conversations where submission = _paper and kind = 'authors'
$$;
create function pg_temp.kinds (_paper uuid) returns text language sql as $$
	select format($q$select string_agg(c.kind || ':' || c.side, ',' order by c.kind) from public.my_conversations(%L) c$q$, _paper)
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

select pg_temp.paper('Asked about', :'ven', :'stype', :'author', :'authoradmin', :'editor') as paper \gset
select tests.create_volunteer(:'unseated', :'top');
-- An Associate Editor can't see authors, and someone in a role like theirs can.
select tests.create_role(:'ven', 1) as open_aes \gset
update public.roles set approver = :'top', name = 'Open Editor', anonymous_authors = false where id = :'open_aes';
select tests.create_role(:'ven', 3) as open_rev \gset
update public.roles set approver = :'open_aes', name = 'Consultant', anonymous_authors = false where id = :'open_rev';
update public.roles set anonymous_authors = true where id = :'aes';
select pg_temp.seat(:'paper', :'ae', :'aes');
select pg_temp.seat(:'paper', :'seeing', :'open_aes');
select pg_temp.seat(:'paper', :'reviewer', :'rev');
select pg_temp.seat(:'paper', :'second', :'open_rev');
select pg_temp.convo(:'paper', null) as c \gset

select isnt(:'c'::uuid, null, 'a paper has a conversation with its authors from the start');

-- Who is in it.
select is(pg_temp.as_(who, format('select side::text from public.my_conversations(%L) where kind = ''authors''', :'paper')), side, format('%s: %s', name, side))
from (values
	(:'author'::uuid, 'its author', 'author'), (:'authoradmin', 'an author who is an admin', 'author'),
	(:'editor', 'its editor', 'editor'), (:'admin', 'an admin', 'editor'), (:'seeing', 'an assigner who may see authors', 'editor'),
	(:'ae', 'an assigner who may not', 'nothing'), (:'reviewer', 'a reviewer', 'nothing'),
	(:'second', 'a reviewer who may see the authors', 'nothing'), (:'unseated', 'an editor of the venue who is not on the paper', 'nothing'),
	(:'coauthor', 'someone who is not an author yet', 'nothing'), (:'steward', 'a steward', 'nothing'), (:'outsider', 'an outsider', 'nothing')
) t (who, name, side);
select is(pg_temp.as_(null, pg_temp.kinds(:'paper')), '42501', 'nobody signed out can ask');
select is(pg_temp.as_(:'author', pg_temp.kinds(:'paper')), 'authors:author', 'an author has no other conversation');
select is(pg_temp.as_(:'authoradmin', pg_temp.kinds(:'paper')), 'authors:author', 'even if they are an admin');

-- Writing.
select is(pg_temp.as_(:'author', pg_temp.post(:'c', 'Could we have another week?')), 'sent', 'an author can write first');
select is(pg_temp.as_(:'authoradmin', pg_temp.post(:'c', 'Two would be better.')), 'sent', 'so can another');
select is(pg_temp.as_(:'editor', pg_temp.post(:'c', 'Two is fine.')), 'sent', 'an editor answers');
select is(pg_temp.as_(:'seeing', pg_temp.post(:'c', 'Agreed.')), 'sent', 'so does an assigner who may see the authors');
select is(pg_temp.as_(:'admin', pg_temp.post(:'c', 'Noted.')), 'sent', 'and an admin');
select is(pg_temp.as_(who, pg_temp.post(:'c', 'Let me in')), 'RR096', format('%s cannot write', name))
from (values
	(:'ae'::uuid, 'an assigner who may not see authors'), (:'reviewer', 'a reviewer'), (:'second', 'a reviewer who may see the authors'),
	(:'unseated', 'an unseated editor'), (:'coauthor', 'a future author'), (:'steward', 'a steward'), (:'outsider', 'an outsider')
) t (who, name);

-- Reading.
select is(pg_temp.as_(:'author', pg_temp.reads(:'c')), 'Could we have another week? / Two would be better. / Two is fine. / Agreed. / Noted.', 'an author reads it all');
select is(pg_temp.as_(who, pg_temp.reads(:'c')), 'nothing', format('%s reads nothing', name))
from (values
	(:'ae'::uuid, 'an assigner who may not see authors'), (:'reviewer', 'a reviewer'), (:'second', 'a reviewer who may see the authors'),
	(:'unseated', 'an unseated editor'), (:'coauthor', 'a future author'), (:'steward', 'a steward'), (:'outsider', 'an outsider')
) t (who, name);
select is(pg_temp.as_(:'author', pg_temp.signed(:'c')), 'mine:author / named:author / hidden:editor:Editor / hidden:editor:Open Editor / hidden:editor',
	'an author knows their co-authors, and editors only by their role');
select is(pg_temp.as_(:'editor', pg_temp.signed(:'c')), 'named:author / named:author / mine:editor:Editor / named:editor:Open Editor / named:editor',
	'an editor knows everyone');
select is(pg_temp.as_(:'editor', format('select public.%s', f)), '42501', format('nobody can call %s', f))
from unnest(array[format('_answers_authors(%L, %L)', :'paper', :'ae'), format('_side_in(%L, %L)', :'c', :'ae')]) f;

-- Unread, for authors and editors and nobody else.
select is(pg_temp.as_(:'author', $$select string_agg(need || count, ',') from public.papers_needing_attention(null)$$), 'unread4', 'unread messages are a task for an author');
select is(pg_temp.as_(:'editor', $$select string_agg(need || count, ',') from public.papers_needing_attention(null) where need = 'unread'$$), 'unread4', 'and for an editor');
select is(pg_temp.as_(:'ae', $$select string_agg(need || count, ',') from public.papers_needing_attention(null) where need = 'unread'$$), 'nothing', 'and not for an assigner who may not see the authors');
select is(pg_temp.as_(:'ae', format($$select string_agg(need || count, ',') from public.papers_needing_attention(%L) where need = 'unread'$$, :'ven')), 'nothing', 'even on the submissions page');
select is(pg_temp.as_(:'reviewer', $$select string_agg(need || count, ',') from public.papers_needing_attention(null) where need = 'unread'$$), 'nothing', 'or for a reviewer');

-- Who is emailed.
select is(pg_temp.tell(), 'MessageFromAuthors:admin,MessageFromAuthors:editor,MessageFromAuthors:seeing,MessageToAuthors:authoradmin,MessageToAuthors:author',
	'the authors, the editor, and whoever else has written');
select is((select count(*)::int from public.emails where event like 'Message%' and (sender is not null or args::text like '%week%')), 0, 'without who wrote, or what');
select is(pg_temp.as_(:'editor', pg_temp.post(:'c', 'One more thing.')), 'sent', 'an editor writes again');
select is(pg_temp.tell(), '', 'nobody is told again until they read it');
select pg_temp.as_(:'author', format('select public.mark_read(%L)', pg_temp.message('One more thing.')));
select is(pg_temp.as_(:'editor', pg_temp.post(:'c', 'And another.')), 'sent', 'and again');
select is(pg_temp.tell(), 'MessageToAuthors:author', 'someone who had read it is');
select throws_ok(format($$insert into public.notification_settings (scholar, event, enabled) values (%L, %L, false)$$, :'author', e), '23503', null, format('nobody can turn off %s', e))
from unnest(array['MessageToAuthors', 'MessageFromAuthors']) e;

-- An author withdraws a message.
select pg_temp.as_(:'author', pg_temp.post(:'c', 'Oops'));
select pg_temp.as_(:'author', format('select public.withdraw_message(%L)', pg_temp.message('Oops')));
select is(pg_temp.as_(:'authoradmin', format('select ''['' || body || '']'' from public.conversation_messages(%L) where withdrawn', :'c')), '[]', 'a co-author no longer reads a withdrawn message');
select is(pg_temp.as_(:'editor', format('select body from public.conversation_messages(%L) where withdrawn', :'c')), 'Oops', 'an editor does');

-- The list of authors changes, as approving a request for it does (_apply_authors).
select set_config('app.linking_author', 'on', true);
update public.submissions set authors = array[:'author', :'coauthor']::uuid[], payments = array[0, 0] where id = :'paper';
select set_config('app.linking_author', '', true);
select is(pg_temp.as_(:'coauthor', pg_temp.kinds(:'paper')), 'authors:author', 'someone added is in it');
select isnt(pg_temp.as_(:'coauthor', pg_temp.reads(:'c')), 'nothing', 'and reads what was said before');
select is(pg_temp.tell(), '', 'without being emailed about it');
select is(pg_temp.as_(:'authoradmin', format('select side::text from public.my_conversations(%L) where kind = ''authors''', :'paper')), 'editor', 'an author taken off it who is an admin has only an admin''s part');
select set_config('app.linking_author', 'on', true);
update public.submissions set authors = array[:'coauthor']::uuid[], payments = array[0], transactions = transactions[1:1] where id = :'paper';
select set_config('app.linking_author', '', true);
select is(pg_temp.as_(:'author', pg_temp.kinds(:'paper')), 'nothing', 'anyone else taken off it has none');
select is(pg_temp.as_(:'author', pg_temp.reads(:'c')), 'nothing', 'and reads nothing more');
select is(pg_temp.as_(:'author', pg_temp.post(:'c', 'Wait')), 'RR096', 'or writes');
select is(pg_temp.as_(:'author', format('select public.withdraw_message(%L)', pg_temp.message('Could we have another week?'))), 'RR096', 'or withdraws');
select is(pg_temp.as_(:'author', $$select string_agg(need || count, ',') from public.papers_needing_attention(null)$$), 'nothing', 'or has a task');
select is((select count(*)::int from public._told_about(:'c') where scholar = :'author'), 0, 'or is emailed');
select is(pg_temp.as_(:'coauthor', format('select string_agg(distinct (writer is null)::text, '','') from public.conversation_messages(%L) where side = ''author''', :'c')), 'false', 'what they wrote stays under their name');

-- Conflicts.
insert into public.conflicts (submissionid, scholarid, reason) values (:'paper', :'seeing', 'Colleagues'), (:'paper', :'admin', 'Relatives');
select is(pg_temp.as_(who, pg_temp.kinds(:'paper')), 'nothing', format('%s with a conflict has none', name))
from (values (:'seeing'::uuid, 'an assigner'), (:'admin', 'an admin')) t (who, name);
select is((select count(*)::int from public._told_about(:'c') where scholar in (:'seeing', :'admin')), 0, 'and neither is emailed');

-- After a decision, and after withdrawing.
select pg_temp.as_(:'editor', format('select public.mark_read(%L)', pg_temp.message('And another.')));
update public.submissions set stage = 'rejected' where id = :'paper';
select is(pg_temp.as_(:'coauthor', pg_temp.post(:'c', 'May we ask why?')), 'sent', 'an author can write after a rejection');
select is(pg_temp.as_(:'editor', $$select string_agg(need || count, ',') from public.papers_needing_attention(null)$$), 'unread1', 'which an editor has as a task');
select is(pg_temp.tell(), 'MessageFromAuthors:editor', 'and is emailed about');
update public.submissions set stage = 'checked', status = 'done' where id = :'paper';
select is(pg_temp.as_(:'editor', pg_temp.post(:'c', 'Of course.')), 'sent', 'and when it is done');
update public.submissions set status = 'reviewing', stage = 'withdrawn' where id = :'paper';
select is(pg_temp.as_(:'coauthor', pg_temp.post(:'c', 'Changed our minds')), 'RR097', 'but not once it is withdrawn');
select isnt(pg_temp.as_(:'coauthor', pg_temp.reads(:'c')), 'nothing', 'though it can be read');

-- A paper that nobody edits.
select tests.clear_authentication();
select pg_temp.tell();
select pg_temp.paper('Nobody edits', :'ven', :'stype', :'author', :'authoradmin', :'editor') as orphan \gset
delete from public.assignments where submission = :'orphan';
select pg_temp.convo(:'orphan', null) as o \gset
select is(pg_temp.as_(:'unseated', format('select string_agg(kind::text, '','') from public.my_conversations(%L)', :'orphan')), 'authors', 'anyone who could edit it answers its authors');
select is(pg_temp.as_(:'author', pg_temp.post(:'o', 'Is anyone there?')), 'sent', 'an author writes');
select is(pg_temp.tell(), 'MessageFromAuthors:admin,MessageFromAuthors:editor,MessageFromAuthors:unseated,MessageToAuthors:authoradmin', 'and they are all emailed');
select is(pg_temp.as_(:'unseated', pg_temp.post(:'o', 'Yes.')), 'sent', 'any of them can answer');
select is(pg_temp.as_(:'author', pg_temp.signed(:'o')), 'mine:author / hidden:editor:Editor', 'by the role they hold');
select tests.clear_authentication();
select pg_temp.seat(:'orphan', :'editor', :'top');
select is(pg_temp.as_(:'unseated', pg_temp.kinds(:'orphan')), 'nothing', 'until someone edits it');
select is((select string_agg(split_part(s.email, '@', 1), ',' order by s.email) from public._told_about(:'o') t join public.scholars s on s.id = t.scholar),
	'am_authoradmin,am_author,am_editor', 'who alone is told then, with the authors');

select tests.clear_authentication();
insert into public.conflicts (submissionid, scholarid, reason) values (:'orphan', :'editor', 'Colleagues');
select is(pg_temp.as_(:'unseated', pg_temp.kinds(:'orphan')), 'editors:editor,authors:editor', 'or a conflict hands it to them');
insert into public.conflicts (submissionid, scholarid, reason) values (:'orphan', :'unseated', 'Relatives');
select is(pg_temp.as_(:'unseated', pg_temp.kinds(:'orphan')), 'nothing', 'but not someone with a conflict of their own');
select is((select count(*)::int from public._told_about(:'o') where scholar in (:'unseated', :'editor')), 0, 'and neither is emailed');

-- A paper reviewed elsewhere has none.
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as elsewhere \gset
select is((select count(*)::int from public.paper_conversations where submission = :'elsewhere'), 0, 'a paper reviewed elsewhere has no conversations');

select tests.clear_authentication();
select * from finish();
rollback;
