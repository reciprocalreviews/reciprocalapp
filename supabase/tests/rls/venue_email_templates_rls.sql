-- A venue's own wording of its emails (#295): who can read and write it, which emails take it, and
-- that nothing a caller sends can choose it.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select no_plan();

select tests.clear_authentication();
alter table public.emails disable trigger send_on_email_insert;
select tests.create_scholar('vt_steward@test.local', true) as steward \gset
select tests.create_scholar('vt_admin@test.local') as admin \gset
select tests.create_scholar('vt_other@test.local') as other \gset
select tests.create_scholar('vt_editor@test.local') as editor \gset
select tests.create_scholar('vt_reader@test.local') as reader \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_venue(:'cur', array[:'other']::uuid[]) as elsewhere \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_volunteer(:'editor', :'top');

create function pg_temp.save (_venue uuid, _template text, _subject text, _body text) returns text language sql as $$
	select format('select public.save_email_template(%L, %L, %L, %L)', _venue, _template, _subject, _body)
$$;
-- Queue an email the way the database's own functions do, and say what wording it took.
create function pg_temp.queued (_event text, _venue uuid, _subject text default null, _message text default null) returns jsonb language sql as $$
	insert into public.emails (event, venue, email, subject, message, args)
	values (_event, _venue, 'someone@test.local', _subject, _message, '[]') returning wording
$$;

-- ---- Writing it ------------------------------------------------------------------------
select tests.authenticate_as(:'admin');
select lives_ok(pg_temp.save(:'ven', 'ReviewInvited', '  Please review {paper}  ', E'Dear colleague,\n\nPlease.'), 'an admin words an email');
select results_eq('select subject, body from public.venue_email_templates', $$values ('Please review {paper}', E'Dear colleague,\n\nPlease.')$$, 'it is trimmed and kept');
select lives_ok(pg_temp.save(:'ven', 'ReviewInvited', 'Second try', 'Again.'), 'and can word it again');
select results_eq('select subject, body from public.venue_email_templates', $$values ('Second try', 'Again.')$$, 'which replaces the first');
select throws_ok(pg_temp.save(:'elsewhere', 'ReviewInvited', 'x', 'x'), '42501', null, 'an admin cannot word another venue''s emails');
select throws_ok(pg_temp.save(:'ven', 'VerifyEmail', 'x', 'x'), '22023', null, 'an email that is not a venue''s cannot be reworded');
select throws_ok(pg_temp.save(:'ven', 'ReviewInvitedByEmail', 'x', 'x'), '22023', null, 'a version of a shared wording has none of its own');
select throws_ok(pg_temp.save(:'ven', 'PaperReturned', ' ', 'x'), '23514', null, 'a subject needs words');
select throws_ok(pg_temp.save(:'ven', 'PaperReturned', 'x', ' '), '23514', null, 'so does a message');
select throws_ok(pg_temp.save(:'ven', 'PaperReturned', E'x\nBcc: y', 'x'), '23514', null, 'a subject is one line');
select throws_ok(pg_temp.save(:'ven', 'PaperReturned', repeat('x', 201), 'x'), '23514', null, 'and at most 200 characters');
select throws_ok(pg_temp.save(:'ven', 'PaperReturned', 'x', repeat('x', 10001)), '23514', null, 'a message is at most 10,000');
select throws_ok(pg_temp.save(:'ven', 'PaperReturned', null, 'x'), '23502', null, 'neither can be missing');
select throws_ok(format('insert into public.venue_email_templates (venueid, template, subject, body) values (%L, ''PaperReturned'', ''x'', ''x'')', :'ven'), '42501', null, 'nobody writes the table directly');
select throws_ok('update public.venue_email_templates set body = ''x''', '42501', null, 'or changes it');
select throws_ok('delete from public.venue_email_templates', '42501', null, 'or deletes from it');
select throws_ok('select * from public.email_templates', '42501', null, 'the list of emails is not read directly');

