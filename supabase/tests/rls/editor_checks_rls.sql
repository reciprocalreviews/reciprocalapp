-- Checking a paper before review (#295): who sees and changes a venue's list, who can pass, return,
-- correct and send back a paper, what each needs, and that nobody is assigned before the check.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select no_plan();

select tests.clear_authentication();
alter table public.emails disable trigger send_on_email_insert;
select tests.create_scholar('ec_steward@test.local', true) as steward \gset
select tests.create_scholar('ec_admin@test.local') as admin \gset
select tests.create_scholar('ec_recused@test.local') as recused \gset
select tests.create_scholar('ec_editor@test.local') as editor \gset
select tests.create_scholar('ec_author@test.local') as author \gset
select tests.create_scholar('ec_coauthor@test.local') as coauthor \gset
select tests.create_scholar('ec_reviewer@test.local') as reviewer \gset
select tests.create_scholar('ec_outsider@test.local') as outsider \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'recused']::uuid[]) as ven \gset
select tests.create_venue(:'cur', array[:'outsider']::uuid[]) as elsewhere \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as rev \gset
update public.roles set approver = :'top', takes_offers = true where id = :'rev';
select tests.create_volunteer(:'editor', :'top');
select tests.create_volunteer(:'reviewer', :'rev');
select tests.create_submission_type(:'ven', 0) as stype \gset
update public.venues set hosting_enabled = true, manuscript_id_pattern = 'EC-{year}-{number}', hosts_reviews = true where id = :'ven';
insert into public.submission_questions (venueid, kind, prompt, required, audience, rank) values (:'ven', 'text', 'Ethics?', true, 'editors', 0) returning id as q_ethics \gset
insert into public.submission_questions (venueid, kind, prompt, required, audience, rank) values (:'ven', 'text', 'Gone soon?', false, 'editors', 1) returning id as q_gone \gset

create function pg_temp.paper (_title text, _ven uuid, _type uuid, _a uuid, _b uuid) returns uuid language plpgsql as $$
declare
	_draft uuid;
	_paper uuid;
begin
	insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people, answers)
	values (_ven, _a, _type, _title, 'Abstract.', jsonb_build_array(
		jsonb_build_object('scholar', _a, 'payment', 0), jsonb_build_object('scholar', _b, 'payment', 0)
	), (select jsonb_object_agg(q.id, 'first') from public.submission_questions q where q.venueid = _ven)) returning id into _draft;
	perform tests.authenticate_as(_a);
	_paper := public.submit_draft(_draft, 1) ->> 'submission_id';
	perform tests.clear_authentication();
	return _paper;
end;
$$;
create function pg_temp.told (_event text) returns uuid[] language sql as $$
	select coalesce(array_agg(scholar order by scholar), '{}') from public.emails where event = _event
$$;
create function pg_temp.sorted (_ids uuid[]) returns uuid[] language sql as $$ select array_agg(x order by x) from unnest(_ids) x $$;

-- ---- The venue's list ------------------------------------------------------------------
select tests.authenticate_as(:'admin');
insert into public.venue_check_items (venueid, item, rank) values (:'ven', 'It is anonymous', 0) returning id as anon_item \gset
insert into public.venue_check_items (venueid, item, rank) values (:'ven', 'It is in scope', 1) returning id as scope_item \gset
select throws_ok(format('insert into public.venue_check_items (venueid, item, rank) values (%L, ''  '', 2)', :'ven'), '23514', null, 'an item needs words');
select throws_ok(format('insert into public.venue_check_items (venueid, item, rank) values (%L, ''x'', 0)', :'elsewhere'), '42501', null, 'an admin cannot add to another venue''s list');
select throws_ok(format('update public.venue_check_items set venueid = %L', :'elsewhere'), '42501', null, 'or move an item there');
select tests.authenticate_as(:'editor');
select is((select count(*)::int from public.venue_check_items), 2, 'an editor sees the list');
select throws_ok(format('insert into public.venue_check_items (venueid, item, rank) values (%L, ''x'', 5)', :'ven'), '42501', null, 'but does not add to it');
select is_empty('update public.venue_check_items set item = ''x'' returning id', 'or change it');
select is_empty('delete from public.venue_check_items returning id', 'or delete from it');
select tests.authenticate_as(:'reviewer');
select is((select count(*)::int from public.venue_check_items), 0, 'a reviewer does not see it');
select tests.authenticate_as(:'author');
select is((select count(*)::int from public.venue_check_items), 0, 'nor an author');
select tests.authenticate_as_anon();
select throws_ok('select * from public.venue_check_items', '42501', null, 'nor anyone signed out');

