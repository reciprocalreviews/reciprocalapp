-- Submitting a draft to a venue that reviews here (#291): who may, what they pay, the ID the
-- paper gets, who reads its authors and answers, and review waiting for unpaid charges.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select plan(59);

select tests.clear_authentication();
select tests.create_scholar('st_steward@test.local', true) as steward \gset
select tests.create_scholar('st_admin@test.local') as admin \gset
select tests.create_scholar('st_admin2@test.local') as admin2 \gset
select tests.create_scholar('st_editor@test.local') as editor \gset
select tests.create_scholar('st_author@test.local') as author \gset
select tests.create_scholar('st_coauthor@test.local') as coauthor \gset
select tests.create_scholar('st_reviewer@test.local') as reviewer \gset
select tests.create_scholar('st_volunteer@test.local') as volunteer \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'admin2']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as rev \gset
update public.roles set takes_offers = true, anonymous_authors = true where id = :'rev';
select tests.create_volunteer(:'editor', :'top');
select tests.create_volunteer(:'reviewer', :'rev');
select tests.create_volunteer(:'volunteer', :'rev');
select tests.create_submission_type(:'ven', 5) as stype \gset
update public.venues
set hosting_enabled = true, manuscript_id_pattern = 'ST-{year}-{number}', hosts_reviews = true, slug = 'submit-tests'
where id = :'ven';
insert into public.tokens (currency, scholar) select :'cur', :'author' from generate_series(1, 20);
insert into public.submission_questions (venueid, kind, prompt, options, required, audience, rank) values
	(:'ven', 'choice', 'Ethics?', array['Yes', 'No'], true, 'editors', 0),
	(:'ven', 'text', 'Materials?', '{}', false, 'assigned', 1);
select id as q_ethics from public.submission_questions where venueid = :'ven' and rank = 0 \gset
select id as q_materials from public.submission_questions where venueid = :'ven' and rank = 1 \gset

-- A finished draft: the author pays 3 and a co-author 2, with a third who has no account.
create function pg_temp.people (_a uuid, _b uuid, _pa int, _pb int) returns jsonb language sql as $$
	select jsonb_build_array(
		jsonb_build_object('scholar', _a, 'name', '', 'email', '', 'affiliation', '', 'payment', _pa),
		jsonb_build_object('scholar', null, 'name', 'Outside Person', 'email', 'Outside@Else.example', 'affiliation', 'Elsewhere', 'payment', 0),
		jsonb_build_object('scholar', _b, 'name', '', 'email', '', 'affiliation', '', 'payment', _pb)
	)
$$;
create function pg_temp.draft (_ven uuid, _who uuid, _type uuid, _people jsonb, _answers jsonb, _previous uuid default null) returns uuid language sql as $$
	insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people, answers, previous)
	values (_ven, _who, _type, 'A method', 'What it does.', _people, _answers, _previous) returning id
$$;
grant execute on function pg_temp.people (uuid, uuid, int, int) to authenticated;
select jsonb_build_object(:'q_ethics', 'Yes', :'q_materials', 'https://example.org/data') as answers \gset

-- ---- What is refused --------------------------------------------------------------
select pg_temp.draft(:'ven', :'author', :'stype', pg_temp.people(:'author', :'coauthor', 3, 2), :'answers') as good \gset
select tests.authenticate_as_anon();
select throws_ok(format('select public.submit_draft(%L, 1)', :'good'), '42501', null, 'a visitor cannot submit');
select tests.authenticate_as(:'coauthor');
select throws_ok(format('select public.submit_draft(%L, 1)', :'good'), 'RR049', null, 'nor can a listed co-author');
select tests.authenticate_as(:'admin');
select throws_ok(format('select public.submit_draft(%L, 1)', :'good'), 'RR049', null, 'nor the venue''s admin');
select tests.authenticate_as(:'author');
select throws_ok(format('select public.submit_draft(%L, 9)', :'good'), 'RR050', null, 'a stale copy is refused');