-- ---- Other people ----------------------------------------------------------------------
select tests.authenticate_as(:'editor');
select is_empty('select * from public.venue_email_templates', 'an editor who is not an admin cannot read it');
select throws_ok(pg_temp.save(:'ven', 'ReviewInvited', 'x', 'x'), '42501', null, 'or write it');
select throws_ok(format('select public.reset_email_template(%L, ''ReviewInvited'')', :'ven'), '42501', null, 'or reset it');
select tests.authenticate_as(:'other');
select is_empty('select * from public.venue_email_templates', 'nor can another venue''s admin read it');
select tests.authenticate_as_anon();
select throws_ok('select * from public.venue_email_templates', '42501', null, 'nor anyone signed out');
select throws_ok(pg_temp.save(:'ven', 'ReviewInvited', 'x', 'x'), '42501', null, 'who cannot write it either');

-- ---- Using it --------------------------------------------------------------------------
select tests.clear_authentication();
select is(pg_temp.queued('ReviewInvited', :'ven'), '{"subject": "Second try", "body": "Again."}', 'the venue''s email takes its wording');
select is(pg_temp.queued('ReviewInvitedByEmail', :'ven'), '{"subject": "Second try", "body": "Again."}', 'so does the version for someone without an account');
select is(pg_temp.queued('ReviewReminder', :'ven'), null, 'another email of the venue does not');
select is(pg_temp.queued('ReviewInvited', :'elsewhere'), null, 'nor the same email from another venue');
select is(pg_temp.queued('ReviewInvited', null), null, 'nor one from no venue');
select is(pg_temp.queued('ReviewInvited', :'ven', 'Written', 'Already'), null, 'nor one already written');

-- The row keeps what it was sent with.
select tests.authenticate_as(:'admin');
select lives_ok(format('select public.reset_email_template(%L, ''ReviewInvited'')', :'ven'), 'an admin goes back to our wording');
select is_empty('select * from public.venue_email_templates', 'which forgets the venue''s');
select lives_ok(format('select public.reset_email_template(%L, ''ReviewInvited'')', :'ven'), 'and doing it twice is harmless');
select tests.clear_authentication();
select is(pg_temp.queued('ReviewInvited', :'ven'), null, 'the next email is in our wording');
select is((select count(*)::int from public.emails where venue = :'ven' and wording ->> 'subject' = 'Second try'), 2, 'and the ones sent keep the wording they had');

-- ---- Emails about anything else (#328) -------------------------------------------------
select tests.authenticate_as(:'admin');
select lives_ok(pg_temp.save(:'ven', 'AssignmentApproved', 'Yours', 'All yours.'), 'an admin of a venue that reviews elsewhere words an email');
select lives_ok(pg_temp.save(:'ven', 'CompensationRequested', 'Asked', 'Please look.'), 'and one that goes to editors');
select throws_ok(pg_temp.save(:'ven', 'CompensationRequestedToAdmins', 'x', 'x'), '22023', null, 'its versions share that wording');
select throws_ok(pg_temp.save(:'ven', t, 'x', 'x'), '22023', null, t || ' stays in our words')
	from unnest(array['VolunteerDigest', 'TransactionsPending', 'SubmissionChargeReminder', 'MergerPrices']) t;
select tests.clear_authentication();
select is(pg_temp.queued('AssignmentApproved', :'ven'), '{"subject": "Yours", "body": "All yours."}', 'the email takes the wording');
select is(pg_temp.queued('CompensationRequestedToAdmins', :'ven'), '{"subject": "Asked", "body": "Please look."}', 'so does a version of it');
select is(pg_temp.queued('AssignmentApproved', :'elsewhere'), null, 'but not at another venue');

-- ---- Nothing sent by a caller can be a wording -----------------------------------------
select tests.authenticate_as(:'admin');
select throws_ok(format('insert into public.emails (event, venue, email, wording) values (''ReviewInvited'', %L, ''x@test.local'', ''{"subject":"x","body":"x"}'')', :'ven'), '42501', null, 'nobody inserts an email with a wording');
select ok(not exists (select from pg_proc where pronamespace = 'public'::regnamespace and proname = 'queue_email' and pg_get_function_arguments(oid) ~ 'wording|body|message'), 'queue_email takes none');

-- ---- The record ------------------------------------------------------------------------
select tests.clear_authentication();
select is((select count(*)::int from public.audit_log where tbl = 'venue_email_templates' and actor = :'admin'), 5, 'each change is logged with who made it');

select * from finish();
rollback;
