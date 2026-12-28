-- Authors withdrawing a paper reviewed here (#291): who can, what happens to the tokens when
-- nobody had started, when somebody had, and when the reserve is short, and that it happens once.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select plan(49);

select tests.clear_authentication();
alter table public.emails disable trigger send_on_email_insert;
select tests.create_scholar('wd_steward@test.local', true) as steward \gset
select tests.create_scholar('wd_admin@test.local') as admin \gset
select tests.create_scholar('wd_admin2@test.local') as admin2 \gset
select tests.create_scholar('wd_editor@test.local') as editor \gset
select tests.create_scholar('wd_author@test.local') as author \gset
select tests.create_scholar('wd_coauthor@test.local') as coauthor \gset
select tests.create_scholar('wd_late@test.local') as late \gset
select tests.create_scholar('wd_reviewer@test.local') as reviewer \gset
select tests.create_scholar('wd_reviewer2@test.local') as reviewer2 \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'admin2']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as rev \gset
update public.roles set approver = :'top', takes_offers = true where id = :'rev';
select tests.create_volunteer(:'editor', :'top');
select tests.create_volunteer(:'reviewer', :'rev');
select tests.create_volunteer(:'reviewer2', :'rev');
select tests.create_submission_type(:'ven', 6) as stype \gset
insert into public.compensation (submission_type, role, amount, rationale) values (:'stype', :'top', 1, ''), (:'stype', :'rev', 1, '')
on conflict do nothing;
update public.venues
set hosting_enabled = true, manuscript_id_pattern = 'WD-{year}-{number}', hosts_reviews = true,
	review_waits_for_payment = false
where id = :'ven';
insert into public.tokens (currency, scholar) select :'cur', :'author' from generate_series(1, 20);
insert into public.tokens (currency, scholar) select :'cur', :'coauthor' from generate_series(1, 20);

-- The author pays 3, a co-author has paid 2, and a third has 1 still to approve.
create function pg_temp.paper (_title text, _ven uuid, _type uuid, _a uuid, _b uuid, _c uuid) returns uuid language plpgsql as $$
declare
	_draft uuid;
	_paper uuid;
begin
	insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people)
	values (_ven, _a, _type, _title, 'Abstract.', jsonb_build_array(
		jsonb_build_object('scholar', _a, 'payment', 3),
		jsonb_build_object('scholar', _b, 'payment', 2),
		jsonb_build_object('scholar', _c, 'payment', 1),
		jsonb_build_object('name', 'Elsewhere', 'email', 'wd@else.example')
	)) returning id into _draft;
	perform tests.authenticate_as(_a);
	_paper := public.submit_draft(_draft, 1) ->> 'submission_id';
	perform tests.authenticate_as(_b);
	perform public.approve_transaction(s.transactions[2]) from public.my_submissions() s where s.id = _paper;
	perform tests.clear_authentication();
	return _paper;
end;
$$;
create function pg_temp.held (_scholar uuid) returns int language sql as $$
	select count(*)::int from public.tokens where scholar = _scholar
$$;
create function pg_temp.told (_event text) returns uuid[] language sql as $$
	select coalesce(array_agg(scholar order by scholar), '{}') from public.emails where event = _event
$$;
create function pg_temp.refunds (_paper uuid) returns text language sql as $$
	select coalesce(string_agg(status || ':' || amount, ',' order by amount), '') from public.transactions
	where submission = _paper and from_venue is not null
$$;

select pg_temp.paper('Untouched', :'ven', :'stype', :'author', :'coauthor', :'late') as fresh \gset
select is((select count(*)::int from public.assignments where submission = :'fresh'), 1, 'its editor was assigned on submission');

-- ---- Who may -----------------------------------------------------------------------
select tests.authenticate_as_anon();
select throws_ok(format('select public.withdraw_submission(%L)', :'fresh'), '42501', null, 'not signed out');
select tests.authenticate_as(:'admin');
select throws_ok(format('select public.withdraw_submission(%L)', :'fresh'), '42501', null, 'not an admin');
select tests.authenticate_as(:'editor');
select throws_ok(format('select public.withdraw_submission(%L)', :'fresh'), '42501', null, 'not its editor');
select tests.authenticate_as(:'author');
select throws_ok(
	format('update public.submissions set stage = ''withdrawn'' where id = %L', :'fresh'), '42501', null,
	'and nobody by writing the stage'
);

