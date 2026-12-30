-- Writing and submitting reviews (#59, #296): only a review's writer reads it before it is submitted,
-- only they and whoever answers for their role read it afterward, and nobody recused reads any.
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
insert into public.compensation (submission_type, role, amount) values (:'stype', :'top', 0), (:'stype', :'aes', 0), (:'stype', :'rev', 0);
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

select pg_temp.paper('First', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p1 \gset
select pg_temp.paper('Second', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p2 \gset
delete from public.emails;
select pg_temp.seat(:'p1', :'ae', :'aes') as ae_seat \gset
select pg_temp.seat(:'p1', :'writer', :'rev') as seat \gset
select pg_temp.seat(:'p1', :'second', :'rev') as second_seat \gset
select pg_temp.seat(:'p1', :'idle', :'rev', false) as idle_seat \gset

-- ---- Starting --------------------------------------------------------------------
select is(pg_temp.as_(:'second', format('select public.start_review(%L)', :'seat')), 'RR088', 'nobody starts someone else''s review');
select is(pg_temp.as_(:'editor', format('select public.start_review(%L)', :'seat')), 'RR088', 'not even the editor');
select is(pg_temp.as_(null, format('select public.start_review(%L)', :'seat')), '42501', 'nor a visitor');
select is(pg_temp.as_(:'idle', format('select public.start_review(%L)', :'idle_seat')), 'RR088', 'someone who hasn''t said they have no conflict can''t start');
select is(pg_temp.as_(:'ae', format('select public.start_review(%L)', :'ae_seat')), 'RR089', 'nor can someone in a role with no form');
select matches(pg_temp.as_(:'writer', format('select public.start_review(%L)', :'seat')), '^[0-9a-f-]{36}$', 'someone assigned starts one');
select tests.clear_authentication();
select pg_temp.review_of(:'p1', :'writer') as review \gset
select is(pg_temp.as_(:'writer', format('select public.start_review(%L)', :'seat')), :'review', 'and starting again finds the same one');
select is(
	pg_temp.as_(:'writer', format($$select string_agg(q ->> 'prompt', '|') from public.my_reviews(%L) r, jsonb_array_elements(r.form) q$$, :'p1')),
	'Strengths?|Methods?|Editors only?', 'it asks what the form asks about this type of paper, in order'
);

-- ---- Drafts ----------------------------------------------------------------------
select is(pg_temp.as_(:'writer', pg_temp.save(:'review', 1, jsonb_build_object(:'q_text', 'Half a'))), '2', 'its writer saves it');
select is(pg_temp.as_(:'writer', pg_temp.save(:'review', 1, '{}')), 'RR050', 'but not from a stale copy');
select is(pg_temp.as_(who, pg_temp.save(:'review', 2, '{}')), 'RR090', 'nobody else saves it: ' || name)
from (values ('editor', :'editor'::uuid), ('associate editor', :'ae'), ('reviewer', :'second'), ('admin', :'admin'), ('author', :'author'), ('steward', :'steward')) x (name, who);
select is(pg_temp.as_(who, pg_temp.reads(:'p1')), 'nothing', 'nobody is told there is a draft: ' || name)
from (values ('editor', :'editor'::uuid), ('associate editor', :'ae'), ('reviewer', :'second'), ('admin', :'admin'), ('author', :'author'), ('steward', :'steward'), ('writer', :'writer')) x (name, who);
select is(pg_temp.as_(:'editor', format('select count(*) from public.my_reviews(%L)', :'p1')), '0', 'nor by asking for reviews of one''s own');
select is(pg_temp.as_(who, format('select count(*) from public.%I', tbl)), '42501', 'the tables can''t be read directly: ' || tbl)
from unnest(array['reviews', 'review_versions', 'review_answers']) tbl, unnest(array[:'writer', :'editor', :'admin']::uuid[]) who;
select is(pg_temp.as_(:'writer', format('select compensation_requested_at is null from public.assignments where id = %L', :'seat')), 'true', 'a draft asks for nothing');

-- A form changed since doesn't change it (R9)
select tests.clear_authentication();
update public.review_questions set prompt = 'Changed', required = true where id = :'q_secret';
delete from public.review_questions where id = :'q_scale';
select is(
	pg_temp.as_(:'writer', format($$select string_agg((q ->> 'prompt') || (q ->> 'required'), '|') from public.my_reviews(%L) r, jsonb_array_elements(r.form) q$$, :'p1')),
	'Strengths?true|Methods?false|Editors only?false', 'changing the form leaves a review under way as it was'
);

-- ---- Submitting ------------------------------------------------------------------
select is(pg_temp.as_(:'writer', pg_temp.save(:'review', 2, jsonb_build_object(:'q_scale', 'Sound'))), '3', 'a draft can lack a required answer');
select is(pg_temp.as_(:'writer', pg_temp.submit(:'review', 3)), 'RR091', 'but a review can''t');
select is(pg_temp.as_(:'writer', pg_temp.save(:'review', 3, jsonb_build_object(:'q_text', 'One two three four five six'))), '4', 'a draft can be over a word limit');
select is(pg_temp.as_(:'writer', pg_temp.submit(:'review', 4)), 'RR091', 'but a review can''t');
select is(pg_temp.as_(:'writer', pg_temp.save(:'review', 4, jsonb_build_object(:'q_text', 'Fine', :'q_scale', '3'))), '5', 'nor');
select is(pg_temp.as_(:'writer', pg_temp.submit(:'review', 5)), 'RR091', 'can a scale be answered with anything but a label');
select pg_temp.as_(:'writer', format('select public.request_extension(%L, now() + interval ''20 days'')', :'seat'));
select is(pg_temp.as_(:'writer', pg_temp.save(:'review', 5, jsonb_build_object(
	:'q_text', E'- One two *three* - four five\n', :'q_scale', 'Questionable', :'q_secret', 'Secret', gen_random_uuid()::text, 'Not asked'
))), '6', 'marks aren''t words');
select is(pg_temp.as_(:'writer', pg_temp.submit(:'review', 5)), 'RR050', 'what was checked is what is sent');
select is(pg_temp.as_(:'editor', pg_temp.submit(:'review', 6)), 'RR090', 'only its writer submits it');
select is(pg_temp.as_(:'writer', pg_temp.submit(:'review', 6)), '1', 'it is submitted');
select is(pg_temp.as_(:'writer', pg_temp.submit(:'review', 6)), '1', 'and a second click sends nothing more');
select tests.clear_authentication();
select is((select count(*)::int from public.review_versions where review = :'review'), 1, 'so there is one version');
select results_eq(
	$$ select kind::text, audience::text, answer, rank from public.review_answers order by position $$,
	$$ values ('text', 'authors', '- One two *three* - four five', null::int), ('scale', 'reviewers', 'Questionable', 2), ('text', 'editors', 'Secret', null) $$,
	'each answer keeps its audience, and a scale''s its rank, though the question is gone'
);
select is((select compensation_requested_at is not null from public.assignments where id = :'seat'), true, 'submitting asks to be paid');
select is((select count(*)::int from public.extension_requests where assignment = :'seat'), 0, 'and closes a request for more time');
select is(pg_temp.told('ReviewSubmitted'), 'rv_ae@test.local', 'whoever answers for the role is told');
select is((select count(*)::int from public.emails where event = 'ReviewSubmitted' and (sender is not null or args::text ~ 'Secret|writer')), 0, 'but not by whom, nor what it says');

-- ---- Reading ---------------------------------------------------------------------
select is(pg_temp.as_(who, pg_temp.reads(:'p1')), '- One two *three* - four five|Questionable|Secret', 'read in full by: ' || name)
from (values ('writer', :'writer'::uuid), ('associate editor', :'ae'), ('editor', :'editor'), ('admin', :'admin')) x (name, who);
select is(pg_temp.as_(who, pg_temp.reads(:'p1')), 'nothing', 'not read by: ' || name)
from (values ('reviewer', :'second'::uuid), ('author', :'author'), ('author who is an admin', :'authoradmin'), ('outsider', :'outsider'), ('steward', :'steward')) x (name, who);
select is(pg_temp.as_(null, pg_temp.reads(:'p1')), '42501', 'nor by a visitor');
select is(pg_temp.as_(:'editor', format($$select count(*) from public.paper_reviews(%L) r, jsonb_array_elements(r.answers) a where a ? 'rank'$$, :'p1')), '0', 'nobody is shown a rank');
select is(pg_temp.as_(:'editor', format('select count(*) from public.paper_reviews(%L)', :'p2')), '0', 'nor a review of another paper');

-- ---- Revising --------------------------------------------------------------------
select is(pg_temp.as_(:'writer', pg_temp.save(:'review', 6, jsonb_build_object(:'q_text', 'Better'))), '7', 'its writer changes it');
select is(pg_temp.as_(:'editor', pg_temp.reads(:'p1')), '- One two *three* - four five|Questionable|Secret', 'which nobody sees yet');
select tests.clear_authentication();
update public.assignments set completed = true where id = :'seat';
select is(pg_temp.as_(:'writer', pg_temp.submit(:'review', 7)), '2', 'until they submit it again, even once paid');
select is(pg_temp.as_(:'editor', pg_temp.reads(:'p1')), 'Better', 'the latest version is the one read');
select is(pg_temp.told('ReviewRevised'), 'rv_ae@test.local', 'and whoever answers for the role is told');

-- ---- Asking to be paid some other way ----------------------------------------------
select is(
	pg_temp.as_(:'second', format('select public.request_compensation(%L, %L, %L)', :'ven', (select externalid from public.submissions where id = :'p1'), :'rev')),
	'RR092', 'a reviewer with a form asks by submitting a review'
);
select isnt(
	pg_temp.as_(:'ae', format('select public.request_compensation(%L, %L, %L)', :'ven', (select externalid from public.submissions where id = :'p1'), :'aes')),
	'RR092', 'and someone without one as before'
);

-- ---- When things change ------------------------------------------------------------
select pg_temp.as_(:'second', format('select public.start_review(%L)', :'second_seat'));
select tests.clear_authentication();
select pg_temp.review_of(:'p1', :'second') as second_review \gset
select is(pg_temp.as_(:'second', pg_temp.save(:'second_review', 1, jsonb_build_object(:'q_text', 'Mine', :'q_secret', 'x'))), '2', 'someone else writes one');
select tests.clear_authentication();
delete from public.assignments where id = :'second_seat';
select is(pg_temp.as_(:'second', pg_temp.submit(:'second_review', 2)), 'RR088', 'taken off the paper, they can''t submit it');
select tests.clear_authentication();
select pg_temp.seat(:'p1', :'second', :'rev') as second_seat \gset
select is(pg_temp.as_(:'second', format('select public.start_review(%L)', :'second_seat')), :'second_review', 'put back, they carry on with it');
select tests.clear_authentication();
insert into public.conflicts (submissionid, scholarid) values (:'p1', :'second'), (:'p1', :'admin');
select is(pg_temp.as_(:'second', pg_temp.save(:'second_review', 2, '{}')), 'RR090', 'someone with a conflict can''t write');
select is(pg_temp.as_(:'second', format('select count(*) from public.my_reviews(%L)', :'p1')), '0', 'or read their own');
select is(pg_temp.as_(:'admin', pg_temp.reads(:'p1')), 'nothing', 'and an admin with one reads none');
select tests.clear_authentication();
delete from public.conflicts where submissionid = :'p1';
update public.submissions set status = 'done' where id = :'p1';
select is(pg_temp.as_(:'second', pg_temp.save(:'second_review', 2, jsonb_build_object(:'q_text', 'Kept', :'q_secret', 'x'))), '3', 'once the paper is done, what they are typing is still saved');
select is(pg_temp.as_(:'second', pg_temp.submit(:'second_review', 3)), 'RR088', 'but it can''t be submitted');
select is(pg_temp.as_(:'writer', format('select open from public.my_reviews(%L)', :'p1')), 'false', 'nor another revised');
select tests.clear_authentication();
delete from public.assignments where submission = :'p1';
select is(pg_temp.as_(:'editor', pg_temp.reads(:'p1')), 'nothing', 'someone no longer its editor stops reading reviews');
select is(pg_temp.as_(:'admin', pg_temp.reads(:'p1')), 'Better', 'but a review outlives its assignment');

-- ---- Export and erasure --------------------------------------------------------------
select is(pg_temp.as_(:'second', $$select public.export_scholar_data() -> 'reviews' -> 0 -> 'draft' ->> (public.export_scholar_data() -> 'reviews' -> 0 -> 'form' -> 0 ->> 'id')$$), 'Kept', 'someone''s data includes their drafts');
select is(pg_temp.as_(:'steward', format($$select jsonb_array_length(public.export_scholar_data(%L) -> 'reviews')$$, :'second')), '0', 'but not when a steward asks');
select is(pg_temp.as_(:'steward', format($$select (public.export_scholar_data(%L) -> 'reviews' -> 0) ? 'draft'$$, :'writer')), 'false', 'nor what they changed after submitting');
select tests.clear_authentication();
select public.forget_scholar(:'second');
select public.forget_scholar(:'writer');
select is((select count(*)::int from public.reviews where id = :'second_review'), 0, 'erasing someone deletes a review they never submitted');
select results_eq(
	format($$ select scholar is null, draft::text from public.reviews where id = %L $$, :'review'),
	$$ values (true, '{}') $$, 'and takes their name off one they did'
);

select * from finish();
rollback;
