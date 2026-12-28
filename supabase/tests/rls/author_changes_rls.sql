-- Changing who wrote a paper after it is submitted (#291): who may propose, decide and see a
-- change, what approving one does, and that nobody who was charged can be removed.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select plan(58);

select tests.clear_authentication();
alter table public.emails disable trigger send_on_email_insert;
do $$
begin
	if not exists (select 1 from vault.secrets where name = 'site_url') then
		perform vault.create_secret('http://localhost:5173', 'site_url');
	end if;
end $$;
select tests.create_scholar('ac_steward@test.local', true) as steward \gset
select tests.create_scholar('ac_admin@test.local') as admin \gset
select tests.create_scholar('ac_admin2@test.local') as admin2 \gset
select tests.create_scholar('ac_editor@test.local') as editor \gset
select tests.create_scholar('ac_author@test.local') as author \gset
select tests.create_scholar('ac_payer@test.local') as payer \gset
select tests.create_scholar('ac_free@test.local') as free \gset
select tests.create_scholar('ac_reviewer@test.local') as reviewer \gset
select tests.create_scholar('ac_outsider@test.local') as outsider \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'admin2']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as rev \gset
select tests.create_volunteer(:'editor', :'top');
select tests.create_volunteer(:'reviewer', :'rev');
select tests.create_submission_type(:'ven', 5) as stype \gset
update public.venues
set hosting_enabled = true, manuscript_id_pattern = 'AC-{year}-{number}', hosts_reviews = true, review_waits_for_payment = false
where id = :'ven';
insert into public.tokens (currency, scholar) select :'cur', :'author' from generate_series(1, 5);

create function pg_temp.person (_paper uuid, _name text) returns jsonb language sql as $$
	select p.value from jsonb_array_elements(public._author_list(_paper)) p
	where p.value ->> 'name' = _name or p.value ->> 'scholar' = _name
$$;
create function pg_temp.told (_event text) returns uuid[] language sql as $$
	select coalesce(array_agg(scholar order by scholar), '{}') from public.emails where event = _event
$$;
create function pg_temp.names (_paper uuid) returns text language sql as $$
	select string_agg(coalesce(nullif(p.name, ''), c.email), ' | ' order by p.position)
	from public.submission_people p left join public.scholars c on c.id = p.scholar where p.submission = _paper
$$;

insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people)
select :'ven', :'author', :'stype', 'A method', 'Abstract.', jsonb_build_array(
	jsonb_build_object('scholar', :'author', 'payment', 3),
	jsonb_build_object('scholar', :'payer', 'payment', 2),
	jsonb_build_object('scholar', :'free', 'payment', 0),
	jsonb_build_object('name', 'One', 'email', 'one@else.example', 'affiliation', 'Elsewhere'),
	jsonb_build_object('name', 'Two', 'email', 'two@else.example')
)
returning id as draft \gset
select tests.authenticate_as(:'author');
select public.submit_draft(:'draft', 1) ->> 'submission_id' as paper \gset
select tests.clear_authentication();
update public.submissions set stage = 'checked' where id = :'paper';
select tests.create_assignment(:'ven', :'paper', :'reviewer', :'rev') as seat \gset
delete from public.emails;
select pg_temp.person(:'paper', :'author') as p_author, pg_temp.person(:'paper', :'payer') as p_payer,
	pg_temp.person(:'paper', :'free') as p_free, pg_temp.person(:'paper', 'One') as p_one,
	pg_temp.person(:'paper', 'Two') as p_two, public._author_list(:'paper') as before \gset

-- ---- Who may propose, and what ------------------------------------------------------------
create function pg_temp.propose (_paper uuid, _people jsonb, _reason text default 'They helped') returns uuid language sql as $$
	select public.propose_author_change(_paper, _people, _reason)
