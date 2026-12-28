-- Rejecting a paper without review (#295): who can, when, how the refund is divided and the editor
-- paid, what happens when the reserve is short, and what is then refused.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select no_plan();

select tests.clear_authentication();
alter table public.emails disable trigger send_on_email_insert;
select tests.create_scholar('rj_steward@test.local', true) as steward \gset
select tests.create_scholar('rj_admin@test.local') as admin \gset
select tests.create_scholar('rj_recused@test.local') as recused \gset
select tests.create_scholar('rj_editor@test.local') as editor \gset
select tests.create_scholar('rj_author@test.local') as author \gset
select tests.create_scholar('rj_coauthor@test.local') as coauthor \gset
select tests.create_scholar('rj_late@test.local') as late \gset
select tests.create_scholar('rj_reviewer@test.local') as reviewer \gset
select tests.create_scholar('rj_outsider@test.local') as outsider \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'recused']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as rev \gset
update public.roles set approver = :'top', takes_offers = true where id = :'rev';
select tests.create_volunteer(:'editor', :'top');
select tests.create_volunteer(:'reviewer', :'rev');
select tests.create_submission_type(:'ven', 6) as stype \gset
delete from public.compensation where submission_type = :'stype';
insert into public.compensation (submission_type, role, amount, rationale) values (:'stype', :'top', 2, ''), (:'stype', :'rev', 1, '');
update public.venues
set hosting_enabled = true, manuscript_id_pattern = 'RJ-{year}-{number}', hosts_reviews = true, review_waits_for_payment = false
where id = :'ven';
delete from public.tokens where venue = :'ven';
insert into public.tokens (currency, scholar) select :'cur', :'author' from generate_series(1, 60);
insert into public.tokens (currency, scholar) select :'cur', :'coauthor' from generate_series(1, 40);
insert into public.tokens (currency, scholar) select :'cur', :'late' from generate_series(1, 20);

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
		jsonb_build_object('name', 'Elsewhere', 'email', 'rj@else.example')
	)) returning id into _draft;
	perform tests.authenticate_as(_a);
	_paper := public.submit_draft(_draft, 1) ->> 'submission_id';
	perform tests.authenticate_as(_b);
	perform public.approve_transaction(s.transactions[2]) from public.my_submissions() s where s.id = _paper;
	perform tests.clear_authentication();
	return _paper;
end;
$$;
create function pg_temp.reject (_paper uuid, _refund text) returns jsonb language sql as $$
	select public.reject_submission(_paper, 'Out of **scope**.', _refund::public.desk_reject_refund, 'Pay {role}', 'Mint {shortfall}')
$$;
create function pg_temp.held (_scholar uuid) returns int language sql as $$
	select count(*)::int from public.tokens where scholar = _scholar
$$;
create function pg_temp.moved (_paper uuid) returns text language sql as $$
	select coalesce(string_agg(status || ':' || amount, ',' order by amount, status), '') from public.transactions
	where submission = _paper and from_venue is not null
$$;
create function pg_temp.told (_event text) returns uuid[] language sql as $$
	select coalesce(array_agg(scholar order by scholar), '{}') from public.emails where event = _event
$$;
create function pg_temp.sorted (_ids uuid[]) returns uuid[] language sql as $$ select array_agg(x order by x) from unnest(_ids) x $$;

-- ---- The setting ------------------------------------------------------------------------
select is((select desk_reject_refund::text from public.venues where id = :'ven'), 'partial', 'venues start with a partial refund');
select tests.authenticate_as(:'admin');
select lives_ok(format('update public.venues set desk_reject_refund = ''full'' where id = %L', :'ven'), 'an admin can change it');
select tests.authenticate_as(:'editor');
update public.venues set desk_reject_refund = 'none' where id = :'ven';
select tests.clear_authentication();
select is((select desk_reject_refund::text from public.venues where id = :'ven'), 'full', 'an editor cannot');
update public.venues set desk_reject_refund = 'partial' where id = :'ven';

-- ---- Dividing what is kept ----------------------------------------------------------------
select pg_temp.paper('Shares', :'ven', :'stype', :'author', :'coauthor', :'late') as shares \gset
select tests.authenticate_as(:'late');
select public.approve_transaction(s.transactions[3]) from public.my_submissions() s where s.id = :'shares';
select tests.clear_authentication();
select results_eq(
	format('select k, sum(x.kept)::int from generate_series(-1, 9) k, public._kept_shares(%L, k) x group by k order by k', :'shares'),
	'select k, greatest(0, least(k, 6)) from generate_series(-1, 9) k', 'the shares always add up to what is kept, and never to more than was paid'
);
select is(
	(select count(*)::int from generate_series(-1, 9) k, public._kept_shares(:'shares', k) x where x.kept < 0 or x.kept > x.paid), 0,
	'and nobody gives up more than they paid'
);
select is(
	(select string_agg(x.kept::text, ',' order by x.paid desc) from public._kept_shares(:'shares', 2) x), '1,1,0',
	'a token left over goes to the share rounded down furthest'
);
select is(
	(select string_agg(x.kept::text, ',' order by x.paid desc) from public._kept_shares(:'shares', 3) x), '2,1,0',
	'or among equals, to whoever is listed first'
);

