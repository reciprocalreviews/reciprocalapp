-- Changing one email about any paper before it is sent (#328): only from someone who may act on
-- the paper, only to people that action concerns, only while it is true, and used once.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select no_plan();

select tests.clear_authentication();
alter table public.emails disable trigger send_on_email_insert;
select tests.create_scholar('ca_steward@test.local', true) as steward \gset
select tests.create_scholar('ca_admin@test.local') as admin \gset
select tests.create_scholar('ca_recused@test.local') as recused \gset
select tests.create_scholar('ca_editor@test.local') as editor \gset
select tests.create_scholar('ca_other@test.local') as other \gset
select tests.create_scholar('ca_author@test.local') as author \gset
select tests.create_scholar('ca_reviewer@test.local') as reviewer \gset
select tests.create_scholar('ca_ghost@test.local') as ghost \gset
select tests.create_scholar('ca_outsider@test.local') as outsider \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'recused']::uuid[]) as ven \gset
select tests.create_venue(:'cur', array[:'other']::uuid[]) as ven2 \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as rev \gset
update public.roles set approver = :'top', name = 'Reviewer' where id = :'rev';
select tests.create_volunteer(:'editor', :'top');
select tests.create_submission_type(:'ven', 0) as stype \gset
insert into public.compensation (submission_type, role, amount) values (:'stype', :'top', 0), (:'stype', :'rev', 0);
insert into public.submissions (venue, submission_type, externalid, title, authors, payments, transactions)
values (:'ven', :'stype', 'CA-1', 'The Paper', array[:'author']::uuid[], array[0], array['00000000-0000-0000-0000-000000000000']::uuid[]) returning id as sub \gset
insert into public.submissions (venue, submission_type, externalid, title, authors, payments, transactions)
values (:'ven', :'stype', 'CA-2', 'Another', array[:'author']::uuid[], array[0], array['00000000-0000-0000-0000-000000000000']::uuid[]) returning id as sub2 \gset
insert into public.conflicts (submissionid, scholarid, reason) values (:'sub', :'recused', '');
insert into public.assignments (venue, submission, scholar, role, approved) values (:'ven', :'sub', :'editor', :'top', true);
insert into public.assignments (venue, submission, scholar, role, approved) values (:'ven', :'sub', :'reviewer', :'rev', true) returning id as seat \gset
insert into public.assignments (venue, submission, scholar, role, approved) values (:'ven', :'sub', :'ghost', :'rev', true) returning id as seat2 \gset
delete from public.emails;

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
create function pg_temp.msg (_template text, _subject text default 'One-off') returns jsonb language sql as $$
	select jsonb_build_object(_template, jsonb_build_object('subject', _subject, 'body', 'Just for you.'))
$$;
create function pg_temp.send (_event text, _to uuid, _sub uuid, _template text default null) returns text language sql as $$
	select format('select jsonb_array_length(public.send_venue_email(%L, array[''a'',''b'',''c'',''d'',''e'',''f'',''g''], array[%L]::uuid[], %L, %L))',
		_event, _to, _sub, pg_temp.msg(coalesce(_template, _event)))
$$;
create function pg_temp.worded (_event text) returns text language sql security definer as $$
	select coalesce(string_agg(e.email || '=' || coalesce(e.wording ->> 'subject', 'ours') || coalesce('/' || w.email, ''), ',' order by e.email, w.email), '')
	from public.emails e
	left join public.email_authors a on a.email = e.id
	left join public.scholars w on w.id = a.scholar
	where e.event = _event
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

-- Who may send
select is(pg_temp.as_(:'editor', pg_temp.send('AssignmentApproved', :'reviewer', :'sub')), '1', 'the paper''s editor tells someone they are assigned, in their words');
select is(pg_temp.as_(:'admin', pg_temp.send('AssignmentApproved', :'reviewer', :'sub')), '1', 'so does an admin');
select is(pg_temp.worded('AssignmentApproved'), 'ca_reviewer@test.local=One-off/ca_admin@test.local,ca_reviewer@test.local=One-off/ca_editor@test.local', 'which are kept with who wrote them');
select is(pg_temp.as_(:'recused', pg_temp.send('AssignmentApproved', :'reviewer', :'sub')), '42501', 'not an admin with a conflict');
select is(pg_temp.as_(:'other', pg_temp.send('AssignmentApproved', :'reviewer', :'sub')), '42501', 'nor another venue''s admin');
select is(pg_temp.as_(:'author', pg_temp.send('AssignmentApproved', :'reviewer', :'sub')), '42501', 'nor an author');
select is(pg_temp.as_(:'reviewer', pg_temp.send('AssignmentApproved', :'ghost', :'sub')), '42501', 'nor a reviewer');
select is(pg_temp.as_(:'outsider', pg_temp.send('AssignmentApproved', :'reviewer', :'sub')), '42501', 'nor an outsider');
select is(pg_temp.as_(null, pg_temp.send('AssignmentApproved', :'reviewer', :'sub')), '42501', 'nor someone signed out');

