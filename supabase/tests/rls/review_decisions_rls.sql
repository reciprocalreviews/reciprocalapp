-- Answering reviews (#59, #296): only whoever answers for the reviewer's role accepts, returns or
-- withholds one, accepting pays once, and until then its writer can't be paid, removed or closed over.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select no_plan();

select tests.clear_authentication();
alter table public.emails disable trigger send_on_email_insert;
do $$
begin
	if not exists (select 1 from vault.secrets where name = 'site_url') then
		perform vault.create_secret('http://localhost:5173', 'site_url');
	end if;
end $$;
select tests.create_scholar('rv_steward@test.local', true) as steward \gset
select tests.create_scholar('rv_admin@test.local') as admin \gset
select tests.create_scholar('rv_authoradmin@test.local') as authoradmin \gset
select tests.create_scholar('rv_editor@test.local') as editor \gset
select tests.create_scholar('rv_ae@test.local') as ae \gset
select tests.create_scholar('rv_author@test.local') as author \gset
select tests.create_scholar('rv_writer@test.local') as writer \gset
select tests.create_scholar('rv_second@test.local') as second \gset
select tests.create_scholar('rv_idle@test.local') as idle \gset
select tests.create_scholar('rv_outsider@test.local') as outsider \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'authoradmin']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as aes \gset
select tests.create_role(:'ven', 2) as rev \gset
update public.roles set approver = :'top', name = 'Associate Editor' where id = :'aes';
update public.roles set approver = :'aes', name = 'Reviewer' where id = :'rev';
select tests.create_volunteer(:'editor', :'top');
select tests.create_submission_type(:'ven', 0) as stype \gset
select tests.create_submission_type(:'ven', 0) as other_type \gset
update public.venues
set hosting_enabled = true, manuscript_id_pattern = 'RV-{year}-{number}', hosts_reviews = true
where id = :'ven';
insert into public.compensation (submission_type, role, amount) values (:'stype', :'top', 0), (:'stype', :'aes', 0), (:'stype', :'rev', 10);
insert into public.review_questions (venueid, roleid, kind, prompt, word_limit, audience, rank)
values (:'ven', :'rev', 'text', 'Strengths?', 5, 'authors', 0) returning id as q_text \gset
insert into public.review_questions (venueid, roleid, kind, prompt, options, required, audience, rank)
values (:'ven', :'rev', 'scale', 'Methods?', '{Unsound,Questionable,Sound}', false, 'reviewers', 1) returning id as q_scale \gset
insert into public.review_questions (venueid, roleid, kind, prompt, required, audience, rank)
values (:'ven', :'rev', 'text', 'Editors only?', false, 'editors', 2) returning id as q_secret \gset
insert into public.review_questions (venueid, roleid, kind, prompt, submission_types, rank)
values (:'ven', :'rev', 'text', 'About another type', array[:'other_type']::uuid[], 3);

create function pg_temp.paper (_title text, _ven uuid, _type uuid, _a uuid, _b uuid, _editor uuid) returns uuid language plpgsql as $$
declare
	_draft uuid;
	_paper uuid;
begin
	insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people)
	values (_ven, _a, _type, _title, 'The abstract.', jsonb_build_array(
		jsonb_build_object('scholar', _a, 'payment', 0), jsonb_build_object('scholar', _b, 'payment', 0),
		jsonb_build_object('name', 'Elsa Where', 'email', 'Elsa@else.example')
	)) returning id into _draft;
	perform tests.authenticate_as(_a);
	_paper := public.submit_draft(_draft, 1) ->> 'submission_id';
	perform tests.authenticate_as(_editor);
	perform public.pass_check(_paper);
	perform tests.clear_authentication();
	return _paper;
end;
$$;
create function pg_temp.as_ (_who uuid, _sql text) returns text language plpgsql as $$
declare
	_out text;
begin
	if _who is null then perform tests.authenticate_as_anon(); else perform tests.authenticate_as(_who); end if;
	execute _sql into _out;
	return coalesce(_out, 'nothing');