-- ---- Who may, and when ---------------------------------------------------------------------
select pg_temp.paper('Partial', :'ven', :'stype', :'author', :'coauthor', :'late') as paper \gset
insert into public.conflicts (scholarid, submissionid) values (:'recused', :'paper');
insert into public.author_change_requests (submission, proposer, reason, previous, people) values (:'paper', :'author', 'x', '[]', '[]');
select tests.authenticate_as_anon();
select throws_ok(format('select pg_temp.reject(%L, null)', :'paper'), '42501', null, 'not signed out');
select throws_ok(format('select * from public.rejection_quote(%L)', :'paper'), '42501', null, 'nor the sums');
select tests.authenticate_as(:'author');
select throws_ok(format('select pg_temp.reject(%L, null)', :'paper'), '42501', null, 'not an author');
select is_empty(format('select * from public.rejection_quote(%L)', :'paper'), 'who sees no sums');
select tests.authenticate_as(:'reviewer');
select throws_ok(format('select pg_temp.reject(%L, null)', :'paper'), '42501', null, 'not a volunteer');
select is_empty(format('select * from public.rejection_quote(%L)', :'paper'), 'who sees no sums');
select tests.authenticate_as(:'outsider');
select throws_ok(format('select pg_temp.reject(%L, null)', :'paper'), '42501', null, 'not anyone else');
select tests.authenticate_as(:'recused');
select throws_ok(format('select pg_temp.reject(%L, null)', :'paper'), '42501', null, 'not a recused admin');
select is_empty(format('select * from public.rejection_quote(%L)', :'paper'), 'who sees no sums');
select throws_ok(format('select * from public._kept_shares(%L, 1)', :'paper'), '42501', null, 'or the function behind them');
select tests.authenticate_as(:'editor');
select throws_ok(
	format('select public.reject_submission(%L, E'' \n'', null, '''', '''')', :'paper'), 'RR051', null, 'it needs a letter'
);
select results_eq(
	format('select scholar, is_editor, amount, kept from public.rejection_quote(%L)', :'paper'),
	format('values (%L::uuid, false, 3, 1), (%L::uuid, false, 2, 1), (%L::uuid, true, 2, null)', :'author', :'coauthor', :'editor'),
	'its editor sees who gets what beforehand'
);
select tests.clear_authentication();
update public.submissions set stage = 'checked' where id = :'paper';
select tests.create_assignment(:'ven', :'paper', :'reviewer', :'rev') as seat \gset
select tests.authenticate_as(:'editor');
select throws_ok(format('select pg_temp.reject(%L, null)', :'paper'), 'RR071', null, 'not once someone is assigned to review it');
select tests.clear_authentication();
update public.assignments set approved = false, offer = true where id = :'seat';
delete from public.compensation where submission_type = :'stype' and role = :'top';
select tests.authenticate_as(:'editor');
select throws_ok(format('select pg_temp.reject(%L, null)', :'paper'), 'RR073', null, 'not while its editor''s pay is unset');
select is((select amount from public.rejection_quote(:'paper') where is_editor), null, 'which the sums show');
select tests.clear_authentication();
insert into public.compensation (submission_type, role, amount, rationale) values (:'stype', :'top', 2, '');

-- ---- A partial refund ------------------------------------------------------------------------
delete from public.emails;
select pg_temp.held(:'author') as a0, pg_temp.held(:'coauthor') as b0, pg_temp.held(:'editor') as e0,
	(select count(*)::int from public.tokens where venue = :'ven') as v0, (select count(*)::int from public.tokens where currency = :'cur') as all0 \gset