select tests.clear_authentication();
update public.submission_drafts set abstract = '  ' where id = :'good';
select tests.authenticate_as(:'author');
select throws_ok(format('select public.submit_draft(%L, 1)', :'good'), 'RR051', null, 'an abstract is needed');
select tests.clear_authentication();
update public.submission_drafts set abstract = 'What it does.', answers = '{}' where id = :'good';
select tests.authenticate_as(:'author');
select throws_ok(format('select public.submit_draft(%L, 1)', :'good'), 'RR051', null, 'so are the required answers');
select tests.clear_authentication();
update public.submission_drafts set answers = jsonb_build_object(:'q_ethics', 'Maybe') where id = :'good';
select tests.authenticate_as(:'author');
select throws_ok(format('select public.submit_draft(%L, 1)', :'good'), 'RR051', null, 'and a choice must be one of its options');
select tests.clear_authentication();
update public.submission_drafts set answers = :'answers', people = pg_temp.people(:'author', :'coauthor', 3, 1) where id = :'good';
select tests.authenticate_as(:'author');
select throws_ok(format('select public.submit_draft(%L, 1)', :'good'), 'RR007', null, 'payments must add up to the cost');
select tests.clear_authentication();
update public.submission_drafts set people = pg_temp.people(:'author', :'coauthor', 6, -1) where id = :'good';
select tests.authenticate_as(:'author');
select throws_ok(format('select public.submit_draft(%L, 1)', :'good'), 'RR007', null, 'and none may be negative');
select tests.clear_authentication();
update public.submission_drafts set people = pg_temp.people(:'author', :'author', 3, 2) where id = :'good';
select tests.authenticate_as(:'author');
select throws_ok(format('select public.submit_draft(%L, 1)', :'good'), 'RR008', null, 'nobody is listed twice');
select tests.clear_authentication();
update public.submission_drafts set people = pg_temp.people(:'reviewer', :'coauthor', 3, 2) where id = :'good';
select tests.authenticate_as(:'author');
select throws_ok(format('select public.submit_draft(%L, 1)', :'good'), 'RR009', null, 'only an author can submit a paper');
select tests.clear_authentication();
update public.submission_drafts set people = jsonb_set(pg_temp.people(:'author', :'coauthor', 3, 0), '{1,payment}', '2') where id = :'good';
select tests.authenticate_as(:'author');
select throws_ok(format('select public.submit_draft(%L, 1)', :'good'), 'RR007', null, 'someone without an account cannot be charged');
select tests.clear_authentication();
update public.submission_drafts set people = jsonb_set(pg_temp.people(:'author', :'coauthor', 3, 2), '{1,email}', '"nowhere"') where id = :'good';
select tests.authenticate_as(:'author');
select throws_ok(format('select public.submit_draft(%L, 1)', :'good'), 'RR051', null, 'and needs a usable email address');
select tests.clear_authentication();
update public.submission_drafts set people = pg_temp.people(:'author', :'coauthor', 3, 2) where id = :'good';
update public.venues set hosts_reviews = false where id = :'ven';
select tests.authenticate_as(:'author');
select throws_ok(format('select public.submit_draft(%L, 1)', :'good'), 'RR047', null, 'a venue that stopped reviewing here takes no paper');
select tests.clear_authentication();
update public.venues set hosts_reviews = true where id = :'ven';
select tests.create_scholar('st_poor@test.local') as poor \gset
select pg_temp.draft(:'ven', :'poor', :'stype', pg_temp.people(:'poor', :'coauthor', 5, 0), :'answers') as unaffordable \gset
select tests.authenticate_as(:'poor');
select throws_ok(format('select public.submit_draft(%L, 1)', :'unaffordable'), 'RR003', null, 'the submitter must have their share');
select tests.clear_authentication();
select is((select count(*)::int from public.submissions where venue = :'ven'), 0, 'none of that made a paper');
select is((select count(*)::int from public.transactions where to_venue = :'ven'), 0, 'or charged anyone');

-- ---- Submitting -------------------------------------------------------------------
select tests.authenticate_as(:'author');
select public.submit_draft(:'good', 1) ->> 'submission_id' as paper \gset
select tests.clear_authentication();
select is(
	(select externalid from public.submissions where id = :'paper'),
	'ST-' || extract(year from now() at time zone 'utc') || '-1', 'the paper is numbered from the venue''s pattern'
);
select results_eq(
	format('select hosted, stage::text, offers_closed, abstract, submitter, authors from public.submissions where id = %L', :'paper'),
	format('values (true, ''submitted'', true, ''What it does.'', %L::uuid, array[%L, %L]::uuid[])', :'author', :'author', :'coauthor'),
	'it is hosted, closed to volunteers, and lists the authors with accounts'
);
select is((select count(*)::int from public.submission_drafts where id = :'good'), 0, 'its draft is gone');
select results_eq(
	format('select t.status::text, cardinality(t.tokens) from public.transactions t where t.submission = %L order by 2 desc', :'paper'),
	$$ values ('approved', 3), ('proposed', 2) $$,
	'the submitter has paid their share and the co-author is asked for theirs'
);
select is(
	(select count(*)::int from public.assignments where submission = :'paper' and scholar = :'editor' and approved), 1,
	'its editor is assigned though it is unpaid'
);