exception when others then return sqlstate;
end;
$$;
create function pg_temp.seat (_paper uuid, _who uuid, _role uuid, _confirmed boolean default true) returns uuid language sql security definer as $$
	insert into public.assignments (venue, submission, scholar, role, approved, confirmed_at, due_at)
	select s.venue, _paper, _who, _role, true, case when _confirmed then now() end, now() + interval '10 days'
	from public.submissions s where s.id = _paper returning id
$$;
create function pg_temp.review_of (_paper uuid, _who uuid) returns uuid language sql security definer as $$
	select id from public.reviews where submission = _paper and scholar = _who
$$;
create function pg_temp.save (_review uuid, _revision integer, _answers jsonb) returns text language sql as $$
	select format('select revision from public.save_review(%L, %s, %L)', _review, _revision, _answers)
$$;
create function pg_temp.submit (_review uuid, _revision integer) returns text language sql as $$
	select format('select public.submit_review(%L, %s)', _review, _revision)
$$;
-- What someone reads of a paper's submitted reviews: the answers of each
create function pg_temp.reads (_paper uuid) returns text language sql as $$
	select format($q$select string_agg((select string_agg(a ->> 'answer', '|') from jsonb_array_elements(r.answers) a), ' / ') from public.paper_reviews(%L) r$q$, _paper)
$$;
create function pg_temp.told (_event text) returns text language sql security definer as $$
	select coalesce(string_agg(email, ',' order by email), '') from public.emails where event = _event
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

insert into public.tokens (venue, currency) select :'ven', :'cur' from generate_series(1, 35);
create function pg_temp.told_args (_event text) returns text language sql security definer as $$
	select coalesce(string_agg(args::text, '; ' order by id), '') from public.emails where event = _event
$$;
-- A review by someone newly assigned, submitted
create function pg_temp.reviewed (_paper uuid, _who uuid, _role uuid, _q uuid) returns uuid language plpgsql as $$
declare
	_id uuid;
begin
	perform tests.clear_authentication();
	perform pg_temp.seat(_paper, _who, _role);
	perform tests.authenticate_as(_who);
	select public.start_review(a.id) into _id from public.assignments a where a.submission = _paper and a.scholar = _who;
	perform public.save_review(_id, 1, jsonb_build_object(_q, 'Version one'));
	perform public.submit_review(_id, 2);
	perform tests.clear_authentication();
	return _id;
end;
$$;
create function pg_temp.accept (_review uuid, _version integer) returns text language sql as $$
	select format('select public.accept_review(%L, %s, ''{role} {title}'', ''Mint {shortfall}'') ->> ''status''', _review, _version)
$$;
create function pg_temp.improve (_review uuid, _version integer, _message text default 'Say more', _days integer default 7) returns text language sql as $$
	select format('select public.return_review(%L, %s, %L, now() + make_interval(days => %s))', _review, _version, _message, _days)
$$;
create function pg_temp.withhold (_review uuid, _version integer, _pay boolean, _reason text default 'Not usable') returns text language sql as $$
	select format('select public.withhold_review(%L, %s, %L, ''p'', ''Mint {shortfall}'', %L) ->> ''status''', _review, _version, _reason, _pay)
$$;
-- How a review stands, to whoever asks
create function pg_temp.stands (_paper uuid, _review uuid) returns text language sql as $$
	select format($q$select concat_ws('|', outcome, message, paid) from public.paper_reviews(%L) where id = %L$q$, _paper, _review)
$$;
create function pg_temp.seat_of (_review uuid) returns text language sql security definer as $$
	select concat_ws('|', a.approved, a.completed, a.compensation_requested_at is not null)
	from public.reviews r join public.assignments a on a.id = r.assignment where r.id = _review
$$;
create function pg_temp.balance (_who uuid) returns integer language sql security definer as $$
	select count(*)::integer from public.tokens where scholar = _who
$$;
create function pg_temp.assignment_of (_review uuid) returns uuid language sql security definer as $$
	select assignment from public.reviews where id = _review
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