-- ---- Before the check -------------------------------------------------------------------
select tests.clear_authentication();
select pg_temp.paper('First', :'ven', :'stype', :'author', :'coauthor') as paper \gset
insert into public.conflicts (submissionid, scholarid, reason) values (:'paper', :'recused', 'Friends');
select tests.create_assignment(:'ven', :'paper', :'reviewer', :'rev', false, true) as offer \gset
select is((select array_agg(a.scholar) from public.assignments a where a.submission = :'paper' and a.approved), array[:'editor']::uuid[], 'its editor is assigned before the check');
select tests.authenticate_as(:'editor');
select throws_ok(format('update public.assignments set approved = true where id = %L', :'offer'), 'RR072', null, 'but a reviewer cannot be');
select throws_ok(format('select public.set_submission_open_to_volunteers(%L, true)', :'paper'), 'RR072', null, 'and it cannot open to volunteers');
select is(public.set_submissions_open_to_volunteers(:'ven', array[:'paper']::uuid[], true) -> 'rows' -> 0 ->> 'verdict', 'unchecked', 'nor in bulk');
select is(
	public.assign_submissions(:'ven', :'rev', (select jsonb_agg(jsonb_build_object('externalid', s.externalid, 'person', :'reviewer')) from public.submissions s where s.id = :'paper'), true) -> 'rows' -> 0 ->> 'verdict',
	'unchecked', 'nor from a list'
);

-- ---- Who may --------------------------------------------------------------------------
select throws_ok(format('select * from public.%I', t), '42501', null, 'nobody reads ' || t || ' directly') from unnest(array['submission_checks', 'submission_letters']) t;
create temporary table calls (what text, call text);
insert into calls values
	('tick', format('select public.tick_check_item(%L, %L, true)', :'paper', :'anon_item')),
	('pass', format('select public.pass_check(%L)', :'paper')),
	('return', format('select public.return_submission(%L, ''Fix it'')', :'paper'));
grant select on calls to authenticated, anon;
select tests.authenticate_as(:'author');
select throws_ok(call, '42501', null, 'an author cannot ' || what) from calls;
select tests.authenticate_as(:'reviewer');
select throws_ok(call, '42501', null, 'a volunteer cannot ' || what) from calls;
select tests.authenticate_as(:'recused');
select throws_ok(call, '42501', null, 'a recused admin cannot ' || what) from calls;
select tests.authenticate_as(:'outsider');
select throws_ok(call, '42501', null, 'an outsider cannot ' || what) from calls;
select tests.authenticate_as_anon();
select throws_ok(call, '42501', null, 'nobody signed out can ' || what) from calls;
select throws_ok(format('select * from public.paper_letters(%L)', :'paper'), '42501', null, 'or read letters');