-- The page as it was before drafts had authors saves without naming any.
select pg_temp.draft(:'ven', :'author', :'stype', pg_temp.people(:'author', :'coauthor', 3, 2), '{}') as kept \gset
select tests.authenticate_as(:'author');
select lives_ok(
	format('select public.save_submission_draft(%L, 1, ''T'', ''A'', '''', '''', ''{}'')', :'kept'), 'a save may leave the authors out'
);
select is((select jsonb_array_length(people) from public.submission_drafts where id = :'kept'), 3, 'which keeps them');

-- ---- Who reads the authors -----------------------------------------------------------
select tests.authenticate_as(:'author');
select results_eq(
	format('select scholar, name, email from public.submission_people_for(%L)', :'paper'),
	format('values (%L::uuid, '''', null::text), (null, ''Outside Person'', ''outside@else.example''), (%L, '''', null)', :'author', :'coauthor'),
	'an author sees everyone, in order, with contact addresses'
);
select throws_ok('select 1 from public.submission_people', '42501', null, 'but only through the function');
select tests.authenticate_as(:'editor');
select is(
	(select count(email)::int from public.submission_people_for(:'paper')), 1, 'an editor sees the address too'
);
select tests.authenticate_as(:'volunteer');
select is_empty(format('select 1 from public.submission_people_for(%L)', :'paper'), 'a volunteer sees nobody');
select is_empty(format('select 1 from public.submissions where id = %L', :'paper'), 'nor the paper, until it is opened');

-- ---- Review waits for payment ----------------------------------------------------------
select tests.authenticate_as(:'admin');
select is(public.awaits_payment(:'paper'), true, 'an admin is told it is unpaid');
select throws_ok(
	format('select public.set_submission_open_to_volunteers(%L, true)', :'paper'), 'RR052', null,
	'an unpaid paper cannot be opened to volunteers'
);
select is(
	public.set_submissions_open_to_volunteers(:'ven', array[:'paper']::uuid[], true) -> 'rows' -> 0 ->> 'verdict',
	'unpaid', 'nor in bulk'
);
select throws_ok(
	format('insert into public.assignments (venue, submission, scholar, role, offer, approved) values (%L, %L, %L, %L, false, true)', :'ven', :'paper', :'reviewer', :'rev'),
	'RR052', null, 'nor a reviewer assigned'
);
select tests.clear_authentication();
select tests.create_assignment(:'ven', :'paper', :'reviewer', :'rev', false) as claim \gset
select tests.authenticate_as(:'admin');
select throws_ok(
	format('update public.assignments set approved = true where id = %L', :'claim'), 'RR052', null,
	'or approved'
);
select tests.clear_authentication();
insert into public.unmatched_assignments (venue, submission, role, name) values (:'ven', :'paper', :'rev', 'Some One');
select tests.authenticate_as(:'admin');
select is(
	public.match_assignments(:'ven', 'Some One', :'rev', :'volunteer') ->> 'skipped', '1', 'or matched to a name on it'
);
select tests.authenticate_as(:'volunteer');
select is(public.awaits_payment(:'paper'), false, 'a volunteer is told nothing about payment');
select tests.authenticate_as(:'admin');
select public.pass_check(:'paper');
select lives_ok(
	format('update public.venues set review_waits_for_payment = false where id = %L', :'ven'), 'an admin can let review go ahead'
);
select throws_ok(
	format('update public.assignments set approved = true where id = %L', :'claim'), 'RR075', null, 'and then a reviewer is invited'
);
select tests.clear_authentication();
update public.assignments set approved = true where id = :'claim';
select tests.authenticate_as(:'reviewer');
select is_empty('select 1 from public.submission_answers', 'who reads no answers before saying they have no conflict');
select public.confirm_assignment(:'paper', false);
select tests.authenticate_as(:'admin');
select lives_ok(
	format('select public.set_submission_open_to_volunteers(%L, true)', :'paper'), 'and the paper opened'
);
select tests.clear_authentication();
update public.venues set review_waits_for_payment = true where id = :'ven';

