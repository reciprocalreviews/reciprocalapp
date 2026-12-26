-- Drafts of papers for venues that review here (#291): only the person writing one can read,
-- save or delete it, and a save from a stale copy is refused. Also the venue's own questions.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select plan(45);

select tests.clear_authentication();
select tests.create_scholar('sd_steward@test.local', true) as steward \gset
select tests.create_scholar('sd_admin@test.local') as admin \gset
select tests.create_scholar('sd_editor@test.local') as editor \gset
select tests.create_scholar('sd_author@test.local') as author \gset
select tests.create_scholar('sd_coauthor@test.local') as coauthor \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as elsewhere \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_volunteer(:'editor', :'top');
select tests.create_submission_type(:'ven') as stype \gset
select tests.create_submission_type(:'elsewhere') as other_type \gset
select tests.create_submission(:'ven', :'stype', array[:'author', :'coauthor']::uuid[]) as mine \gset
select tests.create_submission(:'ven', :'stype', array[:'coauthor']::uuid[]) as theirs \gset
update public.venues
set hosting_enabled = true, manuscript_id_pattern = '{number}', hosts_reviews = true, slug = 'draft-tests'
where id = :'ven';

-- ---- Starting one ---------------------------------------------------------------
select tests.authenticate_as_anon();
select throws_ok(
	format('select public.create_submission_draft(%L)', :'ven'), '42501', null,
	'a visitor cannot start a draft'
);
select tests.authenticate_as(:'author');
select throws_ok(
	format('select public.create_submission_draft(%L)', :'elsewhere'), 'RR047', null,
	'a venue that reviews elsewhere takes no drafts'
);
select lives_ok(
	format('select public.create_submission_draft(%L)', :'ven'),
	'a scholar starts a draft where papers are reviewed here'
);
select id as draft from public.submission_drafts \gset
select throws_ok(
	format('insert into public.submission_drafts (venue, creator) values (%L, %L)', :'ven', :'coauthor'),
	'42501', null,
	'nobody inserts one directly, for themselves or anyone else'
);

-- ---- Saving ---------------------------------------------------------------------
select results_eq(
	format($$ select revision from public.save_submission_draft(%L, 1, 'Secret title', 'An abstract', 'E', 'N', '{"q": "a"}', %L, %L) $$, :'draft', :'stype', :'mine'),
	$$ values (2) $$,
	'saving moves to the next revision'
);
select results_eq(
	$$ select title, abstract, expertise, note, answers ->> 'q' from public.submission_drafts $$,
	$$ values ('Secret title', 'An abstract', 'E', 'N', 'a') $$,
	'and keeps what was written'
);
select throws_ok(
	format($$ select public.save_submission_draft(%L, 1, 'From another tab', '', '', '', '{}') $$, :'draft'),
	'RR050', null,
	'a save from an earlier revision is refused'
);
select is((select title from public.submission_drafts), 'Secret title', 'and overwrites nothing');
select throws_ok(
	format($$ select public.save_submission_draft(%L, 2, '', '', '', '', '{}', %L) $$, :'draft', :'other_type'),
	'P0001', null,
	'another venue''s submission type is refused'
);
select throws_ok(
	format($$ select public.save_submission_draft(%L, 2, '', '', '', '', '{}', %L, %L) $$, :'draft', :'stype', :'theirs'),
	'P0001', null,
	'so is revising a paper somebody else wrote'
);
select throws_ok(
	format($$ select public.save_submission_draft(%L, 2, '', '', '', '', '[]') $$, :'draft'),
	'23514', null,
	'answers are keyed by question'
);
select throws_ok(
	format($$ select public.save_submission_draft(%L, 2, '', %L, '', '', '{}') $$, :'draft', repeat('a', 10001)),
	'23514', null,
	'an abstract is as long as a submission''s may be'
);
select throws_ok(
	$$ update public.submission_drafts set title = 'x' $$, '42501', null,
	'nobody updates one directly, which would skip the revision'
);

-- ---- Nobody else ----------------------------------------------------------------
select tests.authenticate_as(:'admin');
select is_empty('select 1 from public.submission_drafts', 'the venue''s admin cannot read a draft');
select throws_ok(
	format($$ select public.save_submission_draft(%L, 2, 'x', '', '', '', '{}') $$, :'draft'),
	'RR049', null,
	'nor save over it'
);
select tests.authenticate_as(:'editor');
select is_empty('select 1 from public.submission_drafts', 'the venue''s editor cannot');
select tests.authenticate_as(:'steward');
select is_empty('select 1 from public.submission_drafts', 'a steward cannot');
select is(
	public.export_scholar_data(:'author') ->> 'submission_drafts', null,
	'nor through the export they can run for someone else'
);
select ok(
	public.export_scholar_data(:'author') ? 'submission_drafts',
	'though the export says drafts were left out'
);
select tests.authenticate_as(:'coauthor');
select is_empty('select 1 from public.submission_drafts', 'an author of the paper it revises cannot');
select lives_ok(
	format('delete from public.submission_drafts where id = %L', :'draft'),
	'their delete runs'
);
select throws_ok(
	format('select public.export_scholar_data(%L)', :'author'), 'RR006', null,
	'nor can they export the author''s data'
);
select tests.authenticate_as_anon();
select throws_ok('select 1 from public.submission_drafts', '42501', null, 'a visitor cannot ask');
select tests.clear_authentication();
select is(
	(select count(*)::int from public.submission_drafts where id = :'draft'), 1,
	'and the draft is still there'
);
select is(
	has_table_privilege('service_role', 'public.submission_drafts', 'select'), false,
	'no background job can read drafts'
);
select is_empty(
	$$ select 1 from public.audit_log where tbl = 'submission_drafts' $$,
	'nothing about a draft reaches the permanent change log'
);
select is_empty(
	$$ select 1 from pg_publication_tables where tablename = 'submission_drafts' $$,
	'or the live change feed'
);

-- ---- When the venue changes -----------------------------------------------------
update public.venues set hosts_reviews = false where id = :'ven';
select tests.authenticate_as(:'author');
select lives_ok(
	format($$ select public.save_submission_draft(%L, 2, 'Kept', '', '', '', '{}') $$, :'draft'),
	'a draft can still be saved after its venue stops reviewing here'
);
select tests.clear_authentication();
update public.venues set hosts_reviews = true, inactive = 'Closed' where id = :'ven';
select tests.authenticate_as(:'author');
select throws_ok(
	format('select public.create_submission_draft(%L)', :'ven'), 'RR028', null,
	'an inactive venue takes no new drafts'
);
select tests.clear_authentication();
update public.venues set inactive = null where id = :'ven';

-- ---- Export, deletion and erasure -------------------------------------------------
select tests.authenticate_as(:'author');
select is(
	public.export_scholar_data() -> 'submission_drafts' -> 0 ->> 'title', 'Kept',
	'the writer''s export has their drafts'
);
select public.create_submission_draft(:'ven') as second \gset
select lives_ok(
	format('delete from public.submission_drafts where id = %L', :'second'), 'the writer deletes one'
);
select is((select count(*)::int from public.submission_drafts), 1, 'and only that one');
select tests.clear_authentication();
insert into public.submission_drafts (venue, creator)
select :'ven', :'author' from generate_series(1, 19);
select tests.authenticate_as(:'author');
select throws_ok(
	format('select public.create_submission_draft(%L)', :'ven'), 'RR048', null,
	'there is a limit on how many'
);
select lives_ok('select public.erase_scholar()', 'the writer erases their account');
select tests.clear_authentication();
select is(
	(select count(*)::int from public.submission_drafts where creator = :'author'), 0,
	'which deletes every draft'
);

-- ---- A venue's questions ----------------------------------------------------------
select tests.authenticate_as(:'admin');
select lives_ok(
	format($$ insert into public.submission_questions (venueid, kind, prompt, rank) values (%L, 'statement', 'We had ethics approval.', 0) $$, :'ven'),
	'an admin adds a statement'
);
select lives_ok(
	format($$ insert into public.submission_questions (venueid, kind, prompt, options, required, audience, rank) values (%L, 'choice', 'Track?', array['A', 'B'], false, 'assigned', 1) $$, :'ven'),
	'and a choice'
);
select throws_ok(
	format($$ insert into public.submission_questions (venueid, kind, prompt, options, rank) values (%L, 'choice', 'Track?', array['A'], 2) $$, :'ven'),
	'23514', null, 'a choice needs two answers'
);
select throws_ok(
	format($$ insert into public.submission_questions (venueid, kind, prompt, options, rank) values (%L, 'text', 'Why?', array['A', 'B'], 2) $$, :'ven'),
	'23514', null, 'a written answer has none to choose from'
);
select throws_ok(
	$$ update public.submission_questions set required = false where kind = 'statement' $$,
	'23514', null, 'a statement is always required'
);
select throws_ok(
	$$ update public.submission_questions set kind = 'text' $$,
	'42501', null, 'a question''s kind is fixed'
);
select tests.authenticate_as(:'coauthor');
select is(
	(select count(*)::int from public.submission_questions where venueid = :'ven'), 2,
	'any scholar reads the questions'
);
select throws_ok(
	format($$ insert into public.submission_questions (venueid, kind, prompt, rank) values (%L, 'text', 'Mine', 5) $$, :'ven'),
	'42501', null, 'only admins add one'
);
update public.submission_questions set prompt = 'Changed' where venueid = :'ven';
delete from public.submission_questions where venueid = :'ven';
select results_eq(
	format('select prompt from public.submission_questions where venueid = %L order by rank', :'ven'),
	$$ values ('We had ethics approval.'), ('Track?') $$,
	'or change or delete one'
);
select tests.authenticate_as_anon();
select throws_ok('select 1 from public.submission_questions', '42501', null, 'visitors are not shown them');

select * from finish();
rollback;
