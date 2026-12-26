-- Drafts of papers for venues that review here, and the questions those venues ask (#59, #291).
-- A draft is readable only by the person writing it, is never written to the permanent change
-- log, and goes with their account.

--------------------------------------
-- Schema
--
-- What a venue that reviews papers here (#59) asks its authors when they submit, beyond the
-- fields every paper has: whether a study had ethics approval, which track it is for, or a
-- statement the authors must make.
create type public.submission_question_kind as enum('text', 'choice', 'statement');

alter type public.submission_question_kind OWNER to "postgres";

-- Who reads the answer once the paper is submitted: its editors, or everyone assigned to it.
create type public.submission_question_audience as enum('editors', 'assigned');

alter type public.submission_question_audience OWNER to "postgres";

create table if not exists public.submission_questions (
	id uuid default gen_random_uuid() not null primary key,
	venueid uuid not null references public.venues (id) on delete cascade,
	kind public.submission_question_kind not null,
	-- The question, or the statement authors agree to
	prompt text not null constraint submission_questions_prompt_check check (char_length(btrim(prompt)) between 1 and 1000),
	-- The answers to choose from, for a choice only
	options text[] not null default '{}'::text[],
	-- Whether a paper can be submitted without an answer
	required boolean not null default true,
	audience public.submission_question_audience not null default 'editors',
	-- The presentation order; lower rank is shown first
	rank integer not null constraint submission_questions_rank_check check (rank>=0),
	created_at timestamp with time zone default now() not null,
	constraint submission_questions_venue_rank_unique unique (venueid, rank),
	constraint submission_questions_options_check check (
		case
			when kind='choice' then cardinality(options) between 2 and 50
			and array_position(options, '') is null
			and array_position(options, null) is null
			and char_length(array_to_string(options, ''))<=5000
			else cardinality(options)=0
		end
	),
	-- A statement an author may skip is not a statement they made.
	constraint submission_questions_statement_check check (
		kind<>'statement'
		or required
	)
);

--------------------------------------
-- Security
alter table public.submission_questions OWNER to postgres;

alter table public.submission_questions ENABLE row LEVEL SECURITY;

revoke all on table public.submission_questions
from
	anon,
	authenticated,
	service_role;

grant
select
,
	insert,
	delete on table public.submission_questions to authenticated;

-- Not venueid, which would move a question to another venue, nor kind, which would leave its
-- answers meaning something else.
grant
update (prompt, options, required, audience, rank) on table public.submission_questions to authenticated;

create policy "authenticated scholars can view submission questions" on public.submission_questions for
select
	to authenticated using (true);

create policy "only admins can create submission questions" on public.submission_questions for INSERT to authenticated
with
	check (public.isAdmin (venueid));

create policy "only admins can update submission questions" on public.submission_questions
for update
	to authenticated using (public.isAdmin (venueid));

create policy "only admins can delete submission questions" on public.submission_questions for DELETE to authenticated using (public.isAdmin (venueid));

alter publication supabase_realtime
add table submission_questions;

--------------------------------------
-- Schema
--
-- A paper being written up for submission to a venue that reviews papers here (#59). Nobody but
-- the person writing it can read it: not the venue's admins, not a steward, not the co-authors.
--
-- A table of its own rather than a stage of public.submissions, so that no query over
-- submissions can return one by mistake.
--
-- Deliberately NOT audited (audit_log.sql) and NOT published to supabase_realtime. The audit
-- log keeps whole rows forever, and a draft must be deletable; a change feed would carry
-- every autosave.
create table if not exists public.submission_drafts (
	id uuid default gen_random_uuid() not null primary key,
	venue uuid not null references public.venues (id) on delete cascade,
	creator uuid not null references public.scholars (id) on delete cascade,
	submission_type uuid default null references public.submission_types (id) on delete set null,
	-- The creator's own earlier paper here that this one revises
	previous uuid default null references public.submissions (id) on delete set null,
	title text not null default '' constraint submission_drafts_title_check check (char_length(title)<=1000),
	-- The same bound as submissions.abstract
	abstract text not null default '' constraint submission_drafts_abstract_check check (char_length(abstract)<=10000),
	expertise text not null default '' constraint submission_drafts_expertise_check check (char_length(expertise)<=1000),
	note text not null default '' constraint submission_drafts_note_check check (char_length(note)<=5000),
	-- Answers to the venue's questions so far: {question id: text}. Unchecked against the
	-- questions, which can change under a draft; submitting is what checks them.
	answers jsonb not null default '{}'::jsonb constraint submission_drafts_answers_check check (
		jsonb_typeof(answers)='object'
		and octet_length(answers::text)<=200000
	),
	-- Counts saves, so that one made from a stale copy is refused rather than overwriting.
	revision integer not null default 1,
	created_at timestamp with time zone not null default now(),
	updated_at timestamp with time zone not null default now()
);

create index submission_drafts_creator_index on public.submission_drafts using btree (creator, venue);

--------------------------------------
-- Security
alter table public.submission_drafts OWNER to postgres;

alter table public.submission_drafts ENABLE row LEVEL SECURITY;

-- Starting and saving go through the functions below. service_role is given nothing: no job
-- has any business reading a draft.
revoke all on table public.submission_drafts
from
	anon,
	authenticated,
	service_role;

grant
select
,
	delete on table public.submission_drafts to authenticated;

create policy "only its creator can view a draft" on public.submission_drafts for
select
	to authenticated using (
		creator=(
			select
				auth.uid ()
		)
	);

create policy "only its creator can delete a draft" on public.submission_drafts for DELETE to authenticated using (
	creator=(
		select
			auth.uid ()
	)
);

--------------------------------------
-- Functions
-- create_submission_draft: start a paper at a venue that reviews papers here.
create or replace function public.create_submission_draft (_venue uuid) returns uuid language plpgsql security definer
set
	search_path='' as $function$
declare
	_caller uuid := (select auth.uid());
	_id uuid;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if public.isVenueInactive(_venue) then
		raise exception 'This venue is inactive' using errcode = 'RR028';
	end if;
	if not exists (select from public.venues where id = _venue and hosts_reviews) then
		raise exception 'This venue does not review papers here' using errcode = 'RR047';
	end if;
	-- Enough for anyone writing papers, and a limit on what a script can fill the table with.
	perform pg_advisory_xact_lock(hashtextextended('submission_drafts' || _caller::text, 0));
	if (select count(*) from public.submission_drafts where creator = _caller and venue = _venue) >= 20 then
		raise exception 'Too many drafts at this venue' using errcode = 'RR048';
	end if;
	insert into public.submission_drafts (venue, creator)
	values (_venue, _caller)
	returning id into _id;
	return _id;
end;
$function$;

alter function public.create_submission_draft (uuid) OWNER to "postgres";

revoke
execute on function public.create_submission_draft (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.create_submission_draft (uuid) to authenticated;

-- save_submission_draft: replace a draft's contents, given the revision they were edited from.
-- Works whatever has become of the venue, so that nobody loses what they are typing.
create or replace function public.save_submission_draft (
	_draft uuid,
	_revision integer,
	_title text,
	_abstract text,
	_expertise text,
	_note text,
	_answers jsonb,
	_submission_type uuid default null,
	_previous uuid default null
) returns table (
	revision integer,
	updated_at timestamp with time zone
) language plpgsql security definer
set
	search_path='' as $function$
declare
	_caller uuid := (select auth.uid());
	_row public.submission_drafts;
begin
	-- One answer for a draft that is gone and one that is somebody else's.
	select * into _row from public.submission_drafts d
	where d.id = _draft and d.creator = _caller
	for update;
	if not found then
		raise exception 'Draft not found' using errcode = 'RR049';
	end if;
	if _row.revision <> _revision then
		raise exception 'This draft was changed somewhere else' using errcode = 'RR050';
	end if;
	if _submission_type is not null and not exists (
		select from public.submission_types t where t.id = _submission_type and t.venue = _row.venue
	) then
		raise exception 'That submission type is not this venue''s';
	end if;
	if _previous is not null and not exists (
		select from public.submissions s
		where s.id = _previous and s.venue = _row.venue and _caller = any (s.authors)
	) then
		raise exception 'That is not an earlier submission of yours here';
	end if;
	return query
	update public.submission_drafts d
	set
		title = _title,
		abstract = _abstract,
		expertise = _expertise,
		note = _note,
		answers = _answers,
		submission_type = _submission_type,
		previous = _previous,
		revision = d.revision + 1,
		updated_at = now()
	where d.id = _draft
	returning d.revision, d.updated_at;
end;
$function$;

alter function public.save_submission_draft (
	uuid,
	integer,
	text,
	text,
	text,
	text,
	jsonb,
	uuid,
	uuid
) OWNER to "postgres";

revoke
execute on function public.save_submission_draft (
	uuid,
	integer,
	text,
	text,
	text,
	text,
	jsonb,
	uuid,
	uuid
)
from
	public,
	anon,
	service_role;

grant
execute on function public.save_submission_draft (
	uuid,
	integer,
	text,
	text,
	text,
	text,
	jsonb,
	uuid,
	uuid
) to authenticated;

--------------------------------------
-- Venue questions are settings, so their changes are logged like any other. Drafts are not.
create or replace trigger submission_questions_audit
after insert or update or delete on public.submission_questions for each row
execute function public.log_audit_event ();

--------------------------------------
-- Erasure deletes drafts, and the data export includes them.
create or replace function public.forget_scholar (_scholar uuid) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_placeholder text := 'erased-' || _scholar || '@invalid';
	_emails int;
	_copied int;
	_audit int;
	_old_email text;
	-- How many ORCID mirror rows went with them. Always 0 or 1; reported because the
	-- receipt is what an erasure request is answered with.
	_orcid integer := 0;
begin
	if _scholar is null then
		raise exception 'forget_scholar requires a scholar id';
	end if;

	-- Captured BEFORE the scholars row below is scrubbed. Mail where this scholar was
	-- merely copied, or was the person replies went to, is reachable only by address:
	-- emails.cc and emails.reply_to hold addresses, and neither is matched by the
	-- scholar/sender scrub further down.
	select email into _old_email from public.scholars where id = _scholar;

	-- The identity behind the account. The row stays so the foreign keys hold, but
	-- nothing in it points at a person any more, and the credentials are destroyed
	-- so the account cannot be used again.
	update auth.users
	set
		email = _placeholder,
		phone = null,
		encrypted_password = null,
		raw_user_meta_data = '{}'::jsonb,
		raw_app_meta_data = '{}'::jsonb,
		confirmation_token = '',
		recovery_token = '',
		email_change = ''
	where id = _scholar;

	-- ORCID is the login identity; `status` is free text the scholar wrote about
	-- themselves and can name anyone.
	update public.scholars
	set
		name = null,
		email = null,
		orcid = null,
		-- Erasure destroys the identity, so it must destroy the privilege with it. A
		-- tombstone that is still a steward appears on the public /about list as
		-- "anonymous", still satisfies isSteward(), and would satisfy set_steward's
		-- last-steward guard on behalf of a uuid nobody can sign into — letting the
		-- last real steward be demoted while nobody is left who can act.
		steward = false,
		-- Emptied rather than nulled: `status` is NOT NULL. It is free text the
		-- scholar wrote about themselves and can name anyone, so it has to go.
		status = '',
		-- The same holds for what they said they can evaluate.
		topics = '',
		methods = '',
		available = false
	where id = _scholar;

	-- What they wrote when offering to review: free text, like the status, about a paper.
	-- The offers themselves stay, as the rest of their assignments do.
	delete from public.offer_expertise e using public.assignments a
	where e.assignment = a.id and a.scholar = _scholar;

	-- Papers they had begun and not submitted. Nobody else has ever seen them.
	delete from public.submission_drafts where creator = _scholar;

	-- The verification email itself. It is attributed to NOBODY — null scholar, null sender,
	-- so that no branch of the emails SELECT policy matches it and the requester cannot read
	-- the token back out of `args` — which means the redaction pass below, keyed on exactly
	-- those two columns, has never touched it. An erased scholar's unverified candidate
	-- address therefore survived in `email`, and the raw verification URL in `args`,
	-- indefinitely. email_verifications.email_id is what makes it findable (#27).
	--
	-- Runs BEFORE the delete below, because it reads the row being deleted.
	update public.emails
	set
		email = _placeholder,
		args = '[]'::jsonb
	where
		id in (
			select email_id from public.email_verifications
			where scholar = _scholar and email_id is not null
		);

	-- A pending verification holds an address that was never even confirmed.
	delete from public.email_verifications where scholar = _scholar;

	-- The ORCID mirror: a cached copy of their name's worth of public record --
	-- affiliation, keywords, recent publications. A hard DELETE rather than a scrub,
	-- and the one table here that gets one, because it is DERIVED: nothing references
	-- it and it can be rebuilt by re-fetching, so there is no reason to keep a husk.
	--
	-- The foreign key is ON DELETE CASCADE and that is NOT enough on its own. Erasure
	-- anonymises the scholar row in place rather than deleting it, so no cascade ever
	-- fires -- the same reason email_verifications is deleted by hand above.
	--
	-- The scholars UPDATE below nulls `orcid`, which is what stops the row coming back:
	-- claim_orcid_refresh skips a scholar with no iD, and the edge function re-reads the
	-- iD before writing, so a batch claimed moments before this runs writes nothing.
	with dropped as (
		delete from public.orcid_profiles where scholar = _scholar returning 1
	) select count(*) into _orcid from dropped;

	-- Queued and sent mail carries the address and, in `args`, rendered values that
	-- can include their name. The row stays as evidence that a message was sent;
	-- its contents do not.
	update public.emails
	set
		email = _placeholder,
		subject = null,
		message = null,
		args = '[]'::jsonb,
		-- Mail addressed TO this scholar may also have copied others and named a third
		-- party as its reply address. Neither belongs to the erased scholar, but both are
		-- contents of a message whose contents are being destroyed.
		cc = null,
		reply_to = null
	where scholar = _scholar or sender = _scholar;
	get diagnostics _emails = row_count;

	-- Mail about SOMEBODY ELSE that merely copied this scholar, or that replied to them.
	-- The rest of the row belongs to other people and stays; only this scholar's address
	-- leaves it. Without this pass an erased address survived indefinitely in notices about
	-- other scholars — the exact thing erasure exists to prevent.
	if _old_email is not null then
		update public.emails
		set
			cc = nullif(array_remove(cc, _old_email), '{}'::text[]),
			-- One address, or several joined by commas (venue_reply_to): the others stay.
			reply_to = nullif(array_to_string(array(
				select u.address
				from unnest(string_to_array(reply_to, ', ')) with ordinality as u (address, position)
				where lower(u.address) <> lower(_old_email)
				order by u.position
			), ', '), '')
		where (cc is not null and _old_email = any (cc))
			or lower(_old_email) = any (string_to_array(lower(reply_to), ', '));
		get diagnostics _copied = row_count;

		-- A venue may have named their address as one of its own. With none left, its replies go
		-- back to its first admin.
		update public.venues
		set reply_emails = array(
			select u.address
			from unnest(reply_emails) with ordinality as u (address, position)
			where lower(u.address) <> lower(_old_email)
			order by u.position
		)
		where lower(_old_email) = any (string_to_array(lower(array_to_string(reply_emails, ',')), ','));
	else
		_copied := 0;
	end if;

	-- audit_log keeps WHOLE rows, so every edit this scholar's profile ever
	-- received contains their name and address. Scrub the payloads and the actor,
	-- leaving which table changed and when — the append-only guard permits exactly
	-- this much and nothing more.
	perform set_config('app.erasure', 'on', true);

	update public.audit_log
	set
		before = case when before is not null then '{}'::jsonb end,
		after = case when after is not null then '{}'::jsonb end
	where tbl = 'scholars' and row_id = _scholar;
	get diagnostics _audit = row_count;

	update public.audit_log set actor = null where actor = _scholar;

	-- token_events.actor is the only field here that names a person; the ownership
	-- columns are left untouched, because the ledger is reconstructed from them.
	update public.token_events set actor = null where actor = _scholar;

	perform set_config('app.erasure', '', true);

	insert into public.erasures (subject, completed_at)
	values (_scholar, now())
	on conflict (subject) do update set completed_at = now();

	return jsonb_build_object(
		'scholar', _scholar,
		'emails_scrubbed', _emails,
		-- Reported separately from emails_scrubbed: these rows were not scrubbed, only
		-- de-addressed, and the receipt should not imply that mail about other people was
		-- emptied out.
		'emails_uncopied', _copied,
		'audit_payloads_scrubbed', _audit,
		'orcid_profile_deleted', _orcid
	);
end;
$$;

create or replace function public.export_scholar_data (_scholar uuid default null) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_target uuid := coalesce(_scholar, _caller);
	_target_email text;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if _target <> _caller and not public.isSteward() then
		raise exception 'You can only export your own data' using errcode = 'RR006';
	end if;

	-- Resolved once rather than per row: emails.cc holds addresses, not ids.
	select email into _target_email from public.scholars s where s.id = _target;

	return jsonb_build_object(
		'exported_at', now(),
		'scholar', (select to_jsonb(s) from public.scholars s where s.id = _target),
		'volunteering', (select coalesce(jsonb_agg(to_jsonb(v)), '[]'::jsonb) from public.volunteers v where v.scholarid = _target),
		'submissions', (select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) from public.submissions x where _target = any (x.authors)),
		-- Only their writer may read drafts, so an export a steward runs for someone gets null.
		'submission_drafts', case when _target = _caller then
			(select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) from public.submission_drafts d where d.creator = _target) end,
		'assignments', (select coalesce(jsonb_agg(to_jsonb(a)), '[]'::jsonb) from public.assignments a where a.scholar = _target),
		-- What they said they could evaluate when offering, kept apart from the assignment.
		'offer_expertise', (select coalesce(jsonb_agg(to_jsonb(e)), '[]'::jsonb)
			from public.offer_expertise e join public.assignments a on a.id = e.assignment where a.scholar = _target),
		'conflicts', (select coalesce(jsonb_agg(to_jsonb(c)), '[]'::jsonb) from public.conflicts c where c.scholarid = _target),
		'supported_proposals', (select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) from public.supporters p where p.scholarid = _target),
		'thanks_written', (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.thanks t where t.author = _target),
		'transactions', (select coalesce(jsonb_agg(to_jsonb(t) order by t.seq), '[]'::jsonb) from public.transactions t
			where t.creator = _target or t.from_scholar = _target or t.to_scholar = _target),
		'tokens_held', (select coalesce(jsonb_object_agg(currency, n), '{}'::jsonb)
			from (select currency, count(*) as n from public.tokens where scholar = _target group by currency) c),
		-- The ledger makes this possible for the first time: before token_events
		-- there was no record of where a scholar's tokens had been.
		'token_history', (select coalesce(jsonb_agg(to_jsonb(e) order by e.seq), '[]'::jsonb)
			from public.token_events e where e.scholar = _target or e.prev_scholar = _target),
		-- Addressed to them, or copied on it. `m.scholar` names only the To recipient, so
		-- before the cc branch a scholar's own export said nothing about notices they
		-- actually received. SECURITY DEFINER, so this scan is not limited by the emails
		-- SELECT policy — which is what lets it report mail the scholar received but cannot
		-- read the row for. Still only the event and the time: the export says what
		-- arrived, not what it said.
		'emails_received', (select coalesce(jsonb_agg(jsonb_build_object('event', m.event, 'time_sent', m.time_sent)), '[]'::jsonb)
			from public.emails m
			where m.scholar = _target
				or (_target_email is not null and m.cc is not null and _target_email = any (m.cc))),
		-- Which notices they have silenced. Small, but it is a preference they set, and so
		-- part of what the platform holds about them.
		'notification_settings', (select coalesce(jsonb_agg(to_jsonb(n)), '[]'::jsonb)
			from public.notification_settings n where n.scholar = _target),
		-- The ORCID mirror. Arguably redundant -- it is a copy of their own public ORCID
		-- record, which they can get from ORCID -- but the promise is everything the
		-- platform holds about them, the platform holds this, and an export that quietly
		-- omitted a section their profile page displays would be a broken promise found
		-- by whoever compared the two.
		'orcid_profile', (select to_jsonb(p) from public.orcid_profiles p where p.scholar = _target)
	);
end;
$$;
