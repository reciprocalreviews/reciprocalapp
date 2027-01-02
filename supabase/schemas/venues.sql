--------------------------------------
-- Schema
-- What a venue makes of the reports authors get on their PDFs (#293): whether they are told what
-- makes one hard to read, and whether they have to say they read it before submitting. Names
-- reviewers could see are always reported.
create type public.pdf_report_setting as enum('off', 'advice', 'acknowledge');

alter type public.pdf_report_setting OWNER to "postgres";

-- What authors get back when a paper is rejected without review (#295): what they paid, less what
-- its editor is paid for checking it; all of it; or nothing.
create type public.desk_reject_refund as enum('partial', 'full', 'none');

alter type public.desk_reject_refund OWNER to "postgres";

-- Where the labels that stand in for reviewers' names are drawn from (#296).
create type public.reviewer_label_set as enum('numbers', 'letters', 'animals', 'fruits');

alter type public.reviewer_label_set OWNER to "postgres";

-- What a paper's reviewers learn from its decision: which it was; its letter to the authors too; or
-- also each other's reviews, without what was only for editors.
create type public.decision_sharing as enum('reviews', 'letter', 'outcome');

alter type public.decision_sharing OWNER to "postgres";

-- When a paper's reviewers can talk to each other (paper_messages.sql): as each submits, once nobody
-- has a review outstanding, when an editor says so, or never.
create type public.discussion_opening as enum('submitted', 'complete', 'editor', 'never');

alter type public.discussion_opening OWNER to "postgres";

create table if not exists public.venues (
	-- The unique ID of the venue
	id uuid default gen_random_uuid() not null,
	-- The title of the venue
	title text default ''::text not null,
	-- The description of the venue
	description text default ''::text not null,
	-- A link to the venue's official web page
	url text default ''::text not null,
	-- An optional link to the system where the venue's reviewing happens (ScholarOne,
	-- OpenReview, ...). Assigning someone in RR only records the work for compensation, so
	-- the pages where approvers assign link here to remind them to assign the person there
	-- too, and assignees are linked here, by email and on the submission, to find the
	-- manuscript. Null when the venue has not given one.
	review_system_url text default null,
	-- Where replies to email about the venue go: an editorial office and its editor, say. All of
	-- them get each reply, though some mail apps write only to the first. Empty sends replies to
	-- the venue's first admin with a verified address (see public.venue_reply_to). Set by its
	-- admins and not confirmed, and as readable as the rest of this row.
	reply_emails text[] default '{}'::text[] not null,
	-- The editor seated on each new submission when the venue has several who could take
	-- it: an editor-in-chief with an acting editor for conflicts, say. Optional. Without
	-- one, a submission is seated only when exactly one editor could take it. Set only to
	-- someone who holds the venue's top-priority role (see venue_default_editor_is_editor),
	-- and never cleared when they pause: a paused default editor is passed over until they
	-- resume, and public._choose_editor says who takes their place meanwhile.
	default_editor uuid default null references public.scholars (id) on delete set null,
	-- A short display name, shown in the venue bar where the full title does not fit:
	-- "TOCE" for "ACM Transactions on Computing Education". Empty until a venue chooses
	-- one, in which case the title is shown instead. Unlike `slug` this is display text
	-- rather than a URL segment, so spaces, capitals and punctuation are all legitimate
	-- ("ACM TOCE", "SIGCSE TS") and nothing here has to be unique.
	short_title text default ''::text not null,
	-- The venue's web address: the path segment it is reached by, in place of its id.
	-- Null until the venue chooses one. Released the moment it is changed — nothing
	-- reserves a former address, so links to it break.
	slug text,
	-- The id of the currency the venue is currently using
	currency uuid not null,
	-- The optional amount of newly minted tokens granted to new volunteers
	welcome_amount integer not null,
	-- Whether the venue operates without payment, hiding all token, currency,
	-- cost, and compensation UI. The venue still has a (hidden) currency.
	payment_free boolean default false not null,
	-- One or more scholars who serve as admins of the venue
	admins uuid[] default '{}'::uuid[] not null,
	-- Whether the venue is active; null if so, text if not, explaining why.
	inactive text default 'This venue is being configured.'::text,
	-- Whether assignments are visible to conflicted scholars (open reviewing)
	anonymous_assignments boolean default true not null,
	-- Whether author thank-you notes to reviewers (#22) must be approved by a
	-- venue admin / editor before reviewers see them. Default on.
	vet_thanks boolean default true not null,
	-- How often, in days, to email admins and minters about this venue's
	-- unapproved proposed transactions. 0 disables reminders for this venue.
	-- The remind edge function gates by this column daily.
	transaction_reminder_frequency_days integer default 0 not null,
	-- When the most recent transaction reminder batch was sent for this venue.
	-- Null means no reminders have been sent yet.
	transaction_reminder_time timestamp with time zone,
	-- Other venues whose publications signal fit for reviewing here, one per element, each
	-- a comma-separated list of the names that venue goes by ("ACM Transactions on
	-- Computing Education, TOCE"). A volunteer whose ORCID record holds a work in one of
	-- these ranks above those with no track record when editors scout the volunteers
	-- roster. Matching is tolerant of "Proceedings of the 55th", years and abbreviations;
	-- the rules live in src/lib/data/trackRecord.ts.
	relevant_venues text[] default '{}'::text[] not null,
	-- There must be at least one admin
	constraint venues_admins_check check (cardinality(admins)>0),
	-- A display cap, not a naming rule: no lower bound, because empty is the unset
	-- state, and no format rule, because this is prose rather than an address. Twenty
	-- characters is generous for an acronym and refuses a pasted full title.
	constraint venues_short_title_check check (length(short_title)<=20),
	-- http(s) only, so never javascript:, and none of the characters that would let the
	-- value end a markdown link or an HTML attribute early: it is rendered as a link
	-- inside a localized sentence.
	constraint venues_review_system_url_check check (
		review_system_url is null
		or review_system_url~'^https?://[^[:space:]()<>"''`\\]+$'
	),
	-- Each address at least as strict as the check the `resend` function makes, which drops one
	-- it refuses. No address can hold a comma, so the list can be checked, and sent, joined by
	-- them. Mirrored by validReplyEmails in src/lib/validation.ts.
	constraint venues_reply_emails_check check (
		cardinality(reply_emails)=0
		or (
			cardinality(reply_emails)<=5
			and array_position(reply_emails, null) is null
			and length(array_to_string(reply_emails, ','))<=1000
			and array_to_string(reply_emails, ',')~'^[A-Za-z0-9_+-]+([.''][A-Za-z0-9_+-]+)*@([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}(,[A-Za-z0-9_+-]+([.''][A-Za-z0-9_+-]+)*@([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,})*$'
		)
	),
	-- Four characters minimum: three-letter acronyms are the ones most likely to be
	-- contested, and handing the first arrival a name a dozen communities have equal claim
	-- to is not a race worth running. Lowercase only, so an address is the same address
	-- however it is typed. And never a UUID's shape: the resolver decides which column to
	-- query by looking at the segment, and `[a-z][a-z0-9-]*` alone admits one.
	constraint venues_slug_check check (
		slug is null
		or (
			slug~'^[a-z][a-z0-9]*(-[a-z0-9]+)*$'
			and length(slug) between 4 and 40
			and slug!~'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
		)
	),
	-- A short list: enough for a field's venues, and too few for a pasted bibliography,
	-- which would match every volunteer and rank none.
	constraint venues_relevant_venues_check check (
		cardinality(relevant_venues)<=20
		and length(array_to_string(relevant_venues, ''))<=2000
	),
	-- Bound reminder frequency to once-a-day through every-90-days
	constraint venues_transaction_reminder_frequency_days_check check (
		transaction_reminder_frequency_days>=0
		and transaction_reminder_frequency_days<=90
	),
	-- The venue's own wording of the question a scholar answers when volunteering for a role,
	-- with {role} standing for the role's name. Null asks the default question, which lives in
	-- the locale so it can be translated; a venue rewords it for its own field's vocabulary.
	role_expertise_prompt text default null constraint venues_role_expertise_prompt_check check (
		role_expertise_prompt is null
		or char_length(btrim(role_expertise_prompt)) between 1 and 300
	),
	-- The same for the question a volunteer answers when offering to review a submission.
	offer_expertise_prompt text default null constraint venues_offer_expertise_prompt_check check (
		offer_expertise_prompt is null
		or char_length(btrim(offer_expertise_prompt)) between 1 and 300
	),
	-- Whether a steward has let this venue host reviewing here (#59), and whether its admins
	-- have chosen to. Written only by set_venue_hosting_enabled and set_venue_hosts_reviews.
	-- The choice applies to new papers: each submission records its own in `hosted`.
	hosting_enabled boolean default false not null,
	hosts_reviews boolean default false not null,
	-- For hosted papers: whether review waits until every author has paid their share.
	review_waits_for_payment boolean default true not null,
	pdf_reports public.pdf_report_setting default 'advice' not null,
	-- The editor rejecting a paper can choose otherwise for it.
	desk_reject_refund public.desk_reject_refund default 'partial' not null,
	-- Where the labels that stand in for reviewers' names come from. Papers that already have labels
	-- keep them (reviewer_labels.sql).
	reviewer_label_set public.reviewer_label_set default 'numbers' not null,
	-- Whether reviewers who have submitted see the names on each other's reviews, and whether they
	-- see those reviews only after a decision. Neither ever tells more about a review than its
	-- writer was told when they started it (reviews.sql).
	reviewers_named boolean default false not null,
	reviews_separate boolean default false not null,
	-- Once open on a paper, its discussion stays open whatever this becomes.
	discussion_opens public.discussion_opening default 'submitted' not null,
	-- Whether reviewers can still write there after a decision, until the paper is closed out.
	discuss_after_decision boolean default false not null,
	-- What reviewers who submitted can read once a decision is released.
	reviewers_see public.decision_sharing default 'reviews' not null,
	-- How many days people have to answer an invitation to review a paper here.
	reply_days integer default 7 not null constraint venues_reply_days_check check (reply_days between 1 and 60),
	-- What reviewers agree to, in Markdown. Shown with every invitation.
	reviewing_policies text default '' not null constraint venues_reviewing_policies_check check (char_length(reviewing_policies)<=20000),
	-- How hosted papers are numbered, such as `ToK-{year}-{number}`. `{number}` appears once,
	-- so that no two papers share an ID; `{year}` is optional. Mirrored by
	-- validManuscriptIDPattern in src/lib/validation.ts.
	manuscript_id_pattern text default null constraint venues_manuscript_id_pattern_check check (
		manuscript_id_pattern is null
		or (
			char_length(manuscript_id_pattern)<=40
			and char_length(manuscript_id_pattern)-char_length(replace(manuscript_id_pattern, '{number}', ''))=8
			and replace(
				replace(manuscript_id_pattern, '{number}', ''),
				'{year}',
				''
			)~'^[A-Za-z0-9._-]*$'
		)
	),
	constraint venues_hosting_check check (
		not hosts_reviews
		or (
			hosting_enabled
			and manuscript_id_pattern is not null
		)
	)
);

alter table only public.venues
add constraint venues_pkey primary key (id);

-- Globally unique, and null is not a value: a btree unique index treats nulls as distinct,
-- so every venue that has not chosen an address coexists with every other.
create unique index if not exists venues_slug_key on public.venues (slug);

alter table only public.venues
add constraint venues_currency_fkey foreign KEY (currency) references public.currencies (id);

alter table public.venues OWNER to "postgres";

--------------------------------------
-- Functions
create or replace function public.isAdmin (_venueid uuid) RETURNS boolean LANGUAGE sql SECURITY DEFINER STABLE
set
	"search_path" to '' as $$
    select ((select auth.uid()) = any((select admins from public.venues where id = _venueid)::uuid[]));
$$;

alter function public.isAdmin (_venueid uuid) OWNER to postgres;

grant all on FUNCTION public.isAdmin (_venueid uuid) to anon;

grant all on FUNCTION public.isAdmin (_venueid uuid) to authenticated;

grant all on FUNCTION public.isAdmin (_venueid uuid) to service_role;

-- Whether a venue is inactive: being configured, or closed. An inactive venue takes no new
-- work -- no submissions, no volunteers signing themselves up, no offers, no calls for volunteers, no
-- reopened volunteering -- while its admins configure it, staff its roles, and settle what is
-- already in flight (#42). The triggers that enforce that call this, so the rule has one
-- definition. Invoker, not definer: venues are world-readable, so it needs no privilege of
-- its own, and it stays out of the definer grant sweep.
create or replace function public.isVenueInactive (_venueid uuid) RETURNS boolean LANGUAGE sql SECURITY INVOKER STABLE
set
	"search_path" to '' as $$
	select coalesce((select v.inactive is not null from public.venues v where v.id = _venueid), false);
$$;

alter function public.isVenueInactive (_venueid uuid) OWNER to postgres;

-- Only the TRANSITION to active is guarded, not the state. A blanket "active implies an
-- address" constraint would be true of the data we want but false of the data we have:
-- every venue already live has no address, and such a rule would refuse every subsequent
-- edit to it — title, compensation, roles — until someone renamed it. Guarding the
-- transition asks for an address at the one moment an admin is already deciding to
-- publish, and leaves a running venue alone.
create or replace function public.venue_needs_address_to_activate () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
begin
	if new.inactive is null and old.inactive is not null and new.slug is null then
		raise exception 'A venue needs a web address before it can be activated' using errcode = 'RR016';
	end if;
	return new;
end;
$$;

alter function public.venue_needs_address_to_activate () OWNER to postgres;

create trigger venue_needs_address_to_activate
before update on public.venues for each row
execute function public.venue_needs_address_to_activate ();

-- A default editor must be someone who could edit here: an accepted, active volunteer in
-- one of the venue's top-priority roles. Checked when it is set, not afterwards. Someone
-- who later pauses or leaves stays the default, and public._choose_editor passes over them
-- until they are eligible again, so an editor-in-chief on leave need not be re-chosen.
create or replace function public.venue_default_editor_is_editor () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
begin
	if new.default_editor is not null
		and new.default_editor is distinct from (case when tg_op = 'UPDATE' then old.default_editor end)
		and not exists (
			select 1
			from public.volunteers v
			join public.roles r on r.id = v.roleid
			where r.venueid = new.id
				and r.priority = 0
				and v.scholarid = new.default_editor
				and v.active
				and v.accepted = 'accepted'
		) then
		raise exception 'The default editor must be one of the venue''s editors' using errcode = 'RR030';
	end if;
	return new;
end;
$$;

alter function public.venue_default_editor_is_editor () OWNER to postgres;

revoke
execute on function public.venue_default_editor_is_editor ()
from
	public,
	anon,
	authenticated;

create trigger venue_default_editor_is_editor
before insert or update of default_editor on public.venues for each row
execute function public.venue_default_editor_is_editor ();

-- A venue's currency is what its reserve, its prices and every payment it has made are
-- denominated in. Nothing in the app changes it, but the update policy below admits any
-- admin to any column, so one could PATCH it and strand the venue's reserve in a
-- currency the venue no longer uses. It changes in exactly one circumstance: its
-- currency is merged into another (#35), and the merger sets app.merger for the length
-- of that statement. A client cannot: PostgREST exposes no way to set a GUC.
create or replace function public.venue_currency_is_fixed () RETURNS trigger LANGUAGE plpgsql
set
	"search_path" to '' as $$
begin
	if new.currency is distinct from old.currency
		and coalesce(current_setting('app.merger', true), '') <> 'on' then
		raise exception 'A venue''s currency changes only when its currency is merged into another'
			using errcode = 'RR037';
	end if;
	return new;
end;
$$;

alter function public.venue_currency_is_fixed () OWNER to postgres;

create trigger venue_currency_is_fixed
before update of currency on public.venues for each row
execute function public.venue_currency_is_fixed ();

-- _venue_cover: everyone who could handle any paper at a venue that they aren't recused from: its
-- admins, and its active volunteers in the top role. A venue that hosts reviewing needs two, so
-- that a paper one of them wrote, or declared a conflict with, still has somebody.
create or replace function public._venue_cover (_venue uuid) returns table (scholar uuid) language plpgsql stable security definer
set
	search_path='' as $function$
begin
	return query
	select unnest(v.admins) from public.venues v where v.id = _venue
	union
	select vo.scholarid
	from public.volunteers vo
	join public.roles r on r.id = vo.roleid
	where r.venueid = _venue and r.priority = 0 and vo.active and vo.accepted = 'accepted';
end;
$function$;

alter function public._venue_cover (uuid) OWNER to "postgres";

revoke
execute on function public._venue_cover (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- venue_cover: the same, for the venue's admins and stewards. Nobody else is told: a role's
-- roster can be hidden.
create or replace function public.venue_cover (_venue uuid) returns table (scholar uuid) language plpgsql stable security definer
set
	search_path='' as $function$
begin
	if public.isAdmin(_venue) or public.isSteward() then
		return query select c.scholar from public._venue_cover(_venue) c order by 1;
	end if;
end;
$function$;

alter function public.venue_cover (uuid) OWNER to "postgres";

revoke
execute on function public.venue_cover (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.venue_cover (uuid) to authenticated;

-- set_venue_hosting_enabled: a steward lets a venue host reviewing here, or stops it. Stopping
-- also returns the venue's new papers to its own system; hosted papers under way are unaffected.
create or replace function public.set_venue_hosting_enabled (_venue uuid, _enabled boolean) returns void language plpgsql security definer
set
	search_path='' as $function$
begin
	if not public.isSteward() then
		raise exception 'Only a steward can enable hosting' using errcode = 'RR010';
	end if;
	update public.venues
	set hosting_enabled = _enabled, hosts_reviews = hosts_reviews and _enabled
	where id = _venue;
	if not found then
		raise exception 'Venue not found';
	end if;
end;
$function$;

alter function public.set_venue_hosting_enabled (uuid, boolean) OWNER to "postgres";

revoke
execute on function public.set_venue_hosting_enabled (uuid, boolean)
from
	public,
	anon,
	service_role;

grant
execute on function public.set_venue_hosting_enabled (uuid, boolean) to authenticated;

-- set_venue_hosts_reviews: an admin chooses whether new papers are reviewed here.
create or replace function public.set_venue_hosts_reviews (_venue uuid, _hosts boolean) returns void language plpgsql security definer
set
	search_path='' as $function$
declare
	_row public.venues;
begin
	if not public.isAdmin(_venue) then
		raise exception 'Only this venue''s admins can choose where reviewing happens' using errcode = 'RR006';
	end if;
	select * into _row from public.venues where id = _venue for update;
	if _hosts then
		if not _row.hosting_enabled then
			raise exception 'Hosting is not enabled for this venue' using errcode = 'RR043';
		end if;
		if _row.manuscript_id_pattern is null then
			raise exception 'Hosting needs a manuscript ID pattern' using errcode = 'RR044';
		end if;
		if (select count(*) from public._venue_cover(_venue)) < 2 then
			raise exception 'Hosting needs two people who could each handle a paper the other cannot' using errcode = 'RR045';
		end if;
		-- Reviewing here needs something to review, so a venue that has not said what it takes
		-- starts with a manuscript.
		if not exists (select from public.venue_file_kinds where venueid = _venue and not retired) then
			insert into public.venue_file_kinds (venueid, name, formats, required, audience, rank)
			values (_venue, 'Manuscript', '{pdf}', true, 'assigned', 0);
		end if;
	end if;
	update public.venues set hosts_reviews = _hosts where id = _venue;
end;
$function$;

alter function public.set_venue_hosts_reviews (uuid, boolean) OWNER to "postgres";

revoke
execute on function public.set_venue_hosts_reviews (uuid, boolean)
from
	public,
	anon,
	service_role;

grant
execute on function public.set_venue_hosts_reviews (uuid, boolean) to authenticated;

--------------------------------------
-- Security
alter table public.venues ENABLE row LEVEL SECURITY;

create policy "anyone can view venues" on public.venues for
select
	to authenticated,
	anon using (true);

create policy "only stewards can create venues" on public.venues for INSERT to authenticated
with
	check (public.isSteward ());

create policy "stewards and admins can update venues" on public.venues
for update
	to authenticated using (
		(
			public.isSteward ()
			or (
				(
					select
						auth.uid () as "uid"
				)=any (admins)
			)
		)
	);

-- No client path deletes a venue: deletion would cascade away its roles,
-- volunteers, assignments, compensation, preference levels, and thanks.
-- service_role keeps its grant for administrative and recovery work.
create policy "venues cannot be deleted" on public.venues for DELETE to authenticated using (false);

grant all on table public.venues to "anon";

grant all on table public.venues to "authenticated";

grant all on table public.venues to "service_role";

-- `grant all` above confers TABLE-level DELETE that the deny policy alone
-- cannot subtract for a caller with a permissive policy elsewhere, so remove it.
revoke delete on public.venues
from
	authenticated,
	anon;

-- Signed-in users may update every column except id, currency, hosting_enabled and
-- hosts_reviews (see the functions that write those two). A venue's currency changes
-- only through a currency merger (_finish_merger, a definer function); venue_currency_is_fixed
-- (RR037) remains as a second guard. A column-level revoke alone would be a no-op under the
-- table-wide grant, so table UPDATE is revoked and the other columns re-granted.
revoke
update on table public.venues
from
	anon,
	authenticated;

grant
update (
	title,
	description,
	url,
	welcome_amount,
	admins,
	inactive,
	anonymous_assignments,
	transaction_reminder_frequency_days,
	transaction_reminder_time,
	payment_free,
	vet_thanks,
	slug,
	short_title,
	review_system_url,
	reply_emails,
	relevant_venues,
	default_editor,
	role_expertise_prompt,
	offer_expertise_prompt,
	review_waits_for_payment,
	pdf_reports,
	desk_reject_refund,
	reviewer_label_set,
	reviewers_named,
	reviews_separate,
	discussion_opens,
	discuss_after_decision,
	reviewers_see,
	reply_days,
	reviewing_policies,
	manuscript_id_pattern
) on public.venues to authenticated;

alter publication supabase_realtime
add table venues;
