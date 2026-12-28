-- Inviting people without accounts to review a paper reviewed here, and reminding everyone once
-- (#295): who can ask and what is refused, that only the email holds the link, what its holder can
-- do signed out and signed in, when reminders go, and that erasing an account forgets the address.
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
select tests.create_scholar('ie_steward@test.local', true) as steward \gset
select tests.create_scholar('ie_admin@test.local') as admin \gset
select tests.create_scholar('ie_recused@test.local') as recused \gset
select tests.create_scholar('ie_editor@test.local') as editor \gset
select tests.create_scholar('ie_author@test.local') as author \gset
select tests.create_scholar('ie_coauthor@test.local') as coauthor \gset
select tests.create_scholar('ie_reviewer@test.local') as reviewer \gset
select tests.create_scholar('ie_second@test.local') as second \gset
select tests.create_scholar('ie_friend@test.local') as friend \gset
select tests.create_scholar('ie_outsider@test.local') as outsider \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'recused']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as rev \gset
update public.roles set approver = :'top', name = 'Reviewer' where id = :'rev';
select tests.create_volunteer(:'editor', :'top');
select tests.create_submission_type(:'ven', 0) as stype \gset
update public.venues
set hosting_enabled = true, manuscript_id_pattern = 'IE-{year}-{number}', hosts_reviews = true, reviewing_policies = 'Be kind.'
where id = :'ven';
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
grant execute on all functions in schema pg_temp to authenticated, anon;

select pg_temp.paper('Main', :'ven', :'stype', :'author', :'coauthor', :'editor') as paper \gset
insert into public.conflicts (submissionid, scholarid) values (:'paper', :'recused'), (:'paper', :'friend');
insert into public.submission_files (submission, kind, original_name, size, format, state, sha256, ready_at)
values (:'paper', :'kind', 'a.pdf', 9, 'pdf', 'ready', repeat('0', 64), now() - interval '1 day') returning id as file \gset

-- ---- Who can call what --------------------------------------------------------------------------
select is(
	(select string_agg(p.proname, ',' order by p.proname) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
		and p.proname in ('_write_to_invitee', '_check_inviting', '_reply_by', '_invitation_says', '_record_answer', '_emailed_invitation', 'remind_invitees',
			'invite_by_email', 'invite_again', 'emailed_invitation', 'answer_emailed_invitation', 'paper_invitations')
		and has_function_privilege(r, p.oid, 'execute')), a, r || ' can call only what is meant for them'
) from (values
	('authenticated', 'answer_emailed_invitation,emailed_invitation,invite_again,invite_by_email,paper_invitations'),
	('anon', 'answer_emailed_invitation,emailed_invitation'),
	('service_role', null)
) x (r, a);

