-- Inviting people to review a paper reviewed here (#295): who can ask whom, what the person asked
-- sees, what each answer does, who is told, and that nobody is put on such a paper, or opens it,
-- without agreeing to.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select no_plan();

select tests.clear_authentication();
alter table public.emails disable trigger send_on_email_insert;
select tests.create_scholar('ri_steward@test.local', true) as steward \gset
select tests.create_scholar('ri_admin@test.local') as admin \gset
select tests.create_scholar('ri_recused@test.local') as recused \gset
select tests.create_scholar('ri_editor@test.local') as editor \gset
select tests.create_scholar('ri_associate@test.local') as associate \gset
select tests.create_scholar('ri_author@test.local') as author \gset
select tests.create_scholar('ri_reviewer@test.local') as reviewer \gset
select tests.create_scholar('ri_second@test.local') as second \gset
select tests.create_scholar('ri_friend@test.local') as friend \gset
select tests.create_scholar('ri_volunteer@test.local') as volunteer \gset
select tests.create_scholar('ri_outsider@test.local') as outsider \gset
update public.scholars set name = 'Ann Author' where id = :'author';
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'recused']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as assoc \gset
select tests.create_role(:'ven', 2) as rev \gset
update public.roles set approver = :'top' where id = :'assoc';
update public.roles set approver = :'assoc', takes_offers = true, name = 'Reviewer' where id = :'rev';
select tests.create_volunteer(:'editor', :'top');
select tests.create_volunteer(:'volunteer', :'rev');
select tests.create_submission_type(:'ven', 0) as stype \gset
delete from public.compensation where submission_type = :'stype';
insert into public.compensation (submission_type, role, amount, rationale) values (:'stype', :'top', 1, ''), (:'stype', :'rev', 3, '');
update public.venues
set hosting_enabled = true, manuscript_id_pattern = 'RI-{year}-{number}', hosts_reviews = true
where id = :'ven';
insert into public.submission_questions (venueid, prompt, kind, required, audience, rank)
values (:'ven', 'Materials?', 'text', false, 'assigned', 0) returning id as question \gset
insert into public.venue_file_kinds (venueid, name, formats, required, audience, rank)
values (:'ven', 'Manuscript', '{pdf}', false, 'assigned', 0) returning id as kind \gset

create function pg_temp.paper (_title text, _ven uuid, _type uuid, _a uuid) returns uuid language plpgsql as $$
declare
	_draft uuid;
	_paper uuid;
begin
	insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people)
	values (_ven, _a, _type, _title, 'The abstract.', jsonb_build_array(
		jsonb_build_object('scholar', _a, 'payment', 0), jsonb_build_object('name', 'Elsa Where', 'email', 'ri@else.example')
	)) returning id into _draft;
	perform tests.authenticate_as(_a);
	_paper := public.submit_draft(_draft, 1) ->> 'submission_id';
	perform tests.clear_authentication();
	return _paper;
end;
$$;
create function pg_temp.invite (_paper uuid, _role uuid, _who uuid) returns text language sql as $$
	select format('select public.invite_to_review(%L, %L, %L, now() + interval ''28 days'')', _paper, _role, _who)
$$;
create function pg_temp.answer (_id uuid, _answer text, _note text default '') returns text language sql as $$
	select public.answer_invitation(_id, _answer::public.review_invitation_status, _note)::text
$$;
create function pg_temp.told (_event text) returns uuid[] language sql security definer as $$
	select coalesce(array_agg(scholar order by scholar), '{}') from public.emails where event = _event
$$;
create function pg_temp.asked (_paper uuid) returns text language sql as $$
	select coalesce(string_agg(status || coalesce(nullif(':' || note, ':'), ''), ',' order by created_at, id), '') from public.paper_invitations(_paper)
