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

insert into public.tokens (venue, currency) select :'ven', :'cur' from generate_series(1, 500);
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
	select format('select public.release_decision(%L, %s, %L::uuid[], ''{role} {title}'', ''Mint {shortfall}'') ->> ''status''', _paper, _revision, coalesce(_versions, pg_temp.versions(_paper)))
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
	from public.emails where event in ('DecisionReleased', 'DecisionToReviewer', 'ReviewNotNeeded', 'DecisionRecommended', 'DecisionToClose', 'ReviewInvitationCancelled', 'DecisionCorrected', 'DecisionChanged', 'DecisionCorrectedByOther')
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
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p1', 4)), 'paid', 'the editor releases it');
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
select is(pg_temp.as_(:'editor', pg_temp.needs(:'ven')), 'Decided:unread', 'the editor has nothing left to answer');
select is(pg_temp.balance(who), paid, format('%s was paid %s', name, paid))
from (values (:'writer'::uuid, 'a reviewer who was waiting', 10), (:'second', 'so was another,', 10), (:'third', 'someone whose review was withheld unpaid', 0)) t (who, name, paid);
select is((select string_agg(completed::text, ',') from public.assignments where submission = :'p1' and scholar = :'ae'), 'true', 'and whoever recommended is paid too');
select is(pg_temp.as_(:'editor', pg_temp.accept(:'r_writer', 1)), 'RR104', 'nobody is paid again');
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
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p2', 1)), 'paid', 'an acceptance is released');
select matches(pg_temp.as_(:'writer', pg_temp.reads(:'p2')), '^(From one / From two|From two / From one)$', 'and open after one');
select pg_temp.ends('Letter', 'letter', :'ven', :'stype', :'author', :'authoradmin', :'editor', :'writer', :'second', :'rev', :'q_text', :'accept') as p3 \gset
select pg_temp.as_(:'editor', pg_temp.saves(:'p3', 0, :'rejecting', 'No'));
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p3', 1)), 'paid', 'another is, where reviewers see the letter');
select is(pg_temp.as_(:'writer', pg_temp.reads(:'p3')), 'From one', 'they still read only their own review');
select is(pg_temp.as_(:'writer', pg_temp.decided(:'p3')), 'reject|Reject|No', 'and the letter');
select pg_temp.ends('Outcome', 'outcome', :'ven', :'stype', :'author', :'authoradmin', :'editor', :'writer', :'second', :'rev', :'q_text', :'accept') as p4 \gset
select pg_temp.as_(:'editor', pg_temp.saves(:'p4', 0, :'rejecting', 'No'));
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p4', 1)), 'paid', 'another is, where they see only the outcome');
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
select is(pg_temp.as_(:'ae', pg_temp.releases(:'p6', 1)), 'nothing', 'an Associate Editor allowed to decides alone');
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

-- ---- What releasing would pay --------------------------------------------------------
create function pg_temp.work (_paper uuid) returns text language sql as $$
	select format($q$select coalesce((select string_agg(concat_ws(' ', w ->> 'role_name', w ->> 'work', w ->> 'amount'), ',' order by w ->> 'role_name', w ->> 'amount') from jsonb_array_elements(work) w), 'none') || ' editors:' || coalesce(editor_pay::text, 'no')
		from public.decision_preview(%L)$q$, _paper)
$$;
create function pg_temp.reserve (_ven uuid) returns integer language sql security definer as $$
	select count(*)::integer from public.tokens where venue = _ven
$$;
create function pg_temp.mints () returns text language sql security definer as $$
	select coalesce(string_agg(purpose, ','), '') from public.transactions where status = 'proposed' and purpose like 'Mint %'
$$;
create function pg_temp.seat_for (_paper uuid, _who uuid) returns uuid language sql security definer as $$
	select id from public.assignments where submission = _paper and scholar = _who
$$;
create function pg_temp.finishes (_paper uuid, _pay uuid[], _remove uuid[], _messages jsonb default null) returns text language sql as $$
	select format('select public.release_decision(%L, 1, %L::uuid[], ''{role} {title}'', ''Mint {shortfall}'', true, %L, %L, %L) ->> ''status''', _paper, pg_temp.versions(_paper), _pay, _remove, _messages)