-- ---- Inviting -----------------------------------------------------------------------------------
select is(pg_temp.as_(u, pg_temp.ask(:'paper', :'rev', 'una@else.example')), '42501', 'someone who cannot assign the role cannot ask')
from unnest(array[:'recused', :'author', :'reviewer', :'outsider', :'steward', null]::uuid[]) u;
select tests.authenticate_as(:'editor');
select throws_ok(pg_temp.ask(:'paper', :'top', 'una@else.example'), '42501', null, 'the top role is not by invitation');
select throws_ok(pg_temp.ask(:'paper', :'rev', e, n), 'RR081', null, 'a name and a real address are needed')
from (values ('una@else.example', '  '), ('una', 'Una'), ('a@b.example, c@d.example', 'Una'), ('', 'Una'), ('una@else.example', repeat('a', 201))) x (e, n);
select throws_ok(format('select public.invite_by_email(%L, %L, ''Una'', ''una@else.example'', now() - interval ''1 day'')', :'paper', :'rev'), 'RR078', null, 'and a date to come');
select throws_ok(pg_temp.ask(:'paper', :'rev', ' ELSA@else.example '), 'RR076', null, 'an author''s address is refused');
select throws_ok(pg_temp.ask(:'paper', :'rev', 'ie_friend@test.local'), 'RR076', null, 'in the same words as an account with a conflict');
select throws_ok(pg_temp.ask(:'paper', :'rev', 'ie_coauthor@test.local'), 'RR076', null, 'or an author''s');
select throws_ok(pg_temp.ask(:'paper', :'rev', 'ie_editor@test.local'), 'RR077', null, 'someone already on it is refused');
select lives_ok(pg_temp.ask(:'paper', :'rev', ' Una@Else.example ', ' Una Known '), 'someone without an account is asked');
select throws_ok(pg_temp.ask(:'paper', :'rev', 'una@else.example', 'Una again'), 'RR077', null, 'once at a time');
select lives_ok(pg_temp.ask(:'paper', :'rev', 'IE_second@test.local', 'Whoever'), 'an address with an account');
select tests.clear_authentication();
select is(pg_temp.sent('ReviewInvitedByEmail'), 'una@else.example', 'one is emailed a link');
select is((select scholar from public.emails where event = 'ReviewInvited'), :'second', 'the other is invited as their account');
select is((select concat_ws('|', name, email) from public.review_invitations where scholar = :'second'), '', 'which needs no name or address');
select throws_ok(format('insert into public.review_invitations (submission, role, name, email, scholar, reply_by, due_at) values (%L, %L, ''x'', %L, %L, now(), now())', :'paper', :'rev', e, w), '23514', null, 'an open invitation is to one or the other')
from (values ('a@b.example', :'outsider'::uuid), (null, null)) x (e, w);
-- Through its function, because newer versions of Vault don't let postgres update the table.
select id as site_url_id from vault.secrets where name = 'site_url' \gset
select vault.update_secret(:'site_url_id', new_name => 'site_url_away');
select is(pg_temp.as_(:'editor', pg_temp.ask(:'paper', :'rev', 'lost@else.example')), 'RR080', 'nobody is invited when the site cannot link to itself');
select tests.clear_authentication();
select vault.update_secret(:'site_url_id', new_name => 'site_url');
select is((select count(*)::int from public.review_invitations where email = 'lost@else.example'), 0, 'and nothing is left of it');

-- ---- Only the email holds the link ------------------------------------------------------------------
select pg_temp.link('una@else.example') as una \gset
select ok(:'una' ~ '^[0-9a-f]{64}$', 'the link holds a long secret');
select is((select count(*)::int from public.review_invitation_links where token_hash = :'una'), 0, 'which is not kept');
select is((select count(*)::int from public.emails where event = 'ReviewInvitedByEmail' and (scholar is not null or sender is not null or args::text ilike '%abstract%')), 0, 'its email is nobody''s, and has no abstract');
select is(pg_temp.as_(u, 'select count(*) from public.emails where event like ''Review%ByEmail'''), '0', 'nobody can read it back')
from unnest(array[:'editor', :'admin', :'steward', :'author', :'second', null]::uuid[]) u;
select is(pg_temp.as_(u, 'select count(*) from public.review_invitation_links'), '42501', 'or reach the links')
from unnest(array[:'editor', :'admin', :'steward', null]::uuid[]) u;
select tests.authenticate_as(:'editor');
select throws_ok(format('select public.queue_email(%L, array[''a'', ''b'', ''c'', ''https://evil.example''], array[]::uuid[])', e), 'P0001', null, 'nobody can send one with a link of their own')
from unnest(array['ReviewInvitedByEmail', 'ReviewReminderByEmail']) e;
select is(pg_temp.listed(:'paper'), 'invited:account,invited:Una Known:una@else.example', 'whoever assigns the role sees both');
select is(pg_temp.as_(u, format('select count(*) from public.paper_invitations(%L)', :'paper')), '0', 'and nobody else')
from unnest(array[:'recused', :'author', :'outsider', :'steward']::uuid[]) u;