select tests.authenticate_as(:'editor');
select results_eq(
	format('select r ->> ''status'', r ->> ''tokens'', r ->> ''total_amount'' from pg_temp.reject(%L, null) r', :'paper'),
	$$values ('completed', 'returned', '2')$$, 'its editor rejects it, with the venue''s refund'
);
select throws_ok(format('select pg_temp.reject(%L, null)', :'paper'), 'RR070', null, 'once');
select throws_ok(format('select public.return_submission(%L, ''x'')', :'paper'), 'RR070', null, 'and cannot return it afterwards');
select tests.clear_authentication();
select results_eq(
	format('select stage::text, status::text, offers_closed, completed_at is not null from public.submissions where id = %L', :'paper'),
	$$values ('rejected', 'done', true, true)$$, 'the paper is kept, rejected and done'
);
select results_eq(
	format('select pg_temp.held(%L), pg_temp.held(%L), pg_temp.held(%L)', :'author', :'coauthor', :'editor'),
	format('values (%s, %s, %s)', :a0 + 2, :b0 + 1, :e0 + 2), 'the authors get back all but the editor''s pay, which the editor gets'
);
select is((select count(*)::int from public.tokens where venue = :'ven'), :v0 - 5, 'the venue gives up exactly what it was paid');
select is((select count(*)::int from public.tokens where currency = :'cur'), :all0, 'and no token is made or lost');
select is(pg_temp.moved(:'paper'), 'approved:1,approved:2,approved:2', 'as transactions tied to the paper');
select is(
	(select status::text from public.transactions where submission = :'paper' and from_scholar = :'late'), 'declined', 'a charge nobody paid is declined'
);
select is((select completed from public.assignments where submission = :'paper' and role = :'top'), true, 'the editor''s work is complete');
select is((select status::text from public.author_change_requests where submission = :'paper'), 'cancelled', 'an open request to change its authors is cancelled');
select is(pg_temp.told('PaperRejected'), pg_temp.sorted(array[:'author', :'coauthor', :'late']::uuid[]), 'every author with an account is told');
select results_eq(
	'select args ->> 4, args ->> 5, args ->> 6 from public.emails where event = ''PaperRejected'' order by args ->> 4',
	$$values ('', '', ''), ('1', '', '1'), ('2', '', '1')$$, 'with what they got back and what the venue kept'
);
select is((select count(*)::int from public.emails where args::text ilike '%scope%' or args::text ilike '%rj_editor%' or (event = 'PaperRejected' and sender is not null)), 0, 'and not the letter or who wrote it');
select is((select count(*)::int from public.emails where event = 'PaperRejectedByOther'), 0, 'its editor is not told what they did');
select tests.authenticate_as(:'coauthor');
select results_eq(format('select kind::text, body, writer from public.paper_letters(%L)', :'paper'), $$values ('rejected', 'Out of **scope**.', null::uuid)$$, 'an author reads the letter, unsigned');
select throws_ok(format('select public.withdraw_submission(%L)', :'paper'), 'RR058', null, 'and can no longer withdraw it');
select throws_ok(format('select public.propose_thanks(%L, ''Thanks'')', :'paper'), 'RR074', null, 'or give thanks for a review');
select throws_ok(format('insert into public.thanks (submission, venue, author, message) values (%L, %L, %L, ''Thanks'')', :'paper', :'ven', :'coauthor'), '42501', null, 'directly either');
select is(public.files_status(:'paper')::text, 'closed', 'or add files');
select tests.authenticate_as(:'admin');
select is(public.refund_submissions(:'ven', array[:'paper']::uuid[], 'Again') -> 'rows' -> 0 ->> 'verdict', 'rejected', 'an admin cannot refund it a second time');

-- ---- The editor's choice --------------------------------------------------------------------
select tests.clear_authentication();
select pg_temp.paper('Full', :'ven', :'stype', :'author', :'coauthor', :'late') as paper_full \gset
select pg_temp.paper('None', :'ven', :'stype', :'author', :'coauthor', :'late') as paper_none \gset
delete from public.emails;
select pg_temp.held(:'author') as a0, pg_temp.held(:'editor') as e0 \gset
select tests.authenticate_as(:'admin');
select is(pg_temp.reject(:'paper_full', 'full') ->> 'tokens', 'returned', 'another admin can reject it, with everything back');
select tests.clear_authentication();
select is(pg_temp.moved(:'paper_full'), 'approved:2,approved:2,approved:3', 'and its editor is still paid');
select is(pg_temp.held(:'editor'), :e0 + 2, 'not the admin');
select is(pg_temp.told('PaperRejectedByOther'), array[:'editor']::uuid[], 'and told');
select tests.authenticate_as(:'editor');
select public.return_submission(:'paper_none', 'Fix it.');
select is(pg_temp.reject(:'paper_none', 'none') ->> 'tokens', 'kept', 'a paper its authors were correcting, with nothing back');
select tests.clear_authentication();
select is(pg_temp.moved(:'paper_none'), 'approved:2', 'so only the editor is paid');
select is(pg_temp.held(:'author'), :a0 + 3, 'and the author has back only the other paper''s');