$$;
create function pg_temp.seat (_paper uuid, _who uuid) returns text language sql security definer as $$
	select string_agg(approved || ':' || (confirmed_at is not null) || ':' || coalesce(round(extract(epoch from due_at - now()) / 86400)::text, 'none'), ',')
	from public.assignments where submission = _paper and scholar = _who
$$;
-- What running a statement as someone gives: its one value, or the code it is refused with.
create function pg_temp.as_ (_who uuid, _sql text) returns text language plpgsql as $$
declare
	_out text;
begin
	perform tests.authenticate_as(_who);
	execute _sql into _out;
	return coalesce(_out, 'nothing');
exception when others then return sqlstate;
end;
$$;
-- Every row here is written at one moment, so put what there is an hour back before the next.
create function pg_temp.earlier () returns void language sql security definer as $$
	update public.review_invitations set created_at = created_at - interval '1 hour'
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

-- ---- The venue's settings ---------------------------------------------------------------
select results_eq(format('select reply_days, reviewing_policies from public.venues where id = %L', :'ven'), $$values (7, '')$$, 'people have a week to answer');
select is((select due_days from public.roles where id = :'rev'), 28, 'and four weeks to review');
select tests.authenticate_as(:'admin');
select lives_ok(format('update public.venues set reply_days = 5, reviewing_policies = ''Be **kind**.'' where id = %L', :'ven'), 'an admin can change both');
select throws_ok(format('update public.venues set reply_days = 0 where id = %L', :'ven'), '23514', null, 'to something sensible');
select throws_ok(format('update public.roles set due_days = 0 where id = %L', :'rev'), '23514', null, 'for reviews too');

-- ---- Nobody reaches the table -----------------------------------------------------------
select throws_ok('select * from public.review_invitations', '42501', null, 'nobody reads invitations directly');
select throws_ok(format('insert into public.review_invitations (submission, role, scholar, reply_by, due_at) values (%L, %L, %L, now(), now())', gen_random_uuid(), :'rev', :'admin'), '42501', null, 'or writes one');
select tests.clear_authentication();
select is_empty($$select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'review_invitations'$$, 'they are not in the live feed');
select is(
	(select string_agg(p.proname, ',' order by p.proname) from pg_proc p where p.pronamespace = 'public'::regnamespace
		and p.proname in ('_tell_inviter', '_cancel_invitations', '_invites_reviewers', 'reviewers_agree', 'stamp_due_date', 'close_review_invitations',
			'invite_to_review', 'paper_invitations', 'cancel_invitation', 'review_invitation', 'my_review_invitations', 'answer_invitation', 'confirm_assignment', 'remove_from_paper')
		and has_function_privilege('authenticated', p.oid, 'execute')),
	'answer_invitation,cancel_invitation,confirm_assignment,invite_to_review,my_review_invitations,paper_invitations,remove_from_paper,review_invitation',
	'signed-in people can call only what is meant for them'
);
select is(
	(select count(*)::int from pg_proc p where p.pronamespace = 'public'::regnamespace
		and (p.proname ~ 'invitation|invite_to_review|invites_reviewers|_tell_inviter|reviewers_agree|confirm_assignment|remove_from_paper|stamp_due')
		and p.proname !~ 'author|emailed' and has_function_privilege('anon', p.oid, 'execute')), 0, 'and signed-out visitors nothing'
);

