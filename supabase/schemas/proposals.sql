--------------------------------------
-- Schema
-- Represents a proposal for a venue to be supported.
create table if not exists "public"."proposals" (
	-- The unique ID of the venue
	id uuid default "gen_random_uuid" () not null,
	-- The title of the venue
	title text default ''::"text" not null,
	-- A link to the venue's official web page
	url text default ''::"text" not null,
	-- The email addresses of editors responsible for the venue
	editors text[] default '{}'::"text" [] not null,
	-- The email addresses of minters for the new currency
	minters text[] default '{}'::"text" [] not null,
	-- The id of the existing currency to use for the venue, if any
	currency uuid,
	-- The estimated size of the research community,
	census integer not null,
	-- Whether the proposed venue should operate without payment. When true,
	-- approval skips the minter requirement and auto-creates a hidden currency.
	payment_free boolean default false not null,
	-- If set, corresponds to the venue created upon approval.
	venue uuid
);

alter table "public"."proposals" OWNER to "postgres";

alter table only "public"."proposals"
add constraint "proposals_currency_fkey" foreign KEY ("currency") references "public"."currencies" ("id");

alter table only "public"."proposals"
add constraint "proposals_venue_fkey" foreign KEY ("venue") references "public"."venues" ("id");

alter table only "public"."proposals"
add constraint "proposals_pkey" primary key ("id");

--------------------------------------
-- Security
alter table "public"."proposals" ENABLE row LEVEL SECURITY;

create policy "anyone can view proposals" on "public"."proposals" for
select
	to authenticated,
	anon using (true);

create policy "anyone can propose venues" on "public"."proposals" for INSERT to authenticated
with
	check (true);

create policy "admins can update proposals" on "public"."proposals"
for update
	to authenticated using (public.isSteward ());

create policy "admins can delete proposals" on "public"."proposals" for DELETE to authenticated using (public.isSteward ());

--------------------------------------
-- RPCs (defined in migration 20260608000000_atomic_crud.sql)
-- approve_venue_proposal: provision a whole venue from an approved proposal —
-- currency (if none was proposed), venue, editor role, editor volunteers,
-- default submission type, and default compensation — and link the proposal to
-- the new venue, all atomically, so a partial failure can't orphan records.
-- SECURITY DEFINER; stewards only. Emails to editors and supporters are
-- dispatched by the application layer from the returned ids.
create or replace function public.approve_venue_proposal (_proposal_id uuid) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_proposal public.proposals;
	_editor_ids uuid[];
	_minter_ids uuid[];
	_currency uuid;
	_venue uuid;
	_role uuid;
	_submission_type uuid;
	_editor uuid;
	_supporter_ids uuid[];
begin
	-- Only an authenticated steward may approve a proposal.
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if not public.isSteward() then
		raise exception 'Only stewards can approve venue proposals';
	end if;

	-- Load the proposal being approved.
	select * into _proposal from public.proposals where id = _proposal_id;
	if not found then
		raise exception 'Proposal not found';
	end if;

	-- Resolve the proposed editor emails to scholar ids, taking whoever has an account
	-- rather than demanding all of them. An editor who has not signed up yet was emailed an
	-- invitation when the proposal was filed and can be added later; requiring them up front
	-- would mean that invitation could only ever reach people who did not need it. At least
	-- one is a hard floor: venues_admins_check forbids a venue with no admins.
	select array_agg(id) into _editor_ids from public.scholars where email = any(_proposal.editors);
	if _editor_ids is null then
		raise exception 'No proposed editors have accounts' using errcode = 'RR014';
	end if;

	-- Determine the venue's currency, creating one if the proposal didn't name
	-- an existing currency to share.
	-- A proposal that named a currency since merged into another gets the living one.
	_currency := public._live_currency(_proposal.currency);
	if _currency is not null then
		perform public._require_live_currency(_currency);
	end if;
	if _currency is null then
		if _proposal.payment_free then
			-- A payment-free venue still needs a (hidden) currency, but no minters
			-- were proposed, so the approving steward holds it.
			_minter_ids := array[_caller];
		else
			-- Whoever has an account mints; if nobody does, the approving steward holds the
			-- currency until the venue names someone. currencies_minters_check requires at
			-- least one, and a community adopting the platform often has not found an
			-- independent minter yet — refusing the venue until it has is the barrier this
			-- replaces. The steward may also be one of the editors above, and so an admin of
			-- this venue: that overlap is permitted, for as long as the venue needs it. The
			-- venue page discloses it to everyone who is neither an admin nor a minter,
			-- which is the safeguard that replaced forbidding it.
			select array_agg(id) into _minter_ids from public.scholars where email = any(_proposal.minters);
			if _minter_ids is null then
				_minter_ids := array[_caller];
			end if;
		end if;
		insert into public.currencies (name, minters)
		values (_proposal.title || ' currency', _minter_ids)
		returning id into _currency;
	end if;

	-- Create the venue with the editors as admins. Paying venues start with a
	-- welcome amount of 10; payment-free venues grant nothing.
	insert into public.venues (title, url, admins, welcome_amount, currency, payment_free)
	values (
		_proposal.title, _proposal.url, _editor_ids,
		case when _proposal.payment_free then 0 else 10 end,
		_currency, _proposal.payment_free
	) returning id into _venue;

	-- Link the proposal to the venue it produced.
	update public.proposals set venue = _venue where id = _proposal_id;

	-- Create the default Editor role for the venue.
	insert into public.roles (venueid, invited, name, description)
	values (
		_venue, true, 'Editor',
		'Triages submissions, assigns meta-reviewers, and makes final decisions on submissions.'
	) returning id into _role;

	-- Enroll every editor as an accepted volunteer in that role.
	foreach _editor in array _editor_ids loop
		insert into public.volunteers (scholarid, roleid, active, accepted, expertise, papers)
		values (_editor, _role, true, 'accepted', '', null);
	end loop;

	-- Create the default submission type (zero cost for payment-free venues). 20 is the
	-- worked example the setup page's token planner suggests (#57): with a token worth about
	-- an hour, an editor's 1, an associate editor's 4 and three reviews at 5.
	insert into public.submission_types (venue, name, description, revision_of, submission_cost)
	values (
		_venue, 'Research Article', 'The default submission type for this venue.', null,
		case when _proposal.payment_free then 0 else 20 end
	) returning id into _submission_type;

	-- Paying venues compensate the Editor role for the default submission type.
	if not _proposal.payment_free then
		insert into public.compensation (submission_type, role, amount, rationale)
		values (
			_submission_type, _role, 1,
			'It takes some time to triage a new submission and make a decision.'
		);
	end if;

	-- Gather the proposal's supporters so the application layer can email them
	-- (alongside the editors) that the venue was approved.
	select array_agg(scholarid) into _supporter_ids from public.supporters where proposalid = _proposal_id;

	-- Return the new venue plus the ids the caller needs for notifications.
	return jsonb_build_object(
		'venue_id', _venue,
		'editor_ids', to_jsonb(_editor_ids),
		'supporter_ids', to_jsonb(coalesce(_supporter_ids, array[]::uuid[])),
		'title', _proposal.title
	);