$$;
select tests.authenticate_as(:'outsider');
select throws_ok(format('select pg_temp.propose(%L, %L)', :'paper', :'before'), '42501', null, 'not an outsider');
select tests.authenticate_as(:'editor');
select throws_ok(format('select pg_temp.propose(%L, %L)', :'paper', :'before'), '42501', null, 'not its editor');
select tests.authenticate_as(:'author');
select throws_ok('select * from public.author_change_requests', '42501', null, 'nobody reads requests directly');
select throws_ok(format('select pg_temp.propose(%L, %L)', :'paper', :'before'), 'RR051', null, 'a request changes something');
select throws_ok(
	format('select pg_temp.propose(%L, %L, '' '')', :'paper', jsonb_build_array(:'p_payer'::jsonb, :'p_author'::jsonb)),
	'RR051', null, 'and gives a reason'
);
select throws_ok(
	format('select pg_temp.propose(%L, %L)', :'paper', jsonb_build_array(:'p_author'::jsonb, :'p_free'::jsonb)),
	'RR057', null, 'nobody who was charged can be left out, paid or not'
);
select throws_ok(
	format('select pg_temp.propose(%L, %L)', :'paper', jsonb_build_array(:'p_author'::jsonb, :'p_payer'::jsonb, '{"name":"No address"}'::jsonb)),
	'RR051', null, 'someone without an account needs an address'
);
select throws_ok(
	format('select pg_temp.propose(%L, %L)', :'paper', jsonb_build_array(:'p_author'::jsonb, :'p_payer'::jsonb, :'p_one'::jsonb, '{"name":"One again","email":"ONE@else.example"}'::jsonb)),
	'RR008', null, 'and is listed once'
);
select throws_ok(format('select pg_temp.propose(%L, ''[]'')', :'paper'), 'RR051', null, 'a paper has authors');
select throws_ok(format('select pg_temp.propose(%L, ''{}'')', :'paper'), 'RR051', null, 'in a list');

-- ---- Declining and cancelling ----------------------------------------------------------------
select pg_temp.propose(:'paper', jsonb_build_array(:'p_payer'::jsonb, :'p_author'::jsonb, :'p_free'::jsonb, :'p_one'::jsonb, :'p_two'::jsonb), 'Order of work') as reorder \gset
select throws_ok(
	format('select pg_temp.propose(%L, %L)', :'paper', jsonb_build_array(:'p_author'::jsonb, :'p_payer'::jsonb)),
	'RR059', null, 'one request at a time'
);
select tests.clear_authentication();
select is(pg_temp.told('AuthorChangeRequested'), array[:'editor']::uuid[], 'its editor is asked');
select is(
	pg_temp.told('AuthorChangeProposed'), (select array_agg(x order by x) from unnest(array[:'payer', :'free']::uuid[]) x),
	'and the other authors are told'
);
select is((select count(*)::int from public.emails where event like 'AuthorChange%' and args::text like '%Order of work%'), 0, 'but no email carries the reason');
select tests.authenticate_as(:'author');
select throws_ok(format('select public.decide_author_change(%L, true, '''')', :'reorder'), '42501', null, 'an author cannot approve it');
select tests.authenticate_as(:'reviewer');
select throws_ok(format('select public.decide_author_change(%L, true, '''')', :'reorder'), '42501', null, 'nor can a reviewer');
select is_empty(format('select 1 from public.author_changes_for(%L)', :'paper'), 'who is not shown it');
select throws_ok(format('select public.cancel_author_change(%L)', :'reorder'), 'RR058', null, 'or able to cancel it');
select tests.authenticate_as(:'editor');
select lives_ok(format('select public.decide_author_change(%L, false, ''Ask everyone first'')', :'reorder'), 'its editor can decline it');
select throws_ok(format('select public.decide_author_change(%L, true, '''')', :'reorder'), 'RR058', null, 'once');
select tests.authenticate_as(:'payer');
select results_eq(
	format('select status::text, response, proposer from public.author_changes_for(%L)', :'paper'),
	format('values (''declined'', ''Ask everyone first'', %L::uuid)', :'author'), 'every author sees the answer'
);
select tests.clear_authentication();
select is(public._author_list(:'paper'), :'before'::jsonb, 'and the list is as it was');
select is(cardinality(pg_temp.told('AuthorChangeDeclined')), 3, 'the authors are told');
select tests.authenticate_as(:'author');
select pg_temp.propose(:'paper', jsonb_build_array(:'p_payer'::jsonb, :'p_author'::jsonb)) as objected \gset
select tests.authenticate_as(:'free');
select lives_ok(format('select public.cancel_author_change(%L)', :'objected'), 'any author can cancel one');
select tests.authenticate_as(:'editor');
select throws_ok(format('select public.decide_author_change(%L, true, '''')', :'objected'), 'RR058', null, 'which then cannot be approved');