$$;
create function pg_temp.closes (_paper uuid, _pay uuid[], _remove uuid[]) returns text language sql as $$
	select format('select public.close_submission(%L, %L, %L, ''p'', ''Mint {shortfall}'') ->> ''status''', _paper, _pay, _remove)
$$;
create function pg_temp.status_of (_paper uuid) returns text language sql security definer as $$
	select status || ' ' || stage || ' ' || (select count(*) from public.released_decisions where submission = _paper) from public.submissions where id = _paper
$$;
create function pg_temp.latest (_paper uuid) returns bigint language sql security definer as $$
	select max(id) from public.released_decisions where submission = _paper
$$;
create function pg_temp.corrects (_paper uuid, _revision integer, _previous bigint default null, _messages jsonb default null) returns text language sql as $$
	select format('select public.correct_decision(%L, %s, %s, %L)::text', _paper, _revision, coalesce(_previous, pg_temp.latest(_paper)), _messages)
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;
select tests.clear_authentication();
delete from public.emails;
update public.review_questions set required = true where id = :'q_text';
update public.venues set reviewers_see = 'reviews' where id = :'ven';
update public.compensation set amount = 7 where submission_type = :'stype' and role = :'aes';
update public.compensation set amount = 3 where submission_type = :'stype' and role = :'top';
select pg_temp.paper('Finishing', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p8 \gset
select pg_temp.seat(:'p8', :'editor', :'top') where not exists (select from public.assignments where submission = :'p8' and role = :'top');
select pg_temp.seat(:'p8', :'ae', :'aes') as ae8 \gset
select pg_temp.seat(:'p8', :'idle', :'rev') as idle8 \gset
select pg_temp.answered(:'p8', :'writer', :'rev', jsonb_build_object(:'q_text', 'Good')) as r8 \gset
select is(pg_temp.as_(:'editor', pg_temp.work(:'p8')), 'Associate Editor 7,Reviewer review 10 editors:3', 'the editor sees what each person''s work would pay, without whoever leaves');
select is(pg_temp.as_(:'admin', pg_temp.work(:'p8')), 'Associate Editor 7,Reviewer review 10 editors:no', 'an admin who isn''t its editor can''t close it out');
select is(pg_temp.as_(:'ae', pg_temp.work(:'p8')), 'nothing', 'someone who only recommends sees none of it');
-- Without a decision nothing closes
select is(pg_temp.as_(:'editor', pg_temp.closes(:'p8', array[pg_temp.assignment_of(:'r8'), :'ae8'::uuid], array[:'idle8'::uuid])), 'RR105', 'a paper can''t be closed out without a decision');
select is(pg_temp.as_(:'editor', format('select public.mark_submission_done(%L, ''p'', ''m'') ->> ''status''', :'p8')), 'RR105', 'or marked done');
select is(pg_temp.as_(:'editor', format('select public.close_submissions(%L, %L, false, ''p'', ''m'') -> ''rows'' -> 0 ->> ''verdict''', :'ven', array[:'p8']::uuid[])), 'undecided', 'or closed with others');
select is(pg_temp.as_(:'editor', format('select count(*) from public.bulk_emails(%L, %L, ''closePayNobody'')', :'ven', array[:'p8']::uuid[])), '0', 'nor is anyone said to be told that it was');
select is(pg_temp.as_(:'editor', format('select count(*) from public.scholar_tasks() where submission = %L', :'p8')), '0', 'so it isn''t ready to close');
-- Anything wrong with the payments but a shortage stops the release
select pg_temp.as_(:'editor', pg_temp.saves(:'p8', 0, :'accept', 'Yes'));
select is(pg_temp.as_(:'editor', pg_temp.finishes(:'p8', array[pg_temp.assignment_of(:'r8')], '{}')), 'P0001', 'closing has to account for everyone');
select is(pg_temp.as_(:'editor', pg_temp.finishes(:'p8', array[:'ae8'::uuid], array[pg_temp.assignment_of(:'r8')])), 'RR094', 'nobody who submitted a review is removed unpaid');
select is(pg_temp.status_of(:'p8'), 'reviewing checked 0', 'and then nothing is released');
select tests.clear_authentication();
select is(pg_temp.mailed(), '', 'and nobody is told');
-- In one step
select is(pg_temp.as_(:'editor', pg_temp.finishes(:'p8', array[pg_temp.assignment_of(:'r8')], array[:'ae8'::uuid], '{"AssignmentClosedUnpaid": {"subject": "Hello", "body": "Thanks anyway"}}')), 'completed', 'the editor releases it and closes it out');
select is(pg_temp.status_of(:'p8'), 'done decided 1', 'it is decided and done');
select is((select count(*)::integer from public.transactions where submission = :'p8' and status = 'approved' and to_scholar is not null), 2, 'its reviewer and its editor are paid');
select is((select string_agg(outcome::text, ',') from public.review_decisions where review = :'r8'), 'accepted', 'the review is accepted, once');
select is((select count(*)::integer from public.assignments where id = :'ae8'), 0, 'whoever the editor said didn''t do theirs is removed');
select is((select count(*)::integer from public.emails where event = 'AssignmentClosedUnpaid' and scholar = :'ae'), 1, 'and told');
select is(pg_temp.as_(:'editor', pg_temp.closes(:'p8', '{}', '{}')), 'P0001', 'it can''t be closed again');

-- Another editor is told that there's something to close only if there is
select tests.clear_authentication();
delete from public.emails;
select pg_temp.paper('Two editors', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p12 \gset
select pg_temp.seat(:'p12', :'editor', :'top') where not exists (select from public.assignments where submission = :'p12' and role = :'top');
select pg_temp.seat(:'p12', :'admin', :'top');
select pg_temp.as_(:'editor', pg_temp.saves(:'p12', 0, :'accept', 'Yes'));
select is(pg_temp.as_(:'editor', pg_temp.finishes(:'p12', '{}', '{}')), 'completed', 'one of two editors releases a decision and closes the paper');
select is(pg_temp.told('DecisionToClose'), '', 'and the other isn''t asked to close it');

-- ---- A venue short of tokens ----------------------------------------------------------
select tests.clear_authentication();
select pg_temp.paper('Short', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p9 \gset
select pg_temp.seat(:'p9', :'editor', :'top') where not exists (select from public.assignments where submission = :'p9' and role = :'top');
select pg_temp.seat(:'p9', :'ae', :'aes') as ae9 \gset
select pg_temp.answered(:'p9', :'writer', :'rev', jsonb_build_object(:'q_text', 'Good')) as r9 \gset
select pg_temp.as_(:'ae', pg_temp.saves(:'p9', 0, :'accept', 'Take it'));
select pg_temp.as_(:'ae', pg_temp.recommends(:'p9', 1));
select is(pg_temp.as_(:'editor', pg_temp.work(:'p9')), 'Associate Editor recommendation 7,Reviewer review 10 editors:3', 'a recommendation is work that releasing pays for');
select tests.clear_authentication();
delete from public.tokens where venue = :'ven' and id not in (select id from public.tokens where venue = :'ven' limit 12);
delete from public.transactions where status = 'proposed';
select pg_temp.balance(:'writer') as had \gset
select pg_temp.as_(:'editor', pg_temp.saves(:'p9', 0, :'accept', 'Yes'));
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p9', 1)), 'insufficient', 'a venue short of tokens');
select is(pg_temp.status_of(:'p9'), 'reviewing decided 1', 'still releases its decision');
select is(pg_temp.mints(), 'Mint 5', 'asks once for what is missing');
select is(pg_temp.balance(:'writer'), :had, 'and pays nobody');
select is((select count(*)::integer from public.review_decisions where review = :'r9'), 0, 'so the review still waits');
select is(pg_temp.as_(:'editor', pg_temp.closes(:'p9', array[pg_temp.assignment_of(:'r9'), :'ae9'::uuid], '{}')), 'insufficient', 'nor can it be closed yet');
select tests.clear_authentication();
insert into public.tokens (venue, currency) select :'ven', :'cur' from generate_series(1, 100);
select is(pg_temp.as_(:'editor', pg_temp.closes(:'p9', array[:'ae9'::uuid], array[pg_temp.assignment_of(:'r9')])), 'RR094', 'its reviewer still can''t be removed unpaid');
select is(pg_temp.as_(:'editor', pg_temp.closes(:'p9', array[pg_temp.assignment_of(:'r9'), :'ae9'::uuid], '{}')), 'completed', 'closing accepts the review and pays for it once there are enough');
select is(pg_temp.balance(:'writer'), :had + 10, 'which pays its writer once');
select is((select string_agg(outcome::text, ',') from public.review_decisions where review = :'r9'), 'accepted', 'and accepts it once');

-- ---- Work the decider can't approve -------------------------------------------------
select tests.clear_authentication();
update public.roles set decision_part = 'decides' where id = :'aes';
update public.roles set approver = :'top' where id = :'rev';
select pg_temp.paper('Limited', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p10 \gset
select pg_temp.seat(:'p10', :'editor', :'top') where not exists (select from public.assignments where submission = :'p10' and role = :'top');
select pg_temp.seat(:'p10', :'ae', :'aes') as ae10 \gset
select pg_temp.answered(:'p10', :'writer', :'rev', jsonb_build_object(:'q_text', 'Good')) as r10 \gset
select is(pg_temp.as_(:'ae', pg_temp.work(:'p10')), 'none editors:no', 'someone who decides isn''t shown work they can''t approve');
select pg_temp.as_(:'ae', pg_temp.saves(:'p10', 0, :'accept', 'Yes'));
select is(pg_temp.as_(:'ae', pg_temp.finishes(:'p10', array[pg_temp.assignment_of(:'r10'), :'ae10'::uuid], '{}')), 'P0001', 'and can''t close the paper out');
select is(pg_temp.as_(:'ae', pg_temp.releases(:'p10', 1)), 'nothing', 'releasing pays for none of it');
select is((select count(*)::integer from public.review_decisions where review = :'r10'), 0, 'which waits for the editor');
select tests.clear_authentication();
update public.compensation set amount = null where submission_type = :'stype' and role = :'rev';
select pg_temp.paper('Unpriced', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p11 \gset
select pg_temp.answered(:'p11', :'writer', :'rev', jsonb_build_object(:'q_text', 'Good'));
select pg_temp.as_(:'editor', pg_temp.saves(:'p11', 0, :'accept', 'Yes'));
select is(pg_temp.as_(:'editor', pg_temp.releases(:'p11', 1)), 'unpriced', 'a role with no pay set doesn''t stop a release');
select is(pg_temp.status_of(:'p11'), 'reviewing decided 1', 'which happened');
select tests.clear_authentication();
select pg_temp.paper('Unpriced too', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p14 \gset
select pg_temp.seat(:'p14', :'editor', :'top') where not exists (select from public.assignments where submission = :'p14' and role = :'top');
select pg_temp.answered(:'p14', :'writer', :'rev', jsonb_build_object(:'q_text', 'Good')) as r15 \gset
select pg_temp.as_(:'editor', pg_temp.saves(:'p14', 0, :'accept', 'Yes'));
select is(pg_temp.as_(:'editor', pg_temp.finishes(:'p14', array[pg_temp.assignment_of(:'r15')], '{}')), 'unpriced', 'or one that would close the paper too');
select is(pg_temp.status_of(:'p14'), 'reviewing decided 1', 'which is released and stays open');
select tests.clear_authentication();
update public.compensation set amount = 10 where submission_type = :'stype' and role = :'rev';

-- ---- Correcting --------------------------------------------------------------------
create function pg_temp.reasons (_paper uuid) returns text language sql as $$
	select format('select string_agg(concat_ws(''|'', name, letter, reason, jsonb_array_length(reviews)), '' / '') from public.paper_decisions(%L)', _paper)
$$;
create function pg_temp.money () returns integer language sql security definer as $$
	select count(*)::integer from public.transactions
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;
select pg_temp.latest(:'p8') as first8 \gset
select pg_temp.money() as before \gset
select is(pg_temp.as_(who, format('select part || '' '' || open from public.my_decision(%L)', :'p8')), part, format('%s: %s', name, part))
from (values (:'editor'::uuid, 'the editor', 'decides true'), (:'writer', 'a reviewer', 'nothing'), (:'author', 'an author', 'nothing')) t (who, name, part);
select is(pg_temp.as_(:'author', pg_temp.saves(:'p8', 0, :'rejecting', 'Yes!')), '42501', 'an author can''t correct it');
select is(pg_temp.as_(:'editor', pg_temp.saves(:'p8', 0, :'rejecting', 'We were wrong', ' ')), '1', 'the editor starts a correction, though the paper is done');
select is(pg_temp.as_(:'author', pg_temp.reasons(:'p8')), 'Accept|Yes|1', 'its authors see nothing of it yet');
select is(pg_temp.as_(:'editor', pg_temp.corrects(:'p8', 1)), 'RR107', 'which needs a reason');
select is(pg_temp.as_(:'editor', pg_temp.saves(:'p8', 1, :'rejecting', 'We were wrong', 'Wrong paper')), '2', 'and is given one');
select is(pg_temp.as_(:'editor', pg_temp.corrects(:'p8', 1)), 'RR050', 'an old copy isn''t sent');
select is(pg_temp.as_(:'editor', pg_temp.corrects(:'p8', 2, 1)), 'RR106', 'nor one written about another decision');
select is(pg_temp.as_(:'author', pg_temp.corrects(:'p8', 2)), '42501', 'nor by an author');
select tests.clear_authentication();
update public.venues set reviewers_see = 'outcome' where id = :'ven';
delete from public.emails;
select is(pg_temp.as_(:'editor', pg_temp.corrects(:'p8', 2)), '', 'then it is corrected');
select is(pg_temp.mailed(), 'DecisionChanged:writer,DecisionCorrected:authoradmin,DecisionCorrected:author', 'its authors are told, and its reviewers because the outcome changed');
select is((select count(*)::integer from public.emails where event = 'DecisionCorrected' and args::text ~ 'Reject|Wrong'), 0, 'but authors aren''t emailed what it is');
select is(pg_temp.as_(:'author', pg_temp.reasons(:'p8')), 'Reject|We were wrong|Wrong paper|1 / Accept|Yes|1', 'authors read both, the latest first, and why');
select is(pg_temp.as_(:'writer', pg_temp.reasons(:'p8')), 'Reject|We were wrong|Wrong paper / Accept|Yes', 'so do reviewers, as far as they could before');
select is(pg_temp.money(), :before, 'no payment changes');
select is(pg_temp.status_of(:'p8'), 'done decided 2', 'and it stays done');
select is(pg_temp.as_(:'editor', pg_temp.corrects(:'p8', 2)), 'RR050', 'it isn''t corrected twice by one click');
-- The letter alone, by someone who isn't its editor
select tests.clear_authentication();
delete from public.emails;
select pg_temp.as_(:'ae', pg_temp.saves(:'p6', 0, :'accept', 'Yes, truly', 'A typo'));
select is(pg_temp.as_(:'ae', pg_temp.corrects(:'p6', 1)), '', 'whoever decides can correct it');
select is(pg_temp.mailed(), 'DecisionCorrected:authoradmin,DecisionCorrected:author,DecisionCorrectedByOther:editor', 'which its editor is told, and reviewers aren''t when the outcome stands');
update public.roles set decision_part = 'recommends' where id = :'aes';
select is(pg_temp.as_(:'ae', format('select part || '' '' || open from public.my_decision(%L)', :'p6')), 'recommends false', 'someone who only recommends can''t');
select is(pg_temp.as_(:'ae', pg_temp.saves(:'p6', 0, :'accept', 'x', 'x')), 'RR070', 'or start one');
-- One that changes only the letter, where reviewers are told only the outcome
select tests.clear_authentication();
update public.released_decisions set reviewers_see = 'outcome' where submission = :'p9';
delete from public.emails;
select pg_temp.as_(:'editor', pg_temp.saves(:'p9', 0, :'accept', 'Yes, truly', 'A typo'));
select is(pg_temp.as_(:'editor', pg_temp.corrects(:'p9', 1)), '', 'a correction can keep the outcome');
select is(pg_temp.told('DecisionChanged'), '', 'and then nobody who reviewed it is told');
select is(pg_temp.as_(:'writer', pg_temp.reasons(:'p9')), 'Accept / Accept', 'nor can they read why, where they can''t read the letter');
-- Once there is a revision
select tests.clear_authentication();
select pg_temp.paper('Revised', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p12 \gset
select pg_temp.as_(:'editor', pg_temp.saves(:'p8', 0, :'accept', 'Yes after all', 'Again'));
select tests.clear_authentication();
update public.submissions set previous = :'p8' where id = :'p12';
select is(pg_temp.as_(:'editor', pg_temp.corrects(:'p8', 1)), 'RR070', 'nothing is corrected after its authors submit a revision');
select is(pg_temp.as_(:'editor', format('select open::text from public.my_decision(%L)', :'p8')), 'false', 'or offered to be');
select tests.clear_authentication();
update public.submissions set previous = null where id = :'p12';

-- ---- When it is time to decide --------------------------------------------------------
select doesnt_match(pg_temp.as_(:'editor', pg_temp.needs(:'ven')), 'Revised:to_decide', 'a paper without reviews isn''t ready to decide');
select pg_temp.answered(:'p12', :'writer', :'rev', jsonb_build_object(:'q_text', 'Good')) as r12 \gset
select pg_temp.seat(:'p12', :'idle', :'rev') as idle12 \gset
select doesnt_match(pg_temp.as_(:'editor', pg_temp.needs(:'ven')), 'Revised:to_decide', 'nor one still waiting for a review');
select tests.clear_authentication();
delete from public.assignments where id = :'idle12';
select matches(pg_temp.as_(:'editor', pg_temp.needs(:'ven')), 'Revised:to_decide', 'one with every review in is');
select doesnt_match(pg_temp.as_(:'writer', pg_temp.needs(:'ven')), 'to_decide', 'and only whoever decides is told');
select tests.clear_authentication();

-- ---- A paper withdrawn with a review waiting ---------------------------------------------
select pg_temp.paper('Withdrawn', :'ven', :'stype', :'author', :'authoradmin', :'editor') as p13 \gset
select pg_temp.seat(:'p13', :'editor', :'top') where not exists (select from public.assignments where submission = :'p13' and role = :'top');
select pg_temp.answered(:'p13', :'writer', :'rev', jsonb_build_object(:'q_text', 'Good')) as r13 \gset
select pg_temp.answered(:'p13', :'second', :'rev', jsonb_build_object(:'q_text', 'Rude')) as r14 \gset
select is(pg_temp.as_(:'author', format('select public.withdraw_submission(%L) is not null', :'p13')), 'true', 'its authors withdraw a paper whose reviews are waiting');
select is(pg_temp.as_(:'editor', pg_temp.closes(:'p13', array[pg_temp.assignment_of(:'r13'), pg_temp.assignment_of(:'r14')], '{}')), 'RR094', 'its reviews are still answered first');
select is(pg_temp.as_(:'editor', pg_temp.improve(:'r13', 1)), 'RR070', 'nobody is asked to improve one');
select is(pg_temp.as_(:'editor', pg_temp.accept(:'r13', 1)), 'transferred', 'but one can be accepted');
select is(pg_temp.as_(:'editor', pg_temp.withhold(:'r14', 1, false)), 'recorded', 'or withheld');
select is(pg_temp.as_(:'editor', format('select public.mark_submission_done(%L, ''p'', ''m'') ->> ''status''', :'p13')), 'completed', 'and then the paper can be closed');
select tests.clear_authentication();

-- ---- Erasure -----------------------------------------------------------------------
select public.forget_scholar(:'ae');
select is((select count(*)::integer from public.decision_recommendations where submission = :'p1' and writer is null), 1, 'erasing someone keeps what they recommended without their name');
select is((select count(*)::integer from public.released_decisions where submission = :'p6' and decider is null), 2, 'and what they decided');

select * from finish();
rollback;
