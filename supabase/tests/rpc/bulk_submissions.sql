-- RPC tests for the submissions list's bulk actions: public.close_submissions,
-- public.set_submissions_open_to_volunteers and public.delete_submissions.
--
-- What is under test:
--   WHO      the venue's admins and top-role holders, seated on the submission or not;
--            not a reviewer, not an outsider, not anon.
--   SKIPS    rows at another venue (missing), the caller's own or conflicted (recused),
--            already done, editor seats with no compensation (unpriced, paying only).
--   CLOSE    one reserve check for the batch: short, it proposes one mint and closes
--            nothing. Paying editors removes outstanding non-editor seats and pays the
--            editor; paying no one removes every approved seat. Unapproved offers stay.
--   DELETE   refuses anything charged or paid; otherwise removes the row and its conflicts.
--
-- The send_on_email_insert trigger is disabled for this rolled-back test.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan (25);

alter table public.emails disable trigger send_on_email_insert;

-- ---- Fixtures (owner context) -------------------------------------------------
select tests.clear_authentication();

select tests.create_scholar('bs_minter@test.local')   as minter   \gset
select tests.create_scholar('bs_admin@test.local')    as admin    \gset
select tests.create_scholar('bs_chief@test.local')    as chief    \gset
select tests.create_scholar('bs_editor@test.local')   as editor   \gset
select tests.create_scholar('bs_reviewer@test.local') as reviewer \gset
select tests.create_scholar('bs_offerer@test.local')   as volunteer   \gset
select tests.create_scholar('bs_author@test.local')   as author   \gset
select tests.create_scholar('bs_outsider@test.local') as outsider \gset

select tests.create_currency(array[:'minter']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as other \gset

select tests.create_role(:'ven', 0) as edrole \gset
select tests.create_role(:'ven', 1, null, true) as revrole \gset
select tests.create_submission_type(:'ven') as stype \gset
select tests.create_submission_type(:'ven') as unpricedtype \gset
select tests.create_submission_type(:'other') as othertype \gset

-- The chief holds the top role but is seated on nothing; the reviewer volunteers below it.
select tests.create_volunteer(:'chief', :'edrole');
select tests.create_volunteer(:'editor', :'edrole');
select tests.create_volunteer(:'reviewer', :'revrole');

-- Editors are paid 2, reviewers 10. Nothing is configured for unpricedtype.
insert into public.compensation (submission_type, role, amount)
values (:'stype', :'edrole', 2), (:'stype', :'revrole', 10);

-- seated: an editor, an outstanding reviewer, and an unapproved offer.
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as seated \gset
select tests.create_assignment(:'ven', :'seated', :'editor', :'edrole') as seated_ed \gset
select tests.create_assignment(:'ven', :'seated', :'reviewer', :'revrole') as seated_rev \gset
select tests.create_assignment(:'ven', :'seated', :'volunteer', :'revrole', false, true) as seated_offer \gset
-- bare: nobody seated, as a backlog paper arrives.
insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions, imported)
values (:'ven', 'BARE', :'stype', '{}', '{}', '{}', true) returning id as bare \gset
-- mine: the chief wrote it.
select tests.create_submission(:'ven', :'stype', array[:'chief']::uuid[]) as mine \gset
-- unpriced: an editor seat nobody configured pay for.
insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions, imported)
values (:'ven', 'UNPRICED', :'unpricedtype', '{}', '{}', '{}', true) returning id as unpriced \gset
select tests.create_assignment(:'ven', :'unpriced', :'editor', :'edrole') \gset
-- elsewhere: another venue's paper.
insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions, imported)
values (:'other', 'ELSEWHERE', :'othertype', '{}', '{}', '{}', true) returning id as elsewhere \gset

-- 1 token in reserve: short of the 2 the seated editor is owed.
insert into public.tokens (currency, venue) values (:'cur', :'ven');

-- ---- Who may not ---------------------------------------------------------------
select tests.authenticate_as_anon();
select throws_ok(
	format('select public.close_submissions(%L, array[%L]::uuid[], true, '''', '''')', :'ven', :'bare'),
	'42501',
	null,
	'anon cannot close submissions'
);

select tests.authenticate_as(:'outsider');
select throws_ok(
	format('select public.close_submissions(%L, array[%L]::uuid[], true, '''', '''')', :'ven', :'bare'),
	'Only venue admins and editors can act on submissions in bulk',
	'a scholar with no role at the venue cannot'
);

select tests.authenticate_as(:'reviewer');
select throws_ok(
	format('select public.delete_submissions(%L, array[%L]::uuid[])', :'ven', :'bare'),
	'Only venue admins and editors can act on submissions in bulk',
	'a reviewer cannot'
);
select throws_ok(
	format('select public.set_submissions_open_to_volunteers(%L, array[%L]::uuid[], false)', :'ven', :'bare'),
	'Only venue admins and editors can act on submissions in bulk',
	'a reviewer cannot close it to volunteers in bulk'
);

-- ---- A short reserve closes nothing --------------------------------------------
select tests.authenticate_as(:'chief');
select public.close_submissions(
	:'ven',
	array[:'seated', :'bare', :'mine', :'unpriced', :'elsewhere']::uuid[],
	true, 'pay {role}', 'mint {amount} for {count} ({shortfall} short)'
) as short \gset

select is((:'short'::jsonb)->>'status', 'insufficient', 'a batch the reserve cannot cover reports insufficient');
select tests.clear_authentication();
select is(
	(select purpose from public.transactions where to_venue = :'ven' and status = 'proposed'),
	'mint 2 for 2 (1 short)',
	'one mint is proposed for the whole batch: the seated editor''s 2, across the two closable papers'
);
select is(
	(select count(*)::int from public.submissions where venue = :'ven' and status = 'done'),
	0,
	'nothing was closed'
);