-- ---- Ticking and returning ---------------------------------------------------------------
select tests.authenticate_as(:'editor');
select public.tick_check_item(:'paper', :'anon_item', true);
select tests.authenticate_as(:'admin');
select public.tick_check_item(:'paper', :'scope_item', true);
select public.tick_check_item(:'paper', :'scope_item', true);
select is((select pg_temp.sorted(ticked) from public.paper_check(:'paper')), pg_temp.sorted(array[:'anon_item', :'scope_item']::uuid[]), 'two editors'' ticks add up');
select public.tick_check_item(:'paper', :'scope_item', false);
select is((select ticked from public.paper_check(:'paper')), array[:'anon_item']::uuid[], 'and one can be taken back');
select throws_ok(format('select public.tick_check_item(%L, gen_random_uuid(), true)', :'paper'), 'RR070', null, 'only what is on the list');
select throws_ok(format('select public.return_submission(%L, E'' \n'')', :'paper'), 'RR051', null, 'a return needs a letter');
select tests.authenticate_as(:'author');
select results_eq(format('select revision, ticked, checked_at, checker from public.paper_check(%L)', :'paper'), 'values (1, null::uuid[], null::timestamptz, null::uuid)', 'an author sees none of the check');
select throws_ok(format('select public.save_corrections(%L, 1, ''T'', ''A'', '''', '''', ''{}'')', :'paper'), 'RR070', null, 'and cannot correct a paper nobody returned');
select throws_ok(format('select public.send_back(%L, 1)', :'paper'), 'RR070', null, 'or send it back');
select tests.clear_authentication();
delete from public.emails;
select tests.authenticate_as(:'editor');
select public.return_submission(:'paper', '  Please **anonymize** it.  ');
select tests.clear_authentication();
select is(pg_temp.told('PaperReturned'), pg_temp.sorted(array[:'author', :'coauthor']::uuid[]), 'its authors are told');
select is((select count(*)::int from public.emails where args::text ilike '%anonymize%' or args::text ilike '%ec_editor%'), 0, 'and not what the letter says or who wrote it');
select is((select stage::text from public.submissions where id = :'paper'), 'returned', 'it is returned');
select tests.authenticate_as(:'coauthor');
select results_eq(format('select kind::text, body, writer from public.paper_letters(%L)', :'paper'), $$values ('returned', 'Please **anonymize** it.', null::uuid)$$, 'any author reads the letter, unsigned');
select tests.authenticate_as(:'admin');
select is((select writer from public.paper_letters(:'paper')), :'editor'::uuid, 'the other editors see who wrote it');
select throws_ok(format('select public.pass_check(%L)', :'paper'), 'RR070', null, 'it cannot pass while its authors have it');
select tests.authenticate_as(:'recused');
select is((select count(*)::int from public.paper_letters(:'paper')) + (select count(*)::int from public.paper_check(:'paper')), 0, 'a recused admin sees nothing');
select tests.authenticate_as(:'reviewer');
select is((select count(*)::int from public.paper_letters(:'paper')) + (select count(*)::int from public.paper_check(:'paper')), 0, 'nor does a volunteer');
select tests.authenticate_as(:'editor');
select throws_ok(format('select public.save_corrections(%L, 1, ''T'', ''A'', '''', '''', ''{}'')', :'paper'), '42501', null, 'an editor cannot correct it for them');
select throws_ok(format('select public.send_back(%L, 1)', :'paper'), '42501', null, 'or send it back');

-- ---- Correcting ----------------------------------------------------------------------------
select tests.clear_authentication();
select transactions, payments, submission_type, externalid from public.submissions where id = :'paper' \gset before_
delete from public.submission_questions where id = :'q_gone';
insert into public.venue_file_kinds (venueid, name, formats, required, audience, rank) values (:'ven', 'Manuscript', array['pdf']::public.file_format[], true, 'assigned', 0) returning id as kind \gset
select tests.authenticate_as(:'author');
select is(public.files_status(:'paper')::text, 'open', 'its files are open');
select is(public.save_corrections(:'paper', 1, ' Second ', 'New abstract', 'Stats', '', jsonb_build_object(:'q_ethics', 'second')), 2, 'an author saves changes');
select results_eq(format('select title, abstract, expertise, note from public.submissions where id = %L', :'paper'), $$values ('Second', 'New abstract', 'Stats', null)$$, 'which it keeps');
select results_eq(format('select prompt, answer from public.submission_answers where submission = %L order by rank', :'paper'), $$values ('Ethics?', 'second'), ('Gone soon?', 'first')$$, 'with the answer to a question since deleted');
select tests.authenticate_as(:'coauthor');
select throws_ok(format('select public.save_corrections(%L, 1, ''T'', ''A'', '''', '''', ''{}'')', :'paper'), 'RR050', null, 'a co-author looking at an older one cannot overwrite it');
select throws_ok(format('select public.send_back(%L, 1)', :'paper'), 'RR050', null, 'or send it');
select throws_ok(format('select public.save_corrections(%L, 2, '' '', ''A'', '''', '''', ''{}'')', :'paper'), 'RR051', null, 'it needs a title');
select is(public.save_corrections(:'paper', 2, 'Third', 'A', '', '', '{}'), 3, 'unfinished answers can be saved');
select throws_ok(format('select public.send_back(%L, 3)', :'paper'), 'RR051', null, 'but not sent');
select is(public.save_corrections(:'paper', 3, 'Third', 'A', '', '', jsonb_build_object(:'q_ethics', 'yes')), 4, 'answered');
select throws_ok(format('select public.send_back(%L, 4)', :'paper'), 'RR051', null, 'nor without a file the venue needs');
select tests.clear_authentication();
insert into public.submission_files (submission, kind, original_name, size, format, state, sha256, ready_at) values (:'paper', :'kind', 'x.pdf', 10, 'pdf', 'ready', 'x', now());
delete from public.emails;
select tests.authenticate_as(:'coauthor');
select lives_ok(format('select public.send_back(%L, 4)', :'paper'), 'any author sends it back when it is complete');
select throws_ok(format('select public.send_back(%L, 4)', :'paper'), 'RR070', null, 'once');
select tests.clear_authentication();
select is(pg_temp.told('PaperSentBack'), array[:'editor']::uuid[], 'its editor is told');
select results_eq(
	format('select stage::text, transactions, payments, submission_type, externalid from public.submissions where id = %L', :'paper'),
	format('values (''submitted'', %L::uuid[], %L::int[], %L::uuid, %L)', :'before_transactions', :'before_payments', :'before_submission_type', :'before_externalid'),
	'the same paper, with no new charge'
);