select pg_temp.paper('First', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p1 \gset
select pg_temp.paper('Second', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p2 \gset
select pg_temp.seat(:'p1', :'ae', :'aes') as ae_seat \gset
select pg_temp.reviewed(:'p1', :'writer', :'rev', :'q_text') as review \gset
select pg_temp.reviewed(:'p1', :'second', :'rev', :'q_text') as second_review \gset
delete from public.emails;

-- ---- Who may answer ----------------------------------------------------------------
insert into public.conflicts (submissionid, scholarid) values (:'p1', :'admin');
select is(pg_temp.as_(who, sql), '42501', name || ' can''t ' || what)
from (values ('the writer', :'writer'::uuid), ('another reviewer', :'second'), ('an author', :'author'), ('an author who is an admin', :'authoradmin'), ('an admin with a conflict', :'admin'), ('an outsider', :'outsider'), ('a steward', :'steward'), ('a visitor', null)) x (name, who),
	(values ('accept', pg_temp.accept(:'review', 1)), ('return', pg_temp.improve(:'review', 1)), ('withhold', pg_temp.withhold(:'review', 1, false))) y (what, sql);
select is(pg_temp.as_(who, format('select count(*) from public.review_history(%L)', :'review')), n, 'versions read by ' || name || ': ' || n)
from (values ('the writer', :'writer'::uuid, '0'), ('another reviewer', :'second', '0'), ('an author', :'author', '0'), ('an author who is an admin', :'authoradmin', '0'), ('an admin with a conflict', :'admin', '0'), ('the associate editor', :'ae', '1'), ('the editor', :'editor', '1')) x (name, who, n);
select is(pg_temp.as_(:'editor', 'select count(*) from public.review_decisions'), '42501', 'answers can''t be read directly');
select tests.clear_authentication();
delete from public.conflicts where submissionid = :'p1';

-- ---- Until it is answered ------------------------------------------------------------
select is(pg_temp.as_(:'ae', format('select public.complete_assignment(%L, ''p'', ''m'')', pg_temp.assignment_of(:'review'))), 'RR094', 'its writer can''t be paid some other way');
select is(pg_temp.as_(:'ae', format('select public.remove_from_paper(%L)', pg_temp.assignment_of(:'review'))), 'RR094', 'or be taken off the paper');
select is(pg_temp.as_(:'ae', format('update public.assignments set approved = false where id = %L returning id', pg_temp.assignment_of(:'review'))), 'RR094', 'or unassigned');
select is(pg_temp.as_(:'ae', format('update public.assignments set completed = true where id = %L returning id', pg_temp.assignment_of(:'review'))), 'RR094', 'or marked finished');
select is(pg_temp.as_(:'writer', format('delete from public.assignments where id = %L returning id', pg_temp.assignment_of(:'review'))), 'RR094', 'or leave');
select is(
	pg_temp.as_(:'editor', format('select public.close_submission(%L, %L, %L, ''p'', ''m'')', :'p1', array[pg_temp.assignment_of(:'review')], array[pg_temp.assignment_of(:'second_review'), :'ae_seat'::uuid])),
	'RR105', 'and the paper can''t be closed'
);
select is(
	pg_temp.as_(:'editor', format($$select public.close_submissions(%L, %L, false, 'p', 'm') -> 'rows' -> 0 ->> 'verdict'$$, :'ven', array[:'p1']::uuid[])),
	'undecided', 'or closed with others'
);
select is(pg_temp.as_(:'editor', format('select count(*) from public.bulk_emails(%L, %L, ''closePayNobody'')', :'ven', array[:'p1']::uuid[])), '0', 'nor is anyone said to be told that it was');

-- ---- Someone who hasn't submitted one --------------------------------------------------
select tests.clear_authentication();
select pg_temp.seat(:'p1', :'idle', :'rev') as idle_seat \gset
select is(pg_temp.as_(:'ae', format('select public.complete_assignment(%L, ''p'', ''m'')', :'idle_seat')), 'RR095', 'nobody is paid without a review');
select is(pg_temp.as_(:'idle', format('select public.start_review(%L) is not null', :'idle_seat')), 'true', 'they start one');
select is(pg_temp.as_(:'ae', format('select public.complete_assignment(%L, ''p'', ''m'')', :'idle_seat')), 'RR095', 'which isn''t enough');
select is(pg_temp.as_(:'ae', format('update public.assignments set completed = true where id = %L returning id', :'idle_seat')), 'RR095', 'nor can their work be marked finished');
select is(pg_temp.as_(who, format('select public.review_is_owed(%L)', :'idle_seat')), said, name || ' is told ' || said)
from (values ('their editor', :'ae'::uuid, 'true'), ('the reviewer', :'idle', 'true'), ('an author', :'author', 'false'), ('another reviewer', :'second', 'false'), ('a visitor', null, '42501')) x (name, who, said);
select tests.clear_authentication();
select pg_temp.paper('Closing', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p0 \gset
select pg_temp.seat(:'p0', :'idle', :'rev') as late_seat \gset
select pg_temp.seat(:'p0', :'ae', :'aes') as other_seat \gset
-- As if it was decided, without which it can't be closed
update public.submissions set stage = 'decided' where id = :'p0';
select is(pg_temp.as_(:'editor', format('select public.close_submission(%L, %L, %L, ''p'', ''m'')', :'p0', array[:'late_seat', :'other_seat']::uuid[], '{}')), 'RR095', 'closing can''t pay them either');
select is(pg_temp.as_(:'editor', format('select public.close_submission(%L, %L, %L, ''p'', ''m'') ->> ''status''', :'p0', array[:'other_seat']::uuid[], array[:'late_seat']::uuid[])), 'completed', 'but can remove them, and pays a role that writes no reviews');
select is(pg_temp.as_(:'editor', format('select public.pay_missed_work(%L, %L, %L, ''p'', ''m'')', :'p0', :'rev', :'idle')), 'RR095', 'nor are they paid afterwards');
select is(pg_temp.balance(:'idle'), 0, 'so they were paid nothing');
select tests.clear_authentication();
delete from public.assignments where id = :'idle_seat';

-- ---- Asking for improvements ---------------------------------------------------------
select is(pg_temp.as_(:'ae', pg_temp.improve(:'review', 2)), 'RR093', 'what is answered is the version that was read');
select is(pg_temp.as_(:'ae', pg_temp.improve(:'review', 1, ' ')), '22023', 'it needs a message');
select is(pg_temp.as_(:'ae', pg_temp.improve(:'review', 1, 'x', -1)), 'RR078', 'and a date to come');
select is(pg_temp.as_(:'ae', pg_temp.improve(:'review', 1, 'Secretly **weak**')), '', 'the associate editor asks for improvements');
select is(pg_temp.as_(:'editor', pg_temp.improve(:'review', 1)), 'RR093', 'once');
select is(pg_temp.as_(:'ae', pg_temp.stands(:'p1', :'review')), 'returned|Secretly **weak**|f', 'which its editors see');
select is(pg_temp.as_(:'writer', format($$select concat_ws('|', outcome, message, open) from public.my_reviews(%L)$$, :'p1')), 'returned|Secretly **weak**|t', 'and its writer, who can change it');
select is(pg_temp.as_(:'second', pg_temp.stands(:'p1', :'review')), 'nothing', 'but nobody else');
select is(pg_temp.seat_of(:'review'), 't|f|f', 'they are no longer asking to be paid');
select tests.clear_authentication();
select is((select due_at::date from public.assignments where id = pg_temp.assignment_of(:'review')), (now() + interval '7 days')::date, 'and it is due when the editor said');
select is(pg_temp.told('ReviewReturned'), 'rv_writer@test.local', 'the reviewer is told');
select ok(pg_temp.told_args('ReviewReturned') !~ 'weak|rv_ae', 'but not what is wrong with it, nor by whom');
select is(pg_temp.as_(:'ae', format('select public.remove_from_paper(%L)', pg_temp.assignment_of(:'review'))), 'RR094', 'they still can''t be taken off the paper');
select is(pg_temp.as_(:'writer', pg_temp.save(:'review', 2, jsonb_build_object(:'q_text', 'Version two'))), '3', 'they improve it');
select is(pg_temp.as_(:'editor', pg_temp.reads(:'p1')), 'Version one / Version one', 'which nobody sees yet');
select is(pg_temp.as_(:'writer', pg_temp.submit(:'review', 3)), '2', 'and submit it again');
select is(pg_temp.as_(:'ae', pg_temp.stands(:'p1', :'review')), '', 'so it is waiting for an answer again');
select is(pg_temp.seat_of(:'review'), 't|f|t', 'and they are asking to be paid again');
select is(
	pg_temp.as_(:'ae', format($$select string_agg(concat_ws('|', version, answers -> 0 ->> 'answer', decisions -> 0 ->> 'outcome'), ' / ') from public.review_history(%L)$$, :'review')),
	'2|Version two / 1|Version one|returned', 'editors can read every version, and how it was answered'
);

-- ---- Accepting -------------------------------------------------------------------------
select is(pg_temp.as_(:'ae', pg_temp.accept(:'review', 1)), 'RR093', 'not a version since replaced');
select is(pg_temp.as_(:'ae', pg_temp.accept(:'review', 2)), 'transferred', 'the associate editor accepts it');
select is(pg_temp.as_(:'editor', pg_temp.accept(:'review', 2)), 'RR093', 'and a second click is refused');
select is(pg_temp.balance(:'writer'), 10, 'so it pays once');
select is(pg_temp.seat_of(:'review'), 't|t|t', 'and finishes their work');
select is(pg_temp.as_(:'writer', format('select concat_ws(''|'', outcome, paid) from public.my_reviews(%L)', :'p1')), 'accepted|t', 'they are told');
select is(pg_temp.as_(who, format('select count(*) from public.transactions where submission = %L and to_scholar = %L', :'p1', :'writer')), '0', 'the payment isn''t shown to ' || name)
from (values ('an author', :'author'::uuid), ('an author who is an admin', :'authoradmin')) x (name, who);
select is(pg_temp.as_(:'writer', pg_temp.save(:'review', 3, jsonb_build_object(:'q_text', 'Version three'))), '4', 'they can still revise it');
select is(pg_temp.as_(:'writer', pg_temp.submit(:'review', 4)), '3', 'and submit that');
select is(pg_temp.as_(:'ae', pg_temp.stands(:'p1', :'review')), 'accepted||t', 'which leaves it accepted');
select is(pg_temp.as_(:'ae', pg_temp.improve(:'review', 3)), 'RR093', 'and past asking for improvements');
select is(pg_temp.balance(:'writer'), 10, 'without paying again');

-- ---- Withholding -------------------------------------------------------------------------
select is(pg_temp.as_(:'ae', pg_temp.withhold(:'second_review', 1, null)), '22023', 'whether to pay has to be said');
select is(pg_temp.as_(:'ae', pg_temp.withhold(:'second_review', 1, false, '')), '22023', 'and why');
select is(pg_temp.as_(:'ae', pg_temp.withhold(:'second_review', 1, false, 'Rude')), 'recorded', 'it is withheld without pay');
select is(pg_temp.balance(:'second'), 0, 'so nobody is paid');
select is(pg_temp.seat_of(:'second_review'), 'f|f|f', 'and its writer no longer holds the paper open');
select is(pg_temp.as_(:'second', format('select concat_ws(''|'', outcome, message, paid, open) from public.my_reviews(%L)', :'p1')), 'withheld|Rude|f|f', 'they can read why, and not change it');
select is(pg_temp.told_args('ReviewWithheld'), format('["First", "Test Venue", "%s", "%s", "%s", "", "Test Venue", ""]', (select coalesce(slug, id::text) from public.venues where id = :'ven'), :'p1', :'second_review'), 'and are told it isn''t paid for, not why');
select is(pg_temp.as_(:'second', format('select public.start_review(%L)', pg_temp.assignment_of(:'second_review'))), 'RR088', 'nor start again');
select is(pg_temp.as_(:'editor', pg_temp.accept(:'second_review', 1)), 'transferred', 'an editor can change their mind, which pays for it');
select is(pg_temp.balance(:'second'), 10, 'once');
select tests.clear_authentication();
delete from public.emails;
select is(pg_temp.as_(:'editor', pg_temp.withhold(:'second_review', 1, false)), 'recorded', 'or change it back');
select is(pg_temp.balance(:'second'), 10, 'which takes nothing back');
select is(pg_temp.as_(:'editor', pg_temp.stands(:'p1', :'second_review')), 'withheld|Not usable|t', 'and says they were paid');
select ok(pg_temp.told_args('ReviewWithheld') like '%"", "", "Test Venue"]', 'as the email does');

-- ---- A venue short of tokens, and a conflict declared since ----------------------------------
select pg_temp.reviewed(:'p2', :'writer', :'rev', :'q_text') as r3 \gset
select pg_temp.reviewed(:'p2', :'second', :'rev', :'q_text') as r4 \gset
insert into public.conflicts (submissionid, scholarid) values (:'p2', :'writer');
select is(pg_temp.as_(:'editor', format('select conflicted from public.paper_reviews(%L) where id = %L', :'p2', :'r3')), 'true', 'a conflict declared after reviewing is flagged');
select is(pg_temp.as_(:'editor', pg_temp.improve(:'r3', 1)), 'RR070', 'they can''t be asked to improve it');
select tests.clear_authentication();
delete from public.emails;
select is(pg_temp.as_(:'editor', pg_temp.withhold(:'r3', 1, true)), 'transferred', 'but it can be withheld and paid for');
select is(pg_temp.balance(:'writer'), 20, 'which pays them');
select ok(pg_temp.told_args('ReviewWithheld') like '%"", "10", "", ""]', 'and the email says how much, without a link they can''t open');
select is(pg_temp.as_(:'editor', pg_temp.accept(:'r4', 1)), 'insufficient', 'a venue without enough tokens can''t accept');
select is(pg_temp.as_(:'editor', pg_temp.stands(:'p2', :'r4')), '', 'so the review still waits');
select is(pg_temp.seat_of(:'r4'), 't|f|t', 'and so does its writer');
select tests.clear_authentication();
select is((select count(*)::int from public.transactions where purpose = 'Mint 5' and status = 'proposed'), 1, 'while the tokens it needs are asked for');
delete from public.emails;
select is(pg_temp.as_(:'editor', pg_temp.withhold(:'r4', 1, true)), 'insufficient', 'nor withhold and pay');
select is(pg_temp.told('ReviewWithheld'), '', 'and nobody is told that it did');
select is(pg_temp.as_(:'admin', pg_temp.withhold(:'r4', 1, false)), 'recorded', 'though it can without');

-- ---- When the paper is finished ----------------------------------------------------------------
select tests.clear_authentication();
update public.assignments set completed = true where id = :'ae_seat';
update public.submissions set stage = 'decided' where id = :'p1';
select is(pg_temp.as_(:'editor', format('select public.mark_submission_done(%L, ''p'', ''m'') ->> ''status''', :'p1')), 'completed', 'once every review is answered the paper can be done');
select is(pg_temp.as_(:'editor', pg_temp.withhold(:'review', 3, false)), 'RR070', 'after which its reviews'' answers stand');

-- ---- Export and erasure --------------------------------------------------------------------------
select is(pg_temp.as_(:'second', $$select (jsonb_path_exists(public.export_scholar_data(), '$.reviews[*].decisions[*].message ? (@ == "Rude")'))::text$$), 'true', 'someone''s data includes how their reviews were answered');
select is(pg_temp.as_(:'second', $$select public.export_scholar_data()::text ~ 'decider'$$), 'false', 'but not by whom');
select is(pg_temp.as_(:'ae', $$select jsonb_array_length(public.export_scholar_data() -> 'review_decisions')$$), '3', 'and an editor''s includes the answers they gave');
select tests.clear_authentication();
select public.forget_scholar(:'admin');
select is((select count(*)::int from public.review_decisions where decider = :'admin'), 0, 'which stay, unsigned, once they are erased');
select is((select count(*)::int from public.review_decisions where message = 'Rude'), 1, 'with what they said');

select * from finish();
rollback;