-- ---- Paying editors -------------------------------------------------------------
insert into public.tokens (currency, venue) values (:'cur', :'ven');

select tests.authenticate_as(:'chief');
select public.close_submissions(
	:'ven',
	array[:'seated', :'bare', :'mine', :'unpriced', :'elsewhere', :'seated']::uuid[],
	true, 'pay {role}', 'mint'
) as paid \gset
select tests.clear_authentication();

select is((:'paid'::jsonb)->>'status', 'completed', 'a covered batch completes');
select is(
	(select jsonb_object_agg(r->>'submission', r->>'verdict') from jsonb_array_elements((:'paid'::jsonb)->'rows') r),
	jsonb_build_object(
		:'seated', 'closed', :'bare', 'closed', :'mine', 'recused',
		:'unpriced', 'unpriced', :'elsewhere', 'missing'
	),
	'each distinct id gets one verdict'
);
select is(
	(select array_agg(id order by id) from public.submissions where venue = :'ven' and status = 'done'),
	(select array_agg(x order by x) from unnest(array[:'seated', :'bare']::uuid[]) x),
	'the seated paper and the paper nobody was seated on are done'
);
select ok(
	not exists (select 1 from public.assignments where id = :'seated_rev'),
	'the outstanding reviewer seat was removed'
);
select ok(
	(select completed from public.assignments where id = :'seated_ed'),
	'the seated editor was paid'
);
select is(
	(select count(*)::int from public.transactions where to_scholar = :'editor' and status = 'approved' and cardinality(tokens) = 2),
	1,
	'the editor''s payout is one approved transaction of 2'
);
select ok(
	exists (select 1 from public.assignments where id = :'seated_offer' and not approved),
	'the unapproved offer is left alone'
);
select is(
	(select r->'removed'->0->>'scholar_id' from jsonb_array_elements((:'paid'::jsonb)->'rows') r where r->>'submission' = :'seated'),
	:'reviewer',
	'the removed reviewer comes back, so they can be told'
);

-- ---- Already done ----------------------------------------------------------------
select tests.authenticate_as(:'chief');
select is(
	(public.close_submissions(:'ven', array[:'bare']::uuid[], true, '', ''))->'rows'->0->>'verdict',
	'done',
	'a done paper is skipped'
);

-- ---- Paying no one ----------------------------------------------------------------
select tests.clear_authentication();
insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions, imported)
values (:'ven', 'UNPAID', :'stype', '{}', '{}', '{}', true) returning id as unpaid \gset
select tests.create_assignment(:'ven', :'unpaid', :'editor', :'edrole') as unpaid_ed \gset
select tests.create_assignment(:'ven', :'unpaid', :'reviewer', :'revrole') as unpaid_rev \gset
select count(*)::int as txns_before from public.transactions \gset

select tests.authenticate_as(:'admin');
select is(
	(public.close_submissions(:'ven', array[:'unpaid', :'unpriced']::uuid[], false, '', ''))->>'status',
	'completed',
	'an admin closes paying no one'
);
select tests.clear_authentication();
select is(
	(select count(*)::int from public.submissions where id in (:'unpaid', :'unpriced') and status = 'done'),
	2,
	'both are done, including the one with an unpriced editor seat'
);
select ok(
	not exists (select 1 from public.assignments where id in (:'unpaid_ed', :'unpaid_rev')),
	'every approved seat was removed, the editor''s too'
);
select is((select count(*)::int from public.transactions), :'txns_before'::int, 'nobody was paid');

-- ---- Volunteering --------------------------------------------------------------------
insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions, imported)
values (:'ven', 'OPEN1', :'stype', '{}', '{}', '{}', true) returning id as open1 \gset
select tests.authenticate_as(:'chief');
select is(
	(select jsonb_object_agg(r->>'submission', r->>'verdict')
		from jsonb_array_elements((public.set_submissions_open_to_volunteers(:'ven', array[:'open1', :'bare']::uuid[], false))->'rows') r),
	jsonb_build_object(:'open1', 'updated', :'bare', 'done'),
	'volunteering closes on a paper under review; a done one is skipped'
);
select tests.clear_authentication();
select ok((select offers_closed from public.submissions where id = :'open1'), 'it is closed to volunteers');

-- ---- Delete -----------------------------------------------------------------------
insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions, imported)
values (:'ven', 'STRAY', :'stype', '{}', '{}', '{}', true) returning id as stray \gset
insert into public.conflicts (scholarid, submissionid, reason) values (:'outsider', :'stray', 'test');
insert into public.transactions (creator, from_scholar, to_venue, tokens, currency, purpose, status)
values (:'author', :'author', :'ven', array['00000000-0000-0000-0000-000000000000']::uuid[], :'cur', 'charge', 'proposed')
returning id as charge \gset
insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions)
values (:'ven', 'CHARGED', :'stype', array[:'author']::uuid[], array[1], array[:'charge']::uuid[])
returning id as charged \gset

select tests.authenticate_as(:'chief');
select is(
	(select jsonb_object_agg(r->>'submission', r->>'verdict')
		from jsonb_array_elements((public.delete_submissions(:'ven', array[:'stray', :'charged', :'seated']::uuid[]))->'rows') r),
	jsonb_build_object(:'stray', 'deleted', :'charged', 'charged', :'seated', 'paid'),
	'only the paper nothing was charged or paid on is deleted'
);
select tests.clear_authentication();
select ok(not exists (select 1 from public.submissions where id = :'stray'), 'it is gone');
select ok(not exists (select 1 from public.conflicts where submissionid = :'stray'), 'its conflicts went with it');

select * from finish ();

rollback;
