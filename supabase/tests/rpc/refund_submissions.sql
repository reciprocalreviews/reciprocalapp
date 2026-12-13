-- public.refund_submissions: take submissions out of RR and return what their authors paid.
--
-- Under test:
--   WHO      the venue's admins and top-role holders; not an outsider, not anon.
--   SKIPS    rows at another venue (missing), the caller's own (recused), anything someone
--            has been paid for work on (paid), and a reserve that cannot cover the refunds
--            (short), which changes nothing.
--   REFUND   each approved charge goes back to its author as a transaction of its own, each
--            proposed charge is declined, every author charged is emailed, and the
--            submission and its conflicts are deleted.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(16);

alter table public.emails disable trigger send_on_email_insert;

-- ---- Fixtures (owner context) -------------------------------------------------
select tests.clear_authentication();

select tests.create_scholar('rf_minter@test.local') as minter \gset
select tests.create_scholar('rf_admin@test.local') as admin \gset
select tests.create_scholar('rf_chief@test.local') as chief \gset
select tests.create_scholar('rf_outsider@test.local') as outsider \gset
select tests.create_scholar('rf_payer@test.local') as payer \gset
select tests.create_scholar('rf_coauthor@test.local') as coauthor \gset
select tests.create_scholar('rf_reviewer@test.local') as reviewer \gset

select tests.create_currency(array[:'minter']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as edrole \gset
select tests.create_role(:'ven', 1) as revrole \gset
select tests.create_volunteer(:'chief', :'edrole', 'accepted') as v_chief \gset
select tests.create_submission_type(:'ven', 5) as stype \gset

insert into public.tokens (currency, scholar) select :'cur', :'payer' from generate_series(1, 10);

-- The payer pays 3 and their co-author's 2 awaits approval; and a second they pay 3 for alone.
select tests.authenticate_as(:'payer');
select public.create_submission(:'ven', 'RF-1', null, null, :'stype',
	array[:'payer', :'coauthor']::uuid[], array[3, 2], 'Refunded paper', 'x', null, 'Payment for RF-1');
select public.create_submission(:'ven', 'RF-2', null, null, :'stype',
	array[:'payer']::uuid[], array[5], 'Short paper', 'x', null, 'Payment for RF-2');
select tests.clear_authentication();
select id as refunded from public.submissions where venue = :'ven' and externalid = 'RF-1' \gset
select id as short from public.submissions where venue = :'ven' and externalid = 'RF-2' \gset
insert into public.conflicts (scholarid, submissionid, reason) values (:'outsider', :'refunded', 'test');

-- A paper someone has been paid for work on, and one the chief wrote.
select tests.create_submission(:'ven', :'stype', array[:'coauthor']::uuid[]) as paid \gset
select tests.create_assignment(:'ven', :'paid', :'reviewer', :'revrole') as apaid \gset
update public.assignments set completed = true where id = :'apaid';
select tests.create_submission(:'ven', :'stype', array[:'chief']::uuid[]) as mine \gset

-- ---- Who may not ---------------------------------------------------------------
select tests.authenticate_as(:'outsider');
select throws_ok(
	format('select public.refund_submissions(%L, array[%L]::uuid[], ''Refund'')', :'ven', :'refunded'),
	'42501', null,
	'someone who neither administers nor edits the venue cannot refund'
);
select tests.authenticate_as_anon();
select throws_ok(
	format('select public.refund_submissions(%L, array[%L]::uuid[], ''Refund'')', :'ven', :'refunded'),
	'42501', null,
	'an anonymous caller cannot call it'
);

-- ---- A reserve too small to return the payments changes nothing ----------------
select tests.clear_authentication();
-- Park the reserve with the minter for a moment.
update public.tokens set venue = null, scholar = :'minter' where venue = :'ven';
select tests.authenticate_as(:'chief');
select is(
	(select r->>'verdict' from jsonb_array_elements(
		(public.refund_submissions(:'ven', array[:'short']::uuid[], 'Refund'))->'rows') r),
	'short',
	'with the reserve empty, the refund is skipped as short'
);
select tests.clear_authentication();
select ok(exists (select 1 from public.submissions where id = :'short'), 'and the submission stays');
update public.tokens set scholar = null, venue = :'ven' where scholar = :'minter';

-- ---- Refund and remove ---------------------------------------------------------
select tests.authenticate_as(:'chief');
select is(
	(select jsonb_object_agg(r->>'submission', r->>'verdict')
		from jsonb_array_elements((public.refund_submissions(:'ven',
			array[:'refunded', :'paid', :'mine', gen_random_uuid()::text]::uuid[], 'Refund for {title} ({id})'))->'rows') r
		where r->>'verdict' <> 'missing'),
	jsonb_build_object(:'refunded', 'refunded', :'paid', 'paid', :'mine', 'recused'),
	'a charged paper is refunded; one with paid work and the caller''s own are skipped'
);
select tests.clear_authentication();

select ok(not exists (select 1 from public.submissions where id = :'refunded'), 'the refunded paper is gone');
select ok(not exists (select 1 from public.conflicts where submissionid = :'refunded'), 'its conflicts went with it');
select ok(exists (select 1 from public.submissions where id = :'paid'), 'the paper with paid work stays');
select is(
	(select count(*)::integer from public.tokens where scholar = :'payer'),
	5,
	'the payer has their 3 back (10, less 3 and 5 paid, plus 3 returned)'
);
select ok(
	exists (select 1 from public.transactions
		where from_venue = :'ven' and to_scholar = :'payer' and amount = 3 and status = 'approved'
			and purpose = 'Refund for Refunded paper (RF-1)'),
	'the return is its own approved transaction, from the reserve to the payer'
);
select is(
	(select status::text from public.transactions
		where from_scholar = :'coauthor' and purpose = 'Payment for RF-1'),
	'declined',
	'the co-author''s charge awaiting approval is declined'
);
select ok(
	(select decliner = :'chief' from public.transactions
		where from_scholar = :'coauthor' and purpose = 'Payment for RF-1'),
	'by whoever refunded it'
);
select is(
	(select args->>2 from public.emails where event = 'SubmissionRefunded' and scholar = :'payer'),
	'3',
	'the payer is told how much came back'
);
select is(
	(select args->>2 from public.emails where event = 'SubmissionRefunded' and scholar = :'coauthor'),
	'0',
	'the co-author is told too, with nothing to return'
);
select is(
	(select count(*)::integer from public.emails where event = 'SubmissionRefunded'),
	2,
	'one email per author charged, and none for the papers skipped'
);
select is(
	(select count(*)::integer from public.tokens where venue = :'ven'),
	5,
	'the reserve keeps only the other paper''s payment'
);

select * from finish();
rollback;
