-- The forms a venue asks its reviewers to fill in (#296): only its admins write them, a scale says
-- what every rank means, and a question stays with its own role and its own venue's types.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select plan(27);

select tests.clear_authentication();
select tests.create_scholar('rf_steward@test.local', true) as steward \gset
select tests.create_scholar('rf_admin@test.local') as admin \gset
select tests.create_scholar('rf_other@test.local') as other \gset
select tests.create_scholar('rf_reviewer@test.local') as reviewer \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_venue(:'cur', array[:'other']::uuid[]) as elsewhere \gset
select tests.create_role(:'ven', 1) as role \gset
select tests.create_role(:'elsewhere', 1) as their_role \gset
select tests.create_volunteer(:'reviewer', :'role');
select tests.create_submission_type(:'ven') as paper \gset
select tests.create_submission_type(:'ven') as revision \gset
select tests.create_submission_type(:'elsewhere') as their_type \gset

-- ---- Who writes a form ----------------------------------------------------------
select tests.authenticate_as(:'admin');
select lives_ok(
	format($$ insert into public.review_questions (venueid, roleid, kind, prompt, word_limit, rank) values (%L, %L, 'text', 'Strengths?', 300, 0) $$, :'ven', :'role'),
	'an admin adds a question to a role''s form'
);
select is(
	(select audience::text from public.review_questions where roleid = :'role'), 'editors',
	'only editors see an answer unless the venue says otherwise'
);
select throws_ok(
	format($$ insert into public.review_questions (venueid, roleid, kind, prompt, rank) values (%L, %L, 'text', 'Theirs', 5) $$, :'elsewhere', :'their_role'),
	'42501', null, 'but not to another venue''s'
);
select throws_ok(
	format($$ insert into public.review_questions (venueid, roleid, kind, prompt, rank) values (%L, %L, 'text', 'Theirs', 5) $$, :'ven', :'their_role'),
	'23503', null, 'nor to another venue''s role, by naming their own venue'
);
select throws_ok(
	$$ update public.review_questions set kind = 'choice' $$, '42501', null,
	'a question''s kind never changes'
);
select throws_ok(
	format('update public.review_questions set roleid = %L', :'their_role'), '42501', null,
	'nor does its role'
);

-- ---- What a question can be -------------------------------------------------------
select lives_ok(
	format($$ insert into public.review_questions (venueid, roleid, kind, prompt, options, required, rank) values (%L, %L, 'scale', 'Methods?', array['Unsound', 'Questionable', 'Sound'], false, 1) $$, :'ven', :'role'),
	'a scale has a label for each rank'
);
select is(
	(select options from public.review_questions where kind = 'scale' and roleid = :'role'),
	array['Unsound', 'Questionable', 'Sound'], 'and keeps them in order'
);
select throws_ok(
	format($$ insert into public.review_questions (venueid, roleid, kind, prompt, options, rank) values (%L, %L, 'scale', 'Q', array['Unsound', ' '], 9) $$, :'ven', :'role'),
	'23514', null, 'no rank goes without a label'
);
select throws_ok(
	format($$ insert into public.review_questions (venueid, roleid, kind, prompt, options, rank) values (%L, %L, 'scale', 'Q', array['Unsound', null], 9) $$, :'ven', :'role'),
	'23514', null, 'even a null one'
);
select throws_ok(
	format($$ insert into public.review_questions (venueid, roleid, kind, prompt, options, rank) values (%L, %L, 'scale', 'Q', array['Sound', 'sound '], 9) $$, :'ven', :'role'),
	'23514', null, 'and no two share one'
);
select throws_ok(
	format($$ insert into public.review_questions (venueid, roleid, kind, prompt, options, rank) values (%L, %L, 'scale', 'Q', string_to_array('1,2,3,4,5,6,7,8,9,10,11', ','), 9) $$, :'ven', :'role'),
	'23514', null, 'a scale has at most ten ranks'
);
select lives_ok(
	format($$ insert into public.review_questions (venueid, roleid, kind, prompt, options, rank) values (%L, %L, 'choice', 'Track?', string_to_array('1,2,3,4,5,6,7,8,9,10,11', ','), 2) $$, :'ven', :'role'),
	'a choice can have more'
);
select throws_ok(
	format($$ insert into public.review_questions (venueid, roleid, kind, prompt, options, rank) values (%L, %L, 'text', 'Q', array['Yes', 'No'], 9) $$, :'ven', :'role'),
	'23514', null, 'a written answer has nothing to choose from'
);
select throws_ok(
	format($$ insert into public.review_questions (venueid, roleid, kind, prompt, options, word_limit, rank) values (%L, %L, 'choice', 'Q', array['Yes', 'No'], 10, 9) $$, :'ven', :'role'),
	'23514', null, 'and only writing has a word limit'
);

-- ---- Submission types --------------------------------------------------------------
select throws_ok(
	format('update public.review_questions set submission_types = array[%L]::uuid[] where kind = ''choice''', :'their_type'),
	'RR087', null, 'a question can''t be about another venue''s type'
);
select lives_ok(
	format('update public.review_questions set submission_types = array[%L, %L]::uuid[] where kind = ''scale''', :'paper', :'revision'),
	'it can be about some of its own venue''s'
);
select lives_ok(
	format('update public.review_questions set submission_types = array[%L]::uuid[] where kind = ''choice''', :'revision'),
	'or just one'
);
select lives_ok(
	format('delete from public.submission_types where id = %L', :'revision'),
	'a type that questions are about can be deleted'
);
select is(
	(select submission_types from public.review_questions where kind = 'scale' and roleid = :'role'),
	array[:'paper']::uuid[], 'questions about other types too are kept for those'
);
select is_empty(
	format($$ select 1 from public.review_questions where kind = 'choice' and roleid = %L $$, :'role'),
	'and one only about it goes, rather than being asked about everything'
);

-- ---- Everyone else -----------------------------------------------------------------
select tests.authenticate_as(:'reviewer');
select is(
	(select count(*)::int from public.review_questions where roleid = :'role'), 2,
	'a reviewer reads the form'
);
select throws_ok(
	format($$ insert into public.review_questions (venueid, roleid, kind, prompt, rank) values (%L, %L, 'text', 'Mine', 5) $$, :'ven', :'role'),
	'42501', null, 'but can''t add to it'
);
update public.review_questions set prompt = 'Changed' where roleid = :'role';
delete from public.review_questions where roleid = :'role';
select results_eq(
	format('select prompt from public.review_questions where roleid = %L order by rank', :'role'),
	$$ values ('Strengths?'), ('Methods?') $$, 'change it, or delete from it'
);
select tests.authenticate_as_anon();
select throws_ok('select 1 from public.review_questions', '42501', null, 'visitors are not shown forms');

select tests.authenticate_as(:'admin');
select lives_ok(format('delete from public.roles where id = %L', :'role'), 'a role with a form can be deleted');
select is_empty(
	format('select 1 from public.review_questions where venueid = %L', :'ven'), 'and its form goes with it'
);

select * from finish();
rollback;