-- ---- Sending another -------------------------------------------------------------------------------
select tests.clear_authentication();
select id as asked from public.review_invitations where email = 'una@else.example' \gset
select id as account from public.review_invitations where scholar = :'second' \gset
select is(pg_temp.as_(u, format('select public.invite_again(%L)', :'asked')), '42501', 'only whoever assigns the role can email them again')
from unnest(array[:'recused', :'author', :'outsider', null]::uuid[]) u;
select tests.authenticate_as(:'editor');
select throws_ok(format('select public.invite_again(%L)', :'asked'), 'RR054', null, 'not within a minute');
select throws_ok(format('select public.invite_again(%L)', :'account'), 'RR055', null, 'nor someone with an account');
select tests.clear_authentication();
update public.review_invitation_links set created_at = now() - interval '2 minutes';
select tests.authenticate_as(:'editor');
select lives_ok(format('select public.invite_again(%L)', :'asked'), 'later they can be');
select pg_temp.link('una@else.example') as una2 \gset
select isnt(:'una2'::text, :'una'::text, 'with a new link');

-- ---- What the link shows -----------------------------------------------------------------------------
select tests.authenticate_as_anon();
select results_eq(
	format('select r ->> ''state'', r ->> ''title'', r ->> ''abstract'', r ->> ''policies'', r ->> ''name'', r -> ''authors'' from public.emailed_invitation(%L) r', t),
	$$values ('invited', 'Main', 'The abstract.', 'Be kind.', 'Una Known', 'null'::jsonb)$$, 'either link opens it signed out, without who wrote it'
) from unnest(array[:'una', :'una2']) t;
select is(public.emailed_invitation(t), '{"state": "invalid"}'::jsonb, 'a made-up link opens nothing')
from unnest(array['nonsense', '', null, :'asked']::text[]) t;
select is(pg_temp.answer('nonsense', 'declined'), 'invalid', 'or answers anything');
select throws_ok(format('select pg_temp.answer(%L, ''accepted'')', :'una'), '42501', null, 'accepting needs an account');
select throws_ok(format('select pg_temp.answer(%L, ''cancelled'')', :'una'), '22023', null, 'only an answer is an answer');
select throws_ok(format('select public.answer_invitation(%L, ''declined'', '''')', :'asked'), '42501', null, 'its id is not enough');
select is(public.emailed_invitation(:'una') ->> 'state', 'invited', 'and it is still open');

-- ---- Declining signed out ---------------------------------------------------------------------------
select is(pg_temp.answer(:'una', 'declined', ' On leave. '), 'declined', 'they decline without an account');
select is(public.emailed_invitation(:'una2'), '{"state": "declined"}'::jsonb, 'and read no more about it, from either link');
select is(pg_temp.answer(:'una2', 'conflicted'), 'declined', 'which stands');
select tests.authenticate_as(:'reviewer');
select is(pg_temp.answer(:'una', 'accepted'), 'declined', 'for anyone holding it');
select is(pg_temp.seat(:'paper', :'reviewer'), null, 'and seats nobody');
select tests.authenticate_as(:'editor');
select is(pg_temp.sent('ReviewInvitationDeclined'), 'ie_editor@test.local', 'whoever asked is told');
select is(pg_temp.listed(:'paper'), 'invited:account,declined:Una Known:una@else.example:On leave.', 'and sees why');
select throws_ok(format('select public.invite_again(%L)', :'asked'), 'RR079', null, 'and cannot write again about that one');

-- ---- Accepting ------------------------------------------------------------------------------------------
select tests.clear_authentication();
update public.review_invitations set created_at = created_at - interval '1 hour';
update public.review_invitation_links set created_at = created_at - interval '1 hour';
select tests.authenticate_as(:'editor');
select lives_ok(pg_temp.ask(:'paper', :'rev', 'una@else.example', 'Una K.'), 'but can ask again');
select is(pg_temp.listed(:'paper'), 'invited:account,invited:Una K.:una@else.example', 'and only the latest shows');
select pg_temp.link('una@else.example') as una \gset
select tests.authenticate_as(:'reviewer');
select is(pg_temp.answer(:'una', 'accepted'), 'accepted', 'signed in, they accept');
select is(pg_temp.seat(:'paper', :'reviewer'), 'true:true:28', 'and are assigned, for when they were asked');
select is(public.emailed_invitation(:'una') ->> 'submission', :'paper', 'the link now leads them to the paper');
select lives_ok(format('select * from public.open_file(%L)', :'file'), 'whose files open');
select is(pg_temp.as_(u, format('select public.emailed_invitation(%L)::text', :'una')), '{"state": "accepted"}', 'but leads nobody else there')
from unnest(array[:'outsider', :'author', null]::uuid[]) u;
select tests.authenticate_as(:'editor');
select is(pg_temp.listed(:'paper'), 'invited:account,accepted:Una K.:account', 'whoever asked sees the name they invited beside the account');
select tests.clear_authentication();
select is((select count(*)::int from public.review_invitations where email = 'una@else.example'), 0, 'and the address is forgotten');
select id as seat from public.assignments where submission = :'paper' and scholar = :'reviewer' \gset
select tests.authenticate_as(:'editor');
select public.remove_from_paper(:'seat');
select is(pg_temp.listed(:'paper'), 'invited:account', 'until they are removed');

-- ---- Having a conflict -----------------------------------------------------------------------------------
select public.invite_by_email(:'paper', :'rev', 'Con Flict', 'con@else.example', now() + interval '9 days');
select public.invite_by_email(:'paper', :'rev', 'For Warded', 'for@else.example', now() + interval '9 days');
select public.invite_by_email(:'paper', :'rev', 'Own Up', 'own@else.example', now() + interval '9 days');
select pg_temp.link('con@else.example') as con \gset
select pg_temp.link('for@else.example') as forw \gset
select pg_temp.link('own@else.example') as own \gset
select tests.authenticate_as_anon();
select is(pg_temp.answer(:'con', 'conflicted', 'A colleague.'), 'conflicted', 'signed out, someone says they have a conflict');
select tests.authenticate_as(:'coauthor');
select is(pg_temp.answer(:'forw', 'accepted'), 'conflicted', 'an author who accepts a forwarded link is refused');
select is(pg_temp.seat(:'paper', :'coauthor'), null, 'and not assigned');
select tests.authenticate_as(:'outsider');
select is(pg_temp.answer(:'own', 'conflicted', 'A friend.'), 'conflicted', 'and someone signed in says so');
select tests.clear_authentication();
select is((select array_agg(scholarid) from public.conflicts where submissionid = :'paper' and scholarid in (:'coauthor', :'outsider')), array[:'outsider']::uuid[], 'which is recorded for their account, and not for an author');
select tests.authenticate_as(:'editor');
select is(pg_temp.listed(:'paper'), 'invited:account,conflicted:Con Flict:con@else.example:A colleague.,conflicted:For Warded:for@else.example,conflicted:Own Up:own@else.example:A friend.', 'whoever asked sees who they wrote to, not whose account it was');
select throws_ok(pg_temp.ask(:'paper', :'rev', 'CON@else.example'), 'RR076', null, 'nobody asks that address again');

-- ---- Someone already on the paper, or asked twice ----------------------------------------------------------
select public.invite_by_email(:'paper', :'rev', 'Ed Itor', 'ed@else.example', now() + interval '9 days');
select public.invite_by_email(:'paper', :'rev', 'Sec Ond', 'sec@else.example', now() + interval '9 days');
select pg_temp.link('ed@else.example') as ed \gset
select pg_temp.link('sec@else.example') as sec \gset
select is(pg_temp.answer(:'ed', 'accepted'), 'already', 'someone on the paper is told so');
select is(public.emailed_invitation(:'ed') ->> 'state', 'cancelled', 'and that invitation closes');
select tests.authenticate_as(:'second');
select is(pg_temp.answer(:'sec', 'accepted'), 'accepted', 'someone also asked by account accepts the emailed one');
select is(public.review_invitation(:'account') ->> 'state', 'cancelled', 'which closes the other');
select is(pg_temp.answer(:'sec', 'accepted'), 'accepted', 'and accepting again changes nothing');
select is(pg_temp.seat(:'paper', :'second'), 'true:true:9', 'or seats them twice');
select is(pg_temp.sent('ReviewInvitationCancelled'), '', 'nobody is written to about either');

-- An address that has since become an account's
select tests.authenticate_as(:'editor');
select public.invite_by_email(:'paper', :'rev', 'New Comer', 'new@else.example', now() + interval '9 days') as newcomer \gset
select tests.clear_authentication();
update public.scholars set email = 'New@else.example' where id = :'outsider';
delete from public.conflicts where scholarid = :'outsider';
select tests.authenticate_as(:'editor');
select throws_ok(format('select public.invite_to_review(%L, %L, %L, now() + interval ''9 days'')', :'paper', :'rev', :'outsider'), 'RR077', null, 'is not asked twice');

-- ---- Cancelling, and leaving review ------------------------------------------------------------------------
select lives_ok(format('select public.cancel_invitation(%L)', :'newcomer'), 'an emailed invitation can be cancelled');
select is(pg_temp.sent('ReviewInvitationCancelled'), 'new@else.example', 'and they are told');
select pg_temp.link('new@else.example') as newlink \gset
select tests.authenticate_as_anon();
select is(public.emailed_invitation(:'newlink'), '{"state": "cancelled"}'::jsonb, 'their link says so, and no more');
select is(pg_temp.answer(:'newlink', 'declined'), 'cancelled', 'and cannot answer');
select tests.clear_authentication();
select pg_temp.paper('Leaving', :'ven', :'stype', :'author', :'coauthor', :'editor') as leaving \gset
select tests.authenticate_as(:'editor');
select public.invite_by_email(:'leaving', :'rev', 'Lea Ving', 'lea@else.example', now() + interval '9 days');
select tests.authenticate_as(:'author');
select public.withdraw_submission(:'leaving');
select tests.clear_authentication();
select is(pg_temp.sent('ReviewInvitationCancelled'), 'lea@else.example,new@else.example', 'they are told when the paper is withdrawn');

-- ---- How many ---------------------------------------------------------------------------------------------
select pg_temp.paper('Many', :'ven', :'stype', :'author', :'coauthor', :'editor') as many \gset
insert into public.review_invitations (submission, role, name, email, status, reply_by, due_at)
select :'many', :'rev', 'N', n || '@many.example', 'cancelled', now(), now() from generate_series(1, 49) n;
select tests.authenticate_as(:'editor');
select lives_ok(pg_temp.ask(:'many', :'rev', 'fifty@else.example'), 'a paper can have fifty invitations by email');
select throws_ok(pg_temp.ask(:'many', :'rev', 'more@else.example'), 'RR082', null, 'and no more');
select lives_ok(format('select public.invite_to_review(%L, %L, %L, now() + interval ''9 days'')', :'many', :'rev', :'reviewer'), 'though accounts can still be asked');
select tests.clear_authentication();

-- ---- Reminders ---------------------------------------------------------------------------------------------
update public.review_invitations set status = 'cancelled' where status = 'invited';
select pg_temp.paper('Remind', :'ven', :'stype', :'author', :'coauthor', :'editor') as remind \gset
-- Whether someone given `_days` to answer is reminded `_hours` after being asked
create function pg_temp.reminded (_paper uuid, _role uuid, _who uuid, _email text, _days int, _hours int) returns text language plpgsql as $$
declare
	_id uuid;
	_before int := (select count(*) from public.emails where event like 'ReviewReminder%');
	_first int;
begin
	update public.review_invitations set status = 'cancelled' where status = 'invited';
	insert into public.review_invitations (submission, role, scholar, name, email, created_at, reply_by, due_at)
	values (_paper, _role, _who, case when _who is null then 'Una' else '' end, _email,
		now() - make_interval(hours => _hours), now() - make_interval(hours => _hours) + make_interval(days => _days), now() + interval '20 days')
	returning id into _id;
	perform private.remind_invitees();
	_first := (select count(*) from public.emails where event like 'ReviewReminder%') - _before;
	perform private.remind_invitees();
	return _first || ':' || (select count(*) from public.emails where event like 'ReviewReminder%') - _before || ':'
		|| (select reminded_at is not null from public.review_invitations where id = _id);
end;
$$;
select is(pg_temp.reminded(:'remind', :'rev', :'reviewer', null, d, h), a, 'given ' || d || ' days, after ' || h || ' hours: ' || a)
from (values (7, 119, '0:0:false'), (7, 121, '1:1:true'), (7, 169, '0:0:false'), (2, 23, '0:0:false'), (2, 25, '1:1:true'), (1, 11, '0:0:false'), (1, 13, '1:1:true'), (4, 49, '1:1:true')) x (d, h, a);
select is(pg_temp.sent('ReviewReminderByEmail'), '', 'accounts get no link');
select is(pg_temp.reminded(:'remind', :'rev', null, 'una@else.example', 7, 130), '1:1:true', 'someone without an account is reminded too');
select is(pg_temp.sent('ReviewReminderByEmail'), 'una@else.example', 'at their address');
select pg_temp.link('una@else.example', 'ReviewReminderByEmail') as again \gset
select tests.authenticate_as_anon();
select is(public.emailed_invitation(:'again') ->> 'state', 'invited', 'with a link that works');
select tests.authenticate_as(:'editor');
select is((select count(*)::int from public.paper_invitations(:'remind') where reminded_at is not null and email is not null and status = 'invited'), 1, 'and whoever asked sees that they were');
select tests.clear_authentication();
insert into public.conflicts (submissionid, scholarid) values (:'remind', :'reviewer');
select is(pg_temp.reminded(:'remind', :'rev', :'reviewer', null, 7, 130), '0:0:false', 'someone with a conflict is not reminded');
select ok(exists (select from cron.job where jobname = 'remind-invitees' and schedule = '41 * * * *'), 'it runs hourly');

-- ---- Erasing ------------------------------------------------------------------------------------------------
select tests.authenticate_as(:'editor');
select public.invite_by_email(:'remind', :'rev', 'Era Sed', 'era@else.example', now() + interval '9 days');
select pg_temp.link('era@else.example') as era \gset
select tests.clear_authentication();
update public.scholars set email = 'Era@else.example' where id = :'friend';
select tests.authenticate_as(:'friend');
select is((select count(*)::int from jsonb_array_elements(public.export_scholar_data() -> 'review_invitations') i where i ->> 'email' = 'era@else.example' and not i ? 'inviter'), 1, 'an export includes what was sent to their address');
select tests.clear_authentication();
select public.forget_scholar(:'friend');
select public.forget_scholar(:'second');
select is((select count(*)::int from public.review_invitations where email = 'era@else.example' or name in ('Era Sed', 'Sec Ond')), 0, 'erasing an account forgets the name and address it was invited by');
select is((select count(*)::int from public.emails where event like 'Review%' and (email in ('era@else.example', 'sec@else.example') or args::text like '%' || :'era' || '%')), 0, 'and the emails that held them');
select tests.authenticate_as_anon();
select is(public.emailed_invitation(:'era'), '{"state": "invalid"}'::jsonb, 'and the link stops working');
select tests.authenticate_as(:'editor');
select is(pg_temp.listed(:'remind'), '', 'nothing of it is listed');

select * from finish();
rollback;