-- To whom
select is(pg_temp.as_(:'editor', pg_temp.send('AssignmentApproved', :'outsider', :'sub')), '42501', 'only to someone with a part in the paper');
select is(pg_temp.as_(:'editor', format('select public.send_venue_email(''AssignmentApproved'', ''{a}'', array[%L, %L]::uuid[], %L, %L)', :'reviewer', :'outsider', :'sub', pg_temp.msg('AssignmentApproved'))), '42501', 'every one of them');
select is(pg_temp.as_(:'admin', pg_temp.send('AssignmentApproved', :'reviewer', :'sub2')), '42501', 'and in that paper');
select is(pg_temp.as_(:'editor', format('select public.send_venue_email(''AssignmentApproved'', ''{a}'', null, %L, %L)', :'sub', pg_temp.msg('AssignmentApproved'))), '42501', 'and to someone');
select is(pg_temp.as_(:'editor', pg_temp.send('AssignmentApproved', :'reviewer', gen_random_uuid())), '42501', 'and about a paper that exists');

-- Only what is true
select is(pg_temp.as_(:'editor', pg_temp.send('AssignmentRemoved', :'reviewer', :'sub')), '42501', 'not that someone still assigned was removed');
select is(pg_temp.as_(:'editor', pg_temp.send('WorkCompensated', :'reviewer', :'sub')), '42501', 'nor that someone unpaid was paid');
select is(pg_temp.as_(:'editor', pg_temp.send('OfferDeclined', :'reviewer', :'sub')), '42501', 'nor that they were declined');
select is(pg_temp.as_(:'editor', pg_temp.send('SubmissionDone', :'author', :'sub')), '42501', 'nor that an open paper is done');

-- Only these emails
select is(pg_temp.as_(:'admin', pg_temp.send(e, :'reviewer', :'sub')), '22023', e || ' cannot be sent this way')
from unnest(array['VerifyEmail', 'AuthorInvited', 'RoleInvite', 'AssignmentClosedUnpaid', 'ThanksReceived', 'SubmissionChargeNudge', 'Nonsense']) e;
select is(pg_temp.as_(:'editor', pg_temp.send('AssignmentApproved', :'reviewer', :'sub', 'AssignmentRemoved')), '22023', 'and only its own wording');
select is(pg_temp.as_(:'editor', format('select public.send_venue_email(''AssignmentApproved'', ''{a}'', array[%L]::uuid[], %L, ''{"AssignmentApproved":{"subject":"","body":"x"}}'')', :'reviewer', :'sub')), 'RR083', 'with a subject');
select hasnt_function('public', 'queue_email', array['text', 'text[]', 'uuid[]', 'uuid', 'uuid', 'uuid', 'jsonb'], 'queue_email still takes no message');
select tests.clear_authentication();
select is((select reply_to from public.emails where event = 'AssignmentApproved' limit 1) is not null, true, 'replies still go to someone');

-- Used once: whatever is queued next in the transaction is in the venue's words
select is(pg_temp.as_(:'editor', format('select jsonb_array_length(public.queue_email(''AssignmentApproved'', ''{a}'', array[%L]::uuid[], null, %L))', :'ghost', :'ven')), '1', 'the next is sent');
select matches(pg_temp.worded('AssignmentApproved'), 'ca_ghost@test.local=ours', 'as usual');

-- Whether it reaches anyone
select is(pg_temp.as_(:'editor', format('select public.email_reaches(''AssignmentApproved'', %L, array[%L]::uuid[])', :'sub', :'reviewer')), 'true', 'someone with an address is reached');
select tests.clear_authentication();
update public.scholars set email = null where id = :'ghost';
select is(pg_temp.as_(:'editor', format('select public.email_reaches(''AssignmentApproved'', %L, array[%L]::uuid[])', :'sub', :'ghost')), 'false', 'someone without one is not');
select is(pg_temp.as_(:'editor', format('select public.email_reaches(''AssignmentApproved'', %L, array[%L, %L]::uuid[])', :'sub', :'ghost', :'reviewer')), 'true', 'one is enough');
select is(pg_temp.as_(who, format('select public.email_reaches(''AssignmentApproved'', %L, array[%L]::uuid[])', :'sub', :'reviewer')), '42501', 'only those who could send it may ask')
from unnest(array[:'author', :'recused', :'other', :'outsider', null]::uuid[]) who;
select is(pg_temp.as_(:'admin', format('select public.email_reaches(''RoleInvite'', %L, array[%L]::uuid[])', :'sub', :'reviewer')), '42501', 'and only about these emails');