end;
$function$;

revoke
execute on function public.approve_venue_proposal (uuid)
from
	public,
	anon;

grant
execute on function public.approve_venue_proposal (uuid) to authenticated;

--------------------------------------
-- RPC
--
-- decline_venue_proposal: tell the people a proposal was announced to that it has ended, and
-- close it -- in one transaction.
--
-- Why an RPC rather than an email followed by a delete. The proposal's listed editors are
-- plain addresses on the row (proposals.editors), not scholars, so the only way to reach them
-- is public.queue_email's `_proposal` branch, which reads the row. Emailing first and deleting
-- second means a failed delete leaves a live proposal whose editors have been told it is
-- dead; deleting first leaves nobody to address. Doing both here makes that ordering
-- impossible to get wrong.
--
-- The steward names the proposal and nothing else. The one argument ProposalDeclined renders,
-- the proposal's title, is read from the row here and the body is rendered from the registry at
-- send time, so it is escaped like every other email's. This used to take a subject and message
-- rendered by the caller -- stewards only, but a caller-authored body is exactly what the rest
-- of the pipeline refuses to accept, and there is no reason for this to be the exception.
-- Addresses come from the row and from scholars.email; the caller chooses no recipient.
create or replace function public.decline_venue_proposal (_proposal_id uuid) returns integer language plpgsql security definer
set
	"search_path" to 'public',
	'pg_temp' as $function$
declare
	_caller uuid := (select auth.uid());
	_proposal public.proposals;
	_supporters integer;
	_editors integer;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if not public.isSteward() then
		raise exception 'Only stewards can decline venue proposals';
	end if;

	select * into _proposal from public.proposals where id = _proposal_id;
	if not found then
		raise exception 'Proposal not found';
	end if;

	-- The supporters, who are scholars and so have a preference to honour.
	insert into public.emails (event, scholar, sender, venue, email, args)
	select 'ProposalDeclined', s.id, _caller, null, s.email, jsonb_build_array(_proposal.title)
	from public.supporters p
	join public.scholars s on s.id = p.scholarid
	where p.proposalid = _proposal_id
		and s.email is not null
		and public.notification_allowed(s.id, 'ProposalDeclined');

	get diagnostics _supporters = row_count;

	-- The listed editors, who are addresses rather than accounts. No preference applies:
	-- there is no scholar to hold one, which is the same reason ProposalCreatedEditors is
	-- sent to them unconditionally. Anyone listed who also supported is skipped, so a person
	-- who is both does not get two copies.
	insert into public.emails (event, scholar, sender, venue, email, args)
	select 'ProposalDeclined', null, _caller, null, e, jsonb_build_array(_proposal.title)
	from unnest(_proposal.editors) as e
	where e is not null
		and e <> ''
		and e not in (
			select s.email from public.supporters p
			join public.scholars s on s.id = p.scholarid
			where p.proposalid = _proposal_id and s.email is not null
		);

	-- Two counters rather than one: GET DIAGNOSTICS assigns an item to a variable and takes
	-- no expression, so `_count = _count + row_count` is a syntax error rather than a sum.
	get diagnostics _editors = row_count;

	delete from public.proposals where id = _proposal_id;

	return _supporters + _editors;
end;
$function$;

alter function public.decline_venue_proposal (uuid) OWNER to "postgres";

-- Explicitly revoked, not merely un-granted: Supabase's ALTER DEFAULT PRIVILEGES hands anon
-- EXECUTE on every function created in `public` at creation time.
revoke
execute on function public.decline_venue_proposal (uuid)
from
	public,
	anon;

grant
execute on function public.decline_venue_proposal (uuid) to authenticated;

grant all on table "public"."proposals" to "anon";

grant all on table "public"."proposals" to "authenticated";

grant all on table "public"."proposals" to "service_role";

alter publication supabase_realtime
add table proposals;
