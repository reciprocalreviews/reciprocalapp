-- Reviewers and each other (#59, #296): someone who has reviewed a paper reads the others' reviews,
-- but only what was meant for them, under labels drawn at random, and learns nothing else.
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

-- Another reviewer's review, as someone reads it: who, answers, and everything that isn't theirs to know
create function pg_temp.sees (_paper uuid, _review uuid) returns text language sql as $$
	select format($q$select concat_ws('|',
		case when whole then 'whole' end, coalesce(scholar::text, 'no name'), case when hidden then 'hidden' else 'told' end,
		(select string_agg(a ->> 'answer', '+') from jsonb_array_elements(answers) a),
		case when partial then 'more for editors' end, assignment, outcome, message, paid, decided_at,
		case when conflicted then 'conflicted' end)
		from public.paper_reviews(%L) where id = %L$q$, _paper, _review)
$$;
create function pg_temp.answered (_paper uuid, _who uuid, _role uuid, _answers jsonb) returns uuid language plpgsql as $$
declare
	_id uuid;
begin
	perform tests.clear_authentication();
	perform pg_temp.seat(_paper, _who, _role);
	perform tests.authenticate_as(_who);
	select public.start_review(a.id) into _id from public.assignments a where a.submission = _paper and a.scholar = _who;
	perform public.save_review(_id, 1, _answers);
	perform public.submit_review(_id, 2);
	perform tests.clear_authentication();
	return _id;
end;
$$;
create function pg_temp.label_of (_paper uuid, _who uuid) returns text language sql security definer as $$
	select label_set || ' ' || item from public.reviewer_labels where submission = _paper and scholar = _who
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

select pg_temp.paper('First', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p1 \gset
select pg_temp.paper('Second', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p2 \gset
select pg_temp.paper('Third', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p3 \gset
select jsonb_build_object(:'q_text', 'Fine', :'q_scale', 'Sound', :'q_secret', 'Secret') as full_answers \gset
select pg_temp.seat(:'p1', :'ae', :'aes') as ae_seat \gset

-- ---- Labels ------------------------------------------------------------------------
select is((select count(*)::int from public.reviewer_labels where submission = :'p1'), 0, 'someone in a role with no form gets no label');
select pg_temp.seat(:'p1', :'second', :'rev') as second_seat \gset
select matches(pg_temp.label_of(:'p1', :'second'), '^numbers [1-9]$', 'being assigned draws a number from 1 to 9');
select pg_temp.label_of(:'p1', :'second') as second_label \gset
update public.assignments set approved = false where id = :'second_seat';
update public.assignments set approved = true, confirmed_at = now() where id = :'second_seat';
update public.assignments set confirmed_at = now() where id = :'second_seat';
select is(pg_temp.label_of(:'p1', :'second'), :'second_label', 'which being assigned again doesn''t change');
select is(pg_temp.as_(who, 'select count(*) from public.reviewer_labels'), '42501', 'labels can''t be listed: ' || name)
from (values ('admin', :'admin'::uuid), ('reviewer', :'second'), ('visitor', null)) x (name, who);
select is(pg_temp.as_(:'admin', format('select public._label_reviewer(%L, %L)', :'p1', :'idle')), '42501', 'or drawn by hand');

-- ---- Before and after submitting -------------------------------------------------------
select pg_temp.answered(:'p1', :'writer', :'rev', :'full_answers') as review \gset
select is(pg_temp.as_(:'second', pg_temp.reads(:'p1')), 'nothing', 'before they start, a reviewer reads nobody''s');
select is(pg_temp.as_(:'second', format('select count(*) from public.start_review(%L)', :'second_seat')), '1', 'they start');
select tests.clear_authentication();
select pg_temp.review_of(:'p1', :'second') as other \gset
select is(pg_temp.as_(:'second', pg_temp.save(:'other', 1, :'full_answers')), '2', 'and write theirs');
select is(pg_temp.as_(:'second', pg_temp.reads(:'p1')), 'nothing', 'but still read nobody''s');
select is(pg_temp.as_(:'writer', pg_temp.reads(:'p1')), 'Fine|Sound|Secret', 'and whoever has submitted sees only their own, and no sign of the draft');
select is(pg_temp.as_(:'second', pg_temp.submit(:'other', 2)), '1', 'once they submit');
select is(pg_temp.as_(:'second', pg_temp.sees(:'p1', :'review')), 'no name|hidden|Fine+Sound|more for editors', 'they read what was for them, and nothing of whose it is or how it stands');
select is(pg_temp.as_(:'writer', pg_temp.sees(:'p1', :'other')), 'no name|hidden|Fine+Sound|more for editors', 'and the other way around');
select is(
	pg_temp.as_(:'second', format('select label_set || '' '' || label_item from public.paper_reviews(%L) where id = %L', :'p1', :'review')),
	pg_temp.label_of(:'p1', :'writer'), 'with its writer''s label'
);
select is(
	pg_temp.as_(:'second', format('select label_set || '' '' || label_item || '' '' || named || '' '' || separate from public.my_reviews(%L)', :'p1')),
	:'second_label' || ' false false', 'and know what they are called themselves'
);
select is(
	pg_temp.as_(who, format('select label_set || '' '' || label_item || '' '' || scholar || '' '' || hidden from public.paper_reviews(%L) where id = %L', :'p1', :'review')),
	pg_temp.label_of(:'p1', :'writer') || ' ' || :'writer' || ' false', 'the name and the label are both told to: ' || name
) from (values ('editor', :'editor'::uuid), ('associate editor', :'ae'), ('admin', :'admin')) x (name, who);
select is(pg_temp.as_(:'ae', pg_temp.reads(:'p1')), 'Fine|Sound|Secret / Fine|Sound|Secret', 'and they still read everything');
select is(pg_temp.as_(who, pg_temp.reads(:'p1')), 'nothing', 'not read by: ' || name)
from (values ('author', :'author'::uuid), ('author who is an admin', :'authoradmin'), ('outsider', :'outsider'), ('steward', :'steward')) x (name, who);
select is(pg_temp.as_(null, pg_temp.reads(:'p1')), '42501', 'nor by a visitor');
select is(pg_temp.as_(:'second', format('select count(*) from public.review_history(%L)', :'review')), '0', 'a reviewer reads no earlier versions of another''s');
select is(pg_temp.as_(:'second', pg_temp.accept(:'review', 1)), pg_temp.as_(:'second', pg_temp.accept(gen_random_uuid(), 1)), 'and trying to answer it says what a review that doesn''t exist would');
select is(pg_temp.as_(:'second', format('select count(*) from public.assignments where submission = %L', :'p1')), '1', 'and sees nobody else''s assignment');

select tests.clear_authentication();
select pg_temp.seat(:'p1', :'idle', :'rev') as idle_seat \gset
select is(pg_temp.as_(:'second', format('select count(*) from public.paper_reviews(%L)', :'p1')), '2', 'nothing says that somebody else has yet to submit');
select is(pg_temp.as_(:'idle', pg_temp.reads(:'p1')), 'nothing', 'and they read nothing until they do');

-- A review that only answers what is for editors
select tests.clear_authentication();
select pg_temp.answered(:'p2', :'writer', :'rev', :'full_answers') as p2_review \gset
update public.review_answers set audience = 'editors' where version in (select id from public.review_versions where review = :'p2_review');
select pg_temp.answered(:'p2', :'second', :'rev', :'full_answers') as p2_other \gset
select is(pg_temp.as_(:'second', pg_temp.sees(:'p2', :'p2_review')), 'no name|hidden|more for editors', 'a review only for editors shows none of its answers');
select is(pg_temp.as_(:'second', format('select jsonb_array_length(answers) from public.paper_reviews(%L) where id = %L', :'p2', :'p2_review')), '0', 'not even that they are empty');

-- ---- While it is answered ----------------------------------------------------------------
select is(pg_temp.as_(:'ae', pg_temp.accept(:'other', 1)), 'transferred', 'one is accepted');
select is(pg_temp.as_(:'writer', pg_temp.sees(:'p1', :'other')), 'no name|hidden|Fine+Sound|more for editors', 'which other reviewers aren''t told');
select is(pg_temp.as_(:'ae', pg_temp.improve(:'review', 1)), '', 'another is sent back');
select is(pg_temp.as_(:'second', pg_temp.sees(:'p1', :'review')), 'nothing', 'and other reviewers can''t read it');
select is(pg_temp.as_(:'writer', pg_temp.sees(:'p1', :'other')), 'no name|hidden|Fine+Sound|more for editors', 'though its writer still reads theirs');
select is(pg_temp.as_(:'writer', pg_temp.save(:'review', 2, jsonb_build_object(:'q_text', 'Better'))), '3', 'its writer improves it');
select is(pg_temp.as_(:'second', pg_temp.sees(:'p1', :'review')), 'nothing', 'which nobody sees');
select is(pg_temp.as_(:'writer', pg_temp.submit(:'review', 3)), '2', 'until they submit it again');
select is(pg_temp.as_(:'second', pg_temp.sees(:'p1', :'review')), 'no name|hidden|Better', 'and then other reviewers read the new version');
select is(pg_temp.as_(:'ae', pg_temp.withhold(:'review', 2, false)), 'recorded', 'it is withheld');
select is(pg_temp.as_(:'second', pg_temp.sees(:'p1', :'review')), 'nothing', 'and other reviewers no longer read it');
select is(pg_temp.as_(:'writer', pg_temp.sees(:'p1', :'other')), 'nothing', 'nor its writer theirs');
select is(pg_temp.as_(:'writer', pg_temp.reads(:'p1')), 'Better', 'but still their own');

-- ---- When things change --------------------------------------------------------------------
select tests.clear_authentication();
insert into public.conflicts (submissionid, scholarid) values (:'p2', :'second');
select is(pg_temp.as_(:'second', pg_temp.reads(:'p2')), 'nothing', 'someone who declares a conflict reads none');
select is(pg_temp.as_(:'writer', format('select conflicted from public.paper_reviews(%L) where id = %L', :'p2', :'p2_other')), 'false', 'which other reviewers aren''t told');
select is(pg_temp.as_(:'ae', format('select count(*) from public.paper_reviews(%L)', :'p2')), '0', 'an associate editor of another paper reads none of this one');
select tests.clear_authentication();
delete from public.conflicts where submissionid = :'p2';
delete from public.assignments where submission = :'p2' and scholar = :'second';
select is(pg_temp.as_(:'second', pg_temp.reads(:'p2')), 'Fine|Sound|Secret', 'someone no longer on the paper reads only their own');

-- ---- What the venue chooses ------------------------------------------------------------------
select tests.clear_authentication();
select is(pg_temp.as_(:'admin', format($$with u as (update public.venues set reviewers_named = true, reviewer_label_set = 'animals' where id = %L returning 1) select count(*) from u$$, :'ven')), '1', 'an admin shows names and changes the labels');
select is(pg_temp.as_(:'second', format($$with u as (update public.venues set reviews_separate = true where id = %L returning 1) select count(*) from u$$, :'ven')), '0', 'which nobody else can');
select tests.clear_authentication();
select pg_temp.seat(:'p2', :'second', :'rev') as again \gset
update public.reviews set assignment = :'again' where id = :'p2_other';
select is(pg_temp.as_(:'second', pg_temp.sees(:'p2', :'p2_review')), 'no name|hidden|more for editors', 'someone who was told their name was hidden stays hidden');
select tests.clear_authentication();
select pg_temp.answered(:'p2', :'idle', :'rev', :'full_answers') as named_review \gset
select matches(pg_temp.label_of(:'p2', :'idle'), '^numbers ', 'a paper that has labels keeps to their set');
select is(pg_temp.as_(:'second', pg_temp.sees(:'p2', :'named_review')), :'idle' || '|told|Fine+Sound|more for editors', 'and someone told that it would be shown is named');
select is(pg_temp.as_(:'idle', format('select named from public.my_reviews(%L)', :'p2')), 'true', 'as they are told');
select tests.clear_authentication();
update public.venues set reviewers_named = false where id = :'ven';
select is(pg_temp.as_(:'second', pg_temp.sees(:'p2', :'named_review')), 'no name|hidden|Fine+Sound|more for editors', 'hiding names again hides theirs at once');
select tests.clear_authentication();
update public.venues set reviews_separate = true where id = :'ven';
select is(pg_temp.as_(:'second', pg_temp.reads(:'p2')), 'Fine|Sound|Secret', 'keeping reviews separate leaves a reviewer with their own');
select is(pg_temp.as_(:'editor', format('select count(*) from public.paper_reviews(%L)', :'p2')), '3', 'but editors with all of them');
select tests.clear_authentication();
select pg_temp.answered(:'p3', :'writer', :'rev', :'full_answers') as p3_review \gset
select matches(pg_temp.label_of(:'p3', :'writer'), '^animals ([1-9]|1[0-9]|2[0-6])$', 'a paper with no labels uses the new set');
update public.venues set reviews_separate = false where id = :'ven';
select pg_temp.answered(:'p3', :'second', :'rev', :'full_answers') as p3_other \gset
select is(pg_temp.as_(:'second', pg_temp.sees(:'p3', :'p3_review')), 'nothing', 'someone told that theirs waits for a decision still has that');
select is(pg_temp.as_(:'writer', format('select separate from public.my_reviews(%L)', :'p3')), 'true', 'as they are told');
select is(pg_temp.as_(:'writer', pg_temp.sees(:'p3', :'p3_other')), 'no name|hidden|Fine+Sound|more for editors', 'and others are as they were told');

-- ---- Revisions -----------------------------------------------------------------------------------
select tests.clear_authentication();
select pg_temp.paper('First, revised', :'ven', :'stype', :'author', :'authoradmin', :'editor') as r2 \gset
select pg_temp.paper('First, again', :'ven', :'stype', :'author', :'authoradmin', :'editor') as r3 \gset
update public.submissions set previous = :'p1' where id = :'r2';
update public.submissions set previous = :'r2' where id = :'r3';
select pg_temp.seat(:'r3', :'second', :'rev') as r3_seat \gset
select is(pg_temp.label_of(:'r3', :'second'), :'second_label', 'a returning reviewer keeps their label, even past a version they didn''t review');
select tests.create_scholar('rv_new' || n || '@test.local') as made from generate_series(1, 12) n;
select pg_temp.seat(:'r3', s.id, :'rev') from public.scholars s where s.email like 'rv_new%@test.local';
select is((select count(*)::int from public.reviewer_labels where submission = :'r3' and label_set = 'numbers'), 13, 'everyone new gets one from the set the paper started with');
select is(
	(select count(*)::int from public.reviewer_labels a join public.reviewer_labels b on a.label_set = b.label_set and a.item = b.item and a.scholar <> b.scholar
	where a.submission = :'r3' and b.submission in (:'p1', :'r2', :'r3')), 0, 'and none that anyone had on an earlier version'
);
select is((select count(*)::int from public.reviewer_labels where submission = :'r3' and item between 1 and 9), 7, 'single digits go first');
select is((select count(*)::int from public.reviewer_labels where submission = :'r3' and item between 10 and 99), 6, 'and then two');
select tests.create_scholar('rv_more' || n || '@test.local') as made from generate_series(1, 28) n;
select pg_temp.seat(:'p3', s.id, :'rev') from public.scholars s where s.email like 'rv_more%@test.local';
select is((select count(distinct item)::int from public.reviewer_labels where submission = :'p3' and item <= 26), 26, 'every animal is used');
select is((select count(*)::int from public.reviewer_labels where submission = :'p3' and item between 27 and 52), 4, 'before any is used twice');
update public.submissions set previous = :'r3' where id = :'p1';
select pg_temp.seat(:'r2', :'second', :'rev') as r2_seat \gset
select is(pg_temp.label_of(:'r2', :'second'), :'second_label', 'versions that link in a circle do no harm');

-- Paid or not, someone whose review is withheld stops reading the others'
select is(pg_temp.as_(:'writer', format('select count(*) from public.paper_reviews(%L)', :'p2')), '3', 'a reviewer reads the others''');
select is(pg_temp.as_(:'editor', pg_temp.withhold(:'p2_review', 1, true)), 'transferred', 'theirs is withheld, but paid for');
select is(pg_temp.as_(:'writer', format('select count(*) from public.paper_reviews(%L)', :'p2')), '1', 'and then they read only their own');

-- ---- Export and erasure ------------------------------------------------------------------------------
select is(pg_temp.as_(:'idle', $$select jsonb_array_length(public.export_scholar_data() -> 'reviewer_labels')$$), '2', 'someone''s data includes what they are called');
select tests.clear_authentication();
select pg_temp.label_of(:'p2', :'idle') as idle_label \gset
select public.forget_scholar(:'idle');
select is((select count(*)::int from public.reviewer_labels where scholar = :'idle'), 0, 'erasing someone takes their name off it');
select is(
	pg_temp.as_(:'second', format($$select label_set || ' ' || label_item || ' ' || hidden from public.paper_reviews(%L) where id = %L$$, :'p2', :'named_review')),
	:'idle_label' || ' true', 'but other reviewers still see the label, and not that they are gone'
);

select * from finish();
rollback;