-- Closing out: the person whose seat goes is told as it goes
select tests.clear_authentication();
delete from public.emails;
select is(pg_temp.as_(:'editor', format('select public.close_submission(%L, array[%L]::uuid[], array[%L]::uuid[], ''p'', ''m'', ''{"PaperRejected":{"subject":"a","body":"b"}}'') ->> ''status''', :'sub', :'seat', :'seat2')), 'completed', 'closing ignores wording for other emails');
select tests.clear_authentication();
select is(pg_temp.worded('AssignmentClosedUnpaid'), '', 'nobody without an address is written to');

insert into public.assignments (venue, submission, scholar, role, approved) values (:'ven', :'sub2', :'editor', :'top', true);
insert into public.assignments (venue, submission, scholar, role, approved) values (:'ven', :'sub2', :'reviewer', :'rev', true) returning id as seat3 \gset
select is(pg_temp.as_(:'author', format('select public.close_submission(%L, ''{}'', array[%L]::uuid[], ''p'', ''m'', %L)', :'sub2', :'seat3', pg_temp.msg('AssignmentClosedUnpaid'))), 'P0001', 'an author cannot');
select is(pg_temp.as_(:'editor', format('select public.close_submission(%L, ''{}'', array[%L]::uuid[], ''p'', ''m'', %L) #>> ''{removed,0,emailed,0,email}''', :'sub2', :'seat3', pg_temp.msg('AssignmentClosedUnpaid'))), 'ca_reviewer@test.local', 'an editor does, and hears who was told');
select is(pg_temp.worded('AssignmentClosedUnpaid'), 'ca_reviewer@test.local=One-off/ca_editor@test.local', 'in their words');
select tests.clear_authentication();
select is((select args from public.emails where event = 'AssignmentClosedUnpaid'),
	(select jsonb_build_array(coalesce(s.name, ''), 'ca_editor@test.local', 'Reviewer', 'Another', v.title, coalesce(v.slug, v.id::text)) from public.scholars s, public.venues v where s.id = :'editor' and v.id = :'ven'),
	'with the details the app sent before');
select is(pg_temp.as_(:'editor', pg_temp.send('SubmissionDone', :'author', :'sub2')), '1', 'and then tells its authors');
select is(pg_temp.as_(:'editor', pg_temp.send('SubmissionDone', :'reviewer', :'sub2')), '42501', 'and nobody else');
select tests.clear_authentication();
update public.assignments set completed = true where submission = :'sub2';
select is(pg_temp.as_(:'editor', pg_temp.send('WorkCompensated', :'editor', :'sub2')), '1', 'and whoever was paid');
select tests.clear_authentication();
insert into public.notification_settings (scholar, event, enabled) values (:'author', 'SubmissionDone', false);
select is(pg_temp.as_(:'editor', pg_temp.send('SubmissionDone', :'author', :'sub2')), '0', 'but not someone who silenced it');
select is(pg_temp.as_(:'editor', format('select public.email_reaches(''SubmissionDone'', %L, array[%L]::uuid[])', :'sub2', :'author')), 'false', 'and says so beforehand');