-- ---- Nobody had started -------------------------------------------------------------
select tests.clear_authentication();
update public.submissions set stage = 'checked' where id = :'fresh';
select tests.create_assignment(:'ven', :'fresh', :'reviewer', :'rev') as offered \gset
update public.assignments set approved = false, offer = true where id = :'offered';
insert into public.author_change_requests (submission, proposer, reason, previous, people)
values (:'fresh', :'author', 'x', '[]', '[]');
delete from public.emails;
select pg_temp.held(:'author') as author_before \gset
select pg_temp.held(:'coauthor') as coauthor_before \gset
select tests.authenticate_as(:'coauthor');
select is(public.withdraw_submission(:'fresh'), 'returned', 'any author can, and what was paid comes back');
select throws_ok(format('select public.withdraw_submission(%L)', :'fresh'), 'RR058', null, 'but only once');
select tests.clear_authentication();
select is(pg_temp.held(:'author'), :author_before + 3, 'the submitter gets back what they paid');
select is(pg_temp.held(:'coauthor'), :coauthor_before + 2, 'and so does the co-author');
select is(pg_temp.refunds(:'fresh'), 'approved:2,approved:3', 'as transactions tied to the paper');
select is(
	(select status::text from public.transactions where submission = :'fresh' and from_scholar = :'late'),
	'declined', 'a charge nobody paid is declined'
);
select results_eq(
	format('select stage::text, status::text, offers_closed, completed_at is not null from public.submissions where id = %L', :'fresh'),
	$$values ('withdrawn', 'done', true, true)$$, 'the paper is kept, withdrawn and done'
);
select is(
	(select count(*)::int from public.assignments where submission = :'fresh' and approved), 0,
	'its editor is released'
);
select is(
	(select count(*)::int from public.transactions where submission = :'fresh' and to_scholar = :'editor'), 0, 'unpaid'
);
select is((select status::text from public.author_change_requests where submission = :'fresh'), 'cancelled', 'an open request to change its authors is cancelled');
select is(pg_temp.told('WithdrawalClosed'), array[:'editor']::uuid[], 'the editor is told');
select is((select count(*)::int from public.emails where event = 'SubmissionWithdrawn'), 3, 'and every other author, with an account or not');
select is(
	(select args ->> 5 from public.emails where event = 'SubmissionWithdrawn' and scholar = :'author'), '3',
	'each with what they got back'
);
select is((select args ->> 5 from public.emails where event = 'SubmissionWithdrawn' and scholar = :'late'), '', 'which is nothing for one who had not paid');
select is((select count(*)::int from public.emails where event = 'SubmissionWithdrawn' and sender is not null), 0, 'attributed to nobody');
select is((select count(*)::int from public.emails where event in ('WithdrawnAssignment', 'WithdrawalToClose', 'RefundNeedsApproval')), 0, 'and nobody else');
select tests.authenticate_as(:'admin');
select is(
	public.refund_submissions(:'ven', array[:'fresh']::uuid[], 'Again') -> 'rows' -> 0 ->> 'verdict', 'withdrawn',
	'an admin cannot refund it a second time'
);
select is(
	public.set_submissions_open_to_volunteers(:'ven', array[:'fresh']::uuid[], true) -> 'rows' -> 0 ->> 'verdict', 'done',
	'or open it to volunteers'
);
select tests.clear_authentication();
select is(pg_temp.held(:'author'), :author_before + 3, 'so nothing more moves');
select tests.authenticate_as(:'author');
select throws_ok(format('select public.propose_thanks(%L, ''Thanks'')', :'fresh'), 'RR056', null, 'it cannot be given thanks');
select throws_ok(
	format('insert into public.thanks (submission, venue, author, message) values (%L, %L, %L, ''Thanks'')', :'fresh', :'ven', :'author'),
	'42501', null, 'directly either'
);