-- ---- Nobody to pay, and pay above the cost ------------------------------------------------------
select pg_temp.paper('Nobody', :'ven', :'stype', :'author', :'coauthor', :'late') as nobody \gset
delete from public.assignments where submission = :'nobody';
select tests.authenticate_as(:'admin');
select results_eq(format('select r ->> ''status'', r ->> ''tokens'' from pg_temp.reject(%L, null) r', :'nobody'), $$values ('completed', 'returned')$$, 'with no editor assigned');
select tests.clear_authentication();
select is(pg_temp.moved(:'nobody'), 'approved:2,approved:3', 'everything goes back');

update public.compensation set amount = 9 where submission_type = :'stype' and role = :'top';
select pg_temp.paper('Dear', :'ven', :'stype', :'author', :'coauthor', :'late') as dear \gset
delete from public.tokens where id in (select id from public.tokens where venue = :'ven' limit (select greatest(count(*) - 5, 0) from public.tokens where venue = :'ven'));
select tests.authenticate_as(:'editor');
select results_eq(
	format('select r ->> ''status'', r ->> ''tokens'', r ->> ''shortfall'' from pg_temp.reject(%L, null) r', :'dear'),
	$$values ('insufficient', 'kept', '4')$$, 'pay above what was paid leaves nothing to return, and may need minting'
);
select tests.clear_authentication();
select results_eq(
	format('select stage::text, status::text from public.submissions where id = %L', :'dear'), $$values ('rejected', 'reviewing')$$,
	'the paper is rejected and waits for its editor to be paid'
);
insert into public.tokens (currency, venue) select :'cur', :'ven' from generate_series(1, 4);
select tests.authenticate_as(:'editor');
select is(public.mark_submission_done(:'dear', 'Pay', 'Mint') ->> 'status', 'completed', 'who marks it done once the venue has the tokens');

-- ---- A reserve that is short -----------------------------------------------------------------
select tests.clear_authentication();
update public.compensation set amount = 2 where submission_type = :'stype' and role = :'top';
select pg_temp.paper('Short', :'ven', :'stype', :'author', :'coauthor', :'late') as short \gset
insert into public.conflicts (scholarid, submissionid) values (:'recused', :'short');
update public.submissions set stage = 'checked' where id = :'short';
select tests.create_assignment(:'ven', :'short', :'reviewer', :'rev') as offered \gset
update public.assignments set approved = false, offer = true where id = :'offered';
delete from public.emails;
delete from public.tokens where id in (select id from public.tokens where venue = :'ven' limit (select greatest(count(*) - 2, 0) from public.tokens where venue = :'ven'));
select pg_temp.held(:'author') as a0 \gset
select tests.authenticate_as(:'editor');
select results_eq(format('select r ->> ''status'', r ->> ''tokens'' from pg_temp.reject(%L, null) r', :'short'), $$values ('waiting', 'waiting')$$, 'a short reserve does not stop a rejection');
select throws_ok(format('update public.assignments set approved = true where id = %L', :'offered'), 'RR074', null, 'nobody can be assigned to it');
select throws_ok(format('select public.set_submission_open_to_volunteers(%L, true)', :'short'), 'RR074', null, 'or offer');
select tests.authenticate_as(:'admin');
select is(public.set_submissions_open_to_volunteers(:'ven', array[:'short']::uuid[], true) -> 'rows' -> 0 ->> 'verdict', 'rejected', 'one at a time or in bulk');
select is(public.refund_submissions(:'ven', array[:'short']::uuid[], 'Again') -> 'rows' -> 0 ->> 'verdict', 'rejected', 'or refund it twice');
select tests.clear_authentication();
select is(pg_temp.moved(:'short'), 'proposed:1,proposed:2', 'each refund waits, less the editor''s pay');
select is(pg_temp.held(:'author'), :a0, 'and nobody is refunded in part');
select is((select status::text from public.submissions where id = :'short'), 'reviewing', 'the paper stays open for its editor');
select is(pg_temp.told('RefundNeedsApproval'), array[:'admin']::uuid[], 'admins are asked to approve the refunds, but not a recused one');
select is((select args ->> 5 from public.emails where event = 'PaperRejected' and scholar = :'author'), '2', 'and the author is told what is coming');
insert into public.tokens (currency, venue) select :'cur', :'ven' from generate_series(1, 3);
select id as owed_a from public.transactions where submission = :'short' and to_scholar = :'author' \gset
select id as owed_b from public.transactions where submission = :'short' and to_scholar = :'coauthor' \gset
select tests.authenticate_as(:'admin');
select public.approve_transaction(:'owed_a');
select public.approve_transaction(:'owed_b');
select tests.authenticate_as(:'editor');
select is(public.mark_submission_done(:'short', 'Pay', 'Mint') ->> 'status', 'completed', 'then its editor marks it done');
select tests.clear_authentication();
select is(pg_temp.moved(:'short'), 'approved:1,approved:2,approved:2', 'and everyone has what they are owed');

select * from finish();
rollback;