-- ---- Approving --------------------------------------------------------------------------------
-- Reordered; Two and the free author removed; One's address changed; two accounts and a stranger
-- added, of whom one is reviewing the paper and one is an admin.
select tests.clear_authentication();
delete from public.emails;
select tests.authenticate_as(:'author');
select pg_temp.propose(:'paper', jsonb_build_array(
	:'p_payer'::jsonb, :'p_author'::jsonb, :'p_one'::jsonb || '{"email":"one@new.example"}',
	jsonb_build_object('scholar', :'reviewer'), jsonb_build_object('scholar', :'admin'),
	'{"name":"New","email":"New@else.example","affiliation":"There"}'::jsonb
)) as big \gset
select tests.authenticate_as(:'admin');
select throws_ok(format('select public.decide_author_change(%L, true, '''')', :'big'), '42501', null, 'nobody approves their own authorship');
select tests.authenticate_as(:'editor');
select lives_ok(format('select public.decide_author_change(%L, true, '''')', :'big'), 'its editor approves it');
select tests.clear_authentication();
select is(
	pg_temp.names(:'paper'),
	'ac_payer@test.local | ac_author@test.local | One | ac_reviewer@test.local | ac_admin@test.local | New',
	'the paper lists them in the order asked'
);
select results_eq(
	format('select authors, payments, cardinality(transactions) from public.submissions where id = %L', :'paper'),
	format('values (%L::uuid[], array[3, 2, 0, 0], 4)', array[:'author', :'payer', :'reviewer', :'admin']::uuid[]),
	'and nobody''s payment moves'
);
select is(
	(select count(*)::int from public.transactions t join public.submissions s on t.id = s.transactions[1] and t.from_scholar = s.authors[1] where s.id = :'paper'),
	1, 'each charge still beside its author'
);
select is(
	(select array_agg(email order by email) from public.emails where event = 'AuthorInvited'),
	array['new@else.example', 'one@new.example'], 'someone new, or at a new address, is invited'
);
select is(
	(select count(*)::int from public.author_invitations i where i.person = (:'p_one'::jsonb ->> 'id')::uuid), 1,
	'and a link sent to the old address stops working'
);
select is(pg_temp.told('AuthorListed'), (select array_agg(x order by x) from unnest(array[:'reviewer', :'admin']::uuid[]) x), 'new accounts are told');
select is(
	(select array_agg(email order by email) from public.emails where event = 'AuthorRemoved'),
	array['ac_free@test.local', 'two@else.example'], 'and so is whoever was removed'
);
select is(cardinality(pg_temp.told('AuthorChangeApproved')), 4, 'and every author with an account');
select is(pg_temp.told('AuthorIsAssigned'), array[:'editor']::uuid[], 'the editor is told that a reviewer is now an author');
select tests.authenticate_as(:'admin');
select is(public.is_recused(:'paper'), true, 'an admin who became an author is recused');
select throws_ok(format('select public.decide_author_change(%L, true, '''')', :'big'), '42501', null, 'and decides nothing');
select tests.authenticate_as(:'free');
select is_empty(format('select 1 from public.author_changes_for(%L)', :'paper'), 'someone removed no longer sees the paper''s requests');
select tests.authenticate_as(:'editor');
select is(
	(select previous from public.author_changes_for(:'paper') where status = 'approved'), :'before'::jsonb, 'the log keeps the list before'
);
select is(
	(select jsonb_array_length(people) from public.author_changes_for(:'paper') where status = 'approved'), 6, 'and after'
);

-- ---- Somebody links their account while a request waits ----------------------------------------
select tests.clear_authentication();
select public._author_list(:'paper') as now \gset
select tests.authenticate_as(:'author');
select pg_temp.propose(:'paper', (select jsonb_agg(p.value order by p.ordinality desc) from jsonb_array_elements(:'now'::jsonb) with ordinality p)) as flip \gset
select tests.clear_authentication();
select regexp_replace(args ->> 0, '^.*/authorship/', '') as link from public.emails where event = 'AuthorInvited' and email = 'new@else.example' \gset
select tests.authenticate_as(:'outsider');
select is(public.accept_authorship(:'link') ->> 'state', 'linked', 'someone joins while a request is open');
select tests.authenticate_as(:'editor');
select lives_ok(format('select public.decide_author_change(%L, true, '''')', :'flip'), 'which can still be approved');
select tests.clear_authentication();
select is(
	pg_temp.names(:'paper'),
	'ac_outsider@test.local | ac_admin@test.local | ac_reviewer@test.local | One | ac_author@test.local | ac_payer@test.local',
	'and keeps the account they joined with'
);
select is((select cardinality(authors) from public.submissions where id = :'paper'), 5, 'listing them once');