-- ---- Somebody had started -------------------------------------------------------------
select tests.clear_authentication();
select pg_temp.paper('Under review', :'ven', :'stype', :'author', :'coauthor', :'late') as begun \gset
update public.submissions set stage = 'checked' where id = :'begun';
select tests.create_assignment(:'ven', :'begun', :'reviewer', :'rev') as seat \gset
select tests.create_assignment(:'ven', :'begun', :'reviewer2', :'rev') as waiting \gset
update public.assignments set approved = false, offer = true where id = :'waiting';
delete from public.emails;
select pg_temp.held(:'author') as author_before \gset
select tests.authenticate_as(:'author');
select is(public.withdraw_submission(:'begun'), 'kept', 'once anyone is assigned, the venue keeps the tokens');
select tests.clear_authentication();
select is(pg_temp.held(:'author'), :author_before, 'so nothing moves');
select is(pg_temp.refunds(:'begun'), '', 'and no refund is waiting');
select is(
	(select status::text from public.transactions where submission = :'begun' and from_scholar = :'late'),
	'declined', 'a charge nobody paid is still declined'
);
select results_eq(
	format('select stage::text, status::text, offers_closed from public.submissions where id = %L', :'begun'),
	$$values ('withdrawn', 'reviewing', true)$$, 'it stays open for its editor to close out'
);
select is(pg_temp.told('WithdrawalToClose'), array[:'editor']::uuid[], 'who is told to');
select is(pg_temp.told('WithdrawnAssignment'), array[:'reviewer']::uuid[], 'and so is the reviewer, but not someone who only offered');
select is(
	(select count(*)::int from public.emails where event = 'WithdrawnAssignment' and args::text like '%wd_%'), 0,
	'without saying which author withdrew it'
);
select is((select args ->> 7 from public.emails where event = 'SubmissionWithdrawn' and scholar = :'coauthor'), '2', 'an author is told what the venue kept');
select tests.authenticate_as(:'editor');
select throws_ok(
	format('update public.assignments set approved = true where id = %L', :'waiting'), 'RR056', null, 'nobody new can be assigned'
);
select throws_ok(
	format('select public.set_submission_open_to_volunteers(%L, true)', :'begun'), 'RR056', null, 'and it cannot be opened to volunteers'
);
select tests.authenticate_as(:'admin');
select is(
	public.set_submissions_open_to_volunteers(:'ven', array[:'begun']::uuid[], true) -> 'rows' -> 0 ->> 'verdict', 'withdrawn',
	'one at a time or in bulk'
);
select is(
	public.refund_submissions(:'ven', array[:'begun']::uuid[], 'Again') -> 'rows' -> 0 ->> 'verdict', 'withdrawn',
	'an admin cannot refund it either'
);
select tests.authenticate_as(:'editor');
select is(
	public.close_submission(:'begun', array[:'seat']::uuid[], '{}', 'Pay', 'Mint') ->> 'status', 'completed',
	'its editor pays the reviewer and closes it'
);
select tests.clear_authentication();
select is(
	(select count(*)::int from public.transactions where submission = :'begun' and to_scholar in (:'reviewer', :'editor') and status = 'approved'),
	2, 'and both are paid'
);

-- ---- A reserve that is short -----------------------------------------------------------
select pg_temp.paper('Short', :'ven', :'stype', :'author', :'coauthor', :'late') as short \gset
delete from public.emails;
update public.tokens set venue = null, scholar = :'steward' where venue = :'ven';
select pg_temp.held(:'author') as author_before \gset
select tests.authenticate_as(:'author');
select is(public.withdraw_submission(:'short'), 'waiting', 'a short reserve does not stop a withdrawal');
select tests.clear_authentication();
select is(pg_temp.held(:'author'), :author_before, 'nobody is refunded in part');
select is(pg_temp.refunds(:'short'), 'proposed:2,proposed:3', 'each refund waits instead');
select is((select status::text from public.submissions where id = :'short'), 'done', 'the paper is done all the same');
select is(
	pg_temp.told('RefundNeedsApproval'), (select array_agg(x order by x) from unnest(array[:'admin', :'admin2']::uuid[]) x),
	'and the admins are asked to approve them'
);
select id as owed from public.transactions where submission = :'short' and to_scholar = :'author' \gset
select tests.authenticate_as(:'admin');
select throws_ok(format('select public.approve_transaction(%L)', :'owed'), 'RR003', null, 'not before the reserve can cover it');
select tests.clear_authentication();
insert into public.tokens (currency, venue) select :'cur', :'ven' from generate_series(1, 5);
select tests.authenticate_as(:'admin');
select lives_ok(format('select public.approve_transaction(%L)', :'owed'), 'then an admin who mints nothing can');
select tests.clear_authentication();
select is(pg_temp.held(:'author'), :author_before + 3, 'and the author has their tokens back, once');

select * from finish();
rollback;