-- Thank-you notes
select tests.clear_authentication();
insert into public.thanks (submission, venue, author, message, status) values (:'sub2', :'ven', :'author', 'Thanks!', 'approved') returning id as note \gset
insert into public.assignments (venue, submission, scholar, role, approved) values (:'ven', :'sub2', :'reviewer', :'rev', true);
delete from public.emails;
select is(pg_temp.as_(:'editor', format('select public.email_reaches(''ThanksReceived'', %L)', :'note')), 'true', 'a note reaches its reviewers');
select is(pg_temp.as_(:'author', format('select public.email_reaches(''ThanksReceived'', %L)', :'note')), '42501', 'which its author may not ask');
select isnt(pg_temp.as_(:'editor', format('select public.queue_thanks_emails(%L, ''recipients'', %L)', :'note', pg_temp.msg('ThanksReceived'))), '42501', 'an editor delivers it in their words');
select matches(pg_temp.worded('ThanksReceived'), 'ca_reviewer@test.local=One-off/ca_editor', 'which arrive');
select is(pg_temp.as_(:'editor', format('select public.queue_thanks_emails(%L, ''recipients'', %L)', :'note', pg_temp.msg('ThanksShared'))), '22023', 'only its own email');
select is(pg_temp.as_(:'editor', format('select public.queue_thanks_emails(%L, ''author_shared'', %L)', :'note', pg_temp.msg('ThanksShared'))), '1', 'and tells its author');
select tests.clear_authentication();
update public.venues set vet_thanks = false where id = :'ven';
select is(pg_temp.as_(:'author', format('select public.queue_thanks_emails(%L, ''recipients'', %L)', :'note', pg_temp.msg('ThanksReceived'))), '42501', 'an author who delivers their own cannot reword its email');
select isnt(pg_temp.as_(:'author', format('select public.queue_thanks_emails(%L, ''recipients'')', :'note')), '42501', 'but still delivers it');
select tests.clear_authentication();
update public.venues set admins = admins || :'author'::uuid where id = :'ven';
select is(pg_temp.as_(:'author', format('select public.queue_thanks_emails(%L, ''recipients'', %L)', :'note', pg_temp.msg('ThanksReceived'))), '42501', 'nor one who is also an admin');

-- Reminding someone of a charge
select tests.clear_authentication();
insert into public.transactions (creator, from_scholar, to_venue, tokens, currency, purpose, status)
values (:'admin', :'outsider', :'ven', array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[3]), :'cur', 'A paper', 'proposed') returning id as charge \gset
select is(pg_temp.as_(:'admin', format('select public.email_reaches(''SubmissionChargeNudge'', %L)', :'charge')), 'true', 'a reminder reaches its payer');
select is(pg_temp.as_(:'admin', format('select jsonb_array_length(public.remind_payer(%L, %L))', :'charge', pg_temp.msg('SubmissionChargeNudge'))), '1', 'an admin reminds them in their words');
select is(pg_temp.worded('SubmissionChargeNudge'), 'ca_outsider@test.local=One-off/ca_admin@test.local', 'which arrive');
select tests.clear_authentication();
select is((select args from public.emails where event = 'SubmissionChargeNudge'), (select jsonb_build_array('A paper', v.title, '3', :'outsider') from public.venues v where v.id = :'ven'), 'with the details of the charge');
select is(pg_temp.as_(who, format('select public.remind_payer(%L)', :'charge')), '42501', 'nobody else can')
from unnest(array[:'editor', :'other', :'outsider', null]::uuid[]) who;
select tests.clear_authentication();
update public.transactions set status = 'declined', decliner = :'outsider', decline_reason = 'No' where id = :'charge';
select is(pg_temp.as_(:'admin', format('select public.remind_payer(%L)', :'charge')), 'RR086', 'nor once it is answered');

-- Removing and refunding a paper
select tests.clear_authentication();
select gen_random_uuid() as charge3 \gset
insert into public.submissions (venue, submission_type, externalid, title, authors, payments, transactions)
values (:'ven', :'stype', 'CA-3', 'Refunded', array[:'outsider']::uuid[], array[2], array[:'charge3']::uuid[]) returning id as sub3 \gset
insert into public.transactions (id, creator, from_scholar, to_venue, tokens, currency, purpose, status, submission)
values (:'charge3', :'admin', :'outsider', :'ven', array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[2]), :'cur', 'Refunded', 'proposed', :'sub3');
select is(pg_temp.as_(:'admin', format('select public.refund_submissions(%L, array[%L]::uuid[], ''p'', %L)', :'ven', :'sub3', pg_temp.msg('PaperRejected'))), '22023', 'refunding takes only its own email');
select is(pg_temp.as_(:'outsider', format('select public.refund_submissions(%L, array[%L]::uuid[], ''p'', %L)', :'ven', :'sub3', pg_temp.msg('SubmissionRefunded'))), '42501', 'from someone who may refund');
select is(pg_temp.as_(:'admin', format('select public.refund_submissions(%L, array[%L]::uuid[], ''p'', %L) #>> ''{rows,0,verdict}''', :'ven', :'sub3', pg_temp.msg('SubmissionRefunded'))), 'refunded', 'an admin refunds one');
select is(pg_temp.worded('SubmissionRefunded'), 'ca_outsider@test.local=One-off/ca_admin@test.local', 'and tells its author in their words');

select * from finish();
rollback;
