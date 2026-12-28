-- Co-authors linking their account to a paper, or saying they did not write it (#291): what a
-- link does and doesn't do, who may send one, and an editor or reviewer who proves to be an author.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select plan(55);

select tests.clear_authentication();
do $$
begin
	if not exists (select 1 from vault.secrets where name = 'site_url') then
		perform vault.create_secret('http://localhost:5173', 'site_url');
	end if;
end $$;
select tests.create_scholar('ai_steward@test.local', true) as steward \gset
select tests.create_scholar('ai_admin@test.local') as admin \gset
select tests.create_scholar('ai_admin2@test.local') as admin2 \gset
select tests.create_scholar('ai_editor@test.local') as editor \gset
select tests.create_scholar('ai_author@test.local') as author \gset
select tests.create_scholar('ai_coauthor@test.local') as coauthor \gset
select tests.create_scholar('ai_reviewer@test.local') as reviewer \gset
select tests.create_scholar('ai_outsider@test.local') as outsider \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'admin2']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as rev \gset
update public.roles set anonymous_authors = true where id = :'rev';
select tests.create_volunteer(:'editor', :'top');
select tests.create_volunteer(:'reviewer', :'rev');
select tests.create_submission_type(:'ven', 0) as stype \gset
update public.venues
set hosting_enabled = true, manuscript_id_pattern = 'AI-{year}-{number}', hosts_reviews = true, slug = 'invite-tests'
where id = :'ven';

create function pg_temp.token (_email text) returns text language sql as $$
	select regexp_replace(args ->> 0, '^.*/authorship/', '') from public.emails
	where event = 'AuthorInvited' and email = _email limit 1
$$;
create function pg_temp.entry (_paper uuid, _pos int) returns uuid language sql as $$
	select id from public.submission_people where submission = _paper and position = _pos
$$;
create function pg_temp.told (_event text) returns uuid[] language sql as $$
	select coalesce(array_agg(scholar order by scholar), '{}') from public.emails where event = _event
$$;

insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people)
select :'ven', :'author', :'stype', 'A method', 'Secret abstract.', jsonb_build_array(
	jsonb_build_object('scholar', :'author', 'payment', 0),
	jsonb_build_object('name', 'One', 'email', 'one@else.example', 'affiliation', 'Elsewhere'),
	jsonb_build_object('name', 'Two', 'email', 'two@else.example'),
	jsonb_build_object('name', 'Three', 'email', 'three@else.example'),
	jsonb_build_object('name', 'Four', 'email', 'four@else.example'),
	jsonb_build_object('scholar', :'coauthor', 'payment', 0)
)
returning id as draft \gset
select tests.authenticate_as(:'author');
select public.submit_draft(:'draft', 1) ->> 'submission_id' as paper \gset
select tests.clear_authentication();

-- ---- The invitation ---------------------------------------------------------------
select is((select count(*)::int from public.emails where event = 'AuthorInvited' and venue = :'ven'), 4, 'submitting invites everyone without an account, and nobody else');
select is((select count(*)::int from public.emails where event = 'AuthorInvited' and (scholar is not null or sender is not null)), 0, 'attributed to nobody, so nobody can read the link back');
select is((select count(*)::int from public.emails where event = 'AuthorInvited' and args::text like '%Secret abstract%'), 0, 'and never says what the abstract is');
select pg_temp.token('one@else.example') as one \gset
select pg_temp.token('two@else.example') as two \gset
select pg_temp.token('three@else.example') as three \gset
select pg_temp.token('four@else.example') as four \gset
select is((select count(*)::int from public.author_invitations where token_hash = :'one'), 0, 'the secret itself is not kept');
select tests.authenticate_as(:'author');
select throws_ok('select * from public.author_invitations', '42501', null, 'nobody reads invitations directly');
select throws_ok(
	$$select public.queue_email('AuthorInvited', array['https://evil.example', 'a', 'b', 'c'], array[]::uuid[])$$,
	null, null, 'and no client can send one with a link of its own'
);

