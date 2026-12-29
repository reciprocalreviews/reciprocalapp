-- Changing one email before it is sent (#59, #295): each action takes only its own emails, from
-- someone who can perform it; the change wins over the venue's wording and is used once; who wrote
-- it is kept where nobody can read it; and an upcoming reminder can be reworded or turned off.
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
select tests.create_scholar('cm_steward@test.local', true) as steward \gset
select tests.create_scholar('cm_admin@test.local') as admin \gset
select tests.create_scholar('cm_recused@test.local') as recused \gset
select tests.create_scholar('cm_editor@test.local') as editor \gset
select tests.create_scholar('cm_author@test.local') as author \gset
select tests.create_scholar('cm_coauthor@test.local') as coauthor \gset
select tests.create_scholar('cm_reviewer@test.local') as reviewer \gset
select tests.create_scholar('cm_second@test.local') as second \gset
select tests.create_scholar('cm_friend@test.local') as friend \gset
select tests.create_scholar('cm_outsider@test.local') as outsider \gset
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

-- The venue's wording, which a change wins over
select pg_temp.as_(:'admin', format('select public.save_email_template(%L, ''ReviewInvited'', ''Venue says'', ''Please review.'')', :'ven'));
select tests.clear_authentication();
select is((select string_agg(template, ',') from public.venue_email_templates where venueid = :'ven'), 'ReviewInvited', 'the venue has its own wording');

-- Inviting
select isnt(pg_temp.as_(:'editor', format('select public.invite_to_review(%L, %L, %L, now() + interval ''28 days'', %L)', :'p1', :'rev', :'reviewer', pg_temp.msg('ReviewInvited'))), '42501', 'an editor changes an invitation');
select isnt(pg_temp.as_(:'editor', format('select public.invite_to_review(%L, %L, %L, now() + interval ''28 days'')', :'p1', :'rev', :'second')), '42501', 'and leaves the next as it is');
select is(pg_temp.worded('ReviewInvited'), 'cm_reviewer@test.local=One-off/cm_editor@test.local,cm_second@test.local=Venue says', 'the change is used once, and its writer kept');
select is(pg_temp.as_(:'author', format('select public.invite_to_review(%L, %L, %L, now() + interval ''28 days'', %L)', :'p1', :'rev', :'friend', pg_temp.msg('ReviewInvited'))), '42501', 'someone who cannot invite cannot write one');
select is(pg_temp.as_(:'editor', format('select public.invite_to_review(%L, %L, %L, now() + interval ''28 days'', %L)', :'p1', :'rev', :'friend', pg_temp.msg('PaperRejected'))), '22023', 'only the email being sent can be changed');
select is(pg_temp.as_(:'editor', format('select public.invite_to_review(%L, %L, %L, now() + interval ''28 days'', %L)', :'p1', :'rev', :'friend', pg_temp.msg('ReviewInvited', ''))), 'RR083', 'it needs a subject');
select is(pg_temp.as_(:'editor', format('select public.invite_to_review(%L, %L, %L, now() + interval ''28 days'', %L)', :'p1', :'rev', :'friend', pg_temp.msg('ReviewInvited', E'a\nBcc: b'))), 'RR083', 'on one line');
select is(pg_temp.as_(:'editor', format('select public.invite_to_review(%L, %L, %L, now() + interval ''28 days'', %L)', :'p1', :'rev', :'friend', pg_temp.msg('ReviewInvited', 'a', repeat('x', 10001)))), 'RR083', 'and not an endless message');
select is(pg_temp.as_(:'editor', format('select public.invite_to_review(%L, %L, %L, now() + interval ''28 days'', ''[1]'')', :'p1', :'rev', :'friend')), '22023', 'and to be listed by email');
select isnt(pg_temp.as_(:'editor', format('select public.invite_by_email(%L, %L, ''Una'', ''una@else.example'', now() + interval ''28 days'', %L)', :'p1', :'rev', pg_temp.msg('ReviewInvited'))), '42501', 'an emailed invitation can be changed');
select is(pg_temp.worded('ReviewInvitedByEmail'), 'una@else.example=One-off/cm_editor@test.local', 'under the same template');
select isnt(pg_temp.as_(:'editor', format('select public.invite_by_email(%L, %L, ''Fred'', ''cm_friend@test.local'', now() + interval ''28 days'', %L)', :'p1', :'rev', pg_temp.msg('ReviewInvited', 'Friend'))), '42501', 'an address that is an account''s');
select matches(pg_temp.worded('ReviewInvited'), 'cm_friend@test.local=Friend/cm_editor', 'keeps the change');

-- Emailing again
select tests.clear_authentication();
update public.review_invitation_links set created_at = now() - interval '5 minutes';
select is(pg_temp.as_(:'editor', format('select public.invite_again(%L, %L)', pg_temp.invited(:'p1', 'una@else.example'), pg_temp.msg('ReviewInvited', 'Again'))), '', 'emailing again can be changed');
select matches(pg_temp.worded('ReviewInvitedByEmail'), 'una@else.example=Again/cm_editor', 'and is');
select is(pg_temp.as_(:'author', format('select public.invite_again(%L, %L)', pg_temp.invited(:'p1', 'una@else.example'), pg_temp.msg('ReviewInvited'))), '42501', 'not by an author');

-- Reminders
select pg_temp.invited(:'p1', 'cm_reviewer@test.local') as i1 \gset
select pg_temp.invited(:'p1', 'cm_second@test.local') as i2 \gset
select pg_temp.invited(:'p1', 'una@else.example') as i3 \gset
select is(pg_temp.as_(:'reviewer', format('select public.set_reminder(%L, true, null)', :'i1')), '42501', 'the person invited cannot change their reminder');
select is(pg_temp.as_(:'author', format('select public.set_reminder(%L, false, null)', :'i1')), '42501', 'nor an author');
select is(pg_temp.as_(null, format('select public.set_reminder(%L, false, null)', :'i1')), '42501', 'nor someone signed out');
select is(pg_temp.as_(:'editor', format('select public.set_reminder(%L, true, ''{"subject":"","body":"x"}'')', :'i1')), 'RR083', 'a reminder needs a subject too');
select is(pg_temp.as_(:'editor', format('select public.set_reminder(%L, true, ''{"subject":"Nudge","body":"Hello"}'')', :'i1')), '', 'an editor rewords one');
select is(pg_temp.as_(:'editor', format('select public.set_reminder(%L, false, null)', :'i2')), '', 'turns one off');
select is(pg_temp.as_(:'editor', format('select public.set_reminder(%L, true, ''{"subject":"By mail","body":"Hello"}'')', :'i3')), '', 'and rewords an emailed one');
select is(pg_temp.as_(:'editor', format('select string_agg(coalesce(email, ''account'') || '':'' || reminder_off || '':'' || coalesce(reminder ->> ''subject'', '''') || '':'' || (remind_at = reply_by - interval ''2 days''), '','' order by email, reminder ->> ''subject'', reminder_off) from public.paper_invitations(%L) where email is null or email like ''una%%''', :'p1')),
	'una@else.example:false:By mail:true,account:false:Nudge:true,account:false::true,account:true::true', 'whoever assigns sees when each goes and what it says');
select tests.clear_authentication();
update public.review_invitations set created_at = now() - interval '6 days', reply_by = now() + interval '1 day' where submission = :'p1' and status = 'invited';
select tests.clear_authentication();
select private.remind_invitees();
select is(pg_temp.worded('ReviewReminder'), 'cm_friend@test.local=ours,cm_reviewer@test.local=Nudge/cm_editor@test.local', 'reworded as written, off not sent, and the rest as usual');
select is(pg_temp.worded('ReviewReminderByEmail'), 'una@else.example=By mail/cm_editor@test.local', 'an emailed reminder too');
select is(pg_temp.as_(:'editor', format('select public.set_reminder(%L, true, null)', :'i1')), 'RR084', 'a reminder that went out cannot be changed');
select is(pg_temp.as_(:'editor', format('select public.set_reminder(%L, true, null)', :'i2')), '', 'one that was off can be turned on');
select tests.clear_authentication();
select private.remind_invitees();
select matches(pg_temp.worded('ReviewReminder'), 'cm_second@test.local=ours', 'and then goes');

-- Cancelling
select is(pg_temp.as_(:'editor', format('select public.cancel_invitation(%L, %L)', :'i2', pg_temp.msg('ReviewInvitationCancelled', 'Never mind'))), '', 'a cancellation can be changed');
select is(pg_temp.worded('ReviewInvitationCancelled'), 'cm_second@test.local=Never mind/cm_editor@test.local', 'and is');
select is(pg_temp.as_(:'editor', format('select public.set_reminder(%L, true, null)', :'i2')), 'RR079', 'nothing to remind them of then');

-- Accepting an offer, and removing someone
select tests.clear_authentication();
insert into public.assignments (venue, submission, scholar, role, offer) values (:'ven', :'p2', :'reviewer', :'rev', true) returning id as offer \gset
select is(pg_temp.as_(:'author', format('select public.accept_offer(%L)', :'offer')), '42501', 'an author cannot accept an offer');
select is(pg_temp.as_(null, format('select public.accept_offer(%L)', :'offer')), '42501', 'nor someone signed out');
select is(pg_temp.as_(:'editor', format('select public.accept_offer(%L, %L)', :'offer', pg_temp.msg('ReviewOfferAccepted', 'Yes please'))), '', 'an editor accepts one');
select tests.clear_authentication();
select ok((select approved from public.assignments where id = :'offer'), 'it is accepted');
select is(pg_temp.worded('ReviewOfferAccepted'), 'cm_reviewer@test.local=Yes please/cm_editor@test.local', 'in their words');
select is(pg_temp.as_(:'editor', format('select public.accept_offer(%L)', :'offer')), 'RR070', 'once');
select is(pg_temp.as_(:'editor', format('select public.remove_from_paper(%L, %L)', :'offer', pg_temp.msg('RemovedFromPaper', 'Sorry'))), '', 'and removes them');
select is(pg_temp.worded('RemovedFromPaper'), 'cm_reviewer@test.local=Sorry/cm_editor@test.local', 'in their words');

-- Files, and rejecting while someone is invited
select is(pg_temp.as_(:'author', format('select public.allow_new_files(%L, true, %L)', :'p1', pg_temp.msg('NewFilesAllowed'))), '42501', 'an author cannot allow files');
select isnt(pg_temp.as_(:'editor', format('select public.invite_to_review(%L, %L, %L, now() + interval ''28 days'')', :'p3', :'rev', :'second')), '42501', 'someone is invited to the third');
select tests.clear_authentication();
delete from public.emails;
select is(pg_temp.as_(:'editor', format('select public.reject_submission(%L, ''Not for us.'', ''none'', ''a'', ''b'', %L)', :'p3', pg_temp.msg('ReviewInvitationCancelled'))), '22023', 'rejecting cannot change the cancellations it causes');
select isnt(pg_temp.as_(:'editor', format('select public.reject_submission(%L, ''Not for us.'', ''none'', ''a'', ''b'', %L)', :'p3', pg_temp.msg('PaperRejected', 'Our answer'))), '22023', 'but can change its own');
select matches(pg_temp.worded('PaperRejected'), 'cm_author@test.local=Our answer/cm_editor@test.local', 'which its authors get');
select is(pg_temp.worded('ReviewInvitationCancelled'), 'cm_second@test.local=ours', 'and the invitation closes in the usual words');

-- Returning, and changing the authors
select is(pg_temp.as_(:'author', format('select public.return_submission(%L, ''Fix it.'', %L)', :'p2', pg_temp.msg('PaperReturned'))), '42501', 'an author cannot return a paper');
select is(pg_temp.as_(:'editor', format('select public.return_submission(%L, ''Fix it.'', %L)', :'p2', pg_temp.msg('PaperReturned', 'Back to you'))), '', 'an editor returns one in their words');
select matches(pg_temp.worded('PaperReturned'), 'cm_author@test.local=Back to you/cm_editor', 'which its authors get');
select pg_temp.as_(:'author', format('select public.propose_author_change(%L, (select jsonb_agg(jsonb_build_object(''id'', p.id, ''scholar'', p.scholar, ''name'', p.name, ''email'', coalesce(p.email, ''''), ''affiliation'', p.affiliation)) from public.submission_people_for(%L) p where p.name is distinct from ''Elsa Where''), ''She left.'')', :'p2', :'p2')) as change \gset
select tests.clear_authentication();
select is((select count(*)::int from public.author_change_requests where submission = :'p2'), 1, 'an author asks to change the authors');
select is(pg_temp.as_(:'author', format('select public.decide_author_change(%L, true, '''', %L)', :'change', pg_temp.msg('AuthorRemoved'))), '42501', 'but cannot decide it');
select is(pg_temp.as_(:'editor', format('select public.decide_author_change(%L, true, '''', %L)', :'change', pg_temp.msg('AuthorRemoved', 'Goodbye') || pg_temp.msg('AuthorChangeApproved', 'Done'))), '', 'an editor changes both emails');
select is(pg_temp.worded('AuthorRemoved'), 'elsa@else.example=Goodbye/cm_editor@test.local', 'one to whoever is removed');
select matches(pg_temp.worded('AuthorChangeApproved'), 'cm_author@test.local=Done/cm_editor', 'and one to the rest');

-- Reading
select is(pg_temp.as_(:'editor', 'select count(*) from public.email_authors'), '42501', 'nobody reads who wrote an email');
select is(pg_temp.as_(:'steward', 'select count(*) from public.email_authors'), '42501', 'not even a steward');
select is(pg_temp.as_(:'editor', format('select string_agg(template || ''='' || subject, '','') from public.paper_email_wording(%L)', :'p2')), 'ReviewInvited=Venue says', 'an editor sees the venue''s wording');
select is(pg_temp.as_(:'author', format('select count(*) from public.paper_email_wording(%L)', :'p2')), '0', 'an author does not');
select is(pg_temp.as_(:'outsider', format('select count(*) from public.paper_email_wording(%L)', :'p2')), '0', 'nor an outsider');
select is(pg_temp.as_(null, format('select count(*) from public.paper_email_wording(%L)', :'p2')), '42501', 'nor someone signed out');
select is(pg_temp.as_(:'editor', format('select public.paper_reply_to(%L)', :'p2')), 'cm_admin@test.local', 'an editor sees where replies go');
select is(pg_temp.as_(:'author', format('select public.paper_reply_to(%L)', :'p2')), 'nothing', 'an author does not');
select is(pg_temp.as_(:'editor', 'select public._use_messages(null, ''{}'', null)'), '42501', 'nobody sets messages themselves');
select is((select count(*)::int from pg_proc where proname = 'queue_email' and pronargs <> (select max(pronargs) from pg_proc where proname = 'queue_email')), 0, 'queue_email has one form');
select ok(not exists (select from pg_proc where proname = 'queue_email' and pg_get_function_arguments(oid) ~ 'message|wording|body'), 'and it takes no message');

-- Erasure
select isnt(pg_temp.as_(:'editor', format('select public.invite_to_review(%L, %L, %L, now() + interval ''28 days'', %L)', :'p2', :'rev', :'second', pg_temp.msg('ReviewInvited'))), '42501', 'another changed invitation');
select pg_temp.as_(:'editor', format('select public.set_reminder(%L, true, ''{"subject":"Nudge","body":"Hello"}'')', pg_temp.invited(:'p2', 'cm_second@test.local')));
select tests.clear_authentication();
select isnt((select count(*)::int from public.email_authors where scholar = :'editor'), 0, 'the editor has written emails');
select public.forget_scholar(:'editor');
select is((select count(*)::int from public.email_authors where scholar = :'editor') + (select count(*)::int from public.review_invitations where reminder_writer = :'editor'), 0, 'erasing them forgets which');
select public.forget_scholar(:'second');
select is((select count(*)::int from public.emails where scholar = :'second' and wording is not null) + (select count(*)::int from public.review_invitations where scholar = :'second' and reminder is not null), 0, 'and erasing someone clears what was written to them');

select * from finish();
rollback;
