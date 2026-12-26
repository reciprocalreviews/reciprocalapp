-- A payment for work on a submission is hidden from a minter or venue admin who is
-- recused on that submission -- who wrote it, or declared a conflict with it.
--
-- A payment names its recipient. A currency's minters read every transaction in it, and a
-- venue's admins every transaction the venue gives, so without this an author who mints
-- or administers could read who was paid for reviewing their submission.
--
-- What stays visible to them: the charge the authors paid, a refund to an author, and
-- every transaction on submissions they have no stake in. The reviewer always sees their
-- own payment, and a minter or admin with no stake sees everything.
--
-- public.transactions.submission decides this, so a client must not be able to write it.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(17);

-- ---- Fixtures (owner context) -------------------------------------------------
select tests.clear_authentication();
select tests.create_scholar('tr_minter_author@test.local') as minter_author \gset
select tests.create_scholar('tr_minter_clean@test.local') as minter_clean \gset
select tests.create_scholar('tr_admin_author@test.local') as admin_author \gset
select tests.create_scholar('tr_admin_conflict@test.local') as admin_conflict \gset
select tests.create_scholar('tr_admin_clean@test.local') as admin_clean \gset
select tests.create_scholar('tr_coauthor@test.local') as coauthor \gset
select tests.create_scholar('tr_reviewer@test.local') as reviewer \gset

select tests.create_currency(array[:'minter_author', :'minter_clean']::uuid[]) as cur \gset
select tests.create_venue(
	:'cur', array[:'admin_author', :'admin_conflict', :'admin_clean']::uuid[]
) as ven \gset
select tests.create_submission_type(:'ven') as stype \gset
select tests.create_submission(
	:'ven', :'stype', array[:'minter_author', :'admin_author', :'coauthor']::uuid[]
) as sub \gset
-- A second submission none of them wrote.
select tests.create_submission(:'ven', :'stype', array[:'coauthor']::uuid[]) as other \gset

insert into public.conflicts (submissionid, scholarid) values (:'sub', :'admin_conflict');

-- The reviewer's payment for the submission, the co-author's charge, a refund to the
-- co-author, and the same reviewer's payment for the other submission.
insert into public.transactions (creator, from_venue, to_scholar, tokens, currency, purpose, status, submission)
values (:'admin_clean', :'ven', :'reviewer', array[gen_random_uuid()], :'cur', 'Review', 'approved', :'sub')
returning id as payment \gset
insert into public.transactions (creator, from_scholar, to_venue, tokens, currency, purpose, status, submission)
values (:'coauthor', :'coauthor', :'ven', array[gen_random_uuid()], :'cur', 'Charge', 'approved', :'sub')
returning id as charge \gset
insert into public.transactions (creator, from_venue, to_scholar, tokens, currency, purpose, status, submission)
values (:'admin_clean', :'ven', :'coauthor', array[gen_random_uuid()], :'cur', 'Refund', 'approved', :'sub')
returning id as refund \gset
insert into public.transactions (creator, from_venue, to_scholar, tokens, currency, purpose, status, submission)
values (:'admin_clean', :'ven', :'reviewer', array[gen_random_uuid()], :'cur', 'Review', 'approved', :'other')
returning id as other_payment \gset

-- ---- The payment --------------------------------------------------------------
select tests.authenticate_as(:'minter_author');
select is_empty(
	format('select 1 from public.transactions where id = %L', :'payment'),
	'a minter who wrote the submission cannot see who was paid for reviewing it'
);
select tests.authenticate_as(:'admin_author');
select is_empty(
	format('select 1 from public.transactions where id = %L', :'payment'),
	'an admin who wrote the submission cannot see who was paid for reviewing it'
);
select tests.authenticate_as(:'admin_conflict');
select is_empty(
	format('select 1 from public.transactions where id = %L', :'payment'),
	'a conflicted admin cannot see who was paid for reviewing it'
);

select tests.authenticate_as(:'minter_clean');
select isnt_empty(
	format('select 1 from public.transactions where id = %L', :'payment'),
	'a minter with no stake sees the payment'
);
select tests.authenticate_as(:'admin_clean');
select isnt_empty(
	format('select 1 from public.transactions where id = %L', :'payment'),
	'an admin with no stake sees the payment'
);
select tests.authenticate_as(:'reviewer');
select isnt_empty(
	format('select 1 from public.transactions where id = %L', :'payment'),
	'the reviewer sees their own payment'
);

-- ---- What a recused minter or admin still sees --------------------------------
select tests.authenticate_as(:'minter_author');
select isnt_empty(
	format('select 1 from public.transactions where id = %L', :'charge'),
	'a minter who wrote the submission still sees a co-author''s charge'
);
select isnt_empty(
	format('select 1 from public.transactions where id = %L', :'refund'),
	'a minter who wrote the submission still sees a refund to a co-author'
);
select isnt_empty(
	format('select 1 from public.transactions where id = %L', :'other_payment'),
	'a minter who wrote one submission still sees payments on another'
);
select tests.authenticate_as(:'admin_author');
select isnt_empty(
	format('select 1 from public.transactions where id = %L', :'charge'),
	'an admin who wrote the submission still sees a co-author''s charge'
);
select isnt_empty(
	format('select 1 from public.transactions where id = %L', :'refund'),
	'an admin who wrote the submission still sees a refund to a co-author'
);
select isnt_empty(
	format('select 1 from public.transactions where id = %L', :'other_payment'),
	'an admin who wrote one submission still sees payments on another'
);

-- ---- A deleted submission leaves its transactions standing --------------------
select tests.clear_authentication();
select tests.create_submission(:'ven', :'stype', array[:'coauthor']::uuid[]) as gone \gset
insert into public.transactions (creator, from_venue, to_scholar, tokens, currency, purpose, status, submission)
values (:'admin_clean', :'ven', :'reviewer', array[gen_random_uuid()], :'cur', 'Review', 'approved', :'gone')
returning id as gone_payment \gset
delete from public.submissions where id = :'gone';
select is(
	(select count(*)::int from public.transactions where id = :'gone_payment' and submission is null),
	1,
	'deleting a submission unlinks its transactions and keeps them'
);

-- ---- A client cannot write the column -----------------------------------------
select tests.authenticate_as(:'reviewer');
select throws_ok(
	format(
		'insert into public.transactions (creator, from_scholar, to_scholar, tokens, currency, purpose, status, submission) values (%L, %L, %L, array[%L]::uuid[], %L, %L, %L, %L)',
		:'reviewer', :'reviewer', :'coauthor', '00000000-0000-0000-0000-000000000000',
		:'cur', 'Gift', 'proposed', :'sub'
	),
	'42501', null,
	'a client cannot name a submission on a transaction it proposes'
);
select tests.authenticate_as(:'minter_clean');
select throws_ok(
	format('update public.transactions set submission = null where id = %L', :'payment'),
	'42501', null,
	'a minter cannot unlink a payment from its submission'
);
select tests.authenticate_as_anon();
select is_empty(
	format('select 1 from public.transactions where id = %L', :'payment'),
	'anonymous visitors still see no transactions'
);
select throws_ok(
	format('select public.transaction_hidden(%L, %L)', :'sub', :'reviewer'),
	'42501', null,
	'anonymous visitors cannot ask whether a payment is hidden'
);

select * from finish();
rollback;