-- ---- Opening the link ---------------------------------------------------------------
select tests.authenticate_as_anon();
select is(public.authorship_invitation(:'one') ->> 'state', 'open', 'a visitor can open the link');
select is(public.authorship_invitation(:'one') ->> 'title', 'A method', 'and see which paper it is');
select ok(not public.authorship_invitation(:'one')::text like '%Secret abstract%', 'but not its abstract');
select is(public.authorship_invitation('nonsense'), '{"state": "invalid"}'::jsonb, 'a made-up link says nothing');
select throws_ok(format('select public.accept_authorship(%L)', :'one'), '42501', null, 'linking needs an account');
select tests.clear_authentication();
select is((select cardinality(authors) from public.submissions where id = :'paper'), 2, 'opening a link changes nothing');

-- ---- Linking -------------------------------------------------------------------------
select tests.authenticate_as(:'coauthor');
select is(public.accept_authorship(:'one') ->> 'state', 'already', 'an author cannot be listed twice');
select tests.authenticate_as(:'outsider');
select is((select count(*)::int from public.submission_people_for(:'paper')), 0, 'before linking they cannot see the authors');
select is(public.accept_authorship('nonsense'), '{"state": "invalid"}'::jsonb, 'a made-up link links nobody');
select is(
	public.accept_authorship(:'one'),
	jsonb_build_object('state', 'linked', 'submission', :'paper', 'venue', 'invite-tests'), 'a co-author links their account'
);
select is(public.accept_authorship(:'one') ->> 'state', 'linked', 'and may click twice');
select is((select count(*)::int from public.submission_people_for(:'paper')), 6, 'and now sees the paper''s authors');
select tests.clear_authentication();
select results_eq(
	format('select authors, payments, cardinality(transactions) from public.submissions where id = %L', :'paper'),
	format('values (array[%L, %L, %L]::uuid[], array[0, 0, 0], 3)', :'author', :'coauthor', :'outsider'),
	'they join the authors, with nothing to pay'
);
select results_eq(
	format('select scholar, name, email, affiliation from public.submission_people where id = %L', pg_temp.entry(:'paper', 2)),
	format('values (%L::uuid, '''', null::text, '''')', :'outsider'), 'in the place they were listed, without the typed details'
);
select is(pg_temp.told('AuthorLinked'), array[:'author']::uuid[], 'and the submitter is told, once');
select tests.authenticate_as(:'reviewer');
select is(public.accept_authorship(:'one'), '{"state": "linked"}'::jsonb, 'a used link does nothing for anyone else, and does not say who');
select tests.authenticate_as_anon();
select is(public.authorship_invitation(:'one'), '{"state": "linked"}'::jsonb, 'and no longer names the paper');
select is(public.decline_authorship(:'one') ->> 'state', 'linked', 'nor can it be declined');

-- ---- Declining ------------------------------------------------------------------------
select is(public.decline_authorship('nonsense') ->> 'state', 'invalid', 'a made-up link declines nothing');
select is(public.decline_authorship(:'two') ->> 'state', 'declined', 'someone without an account can say they did not write it');
select is(public.decline_authorship(:'two') ->> 'state', 'declined', 'twice');
select tests.clear_authentication();
select is(pg_temp.told('AuthorDisowned'), array[:'editor']::uuid[], 'which its editor is told, once');
select is((select count(*)::int from public.emails where event = 'AuthorDisowned' and sender is not null), 0, 'without the sender learning who that is');
select tests.authenticate_as(:'outsider');
select is(public.accept_authorship(:'two') ->> 'state', 'declined', 'after that the link cannot be used');
select is(
	(select array_agg(position order by position) from public.submission_people_for(:'paper') where disowned), array[3], 'the paper''s authors see it'
);