-- ---- People who say they did not write it ------------------------------------------------------
select tests.authenticate_as(:'reviewer');
select public.disclaim_authorship(:'paper');
select tests.authenticate_as(:'payer');
select public.disclaim_authorship(:'paper');
select tests.clear_authentication();
select id as d_reviewer from public.submission_people where submission = :'paper' and scholar = :'reviewer' \gset
select id as d_payer from public.submission_people where submission = :'paper' and scholar = :'payer' \gset
select id as d_author from public.submission_people where submission = :'paper' and scholar = :'author' \gset
delete from public.emails;
select tests.authenticate_as(:'author');
select throws_ok(format('select public.settle_disowned(%L, true)', :'d_reviewer'), '42501', null, 'an author cannot remove them');
select tests.authenticate_as(:'editor');
select throws_ok(format('select public.settle_disowned(%L, true)', :'d_author'), 'RR058', null, 'an editor cannot remove someone who has not said so');
select throws_ok(format('select public.settle_disowned(%L, true)', :'d_payer'), 'RR057', null, 'or someone who was charged');
select lives_ok(format('select public.settle_disowned(%L, false)', :'d_payer'), 'but can keep them listed');
select lives_ok(format('select public.settle_disowned(%L, true)', :'d_reviewer'), 'and can remove anyone else');
select tests.clear_authentication();
select is((select :'reviewer' = any (authors) from public.submissions where id = :'paper'), false, 'who is an author no more');
select is((select count(*)::int from public.emails where event = 'AuthorRemoved'), 0, 'and needs no telling');
select tests.authenticate_as(:'author');
select is(
	(select count(*)::int from public.author_changes_for(:'paper') where status = 'approved' and proposer is null), 1,
	'an author sees that it happened, and not which editor did it'
);

-- ---- Erasure, and papers no longer open -----------------------------------------------------------
select tests.clear_authentication();
select is((select count(*)::int from public.author_change_requests where people::text like '%new@else.example%') > 0, true, 'requests hold the address someone was listed at');
select public.forget_scholar(:'outsider');
select is((select count(*)::int from public.author_change_requests where people::text like '%new@else.example%' or previous::text like '%new@else.example%'), 0, 'until their account is erased');
select is_empty($$select 1 from public.audit_log where tbl = 'author_change_requests'$$, 'and the change log never held them');
select tests.authenticate_as(:'author');
select pg_temp.propose(:'paper', (select jsonb_agg(p.value order by p.ordinality desc) from jsonb_array_elements((select people from public.author_changes_for(:'paper') limit 1)) with ordinality p)) as last \gset
select tests.clear_authentication();
update public.submissions set stage = 'withdrawn' where id = :'paper';
select tests.authenticate_as(:'editor');
select throws_ok(format('select public.decide_author_change(%L, true, '''')', :'last'), 'RR058', null, 'a withdrawn paper''s authors cannot change');
select tests.authenticate_as(:'author');
select throws_ok(format('select pg_temp.propose(%L, ''[]'')', :'paper'), 'RR058', null, 'or be proposed to');

select * from finish();
rollback;