-- ---- Passing -------------------------------------------------------------------------------
select tests.authenticate_as(:'editor');
select lives_ok(format('select public.pass_check(%L)', :'paper'), 'it passes with an item unticked');
select throws_ok(format('select public.pass_check(%L)', :'paper'), 'RR070', null, 'once');
select throws_ok(format('select public.tick_check_item(%L, %L, true)', :'paper', :'scope_item'), 'RR070', null, 'and its list is settled');
select is((select checker from public.paper_check(:'paper')), :'editor'::uuid, 'with who passed it');
select lives_ok(format('select public.set_submission_open_to_volunteers(%L, true)', :'paper'), 'it opens to volunteers');
select lives_ok(format('select public.return_submission(%L, ''One more thing'')', :'paper'), 'and can still be returned');
select results_eq(format('select stage::text, offers_closed from public.submissions where id = %L', :'paper'), $$values ('returned', true)$$, 'which closes it again');
select is((select checked_at from public.paper_check(:'paper')), null, 'and undoes the check');
select tests.authenticate_as(:'author');
select public.send_back(:'paper', 4);
select tests.authenticate_as(:'editor');
select public.pass_check(:'paper');
select lives_ok(format('update public.assignments set approved = true where id = %L', :'offer'), 'a reviewer is approved');
select throws_ok(format('select public.return_submission(%L, ''Too late'')', :'paper'), 'RR071', null, 'and then it cannot be returned');
select is((select count(*)::int from public.paper_letters(:'paper')), 2, 'every letter is kept');
select tests.authenticate_as(:'reviewer');
select is((select count(*)::int from public.paper_letters(:'paper')), 0, 'and the reviewer reads none');

-- ---- Withdrawing and changing authors at each stage -------------------------------------------
select tests.clear_authentication();
delete from public.venue_file_kinds k where k.id = :'kind' and not exists (select from public.submission_files f where f.kind = k.id);
update public.venue_file_kinds set required = false where id = :'kind';
select pg_temp.paper('Leaving', :'ven', :'stype', :'author', :'coauthor') as leaving \gset
select tests.authenticate_as(:'editor');
select public.return_submission(:'leaving', 'Fix');
select tests.authenticate_as(:'author');
select lives_ok(format('select public.propose_author_change(%L, %L, ''Order'')', :'leaving', jsonb_build_array(jsonb_build_object('scholar', :'coauthor'), jsonb_build_object('scholar', :'author'))), 'a returned paper''s authors can change');
select is(public.withdraw_submission(:'leaving'), 'none', 'and withdraw it');
select throws_ok(format('select public.send_back(%L, 1)', :'leaving'), 'RR070', null, 'after which it cannot come back');

-- ---- Kept out of the record -------------------------------------------------------------------
select tests.clear_authentication();
select is((select count(*)::int from public.audit_log where tbl in ('submission_letters', 'submission_checks')), 0, 'letters and checks stay out of the change log');
select is_empty($$select from pg_publication_tables where pubname = 'supabase_realtime' and tablename in ('submission_letters', 'submission_checks')$$, 'and the live feed');
select tests.authenticate_as(:'editor');
select is(jsonb_array_length(public.export_scholar_data() -> 'submission_letters'), 3, 'an editor''s export has the letters they wrote');

select * from finish();

rollback;