-- ---- Sending another ---------------------------------------------------------------------
select tests.authenticate_as(:'author');
select results_eq(
	format('select invited_at is not null, invitation_expired from public.submission_people_for(%L) where position = 4', :'paper'),
	'values (true, false)', 'authors see that someone was invited'
);
select id as third from public.submission_people_for(:'paper') where position = 4 \gset
select id as second from public.submission_people_for(:'paper') where position = 3 \gset
select id as first from public.submission_people_for(:'paper') where position = 2 \gset
select throws_ok(format('select public.invite_author(%L)', :'third'), 'RR054', null, 'not twice in a minute');
select throws_ok(format('select public.invite_author(%L)', :'second'), 'RR055', null, 'not someone who said they did not write it');
select throws_ok(format('select public.invite_author(%L)', :'first'), 'RR055', null, 'nor someone already linked');
select tests.clear_authentication();
update public.author_invitations set created_at = now() - interval '31 days', expires_at = now() - interval '1 day' where person = :'third';
select tests.authenticate_as(:'reviewer');
select throws_ok(format('select public.invite_author(%L)', :'third'), '42501', null, 'nobody but an author can');
select is(public.accept_authorship(:'three') ->> 'state', 'expired', 'an expired link links nobody');
select tests.authenticate_as_anon();
select is(public.decline_authorship(:'three') ->> 'state', 'expired', 'or declines anything');
select tests.authenticate_as(:'author');
select lives_ok(format('select public.invite_author(%L)', :'third'), 'an author sends another');
select tests.clear_authentication();
select is((select count(*)::int from public.author_invitations where person = :'third' and expires_at > now() + interval '29 days'), 1, 'which lasts 30 days');

-- ---- Someone handling their own paper -------------------------------------------------------
update public.submissions set stage = 'checked' where id = :'paper';
insert into public.assignments (venue, submission, scholar, role, offer, approved) values (:'ven', :'paper', :'reviewer', :'rev', false, true);
select regexp_replace(e.args ->> 0, '^.*/authorship/', '') as again
from public.emails e join public.author_invitations i on i.email_id = e.id
where i.person = :'third' and i.expires_at > now() \gset
select tests.authenticate_as(:'reviewer');
select is(public.can_read_answer(:'paper', 'editors'), false, 'a reviewer');
select is(public.accept_authorship(:'again') ->> 'state', 'linked', 'can prove to be an author');
select is(public.is_recused(:'paper'), true, 'and is recused at once');
select tests.clear_authentication();
select is(pg_temp.told('AuthorIsAssigned'), array[:'editor']::uuid[], 'and the editor is told');

select tests.authenticate_as(:'editor');
select is(public.can_approve_assignment(:'paper', :'rev'), true, 'the editor handles the paper');
select is(public.accept_authorship(:'four') ->> 'state', 'linked', 'until they prove to be an author');
select is(public.can_approve_assignment(:'paper', :'rev'), false, 'after which they cannot');
select tests.clear_authentication();
select is(
	(select count(*)::int from public.assignments where submission = :'paper' and scholar = :'editor'), 0, 'and give up their seat'
);
select ok(pg_temp.told('SubmissionEditorConflicted') @> array[:'admin', :'admin2']::uuid[], 'so whoever could take it is told');
select ok(not (pg_temp.told('SubmissionEditorConflicted') @> array[:'editor']::uuid[]), 'which they are not');

-- ---- A co-author listed by their account ---------------------------------------------------------
select tests.authenticate_as(:'author');
select throws_ok(format('select public.disclaim_authorship(%L)', :'paper'), '42501', null, 'whoever submitted it cannot disclaim it');
select tests.authenticate_as(:'admin');
select throws_ok(format('select public.disclaim_authorship(%L)', :'paper'), '42501', null, 'nor someone not listed');
select tests.authenticate_as(:'coauthor');
select lives_ok(format('select public.disclaim_authorship(%L)', :'paper'), 'a listed co-author can');
select is(public.is_recused(:'paper'), true, 'and stays recused until an editor settles it');

-- ---- Erasure ------------------------------------------------------------------------------------
select tests.clear_authentication();
select public.forget_scholar(:'outsider') \g /dev/null
select is(
	(select count(*)::int from public.emails where event = 'AuthorInvited' and (email = 'one@else.example' or args::text like '%' || :'one' || '%')),
	0, 'erasure reaches the invitation someone linked from'
);

select * from finish();
rollback;