-- ---- When and whom ---------------------------------------------------------------------
select pg_temp.paper('Main', :'ven', :'stype', :'author') as paper \gset
insert into public.conflicts (submissionid, scholarid) values (:'paper', :'recused'), (:'paper', :'friend');
insert into public.submission_files (submission, kind, original_name, size, format, state, sha256, ready_at)
values (:'paper', :'kind', 'a.pdf', 9, 'pdf', 'ready', repeat('0', 64), now() - interval '1 day')
returning id as file \gset
insert into public.submission_answers (submission, question, prompt, kind, audience, rank, answer)
values (:'paper', :'question', 'Materials?', 'text', 'assigned', 0, to_jsonb('Yes'::text));
select tests.authenticate_as(:'editor');
select throws_ok(pg_temp.invite(:'paper', :'rev', :'reviewer'), 'RR072', null, 'nobody is asked before the paper is checked');
select public.pass_check(:'paper');
select throws_ok(pg_temp.invite(:'paper', :'top', :'reviewer'), '42501', null, 'the top role is not by invitation');
select throws_ok(pg_temp.invite(:'paper', :'rev', :'author'), 'RR076', null, 'an author cannot be asked');
select throws_ok(pg_temp.invite(:'paper', :'rev', :'friend'), 'RR076', null, 'nor someone with a conflict, in the same words');
select throws_ok(pg_temp.invite(:'paper', :'rev', :'editor'), 'RR077', null, 'nor someone already on it');
select throws_ok(format('select public.invite_to_review(%L, %L, %L, now() - interval ''1 day'')', :'paper', :'rev', :'reviewer'), 'RR078', null, 'nor for a date gone by');
select throws_ok(format('select public.invite_to_review(%L, %L, %L, null)', :'paper', :'rev', :'reviewer'), 'RR078', null, 'or no date');
select is(pg_temp.as_(u, pg_temp.invite(:'paper', :'rev', :'second')), '42501', 'someone who cannot assign the role cannot ask')
from unnest(array[:'recused', :'author', :'volunteer', :'outsider', :'steward']::uuid[]) u;
select tests.authenticate_as(:'editor');
select lives_ok(pg_temp.invite(:'paper', :'assoc', :'associate'), 'its editor asks someone who does not volunteer here');
select throws_ok(pg_temp.invite(:'paper', :'rev', :'associate'), 'RR077', null, 'once at a time');

-- ---- What the person asked sees ---------------------------------------------------------
select tests.clear_authentication();
select id as asked from public.review_invitations where scholar = :'associate' \gset
select is(pg_temp.told('ReviewInvited'), array[:'associate']::uuid[], 'they are told');
select is((select count(*)::int from public.emails where event like 'ReviewInv%' and args::text ilike '%abstract%'), 0, 'without the abstract');
select is((select round(extract(epoch from reply_by - now()) / 86400)::int from public.review_invitations where id = :'asked'), 5, 'and given as long as the venue gives');
select tests.authenticate_as(:'associate');
select results_eq(
	format('select r ->> ''state'', r ->> ''title'', r ->> ''abstract'', r ->> ''policies'', r ->> ''pay'', r -> ''authors'' from public.review_invitation(%L) r', :'asked'),
	$$values ('invited', 'Main', 'The abstract.', 'Be **kind**.', null, 'null'::jsonb)$$, 'they read the abstract and the policies, but not who wrote it'
);
select is((select count(*)::int from public.my_review_invitations()), 1, 'and it is among their tasks');
select is_empty(format('select 1 from public.submissions where id = %L', :'paper'), 'the paper itself is closed to them');
select is_empty(format('select 1 from public.paper_files(%L)', :'paper'), 'and its files');
select throws_ok(format('select * from public.open_file(%L)', :'file'), 'RR062', null, 'which do not open');
select is_empty('select 1 from public.submission_answers', 'and its answers');
select throws_ok(format('insert into public.assignments (venue, submission, scholar, role, approved) values (%L, %L, %L, %L, true)', :'ven', :'paper', :'associate', :'assoc'), 'RR075', null, 'they cannot seat themselves');
select is(pg_temp.as_(u, format(q, :'asked')), a, 'nobody else can read or answer it')
from unnest(array[:'editor', :'author', :'outsider', :'steward']::uuid[]) u,
	(values ('select public.review_invitation(%L)', 'nothing'), ('select public.answer_invitation(%L, ''accepted'', '''')', '42501')) x (q, a);
select tests.clear_authentication();
update public.roles set anonymous_authors = false where id = :'assoc';
select tests.authenticate_as(:'associate');
select is(public.review_invitation(:'asked') -> 'authors', '["Ann Author", "Elsa Where"]'::jsonb, 'a role that is told who wrote papers is told here');

-- ---- Who sees who was asked ---------------------------------------------------------------
select tests.authenticate_as(:'editor');
select is(pg_temp.asked(:'paper'), 'invited', 'its editor sees who was asked');
select is(pg_temp.as_(u, q), a, 'and nobody who cannot assign the role sees or can cancel it')
from unnest(array[:'author', :'recused', :'associate', :'volunteer', :'outsider', :'steward']::uuid[]) u,
	(values (format('select count(*) from public.paper_invitations(%L)', :'paper'), '0'), (format('select public.cancel_invitation(%L)', :'asked'), '42501')) x (q, a);

-- ---- Accepting -------------------------------------------------------------------------
select tests.authenticate_as(:'associate');
select throws_ok(format('select public.answer_invitation(%L, ''cancelled'', '''')', :'asked'), '22023', null, 'only an answer is an answer');
select is(pg_temp.answer(:'asked', 'accepted'), 'accepted', 'they accept');
select is(pg_temp.answer(:'asked', 'declined'), 'accepted', 'which stands');
select is(pg_temp.seat(:'paper', :'associate'), 'true:true:28', 'and are assigned, for when they were asked');
select is(public.review_invitation(:'asked') ->> 'submission', :'paper', 'the invitation now leads to the paper');
select is((select count(*)::int from public.paper_files(:'paper')), 1, 'whose files they see');
select lives_ok(format('select * from public.open_file(%L)', :'file'), 'and can open');
select is((select count(*)::int from public.submission_answers), 1, 'and answers');
select is(pg_temp.told('ReviewInvitationAccepted'), array[:'editor']::uuid[], 'whoever asked is told');
select tests.authenticate_as(:'editor');
select is(pg_temp.asked(:'paper'), '', 'and it is no longer waiting');

