-- Recommending, releasing and reading a decision about a paper reviewed here (#59, #298): that nobody
-- learns of one before it is released, and what each person reads after. See
-- schemas/paper_decisions.sql and decision_release.sql.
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
select tests.create_scholar('dr_steward@test.local', true) as steward \gset
select tests.create_scholar('dr_admin@test.local') as admin \gset
select tests.create_scholar('dr_authoradmin@test.local') as authoradmin \gset
select tests.create_scholar('dr_editor@test.local') as editor \gset
select tests.create_scholar('dr_ae@test.local') as ae \gset
select tests.create_scholar('dr_author@test.local') as author \gset
select tests.create_scholar('dr_writer@test.local') as writer \gset
select tests.create_scholar('dr_second@test.local') as second \gset
select tests.create_scholar('dr_idle@test.local') as idle \gset
select tests.create_scholar('dr_outsider@test.local') as outsider \gset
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
set hosting_enabled = true, manuscript_id_pattern = 'DR-{year}-{number}', hosts_reviews = true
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

create function pg_temp.settle () returns void language plpgsql as $$
begin
	set constraints all immediate;
	set constraints all deferred;
end;
$$;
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
	set constraints all immediate;
	set constraints all deferred;
	perform tests.clear_authentication();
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
	perform pg_temp.settle();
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
	perform pg_temp.settle();
	perform tests.clear_authentication();
	return _id;
end;
$$;
create function pg_temp.label_of (_paper uuid, _who uuid) returns text language sql security definer as $$
	select label_set || ' ' || item from public.reviewer_labels where submission = _paper and scholar = _who
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;


create function pg_temp.saves (_paper uuid, _revision integer, _choice uuid, _letter text, _note text default '') returns text language sql as $$
	select format('select revision from public.save_decision(%L, %s, %L, %L, %L)', _paper, _revision, _choice, _letter, _note)
$$;
create function pg_temp.recommends (_paper uuid, _revision integer) returns text language sql as $$
	select format('select public.recommend_decision(%L, %s)::text', _paper, _revision)
$$;
create function pg_temp.versions (_paper uuid) returns uuid[] language sql security definer as $$
	select public._versions_to_release(_paper)
$$;
create function pg_temp.releases (_paper uuid, _revision integer, _versions uuid[] default null) returns text language sql as $$
	select format('select public.release_decision(%L, %s, %L::uuid[])::text', _paper, _revision, coalesce(_versions, pg_temp.versions(_paper)))
$$;
-- What someone reads of a decision: outcome, name, letter, terms, whether they learn who, and the reviews
create function pg_temp.decided (_paper uuid) returns text language sql as $$
	select format($q$select string_agg(concat_ws('|', outcome, name, letter, revision_type, revision_cost, case when decider is not null then 'who' end,
		(select string_agg((select string_agg(a ->> 'answer', '+') from jsonb_array_elements(r -> 'answers') a), ',' order by r ->> 'label_item') from jsonb_array_elements(reviews) r)), ' / ')
		from public.paper_decisions(%L)$q$, _paper)
$$;
create function pg_temp.previewed (_paper uuid) returns text language sql as $$
	select format('select reviews::text from public.decision_preview(%L)', _paper)
$$;
create function pg_temp.warned (_paper uuid) returns text language sql as $$
	select format($q$select improving || ' ' || reviewers || ' ' || (select coalesce(string_agg(key || ':' || value, ',' order by key), '') from jsonb_each_text(warnings) where value <> '0')
		from public.decision_preview(%L)$q$, _paper)
$$;
create function pg_temp.mailed () returns text language sql security definer as $$
	select coalesce(string_agg(event || ':' || split_part(split_part(email, '@', 1), '_', 2), ',' order by event, email), '')
	from public.emails where event in ('DecisionReleased', 'DecisionToReviewer', 'ReviewNotNeeded', 'DecisionRecommended', 'DecisionToClose', 'ReviewInvitationCancelled')
$$;
create function pg_temp.stage (_paper uuid) returns text language sql security definer as $$
	select stage || ' ' || offers_closed from public.submissions where id = _paper
$$;
create function pg_temp.convo (_paper uuid) returns uuid language sql security definer as $$
	select id from public.paper_conversations where submission = _paper and kind = 'reviewers'
$$;
create function pg_temp.post (_c uuid, _body text) returns text language sql as $$
	select format('select case when public.post_message(%L, %L) is not null then ''sent'' end', _c, _body)
$$;
create function pg_temp.needs (_venue uuid) returns text language sql as $$
	select format('select string_agg(title || '':'' || need, '','' order by title, need) from public.papers_needing_attention(%L)', _venue)
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

select tests.create_scholar('dr_third@test.local') as third \gset
select tests.create_scholar('dr_asked@test.local') as asked \gset
select jsonb_build_object(:'q_text', 'Fine work', :'q_scale', 'Sound', :'q_secret', 'Secret') as full_answers \gset
select id as accept from public.venue_decisions where venueid = :'ven' and name = 'Accept' \gset
select id as minor from public.venue_decisions where venueid = :'ven' and name = 'Minor revisions' \gset
select id as rejecting from public.venue_decisions where venueid = :'ven' and name = 'Reject' \gset
select id as desk from public.venue_decisions where venueid = :'ven' and outcome = 'desk_reject' \gset
update public.venue_decisions set revision_type = null where id = :'minor';
update public.roles set decision_part = 'recommends' where id = :'aes';
update public.roles set people_needed = 4 where id = :'rev';

select pg_temp.paper('Decided', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p1 \gset
select pg_temp.seat(:'p1', :'ae', :'aes');
select pg_temp.seat(:'p1', :'idle', :'rev') as idle_seat \gset
select pg_temp.as_(:'idle', format('select count(*) from public.start_review(%L)', :'idle_seat'));
select pg_temp.answered(:'p1', :'writer', :'rev', :'full_answers') as r_writer \gset
select pg_temp.answered(:'p1', :'second', :'rev', jsonb_build_object(:'q_text', 'Weak work')) as r_second \gset
select pg_temp.answered(:'p1', :'third', :'rev', jsonb_build_object(:'q_text', 'Rude work')) as r_third \gset
select is(pg_temp.as_(:'editor', pg_temp.withhold(:'r_third', 1, false)), 'recorded', 'one review is withheld');
select is(pg_temp.as_(:'editor', format('select count(*) from public.invite_to_review(%L, %L, %L, now() + interval ''9 days'')', :'p1', :'rev', :'asked')), '1', 'and someone is invited');
select pg_temp.convo(:'p1') as c \gset
delete from public.emails;

-- ---- Who can write one -------------------------------------------------------------
select is(pg_temp.as_(who, format('select part from public.my_decision(%L)', :'p1')), part, format('%s: %s', name, part))
from (values
	(:'editor'::uuid, 'the editor', 'decides'), (:'admin', 'an admin', 'decides'), (:'ae', 'an Associate Editor', 'recommends'),
	(:'writer', 'a reviewer', 'nothing'), (:'author', 'an author', 'nothing'), (:'authoradmin', 'an author who is an admin', 'nothing'),
	(:'steward', 'a steward', 'nothing'), (:'outsider', 'an outsider', 'nothing')
) t (who, name, part);
select is(pg_temp.as_(who, pg_temp.saves(:'p1', 0, :'accept', 'Hi')), '42501', format('%s can''t write one', name))
from (values (:'writer'::uuid, 'a reviewer'), (:'author', 'an author'), (:'authoradmin', 'an author who is an admin'), (:'outsider', 'an outsider'), (null, 'nobody signed out')) t (who, name);
select is(pg_temp.as_(:'ae', pg_temp.saves(:'p1', 0, :'accept', 'Draft letter', 'I trust them')), '1', 'an Associate Editor writes one');
select is(pg_temp.as_(:'ae', pg_temp.saves(:'p1', 0, :'accept', 'Again')), 'RR050', 'a stale save is refused');
select is(pg_temp.as_(:'ae', pg_temp.saves(:'p1', 1, :'desk', 'x')), 'RR100', 'rejecting without review isn''t a choice');
select is(pg_temp.as_(:'editor', format('select letter || revision from public.my_decision(%L)', :'p1')), '0', 'nobody else reads what they are writing');
select is(pg_temp.as_(:'editor', format('select count(*) from public.paper_recommendations(%L)', :'p1')), '0', 'until they recommend it');
select is(pg_temp.as_(:'ae', pg_temp.releases(:'p1', 1)), '42501', 'they can''t release it');
select is(pg_temp.as_(:'editor', pg_temp.recommends(:'p1', 1)), '42501', 'and an editor doesn''t recommend to themselves');
select is(pg_temp.as_(:'ae', pg_temp.recommends(:'p1', 1)), '', 'they recommend it');
select is(pg_temp.mailed(), 'DecisionRecommended:editor', 'only its editor is told');
select is(pg_temp.as_(:'ae', pg_temp.recommends(:'p1', 1)), '', 'saying the same again');
select is(pg_temp.mailed(), 'DecisionRecommended:editor', 'tells nobody');
select is(pg_temp.as_(who, format('select string_agg(name || ''|'' || letter || ''|'' || note, '','') from public.paper_recommendations(%L)', :'p1')), reads, format('%s reads: %s', name, reads))
from (values
	(:'editor'::uuid, 'the editor', 'Accept|Draft letter|I trust them'), (:'admin', 'an admin', 'Accept|Draft letter|I trust them'),
	(:'ae', 'its writer', 'Accept|Draft letter|I trust them'), (:'writer', 'a reviewer', 'nothing'), (:'author', 'an author', 'nothing'),
	(:'authoradmin', 'an author who is an admin', 'nothing'), (:'outsider', 'an outsider', 'nothing')
) t (who, name, reads);
select matches(pg_temp.as_(:'editor', pg_temp.needs(:'ven')), 'Decided:recommended', 'it needs the editor''s attention');
select doesnt_match(pg_temp.as_(:'ae', pg_temp.needs(:'ven')), 'recommended', 'and not its writer''s');
-- Someone else who recommends, on the paper only for this check
select pg_temp.seat(:'p1', :'third', :'aes') as other_seat \gset
select is(pg_temp.as_(:'third', format('select part from public.my_decision(%L)', :'p1')), 'recommends', 'someone else can recommend too');
select is(pg_temp.as_(:'third', format('select count(*) from public.paper_recommendations(%L)', :'p1')), '0', 'but can''t read another''s recommendation');
delete from public.assignments where id = :'other_seat';
select is(pg_temp.as_(who, format('select count(*) from public.%I', tab)), '42501', format('%s can''t read %s directly', who_name, tab))
from (values (:'editor'::uuid, 'an editor'), (:'author', 'an author')) a (who, who_name),
	(values ('decision_drafts'), ('decision_recommendations'), ('released_decisions'), ('released_reviews')) b (tab);

-- ---- Before release ----------------------------------------------------------------
select is(pg_temp.as_(who, pg_temp.decided(:'p1')), 'nothing', format('%s learns of no decision', name))
from (values (:'author'::uuid, 'an author'), (:'writer', 'a reviewer'), (:'editor', 'the editor')) t (who, name);
select is(pg_temp.as_(who, pg_temp.previewed(:'p1')), 'nothing', format('%s gets no preview', name))
from (values (:'ae'::uuid, 'someone who only recommends'), (:'writer', 'a reviewer'), (:'author', 'an author'), (:'authoradmin', 'an author who is an admin')) t (who, name);
select is(pg_temp.as_(:'writer', pg_temp.post(:'c', 'One more thought')), 'sent', 'a reviewer writes in the discussion');
select is(pg_temp.as_(:'editor', pg_temp.warned(:'p1')), '0 3 invited:1,messages:1,too_few:2,unsubmitted:1', 'the editor is warned of anything unusual');
select is(pg_temp.as_(:'editor', format($$select string_agg(a ->> 'answer', ',' order by a ->> 'answer') || ' ' || bool_and(r ->> 'scholar' is null) || ' ' || bool_and((r ->> 'hidden')::boolean)
	from public.decision_preview(%L) p, jsonb_array_elements(p.reviews) r, jsonb_array_elements(r -> 'answers') a$$, :'p1')),
	'Fine work,Weak work true true', 'authors would read only what was for them, not the withheld review, and no names');
select pg_temp.as_(:'editor', pg_temp.previewed(:'p1')) as preview \gset

select is(pg_temp.as_(:'editor', pg_temp.releases(:'p1', 0)), 'RR050', 'nothing written can''t be released');
select pg_temp.as_(:'editor', pg_temp.saves(:'p1', 0, null, 'Dear authors'));
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p1', 1)), 'RR100', 'nor without a choice');
select pg_temp.as_(:'editor', pg_temp.saves(:'p1', 1, :'minor', 'Dear authors'));
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p1', 2)), 'RR100', 'nor a revision without its type');
select pg_temp.as_(:'editor', pg_temp.saves(:'p1', 2, :'rejecting', E' \n '));
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p1', 3)), 'RR101', 'nor without a letter');
update public.submission_types set revision_of = :'stype', submission_cost = 3, name = 'Revision' where id = :'other_type';
update public.venue_decisions set revision_type = :'other_type' where id = :'minor';
select pg_temp.as_(:'editor', pg_temp.saves(:'p1', 3, :'minor', 'Dear authors'));
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p1', 3)), 'RR050', 'nor an earlier revision than the last');
select is(pg_temp.as_(:'editor', pg_temp.improve(:'r_second', 1)), '', 'the editor asks for a review to be improved');
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p1', 4)), 'RR102', 'which has to be settled first');
select pg_temp.as_(:'second', pg_temp.save(:'r_second', 2, jsonb_build_object(:'q_text', 'Weak work, sadly')));
select pg_temp.versions(:'p1') as stale \gset
select is(pg_temp.as_(:'second', pg_temp.submit(:'r_second', 3)), '2', 'its writer improves it');
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p1', 4, :'stale')), 'RR103', 'a review the editor hasn''t read can''t go out');
select is(pg_temp.as_(who, pg_temp.releases(:'p1', 4)), '42501', format('%s can''t release it', name))
from (values (:'writer'::uuid, 'a reviewer'), (:'author', 'an author'), (:'authoradmin', 'an author who is an admin'), (:'outsider', 'an outsider')) t (who, name);
select is(pg_temp.stage(:'p1'), 'checked ' || (select offers_closed from public.submissions where id = :'p1'), 'and it is still being reviewed');

-- ---- Releasing ---------------------------------------------------------------------
select pg_temp.as_(:'editor', pg_temp.previewed(:'p1')) as preview \gset
delete from public.emails;
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p1', 4)), '', 'the editor releases it');
select is(pg_temp.stage(:'p1'), 'decided true', 'it is decided, and closed to volunteers');
select is(pg_temp.mailed(),
	'DecisionReleased:authoradmin,DecisionReleased:author,DecisionToReviewer:second,DecisionToReviewer:third,DecisionToReviewer:writer,ReviewInvitationCancelled:asked,ReviewNotNeeded:idle',
	'everyone is told once');
select is((select count(*)::integer from public.emails where event = 'DecisionReleased' and args::text ~ 'revision|Dear'), 0, 'authors aren''t emailed what was decided');
select is((select count(*)::integer from public.assignments where id = :'idle_seat'), 0, 'whoever hadn''t submitted is off the paper');
select is((select count(*)::integer from public.assignments where submission = :'p1' and scholar = :'ae' and approved), 1, 'the Associate Editor stays');
select is((select count(*)::integer from public.decision_drafts where submission = :'p1'), 0, 'nothing half written is left');
select is(pg_temp.balance(:'idle'), 0, 'and they aren''t paid');
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p1', 4)), 'RR070', 'it can''t be released twice');
select is((select to_char(due_at at time zone 'utc', 'YYYY-MM-DD HH24:MI:SS') from public.released_decisions where submission = :'p1'), to_char((now() at time zone 'utc')::date + 30, 'YYYY-MM-DD') || ' 23:59:59', 'the revision is due at the end of a day');

-- ---- Reading -----------------------------------------------------------------------
select is(pg_temp.as_(who, format('select replace(replace(d, ''Fine work,Weak work, sadly'', ''REVIEWS''), ''Weak work, sadly,Fine work'', ''REVIEWS'') from (%s) x (d)', pg_temp.decided(:'p1'))), reads, format('%s reads: %s', name, reads))
from (values
	(:'author'::uuid, 'an author', 'revise|Minor revisions|Dear authors|Revision|3|REVIEWS'),
	(:'authoradmin', 'an author who is an admin', 'revise|Minor revisions|Dear authors|Revision|3|REVIEWS'),
	(:'editor', 'the editor', 'revise|Minor revisions|Dear authors|Revision|3|who|REVIEWS'),
	(:'ae', 'the Associate Editor', 'revise|Minor revisions|Dear authors|Revision|3|who|REVIEWS'),
	(:'writer', 'a reviewer', 'revise|Minor revisions|Dear authors|Revision|3'),
	(:'third', 'someone whose review was withheld', 'revise|Minor revisions'),
	(:'idle', 'someone who never submitted', 'nothing'), (:'asked', 'someone invited', 'nothing'),
	(:'steward', 'a steward', 'nothing'), (:'outsider', 'an outsider', 'nothing')
) t (who, name, reads);
select is(pg_temp.as_(null, pg_temp.decided(:'p1')), '42501', 'nobody signed out reads any');
-- Someone who recommends and assigns nobody, and a reviewer whose role recommends too
update public.roles set approver = :'top' where id = :'rev';
select is(pg_temp.as_(:'ae', format('select replace(replace(d, ''Fine work,Weak work, sadly'', ''REVIEWS''), ''Weak work, sadly,Fine work'', ''REVIEWS'') from (%s) x (d)', pg_temp.decided(:'p1'))), 'revise|Minor revisions|Dear authors|Revision|3|REVIEWS', 'someone who recommends reads what authors do, even if they assign nobody');
update public.roles set decision_part = 'recommends' where id = :'rev';
select is(pg_temp.as_(:'writer', pg_temp.decided(:'p1')), 'revise|Minor revisions|Dear authors|Revision|3', 'someone who reviewed it reads what the venue lets reviewers read');
select is(pg_temp.as_(:'third', pg_temp.decided(:'p1')), 'revise|Minor revisions', 'and no more if theirs was withheld');
update public.roles set approver = :'aes', decision_part = 'none' where id = :'rev';
select is(pg_temp.as_(:'author', format('select reviews::text from public.paper_decisions(%L)', :'p1')), :'preview', 'authors read exactly what was previewed');
select is(pg_temp.as_(:'author', pg_temp.reads(:'p1')), 'nothing', 'and nothing by the way reviewers read reviews');
select is(pg_temp.as_(:'third', pg_temp.reads(:'p1')), 'Rude work', 'someone withheld reads only their own');
select is(pg_temp.as_(:'editor', format('select count(*) from public.decision_preview(%L)', :'p1')), '0', 'there is nothing left to preview');

-- ---- What has stopped --------------------------------------------------------------
select pg_temp.as_(:'writer', pg_temp.save(:'r_writer', 2, jsonb_build_object(:'q_text', 'Changed my mind')));
select is(pg_temp.as_(:'writer', pg_temp.submit(:'r_writer', 3)), 'RR088', 'a review can''t be revised');
select is(pg_temp.as_(:'editor', pg_temp.withhold(:'r_writer', 1, true)), 'RR104', 'or withheld');
select is(pg_temp.as_(:'editor', pg_temp.improve(:'r_writer', 1)), 'RR104', 'or returned');
select is(pg_temp.as_(:'editor', pg_temp.accept(:'r_third', 1)), 'RR104', 'nor can one that was withheld be accepted');
select is(pg_temp.as_(:'editor', format('select count(*) from public.invite_to_review(%L, %L, %L, now() + interval ''9 days'')', :'p1', :'rev', :'outsider')), 'RR104', 'nobody can be invited');
select throws_ok(format('insert into public.assignments (venue, submission, scholar, role, approved) values (%L, %L, %L, %L, true)', :'ven', :'p1', :'outsider', :'rev'), 'RR104', null, 'or assigned');
select throws_ok(format('update public.submissions set offers_closed = false where id = %L', :'p1'), 'RR104', null, 'or volunteer');
select is(pg_temp.as_(:'author', format('select public.withdraw_submission(%L)', :'p1')), 'RR058', 'its authors can''t withdraw it');
select is(pg_temp.as_(:'editor', format('select public.reject_submission(%L, ''x'', null, ''p'', ''m'')::text', :'p1')), 'RR070', 'an editor can''t reject it without review');
select is(pg_temp.as_(:'writer', pg_temp.post(:'c', 'Still here?')), 'RR097', 'the discussion is closed');
update public.venues set discuss_after_decision = true where id = :'ven';
select is(pg_temp.as_(:'writer', pg_temp.post(:'c', 'Still here?')), 'sent', 'unless the venue keeps it open');
select is(pg_temp.as_(:'author', format('select case when public.post_message(c.id, ''Why?'') is not null then ''sent'' end from public.my_conversations(%L) c', :'p1')), 'sent', 'its authors can ask about it');
select is(pg_temp.as_(:'admin', format('select public.%s ->> ''rows''', call)) ~ '"verdict": "decided"', true, name)
from (values
	(format('delete_submissions(%L, array[%L]::uuid[])', :'ven', :'p1'), 'it can''t be deleted'),
	(format('refund_submissions(%L, array[%L]::uuid[], ''p'')', :'ven', :'p1'), 'or refunded'),
	(format('set_submissions_open_to_volunteers(%L, array[%L]::uuid[], true)', :'ven', :'p1'), 'or opened to volunteers')
) t (call, name);

-- ---- What is left ------------------------------------------------------------------
select is(pg_temp.as_(:'editor', pg_temp.needs(:'ven')), 'Decided:to_answer,Decided:unread', 'the editor still has reviews to answer, and nothing else');
select is(pg_temp.as_(:'editor', pg_temp.accept(:'r_writer', 1)), 'transferred', 'one waiting can still be accepted');
select is(pg_temp.balance(:'writer'), 10, 'which pays for it');
select is(pg_temp.as_(:'editor', pg_temp.accept(:'r_writer', 1)), 'RR104', 'once');
select is(pg_temp.as_(:'editor', pg_temp.accept(:'r_second', 2)), 'transferred', 'and so can the other');
select matches(pg_temp.as_(:'writer', pg_temp.reads(:'p1')), 'Weak work, sadly', 'reviewers still read each other''s');

-- ---- Changes afterwards change nothing ---------------------------------------------
delete from public.venue_decisions where id = :'minor';
update public.submission_types set submission_cost = 9 where id = :'other_type';
update public.venues set reviewers_see = 'outcome' where id = :'ven';
select matches(pg_temp.as_(:'author', pg_temp.decided(:'p1')), '^revise\|Minor revisions\|Dear authors\|Revision\|3\|', 'removing the decision or changing the price doesn''t change one released');
select is(pg_temp.as_(:'writer', pg_temp.decided(:'p1')), 'revise|Minor revisions|Dear authors|Revision|3', 'nor does changing what reviewers see');

-- ---- What a venue lets reviewers read ------------------------------------------------
update public.venues set reviews_separate = true where id = :'ven';
create function pg_temp.ends (_name text, _see public.decision_sharing, _ven uuid, _type uuid, _a uuid, _b uuid, _editor uuid, _one uuid, _two uuid, _rev uuid, _q uuid, _choice uuid) returns uuid language plpgsql as $$
declare
	_p uuid := pg_temp.paper(_name, _ven, _type, _a, _b, _editor);
begin
	perform pg_temp.answered(_p, _one, _rev, jsonb_build_object(_q, 'From one'));
	perform pg_temp.answered(_p, _two, _rev, jsonb_build_object(_q, 'From two'));
	update public.venues set reviewers_see = _see where id = _ven;
	return _p;
end;
$$;
select pg_temp.ends('Shared', 'reviews', :'ven', :'stype', :'author', :'authoradmin', :'editor', :'writer', :'second', :'rev', :'q_text', :'accept') as p2 \gset
select is(pg_temp.as_(:'writer', pg_temp.reads(:'p2')), 'From one', 'reviews kept separate are, before a decision');
select pg_temp.as_(:'editor', pg_temp.saves(:'p2', 0, :'accept', 'Yes'));
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p2', 1)), '', 'an acceptance is released');
select matches(pg_temp.as_(:'writer', pg_temp.reads(:'p2')), '^(From one / From two|From two / From one)$', 'and open after one');
select pg_temp.ends('Letter', 'letter', :'ven', :'stype', :'author', :'authoradmin', :'editor', :'writer', :'second', :'rev', :'q_text', :'accept') as p3 \gset
select pg_temp.as_(:'editor', pg_temp.saves(:'p3', 0, :'rejecting', 'No'));
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p3', 1)), '', 'another is, where reviewers see the letter');
select is(pg_temp.as_(:'writer', pg_temp.reads(:'p3')), 'From one', 'they still read only their own review');
select is(pg_temp.as_(:'writer', pg_temp.decided(:'p3')), 'reject|Reject|No', 'and the letter');
select pg_temp.ends('Outcome', 'outcome', :'ven', :'stype', :'author', :'authoradmin', :'editor', :'writer', :'second', :'rev', :'q_text', :'accept') as p4 \gset
select pg_temp.as_(:'editor', pg_temp.saves(:'p4', 0, :'rejecting', 'No'));
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p4', 1)), '', 'another is, where they see only the outcome');
select is(pg_temp.as_(:'writer', pg_temp.decided(:'p4')), 'reject|Reject', 'which is all they read');

-- ---- Names -------------------------------------------------------------------------
create function pg_temp.names (_paper uuid) returns text language sql as $$
	select format($q$select string_agg(coalesce(r ->> 'scholar', 'label'), ',' order by r ->> 'scholar') from public.paper_decisions(%L) d, jsonb_array_elements(d.reviews) r$q$, _paper)
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;
update public.venues set anonymous_assignments = false where id = :'ven';
select is(pg_temp.as_(:'author', pg_temp.names(:'p4')), 'label,label', 'reviewers told they''d be anonymous stay so when the venue changes');
select pg_temp.paper('Open', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p5 \gset
select pg_temp.answered(:'p5', :'writer', :'rev', jsonb_build_object(:'q_text', 'Signed'));
select is(pg_temp.as_(:'writer', format('select named_to_authors::text from public.my_reviews(%L)', :'p5')), 'true', 'someone who starts now is told authors will see their name');
select pg_temp.as_(:'editor', pg_temp.saves(:'p5', 0, :'accept', 'Yes'));
select pg_temp.as_(:'editor', pg_temp.releases(:'p5', 1));
select is(pg_temp.as_(:'author', pg_temp.names(:'p5')), :'writer', 'and they do');
update public.venues set anonymous_assignments = true where id = :'ven';
select is(pg_temp.as_(:'author', pg_temp.names(:'p5')), 'label', 'unless the venue stops showing them');

-- ---- A role that decides -----------------------------------------------------------
update public.roles set decision_part = 'decides' where id = :'aes';
select pg_temp.paper('Alone', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p6 \gset
select pg_temp.seat(:'p6', :'ae', :'aes');
select pg_temp.seat(:'p6', :'editor', :'top') where not exists (select from public.assignments where submission = :'p6' and role = :'top');
insert into public.conflicts (scholarid, submissionid, reason) select :'admin', :'p6', 'Friends';
select is(pg_temp.as_(:'admin', format('select count(*) from public.my_decision(%L)', :'p6')), '0', 'an admin with a conflict has no part');
select is(pg_temp.as_(:'admin', pg_temp.saves(:'p6', 0, :'accept', 'x')), '42501', 'and can''t write a decision');
delete from public.emails;
select pg_temp.as_(:'ae', pg_temp.saves(:'p6', 0, :'accept', 'Yes'));
select is(pg_temp.as_(:'ae', pg_temp.releases(:'p6', 1)), '', 'an Associate Editor allowed to decides alone');
select is(pg_temp.mailed(), 'DecisionReleased:authoradmin,DecisionReleased:author,DecisionToClose:editor', 'and its editor is told to close it out');
select is(pg_temp.as_(:'admin', pg_temp.decided(:'p6')), 'nothing', 'someone with a conflict isn''t told what was decided');

-- ---- The other warnings -----------------------------------------------------------
update public.roles set decision_part = 'recommends' where id = :'aes';
update public.review_questions set required = false where id = :'q_text';
select pg_temp.paper('Warned', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p7 \gset
select pg_temp.seat(:'p7', :'ae', :'aes');
select pg_temp.answered(:'p7', :'writer', :'rev', jsonb_build_object(:'q_scale', 'Sound'));
select pg_temp.answered(:'p7', :'second', :'rev', jsonb_build_object(:'q_text', 'Fine'));
insert into public.conflicts (scholarid, submissionid, reason) select :'second', :'p7', 'Friends';
select is(pg_temp.as_(:'editor', pg_temp.warned(:'p7')), '0 1 conflicted:1,nothing:1,too_few:2,unrecommended:1', 'a conflict, a review with nothing for authors, and a missing recommendation');

-- ---- Erasure -----------------------------------------------------------------------
select public.forget_scholar(:'ae');
select is((select count(*)::integer from public.decision_recommendations where submission = :'p1' and writer is null), 1, 'erasing someone keeps what they recommended without their name');
select is((select count(*)::integer from public.released_decisions where submission = :'p6' and decider is null), 1, 'and what they decided');

select * from finish();
rollback;