-- ---- Who reads the answers --------------------------------------------------------------
select tests.authenticate_as(:'coauthor');
select is((select count(*)::int from public.submission_answers), 2, 'every author reads every answer');
select tests.authenticate_as(:'admin');
select is((select count(*)::int from public.submission_answers), 2, 'so does an admin');
select tests.authenticate_as(:'editor');
select is((select count(*)::int from public.submission_answers), 2, 'and an editor');
select tests.authenticate_as(:'reviewer');
select results_eq(
	'select prompt from public.submission_answers', $$ values ('Materials?') $$,
	'a reviewer reads only what everyone assigned may'
);
select is_empty(format('select 1 from public.submission_people_for(%L)', :'paper'), 'and not who wrote it');
select tests.authenticate_as(:'volunteer');
select is_empty('select 1 from public.submission_answers', 'a volunteer reads none');
select tests.authenticate_as(:'steward');
select is_empty('select 1 from public.submission_answers', 'nor does a steward');
select tests.clear_authentication();
insert into public.conflicts (submissionid, scholarid, reason) values (:'paper', :'admin2', 'Friend');
select tests.authenticate_as(:'admin2');
select is_empty('select 1 from public.submission_answers', 'nor an admin with a conflict');
select is(
	(select count(email)::int from public.submission_people_for(:'paper')), 0, 'who is given no addresses either'
);
select tests.clear_authentication();
update public.submission_questions set prompt = 'Changed?', audience = 'assigned' where id = :'q_ethics';
select results_eq(
	format('select prompt, audience::text from public.submission_answers where submission = %L and question = %L', :'paper', :'q_ethics'),
	$$ values ('Ethics?', 'editors') $$, 'an answer keeps the wording and audience it was given under'
);

-- ---- Numbering --------------------------------------------------------------------------
select pg_temp.draft(:'ven', :'author', :'stype', pg_temp.people(:'author', :'coauthor', 5, 0), :'answers', :'paper') as second \gset
select tests.authenticate_as(:'author');
select public.submit_draft(:'second', 1) ->> 'externalid' as rev1 \gset
select ok(:'rev1' like 'ST-%-1.R1', 'a revision is numbered from the paper it revises');
select tests.clear_authentication();
select id as revision1 from public.submissions where externalid = :'rev1' \gset
select pg_temp.draft(:'ven', :'author', :'stype', pg_temp.people(:'author', :'coauthor', 5, 0), :'answers', :'revision1') as third \gset
select tests.authenticate_as(:'author');
select ok(public.submit_draft(:'third', 1) ->> 'externalid' like 'ST-%-1.R2', 'and so is a revision of a revision');
select tests.clear_authentication();
insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions)
values (:'ven', 'ST-' || extract(year from now() at time zone 'utc') || '-2', :'stype', array[:'coauthor']::uuid[], array[0], array['00000000-0000-0000-0000-000000000000']::uuid[]);
select pg_temp.draft(:'ven', :'author', :'stype', pg_temp.people(:'author', :'coauthor', 5, 0), :'answers') as fourth \gset
select tests.authenticate_as(:'author');
select ok(public.submit_draft(:'fourth', 1) ->> 'externalid' like 'ST-%-3', 'an ID already in use is skipped');
select throws_ok(
	format('update public.submissions set externalid = ''Mine'' where id = %L', :'paper'), 'RR053', null,
	'an author cannot renumber a paper reviewed here'
);
select throws_ok('select 1 from public.venue_manuscript_numbers', '42501', null, 'how many papers a venue has had is private');
select is(public.awaits_payment(:'revision1'), false, 'a paper whose authors have paid does not wait');

-- ---- Erasure and the change log -----------------------------------------------------------
select tests.clear_authentication();
select is_empty(
	$$ select 1 from public.audit_log where tbl in ('submission_people', 'submission_answers') $$,
	'authors'' contact details and answers stay out of the permanent change log'
);
select tests.create_scholar('outside@else.example') as outsider \gset
select public.forget_scholar(:'outsider');
select is(
	(select jsonb_array_length(people) from public.submission_drafts where id = :'kept'), 2, 'erasing someone takes them out of others'' drafts'
);
select is(
	(select count(*)::int from public.submission_people where email = 'outside@else.example' or name = 'Outside Person'), 0,
	'and off the papers where they were listed by address'
);

select * from finish();
rollback;