-- ---- Declining, and saying why ------------------------------------------------------------
select tests.authenticate_as(:'associate');
select throws_ok(pg_temp.invite(:'paper', :'assoc', :'reviewer'), '42501', null, 'they cannot fill their own role');
select public.invite_to_review(:'paper', :'rev', :'reviewer', now() + interval '10 days') as r1 \gset
select pg_temp.earlier();
select public.invite_to_review(:'paper', :'rev', :'second', now() + interval '10 days') as s1 \gset
select tests.authenticate_as(:'reviewer');
select is(public.review_invitation(:'r1') ->> 'pay', '3', 'a reviewer is told what it pays');
select is(public.review_invitation(:'r1') -> 'authors', 'null'::jsonb, 'and not who wrote it');
select is(pg_temp.answer(:'r1', 'declined', '  Too busy.  '), 'declined', 'they decline');
select is(public.review_invitation(:'r1'), '{"state": "declined"}'::jsonb, 'and read no more about it');
select tests.authenticate_as(:'second');
select is(pg_temp.answer(:'s1', 'conflicted', 'We share a grant.'), 'conflicted', 'another has a conflict');
select tests.clear_authentication();
select is((select reason from public.conflicts where submissionid = :'paper' and scholarid = :'second'), 'We share a grant.', 'which is recorded');
select is(pg_temp.told('ReviewInvitationDeclined'), array[:'associate', :'associate']::uuid[], 'whoever asked is told of both');
select is((select count(*)::int from public.emails where args::text ~* 'busy|grant'), 0, 'but not why, except on the page');
select is(pg_temp.seat(:'paper', :'reviewer'), null, 'neither is assigned');
select tests.authenticate_as(:'associate');
select is(pg_temp.asked(:'paper'), 'declined:Too busy.,conflicted:We share a grant.', 'which says so');
select throws_ok(pg_temp.invite(:'paper', :'rev', :'second'), 'RR076', null, 'the one with a conflict is not asked again');
select pg_temp.earlier();
select lives_ok(pg_temp.invite(:'paper', :'rev', :'reviewer'), 'the other can be');
select is(pg_temp.asked(:'paper'), 'conflicted:We share a grant.,invited', 'and only the latest shows');

-- ---- Cancelling ------------------------------------------------------------------------------
select id as r2 from public.paper_invitations(:'paper') where status = 'invited' \gset
select lives_ok(format('select public.cancel_invitation(%L)', :'r2'), 'an invitation can be cancelled');
select throws_ok(format('select public.cancel_invitation(%L)', :'r2'), 'RR079', null, 'once');
select is(pg_temp.told('ReviewInvitationCancelled'), array[:'reviewer']::uuid[], 'and they are told');
select tests.authenticate_as(:'reviewer');
select is(pg_temp.answer(:'r2', 'accepted'), 'cancelled', 'and cannot accept it');
select is(pg_temp.seat(:'paper', :'reviewer'), null, 'or be assigned');

-- ---- Nobody is assigned without agreeing ---------------------------------------------------------
select tests.authenticate_as(:'admin');
select throws_ok(format('insert into public.assignments (venue, submission, scholar, role, offer, approved) values (%L, %L, %L, %L, %L, %L)', :'ven', :'paper', :'reviewer', :'rev', o, a), 'RR075', null, 'an admin cannot assign them, offer ' || o || ' approved ' || a)
from (values (false, true), (true, true), (true, false), (false, false)) x (o, a);
select is(public.assign_submissions(:'ven', :'rev', jsonb_build_array(jsonb_build_object('externalid', s.externalid, 'person', :'volunteer')), d) -> 'rows' -> 0 ->> 'verdict', 'invite', 'or from a list')
from public.submissions s, unnest(array[true, false]) d where s.id = :'paper';
select tests.clear_authentication();
insert into public.unmatched_assignments (venue, submission, role, name) values (:'ven', :'paper', :'rev', 'Vol Unteer');
select tests.authenticate_as(:'admin');
select is(public.match_assignments(:'ven', 'Vol Unteer', :'rev', :'volunteer') ->> 'skipped', '1', 'or from an import');
select tests.clear_authentication();
delete from public.unmatched_assignments where submission = :'paper';
select tests.create_assignment(:'ven', :'paper', :'outsider', :'rev', false) as claim \gset
update public.assignments set compensation_requested_at = now() where id = :'claim';
insert into public.tokens (currency, venue) select :'cur', :'ven' from generate_series(1, 9);
select tests.authenticate_as(:'admin');
select throws_ok(format('update public.assignments set approved = true where id = %L', :'claim'), 'RR075', null, 'a claim is not approved');
select throws_ok(format('select public.complete_assignment(%L, ''{role}'', ''{shortfall}'')', :'claim'), 'RR075', null, 'or paid');
select lives_ok(format('insert into public.assignments (venue, submission, scholar, role, approved) values (%L, %L, %L, %L, true)', :'ven', :'paper', :'admin', :'top'), 'the top role is still assigned');
select tests.clear_authentication();
delete from public.assignments where submission = :'paper' and scholar in (:'admin', :'outsider');

-- ---- A volunteer whose offer is approved ------------------------------------------------------------
insert into public.assignments (venue, submission, scholar, role, offer) values (:'ven', :'paper', :'volunteer', :'rev', true) returning id as offer \gset
select tests.authenticate_as(:'volunteer');
select throws_ok(format('select public.confirm_assignment(%L, false)', :'paper'), 'RR070', null, 'an offer has nothing to confirm');
select tests.authenticate_as(:'associate');
select lives_ok(format('update public.assignments set approved = true, confirmed_at = now(), due_at = now() where id = %L', :'offer'), 'an offer is approved as before');
select is(pg_temp.seat(:'paper', :'volunteer'), 'true:false:28', 'due when the role says, and nobody confirms it for them');
select tests.authenticate_as(:'volunteer');
select is((select count(*)::int from public.submissions where id = :'paper'), 1, 'they see the paper');
select is_empty(format('select 1 from public.paper_files(%L)', :'paper'), 'but not its files');
select throws_ok(format('select * from public.open_file(%L)', :'file'), 'RR062', null, 'which do not open');
select throws_ok(format('select public.request_accessible_version(%L, %L)', :'paper', :'kind'), 'RR062', null, 'or be asked for');
select is_empty('select 1 from public.submission_answers', 'or its answers');
update public.assignments set confirmed_at = now() where id = :'offer';
select is(pg_temp.seat(:'paper', :'volunteer'), 'true:false:28', 'writing the row does not count');
select lives_ok(format('select public.confirm_assignment(%L, false)', :'paper'), 'they say they have no conflict');
select throws_ok(format('select public.confirm_assignment(%L, true)', :'paper'), 'RR070', null, 'once');
select lives_ok(format('select * from public.open_file(%L)', :'file'), 'and it opens');
select is((select count(*)::int from public.submission_answers), 1, 'with its answers');
select tests.authenticate_as(:'associate');
update public.assignments set approved = false where id = :'offer';
update public.assignments set approved = true where id = :'offer';
select is(pg_temp.seat(:'paper', :'volunteer'), 'true:false:28', 'someone approved again confirms again');
select tests.authenticate_as(:'volunteer');
select lives_ok(format('select public.confirm_assignment(%L, true)', :'paper'), 'and can say they do have one');
select is(pg_temp.seat(:'paper', :'volunteer'), null, 'which takes them off it');
select tests.clear_authentication();
select is((select count(*)::int from public.conflicts where submissionid = :'paper' and scholarid = :'volunteer'), 1, 'and is recorded');
select is(pg_temp.told('ReviewerConflicted'), array[:'editor']::uuid[], 'and its editor is told');

-- ---- Removing ----------------------------------------------------------------------------------
select tests.authenticate_as(:'associate');
select public.invite_to_review(:'paper', :'rev', :'reviewer', now() + interval '10 days') as r3 \gset
select tests.authenticate_as(:'reviewer');
select pg_temp.answer(:'r3', 'accepted');
select id as seat from public.assignments where submission = :'paper' and scholar = :'reviewer' \gset
select is(pg_temp.as_(u, format('select public.remove_from_paper(%L)', :'seat')), '42501', 'only whoever assigns the role can remove someone')
from unnest(array[:'reviewer', :'author', :'recused', :'outsider']::uuid[]) u;
select tests.authenticate_as(:'editor');
select throws_ok(format('select public.return_submission(%L, ''Fix'')', :'paper'), 'RR071', null, 'a paper with a reviewer is not returned');
select throws_ok(format('select public.remove_from_paper(%L)', a.id), 'RR070', null, 'the top role is not removed this way')
from public.assignments a where a.submission = :'paper' and a.role = :'top';
select tests.authenticate_as(:'associate');
select lives_ok(format('select public.remove_from_paper(%L)', :'seat'), 'whoever assigns it can');
select tests.authenticate_as(:'reviewer');
select throws_ok(format('select * from public.open_file(%L)', :'file'), 'RR062', null, 'and it closes to them');
select is(public.review_invitation(:'r3') ->> 'state', 'cancelled', 'their invitation too');
select throws_ok(format('insert into public.assignments (venue, submission, scholar, role, approved) values (%L, %L, %L, %L, true)', :'ven', :'paper', :'reviewer', :'rev'), 'RR075', null, 'and does not let them back');
select tests.clear_authentication();
select is(pg_temp.told('RemovedFromPaper'), array[:'reviewer']::uuid[], 'they are told');

-- ---- A paper that leaves review ---------------------------------------------------------------------
create function pg_temp.leaves (_title text, _ven uuid, _type uuid, _author uuid, _editor uuid, _role uuid, _who uuid, _how text) returns text language plpgsql as $$
declare
	_paper uuid;
	_id uuid;
	_before int := cardinality(pg_temp.told('ReviewInvitationCancelled'));
begin
	perform tests.clear_authentication();
	_paper := pg_temp.paper(_title, _ven, _type, _author);
	perform tests.authenticate_as(_editor);
	perform public.pass_check(_paper);
	_id := public.invite_to_review(_paper, _role, _who, now() + interval '9 days');
	if _how like '%withdraw%' then perform tests.authenticate_as(_author); end if;
	execute format(_how, _paper);
	perform tests.authenticate_as(_who);
	return (public.review_invitation(_id) ->> 'state') || ':' || pg_temp.answer(_id, 'accepted') || ':'
		|| coalesce(pg_temp.seat(_paper, _who), 'none') || ':' || cardinality(pg_temp.told('ReviewInvitationCancelled')) - _before;
end;
$$;
select is(pg_temp.leaves(t, :'ven', :'stype', :'author', :'editor', :'rev', :'reviewer', h), 'cancelled:cancelled:none:1', 'an open invitation ends when a paper is ' || t)
from (values
	('returned', 'select public.return_submission(%L, ''Fix'')'),
	('rejected', 'select public.reject_submission(%L, ''No'', null, ''{role}'', ''{shortfall}'')'),
	('withdrawn', 'select public.withdraw_submission(%L)')
) x (t, h);
select tests.clear_authentication();

-- ---- Someone who turns out to be an author ---------------------------------------------------------
select pg_temp.paper('Late', :'ven', :'stype', :'author') as late \gset
select tests.authenticate_as(:'editor');
select public.pass_check(:'late');
select public.invite_to_review(:'late', :'rev', :'second', now() + interval '9 days') as l1 \gset
select tests.clear_authentication();
alter table public.submissions disable trigger user;
update public.submissions set authors = authors || :'second'::uuid, payments = payments || 0, transactions = transactions || transactions[1] where id = :'late';
alter table public.submissions enable trigger user;
select tests.authenticate_as(:'second');
select is(public.review_invitation(:'l1'), '{"state": "conflicted"}'::jsonb, 'is shown nothing');
select is(pg_temp.answer(:'l1', 'accepted'), 'conflicted', 'and cannot accept');
select is(pg_temp.seat(:'late', :'second'), null, 'and is not assigned');

-- ---- Whoever asked has since stepped away ------------------------------------------------------
select tests.authenticate_as(:'associate');
select public.invite_to_review(:'paper', :'rev', :'reviewer', now() + interval '10 days') as r4 \gset
select tests.clear_authentication();
delete from public.emails;
delete from public.assignments where submission = :'paper' and scholar = :'associate';
select tests.authenticate_as(:'reviewer');
select pg_temp.answer(:'r4', 'declined', 'Private words');
select is(pg_temp.told('ReviewInvitationDeclined'), array[:'editor']::uuid[], 'the paper''s editor is told instead');

-- ---- The record, exports and erasure ----------------------------------------------------------------
select is(jsonb_array_length(public.export_scholar_data() -> 'review_invitations') > 3, true, 'an export has the invitations someone received');
select is(public.export_scholar_data() -> 'review_invitations' -> 0 ? 'inviter', false, 'but not who sent them');
select tests.clear_authentication();
select is((select count(*)::int from public.audit_log where tbl = 'review_invitations'), 0, 'they stay out of the change log');
select tests.authenticate_as(:'editor');
select public.invite_to_review(:'paper', :'rev', :'reviewer', now() + interval '10 days');
select tests.clear_authentication();
delete from public.emails;
select public.forget_scholar(:'reviewer');
select is((select count(*)::int from public.review_invitations where scholar = :'reviewer' and (note <> '' or status = 'invited')), 0, 'erasing an account clears what they wrote and cancels what is open');
select is(pg_temp.told('ReviewInvitationCancelled'), '{}'::uuid[], 'without writing to them');

select * from finish();
rollback;
