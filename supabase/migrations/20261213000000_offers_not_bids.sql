-- "Bid" becomes "offer to review" and "volunteer", in the database as in the interface. A
-- bid suggested offering a price, and, from conference systems, a near-certain assignment;
-- here a scholar steps forward and an approver decides. Everything is renamed in place, so
-- no row is lost: columns, the digest table, constraints, a policy, a trigger, and the
-- functions (renamed with ALTER so the policies and triggers that call them keep pointing
-- at them), then each function whose body names the old terms is recreated from
-- supabase/schemas/. Stored event names, notification opt-outs and the cron jobs follow.

-- Tables, columns and constraints.
alter table public.assignments rename column bid to offer;
alter table public.assignments rename constraint assignments_decline_only_bids_check to assignments_decline_only_offers_check;
alter table public.roles rename column biddable to takes_offers;
alter table public.roles rename column max_bids to max_offers;
alter table public.roles rename constraint roles_max_bids_check to roles_max_offers_check;
alter table public.submissions rename column bidding_closed to offers_closed;
alter table public.bidding_digests rename to volunteer_digests;
alter table public.volunteer_digests rename constraint bidding_digests_pkey to volunteer_digests_pkey;
alter table public.volunteer_digests rename constraint bidding_digests_scholar_fkey to volunteer_digests_scholar_fkey;
alter table public.volunteer_digests rename constraint bidding_digests_fingerprint_check to volunteer_digests_fingerprint_check;
alter table public.volunteer_digests rename constraint bidding_digests_sent_check to volunteer_digests_sent_check;
alter policy "admins, authors, assigned, and bidders can view submissions" on public.submissions rename to "admins, authors, assigned, and volunteers can view submissions";
alter trigger enforce_bid_rules on public.assignments rename to enforce_offer_rules;

-- Functions whose signatures are unchanged are renamed in place.
alter function public.bid_notice_recipients (uuid, uuid) rename to offer_notice_recipients;
alter function public.submission_bidding_closed (uuid) rename to submission_offers_closed;
alter function public.set_submission_open_for_bidding (uuid, boolean) rename to set_submission_open_to_volunteers;
alter function public.enforce_bid_rules () rename to enforce_offer_rules;
alter function public.decline_bid (uuid, text, uuid) rename to decline_offer;
alter function private.holds_unbiddable_role (uuid, uuid) rename to holds_role_without_offers;
alter function private.bidding_digest_recipients (interval) rename to volunteer_digest_recipients;
alter function public.bidding_digest_candidates (integer, integer, interval) rename to volunteer_digest_candidates;
alter function public.queue_bidding_digest (uuid, text[], text, interval) rename to queue_volunteer_digest;
alter function public.mark_bidding_digests_checked (uuid[]) rename to mark_volunteer_digests_checked;
alter function public.report_bidding_digest_backlog (interval) rename to report_volunteer_digest_backlog;
alter function public.set_submissions_open_for_bidding (uuid, uuid[], boolean) rename to set_submissions_open_to_volunteers;
alter function public.queue_call_for_bids (uuid, text) rename to queue_call_for_volunteers;
alter function public.call_for_bids_status (uuid) rename to call_for_volunteers_status;

-- These two return a column named for the limit, which CREATE OR REPLACE cannot rename.
drop function public._bid_limit (uuid, uuid);
drop function public.my_bid_budget (uuid);

create or replace function public._offer_limit (_role uuid, _scholar uuid) returns table (used integer, offer_limit integer) language sql security definer stable
set
	"search_path" to '' as $$
	select
		(
			select count(*)::integer
			from public.assignments a
			join public.submissions s on s.id = a.submission
			where a.role = r.id and a.scholar = _scholar and a.offer and s.status = 'reviewing'
		),
		r.max_offers
	from public.roles r
	where r.id = _role;
$$;
revoke
execute on function public._offer_limit (uuid, uuid)
from
	public,
	anon,
	authenticated;

-- Every function whose body changed, as supabase/schemas/ now defines it, with its grants
-- re-issued: CREATE OR REPLACE re-opens EXECUTE to anon.

create or replace function private.expertise_keys (_expertise text) returns table (ord bigint, label text, key text) language sql immutable
set
	search_path='' as $$
	select t.ord, t.label, lower(t.label)
	from (
		select u.ord, regexp_replace(u.raw, '^[[:space:]]+|[[:space:]]+$', '', 'g') as label
		from unnest(string_to_array(coalesce(_expertise, ''), ',')) with ordinality as u (raw, ord)
	) t
	where t.label <> '';
$$;

create or replace function private.holds_role_without_offers (_scholar uuid, _venue uuid) returns boolean language sql stable
set
	search_path='' as $$
	select exists (
		select 1
		from public.volunteers v
		join public.roles r on r.id = v.roleid
		where v.scholarid = _scholar
			and r.venueid = _venue
			and not r.takes_offers
			and v.accepted = 'accepted'
	);
$$;
revoke
execute on function private.holds_role_without_offers (uuid, uuid)
from
	public,
	anon,
	authenticated;

create or replace function private.volunteer_digest_recipients (_min_interval interval) returns table (
	id uuid,
	last text,
	sent_at timestamp with time zone
) language sql stable
set
	search_path='' as $$
	select s.id, d.fingerprint, d.sent_at
	from public.scholars s
	left join public.volunteer_digests d on d.scholar = s.id
	where s.available
		and s.email is not null
		and coalesce(greatest(d.sent_at, d.checked_at), '-infinity') <= now() - _min_interval
		and exists (
			select 1
			from public.volunteers v
			join public.roles r on r.id = v.roleid and r.takes_offers
			where v.scholarid = s.id and v.active and v.accepted = 'accepted'
				and not private.holds_role_without_offers (s.id, r.venueid)
		)
		and public.notification_allowed(s.id, 'VolunteerDigest');
$$;

create or replace function public.volunteer_digest_candidates (
	_limit integer default 200,
	_cap integer default 7,
	_min_interval interval default '6 days'
) returns table (
	scholar uuid,
	fingerprint text,
	total integer,
	digest jsonb
) language sql stable security definer
set
	search_path='' as $$
	with recipients as materialized (
		select r.id, r.last, r.sent_at
		from private.volunteer_digest_recipients (_min_interval) r
		order by r.sent_at nulls first, r.id
		limit _limit
	),
	open_seats as materialized (
		select
			r.id as role,
			r.name as role_name,
			r.priority as role_priority,
			ve.id as venue,
			coalesce(nullif(btrim(ve.short_title), ''), ve.title) as venue_name,
			coalesce(ve.slug, ve.id::text) as venue_path,
			sub.id as submission,
			sub.title,
			sub.expertise,
			sub.created_at,
			sub.authors,
			r.desired_assignments - (
				select count(*)
				from public.assignments a
				where a.submission = sub.id and a.role = r.id and a.approved
			) as missing
		from public.roles r
		join public.venues ve on ve.id = r.venueid and ve.inactive is null
		join public.submissions sub on sub.venue = ve.id and sub.status = 'reviewing'
			and not sub.offers_closed
		where r.takes_offers
	),
	candidates as (
		select
			rc.id as scholar,
			o.*,
			coalesce(m.matches, '{}') as matches
		from recipients rc
		join public.volunteers v on v.scholarid = rc.id and v.active and v.accepted = 'accepted'
		join open_seats o on o.role = v.roleid
		left join lateral (
			-- The submission's keywords the volunteer claims for this role, once each, in the
			-- submission's spelling and order.
			select array_agg(k.label order by k.ord) as matches
			from (
				select distinct on (sk.key) sk.key, sk.label, sk.ord
				from private.expertise_keys (o.expertise) sk
				where sk.key in (select vk.key from private.expertise_keys (v.expertise) vk)
				order by sk.key, sk.ord
			) k
		) m on true
		where o.missing > 0
			and not private.holds_role_without_offers (rc.id, o.venue)
			and not coalesce(rc.id = any (o.authors), false)
			and not exists (
				select 1 from public.conflicts c where c.submissionid = o.submission and c.scholarid = rc.id
			)
			and not exists (
				select 1 from public.assignments a where a.submission = o.submission and a.scholar = rc.id
			)
	),
	ranked as (
		select
			c.*,
			row_number() over (
				partition by c.scholar, c.role
				order by c.missing desc, cardinality(c.matches) desc, c.created_at, c.submission
			) as place,
			count(*) over (partition by c.scholar, c.role) as in_group
		from candidates c
	),
	groups as (
		select
			scholar,
			jsonb_build_object(
				'venue', venue_name,
				'path', venue_path,
				'role', role_name,
				'items', jsonb_agg(
					jsonb_build_object('title', btrim(title), 'matches', to_jsonb(matches))
					order by place
				) filter (where place <= _cap),
				'more', greatest(max(in_group) - _cap, 0)
			) as grp,
			venue_name,
			role_priority
		from ranked
		group by scholar, role, venue_name, venue_path, role_name, role_priority
	),
	sets as (
		select
			scholar,
			count(*)::integer as total,
			encode(
				sha256(convert_to(string_agg(submission::text || ':' || role::text, E'\n' order by submission::text || ':' || role::text), 'UTF8')),
				'hex'
			) as fingerprint
		from candidates
		group by scholar
	)
	select
		rc.id,
		st.fingerprint,
		coalesce(st.total, 0),
		case
			when st.fingerprint is null or st.fingerprint = rc.last then null
			else (
				select jsonb_build_object('groups', jsonb_agg(g.grp order by g.venue_name, g.role_priority))
				from groups g
				where g.scholar = rc.id
			)
		end
	from recipients rc
	left join sets st on st.scholar = rc.id
	order by rc.sent_at nulls first, rc.id;
$$;
revoke
execute on function public.volunteer_digest_candidates (integer, integer, interval)
from
	public,
	anon,
	authenticated;
grant
execute on function public.volunteer_digest_candidates (integer, integer, interval) to service_role;

create or replace function public.queue_volunteer_digest (
	_scholar uuid,
	_args text[],
	_fingerprint text,
	_min_interval interval default '6 days'
) returns integer language plpgsql security definer
set
	search_path='' as $$
declare
	_last public.volunteer_digests;
	_count integer;
begin
	if _fingerprint is null or _fingerprint !~ '^[0-9a-f]{64}$' then
		raise exception 'A SHA-256 fingerprint is required';
	end if;

	perform pg_advisory_xact_lock(hashtextextended('volunteer_digest:' || _scholar::text, 0));

	select * into _last from public.volunteer_digests where scholar = _scholar;
	if found and (_last.sent_at > now() - _min_interval or _last.fingerprint = _fingerprint) then
		return 0;
	end if;

	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'VolunteerDigest', s.id, null, null, s.email, null, null, to_jsonb(_args)
	from public.scholars s
	where s.id = _scholar
		and s.email is not null
		and s.available
		and public.notification_allowed(s.id, 'VolunteerDigest');
	get diagnostics _count = row_count;

	if _count > 0 then
		insert into public.volunteer_digests (scholar, sent_at, fingerprint)
		values (_scholar, now(), _fingerprint)
		on conflict (scholar) do update
		set sent_at = excluded.sent_at, fingerprint = excluded.fingerprint;
	end if;

	return _count;
end;
$$;
revoke
execute on function public.queue_volunteer_digest (uuid, text[], text, interval)
from
	public,
	anon,
	authenticated;
grant
execute on function public.queue_volunteer_digest (uuid, text[], text, interval) to service_role;

create or replace function public.mark_volunteer_digests_checked (_scholars uuid[]) returns integer language plpgsql security definer
set
	search_path='' as $$
declare
	_count integer;
begin
	insert into public.volunteer_digests (scholar, checked_at)
	select distinct u.id, now()
	from unnest(_scholars) as u (id)
	join public.scholars s on s.id = u.id
	on conflict (scholar) do update
	set checked_at = excluded.checked_at;
	get diagnostics _count = row_count;
	return _count;
end;
$$;
revoke
execute on function public.mark_volunteer_digests_checked (uuid[])
from
	public,
	anon,
	authenticated;
grant
execute on function public.mark_volunteer_digests_checked (uuid[]) to service_role;

create or replace function public.report_volunteer_digest_backlog (_min_interval interval default '6 days') returns integer language plpgsql security definer
set
	search_path='' as $$
declare
	_left integer;
begin
	select count(*) into _left from private.volunteer_digest_recipients (_min_interval);
	if _left > 0 then
		raise warning 'volunteering digest: % volunteer(s) due a digest were not reached', _left;
		insert into public.emails (event, email, scholar, args)
		values (
			'VolunteerDigestBacklog',
			public.steward_inbox(),
			null,
			jsonb_build_array(to_char(now() at time zone 'utc', 'YYYY-MM-DD'), _left::text)
		);
	end if;
	return _left;
end;
$$;
revoke
execute on function public.report_volunteer_digest_backlog (interval)
from
	public,
	anon,
	authenticated;
grant
execute on function public.report_volunteer_digest_backlog (interval) to service_role;

create or replace function public.submissions_need_active_venue () RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER
set
	"search_path" to '' as $$
begin
	if tg_op = 'INSERT' or (old.offers_closed and not new.offers_closed) then
		if public.isVenueInactive(new.venue) then
			raise exception 'This venue is inactive' using errcode = 'RR028';
		end if;
	end if;
	return new;
end;
$$;

create or replace function public.create_submission (
	_venue uuid,
	_external_id text,
	_previous_id text,
	_previous uuid,
	_submission_type uuid,
	_authors uuid[],
	_payments integer[],
	_title text,
	_expertise text,
	_note text,
	_purpose text
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_currency uuid;
	_cost integer;
	_transactions uuid[] := array[]::uuid[];
	_i integer;
	_author uuid;
	_payment integer;
	_txn_id uuid;
	_token_ids uuid[];
	_submission_id uuid;
	_editor_role uuid;
	_editor uuid;
begin
	-- Identify and require an authenticated caller (the submitter).
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	-- Every author must have a corresponding payment, and there must be one.
	if cardinality(_authors) <> cardinality(_payments) then
		raise exception 'Authors and payments must align';
	end if;
	if cardinality(_authors) = 0 then
		raise exception 'A submission needs at least one author';
	end if;

	-- Only a listed author may create a submission, unless the caller is a venue
	-- admin adding one manually. RR009 surfaces the specific message.
	if not (_caller = any(_authors) or public.isadmin(_venue)) then
		raise exception 'Only a listed author or a venue admin can create a submission'
			using errcode = 'RR009';
	end if;

	-- No author may be listed twice. The loop below indexes _authors positionally,
	-- so a repeat would be charged twice for one manuscript.
	if cardinality(_authors) <> (select count(distinct a) from unnest(_authors) a) then
		raise exception 'A submission cannot list the same author more than once'
			using errcode = 'RR008';
	end if;

	-- The type must belong to this venue, and the charges must add up to its cost.
	select submission_cost into _cost
	from public.submission_types
	where id = _submission_type and venue = _venue;
	if _cost is null then
		raise exception 'Submission type not found for this venue';
	end if;
	-- sum() ignores NULLs and returns NULL over an empty set; the loop below reads
	-- a NULL payment as 0, so coalesce here to agree with it. Payment-free venues
	-- have zero-cost types and zero payments, so this holds as 0 = 0.
	if coalesce((select sum(p) from unnest(_payments) p), 0) <> _cost then
		raise exception 'Author payments must add up to the submission cost of %', _cost
			using errcode = 'RR007';
	end if;

	-- Charges are denominated in the venue's currency.
	select currency into _currency from public.venues where id = _venue;
	if _currency is null then
		raise exception 'Venue not found';
	end if;

	-- Build the parallel transactions[] array, one entry per author.
	for _i in 1 .. cardinality(_authors) loop
		_author := _authors[_i];
		_payment := _payments[_i];

		-- A non-paying co-author (zero charge) gets a placeholder, not a
		-- transaction — there is nothing to collect from them.
		if coalesce(_payment, 0) = 0 then
			_transactions := _transactions || '00000000-0000-0000-0000-000000000000'::uuid;
			continue;
		end if;

		-- Record this author's charge as a proposed scholar->venue payment.
		insert into public.transactions (
			creator, from_scholar, from_venue, to_scholar, to_venue,
			tokens, currency, purpose, status
		) values (
			_caller, _author, null, null, _venue,
			array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_payment]),
			_currency, _purpose, 'proposed'
		) returning id into _txn_id;

		-- Attribute this author's token movement to this author's charge. Set inside
		-- the loop, not once for the function: each author is a separate transaction,
		-- and one GUC for the whole call would file every movement under the last id.
		perform set_config('app.txn', _txn_id::text, true);

		-- The submitter's own charge is settled now: move their tokens to the
		-- venue and approve the transaction. Co-authors approve theirs later.
		if _author = _caller then
			-- Take exactly _payment of the submitter's tokens under lock and move
			-- them to the venue. Can't pay? Abort the whole submission (everything
			-- rolls back); RR003 surfaces the specific "insufficient tokens" message.
			_token_ids := public._move_tokens(
				_currency, _caller, null, null, _venue,
				_payment, 'You do not have enough tokens to pay your submission charge'
			);
			update public.transactions set status = 'approved', tokens = _token_ids where id = _txn_id;
		end if;

		perform set_config('app.txn', '', true);

		_transactions := _transactions || _txn_id;
	end loop;

	-- Insert the submission with the three aligned arrays. The equal-cardinality
	-- CHECK constraints hold because we appended exactly one entry per author.
	insert into public.submissions (
		venue, externalid, previousid, previous, submission_type,
		authors, payments, transactions, title, expertise, note
	) values (
		_venue, _external_id, _previous_id, _previous, _submission_type,
		_authors, _payments, _transactions, coalesce(_title, ''), _expertise, _note
	) returning id into _submission_id;

	-- Seat the venue's editor, when public._choose_editor names one: its default editor, or
	-- the only editor who could take this submission. Otherwise nobody is seated, and the
	-- caller notifies the candidates instead.
	select ce.scholar, ce.role into _editor, _editor_role
	from public._choose_editor(_venue, _authors, _submission_id) ce;

	if _editor is not null then
		insert into public.assignments (venue, submission, scholar, role, offer, approved)
		values (_venue, _submission_id, _editor, _editor_role, false, true);
	end if;

	-- Return the new submission id, and who is editing it. A null editor is the
	-- caller's cue to send the "this submission needs an editor" notice instead of
	-- the "you were assigned one" notice.
	return jsonb_build_object('submission_id', _submission_id, 'editor', _editor);
end;
$function$;
revoke
execute on function public.create_submission (
	uuid,
	text,
	text,
	uuid,
	uuid,
	uuid[],
	integer[],
	text,
	text,
	text,
	text
)
from
	public;
grant
execute on function public.create_submission (
	uuid,
	text,
	text,
	uuid,
	uuid,
	uuid[],
	integer[],
	text,
	text,
	text,
	text
) to authenticated;

create or replace function public.bulk_import_submissions (
	_venueid uuid,
	_submissions jsonb,
	_import_note text
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
    _admin_id uuid;
    _currency uuid;
    _count integer;
    _mint_amount integer;
    _submission_ids uuid[];
    _new_submission_id uuid;
    _transaction_id uuid;
    _row jsonb;
    _previousid text;
    _previous uuid;
    _type_cost integer;
    _tokens uuid[];
    _editor_role uuid;
    _editor uuid;
    _seated integer := 0;
    _entry jsonb;
    _entry_person uuid;
    _entry_role uuid;
    _entry_priority integer;
    _row_roles uuid[];
    _row_priority_zero boolean;
    _row_editor_seated boolean;
    _entry_name text;
    _unmatched integer := 0;
    _seated_by jsonb := '{}'::jsonb;
    _waiting integer := 0;
    _skipped integer := 0;
begin
    _admin_id := (select auth.uid());

    if _admin_id is null then
        raise exception 'Authentication required';
    end if;

    -- The venue's priority-0 editors as well as its admins: they are the ones managing
    -- submissions. Neither can spend anything here -- the mint below is only proposed,
    -- and a minter still has to approve it.
    if not (public.isadmin(_venueid) or public.ispriorityzero(_venueid)) then
        raise exception 'Only venue admins and editors can bulk import submissions';
    end if;

    select currency into _currency
    from public.venues
    where id = _venueid;

    if _currency is null then
        raise exception 'Venue not found';
    end if;

    _count := jsonb_array_length(_submissions);
    if _count = 0 then
        raise exception 'No submissions provided';
    end if;

    _mint_amount := 0;

    -- Resolve the venue's editor once, by the same rule as create_submission. Imported rows
    -- carry no authors and cannot have conflicts yet, so the answer is the same for every
    -- row.
    select ce.scholar, ce.role into _editor, _editor_role
    from public._choose_editor(_venueid, array[]::uuid[], null) ce;

    _submission_ids := array[]::uuid[];
    for _row in select * from jsonb_array_elements(_submissions)
    loop
        _previousid := nullif(_row->>'previousid', '');

        -- Best-effort resolve the free-text predecessor to an on-platform
        -- submission in this venue. Unresolved (off-platform) predecessors
        -- keep previousid only, with previous left null.
        _previous := null;
        if _previousid is not null then
            select id into _previous
            from public.submissions
            where venue = _venueid and externalid = _previousid
            limit 1;
        end if;

        insert into public.submissions (
            venue,
            externalid,
            previousid,
            previous,
            authors,
            payments,
            transactions,
            title,
            expertise,
            submission_type,
            note,
            imported
        ) values (
            _venueid,
            _row->>'externalid',
            _previousid,
            _previous,
            array[]::uuid[],
            array[]::integer[],
            array[]::uuid[],
            coalesce(_row->>'title', ''),
            nullif(_row->>'expertise', ''),
            (_row->>'submission_type')::uuid,
            nullif(_row->>'note', ''),
            true
        ) on conflict (venue, externalid) do nothing
        returning id into _new_submission_id;

        -- Already at this venue: skip the row and carry on with the batch.
        --
        -- An export of a venue's queue is exported again next month still carrying last
        -- month's manuscripts, so an overlap with what is already here is the ordinary
        -- shape of this feature's input rather than a mistake in the file. Without this,
        -- submissions_venue_externalid_unique raised 23505 and rolled the whole import
        -- back, and the only way to import the new rows was to delete the old ones from
        -- the file by hand. The form flags these rows before submitting and leaves them
        -- out; this clause is what makes a list of existing IDs that has gone stale --
        -- the page left open while somebody else imported -- cost those rows and nothing
        -- else.
        --
        -- Targeted at (venue, externalid) rather than a bare `do nothing`, so any other
        -- unique violation is still an error rather than a submission that silently
        -- vanishes from the batch.
        --
        -- `continue` lands ahead of the people loop, the sole-editor fallback, the
        -- waiting count and the mint: a row that was not written seats nobody, is not
        -- waiting for an editor, and funds nothing.
        if not found then
            _skipped := _skipped + 1;
            continue;
        end if;

        _submission_ids := _submission_ids || _new_submission_id;

        -- A row may name one person per venue role. An export carrying both an
        -- "Editor in Chief" column and an "Editor" column names two different people
        -- in two different roles on the same manuscript, and reading only one of them
        -- throws the other away. The client resolves each name against the venue's own
        -- volunteers and refuses to submit a row it could not; every entry is checked
        -- again here because a rule that lives only in the form is a rule that holds
        -- only for people who use the form -- the same reason create_submission
        -- re-checks its own charges. Any raise below rolls the whole import back,
        -- including submissions and assignments earlier rows already wrote: a
        -- half-seated batch is worse than none, and reaching this means the form was
        -- bypassed.
        --
        -- The submission is inserted above, before these checks run. That is fine and
        -- deliberate -- a raise anywhere aborts the transaction -- so there is nothing
        -- to gain by hoisting the validation.
        --
        -- RESET PER ROW. These two carry the per-submission guarantees below, and
        -- `declare` runs once per call, not once per row. Leaking either would let the
        -- first row's editor suppress the fallback for every row after it, silently:
        -- right submission count, right mint, no error, and nothing else holding an
        -- editor.
        _row_roles := array[]::uuid[];
        _row_priority_zero := false;
        _row_editor_seated := false;

        if jsonb_typeof(coalesce(_row->'people', '[]'::jsonb)) <> 'array' then
            raise exception 'A row''s people must be a list of person and role pairs';
        end if;

        for _entry in select * from jsonb_array_elements(coalesce(_row->'people', '[]'::jsonb))
        loop
            _entry_person := nullif(_entry->>'person', '')::uuid;
            _entry_role := nullif(_entry->>'person_role', '')::uuid;
            _entry_name := nullif(btrim(coalesce(_entry->>'name', '')), '');

            -- A blank cell in one role's column says nothing about the other roles on
            -- the same row, so it is skipped rather than refused.
            continue when _entry_person is null and _entry_name is null;

            if _entry_person is not null and _entry_name is not null then
                raise exception 'An entry names either a scholar or an unmatched name, not both';
            end if;

            if _entry_role is null then
                raise exception 'A named person needs a role to be seated in';
            end if;

            select r.priority into _entry_priority
            from public.roles r
            where r.id = _entry_role and r.venueid = _venueid;

            if _entry_priority is null then
                raise exception 'That role does not belong to this venue';
            end if;

            -- One seat per role per submission. The form offers each role exactly one
            -- column, so two of them cannot target the same role; nothing outside the
            -- form is bound by that, and two assignments in one role are two claims on
            -- the venue's reserve for one piece of work. Refused rather than
            -- de-duplicated, so a caller cannot decide which of the two survives.
            if _entry_role = any(_row_roles) then
                raise exception 'A submission cannot seat two people in the same role';
            end if;

            -- At most one priority-0 seat per submission -- stated by PRIORITY, not by
            -- role identity. mark_submission_done pays every approved priority-0
            -- assignment on a submission, so a second one is a second editor's fee for
            -- one paper. roles.priority carries no per-venue uniqueness constraint,
            -- which is why the sole-editor lookup above already says `order by r.id
            -- limit 1`; two distinct priority-0 roles would be two distinct columns in
            -- the form, and checking the priority is what covers that.
            if _entry_priority = 0 and _row_priority_zero then
                raise exception 'A submission can have only one editor';
            end if;

            -- A name the platform does not know yet is kept as an unmatched assignment
            -- rather than thrown away, so whoever approves it can match it once the person
            -- joins (public.match_assignments). It still occupies the role for the two
            -- checks above, and an unmatched editor still suppresses the sole-editor
            -- fallback below -- the file says someone else edits this paper -- but it does
            -- not count as assigned: nobody can act on the submission yet, so it is still
            -- waiting for an editor.
            if _entry_person is null then
                insert into public.unmatched_assignments (venue, submission, role, name)
                values (_venueid, _new_submission_id, _entry_role, _entry_name);

                _row_roles := _row_roles || _entry_role;
                if _entry_priority = 0 then
                    _row_priority_zero := true;
                end if;

                _unmatched := _unmatched + 1;
                continue;
            end if;

            -- Seating is not a way to hand out a role. Priority-0 holders can approve
            -- any assignment on the submission, edit its author list and mark it done,
            -- and every seat is a claim on the venue's tokens, so the person must
            -- already hold the role.
            if not exists (
                select 1
                from public.volunteers v
                where v.roleid = _entry_role
                    and v.scholarid = _entry_person
                    and v.active
                    and v.accepted = 'accepted'
            ) then
                raise exception 'A named person must already be an accepted, active volunteer in that role';
            end if;

            insert into public.assignments (venue, submission, scholar, role, offer, approved)
            values (_venueid, _new_submission_id, _entry_person, _entry_role, false, true);

            _row_roles := _row_roles || _entry_role;
            if _entry_priority = 0 then
                _row_priority_zero := true;
                _row_editor_seated := true;
            end if;

            _seated := _seated + 1;
        end loop;

        -- The venue's editor is still seated, except on a row that named
        -- somebody for the editor role itself. Doing both would put two priority-0
        -- assignments on one submission, and marking a submission done pays every
        -- approved priority-0 assignment on it -- an editor's compensation per editor
        -- per paper.
        if _editor is not null and not _row_priority_zero then
            insert into public.assignments (venue, submission, scholar, role, offer, approved)
            values (_venueid, _new_submission_id, _editor, _editor_role, false, true);
            _seated := _seated + 1;
            _row_editor_seated := true;
        end if;

        -- A submission with nobody in the venue's top-priority role is waiting for an
        -- editor, and is flagged as such on the venue's submissions list. Counted per
        -- row rather than derived from _seated, which counts assignments: a row can
        -- carry two of them -- an associate editor named by the file and the venue's
        -- editor -- and subtracting one from the other would report nonsense.
        if not _row_editor_seated then
            _waiting := _waiting + 1;
        end if;

        -- Each row bills its submission type's cost.
        select submission_cost into _type_cost
        from public.submission_types
        where id = (_row->>'submission_type')::uuid;
        _mint_amount := _mint_amount + coalesce(_type_cost, 0);
    end loop;

    -- Who now holds what, counted by DISTINCT SUBMISSION rather than by assignment.
    -- The digest this feeds tells a scholar how many submissions they were given, and
    -- the two seating paths above are independently reachable on one row: the venue's
    -- editor, also named in the file for some other role, takes both seats and
    -- would otherwise be told two papers arrived when one did. That is the same hazard
    -- _waiting states above, which is why it is counted per row rather than derived
    -- from _seated. Derived here, after the loop, rather than incremented inside it:
    -- the rows are the answer, and counting them twice in two places is how the two
    -- numbers came to disagree.
    select coalesce(jsonb_object_agg(x.scholar::text, x.submissions), '{}'::jsonb)
        into _seated_by
    from (
        select a.scholar, count(distinct a.submission) as submissions
        from public.assignments a
        where a.submission = any(_submission_ids)
        group by a.scholar
    ) x;

    if _mint_amount > 0 then
        _tokens := array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_mint_amount]);

        insert into public.transactions (
            creator,
            from_scholar,
            from_venue,
            to_scholar,
            to_venue,
            tokens,
            currency,
            purpose,
            status
        ) values (
            _admin_id,
            null,
            null,
            null,
            _venueid,
            _tokens,
            _currency,
            coalesce(nullif(_import_note, ''), 'Mint to fund imported pre-launch submissions'),
            'proposed'
        ) returning id into _transaction_id;
    end if;

    return jsonb_build_object(
        'submission_ids', to_jsonb(_submission_ids),
        'transaction_id', _transaction_id,
        'mint_amount', _mint_amount,
        'editor', _editor,
        'seated', _seated,
        'seated_by', _seated_by,
        'waiting', _waiting,
        'unmatched', _unmatched,
        'skipped', _skipped
    );
end;
$function$;

create or replace function public.close_submissions (
	_venue uuid,
	_submissions uuid[],
	_pay_editors boolean,
	_payment_purpose_template text,
	_mint_purpose_template text
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := public._authorize_bulk_submissions(_venue);
	_v public.venues;
	_id uuid;
	_s public.submissions;
	_verdict text;
	_closing uuid[] := array[]::uuid[];
	_rows jsonb := '[]'::jsonb;
	_total integer := 0;
	_available integer;
	_shortfall integer;
	_mint uuid;
	_seat record;
	_removed jsonb;
	_done jsonb;
begin
	select * into _v from public.venues where id = _venue;
	if not found then
		raise exception 'Venue not found';
	end if;
	if _submissions is null or cardinality(_submissions) = 0 then
		raise exception 'No submissions provided';
	end if;

	for _id in select distinct x from unnest(_submissions) as x
	loop
		-- Locked, so a close-out on the same paper in another session cannot interleave.
		select * into _s from public.submissions where id = _id and venue = _venue for update;
		if not found then
			_verdict := 'missing';
		elsif _s.status = 'done' then
			_verdict := 'done';
		elsif _caller = any(_s.authors) or public.isConflicted(_s.id) then
			_verdict := 'recused';
		elsif _pay_editors and exists (
			select 1
			from public.assignments a
			join public.roles r on r.id = a.role
			left join public.compensation c
				on c.role = a.role and c.submission_type = _s.submission_type
			where a.submission = _s.id and a.approved and not a.completed and r.priority = 0
				and c.amount is null
		) then
			_verdict := 'unpriced';
		else
			_verdict := null;
			_closing := _closing || _s.id;
		end if;

		if _verdict is not null then
			_rows := _rows || jsonb_build_object(
				'submission', _id,
				'externalid', case when _verdict <> 'missing' then _s.externalid end,
				'verdict', _verdict
			);
		end if;
	end loop;

	if _pay_editors and cardinality(_closing) > 0 then
		select coalesce(sum(c.amount), 0) into _total
		from public.assignments a
		join public.roles r on r.id = a.role
		join public.submissions s on s.id = a.submission
		join public.compensation c on c.role = a.role and c.submission_type = s.submission_type
		where a.submission = any(_closing) and a.approved and not a.completed and r.priority = 0;

		select count(*) into _available from public.tokens
			where venue = _venue and currency = _v.currency;

		if _available < _total then
			_shortfall := _total - _available;
			insert into public.transactions (
				creator, from_scholar, from_venue, to_scholar, to_venue,
				tokens, currency, purpose, status
			) values (
				_caller, null, null, null, _venue,
				array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_shortfall]),
				_v.currency,
				replace(
					replace(
						replace(_mint_purpose_template, '{amount}', _total::text),
						'{count}', cardinality(_closing)::text
					),
					'{shortfall}', _shortfall::text
				),
				'proposed'
			) returning id into _mint;

			return jsonb_build_object(
				'status', 'insufficient',
				'shortfall', _shortfall,
				'total_amount', _total,
				'mint_transaction_id', _mint,
				'venue_id', _venue,
				'venue_title', _v.title,
				'currency_id', _v.currency,
				'rows', _rows
			);
		end if;
	end if;

	foreach _id in array _closing
	loop
		_removed := '[]'::jsonb;
		for _seat in
			select a.id, a.scholar, r.name as role_name
			from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = _id and a.approved and not a.completed
				and (r.priority > 0 or not _pay_editors)
			order by a.id
		loop
			delete from public.assignments where id = _seat.id;
			_removed := _removed || jsonb_build_object(
				'scholar_id', _seat.scholar,
				'role_name', _seat.role_name
			);
		end loop;

		_done := public._finish_submission(
			_id, _caller, _payment_purpose_template, _mint_purpose_template
		);
		if _done->>'status' <> 'completed' then
			raise exception 'Insufficient tokens to compensate these submissions'' editors'
				using errcode = 'RR003';
		end if;

		_rows := _rows || jsonb_build_object(
			'submission', _id,
			'externalid', (select externalid from public.submissions where id = _id),
			'verdict', 'closed',
			'payouts', coalesce(_done->'payouts', '[]'::jsonb),
			'removed', _removed
		);
	end loop;

	return jsonb_build_object(
		'status', 'completed',
		'venue_id', _venue,
		'currency_id', _v.currency,
		'rows', _rows
	);
end;
$$;
revoke
execute on function public.close_submissions (uuid, uuid[], boolean, text, text)
from
	public,
	anon;
grant
execute on function public.close_submissions (uuid, uuid[], boolean, text, text) to authenticated;

create or replace function public.set_submissions_open_to_volunteers (_venue uuid, _submissions uuid[], _open boolean) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := public._authorize_bulk_submissions(_venue);
	_id uuid;
	_s public.submissions;
	_verdict text;
	_rows jsonb := '[]'::jsonb;
begin
	if _submissions is null or cardinality(_submissions) = 0 then
		raise exception 'No submissions provided';
	end if;

	for _id in select distinct x from unnest(_submissions) as x
	loop
		select * into _s from public.submissions where id = _id and venue = _venue for update;
		if not found then
			_verdict := 'missing';
		elsif _s.status = 'done' then
			_verdict := 'done';
		elsif _caller = any(_s.authors) or public.isConflicted(_s.id) then
			_verdict := 'recused';
		else
			update public.submissions set offers_closed = not _open where id = _id;
			_verdict := 'updated';
		end if;

		_rows := _rows || jsonb_build_object(
			'submission', _id,
			'externalid', case when _verdict <> 'missing' then _s.externalid end,
			'verdict', _verdict
		);
	end loop;

	return jsonb_build_object('rows', _rows);
end;
$$;
revoke
execute on function public.set_submissions_open_to_volunteers (uuid, uuid[], boolean)
from
	public,
	anon;
grant
execute on function public.set_submissions_open_to_volunteers (uuid, uuid[], boolean) to authenticated;

create or replace function public.request_compensation (_venue uuid, _externalid text, _role uuid) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid;
	_submission uuid;
	_priority integer;
	_a public.assignments;
	_recipients uuid[];
	_title text;
	_role_name text;
	_requester text;
	_tier text;
	_approver_role text;
begin
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	select s.id into _submission
	from public.submissions s
	where s.venue = _venue and s.externalid = btrim(coalesce(_externalid, ''));
	if _submission is null then
		raise exception 'No submission with that manuscript ID at this venue'
			using errcode = 'RR020';
	end if;

	select r.priority into _priority
	from public.roles r
	where r.id = _role and r.venueid = _venue;
	if _priority is null then
		raise exception 'That role does not belong to this venue';
	end if;

	select * into _a
	from public.assignments a
	where a.submission = _submission and a.role = _role and a.scholar = _caller
	limit 1
	for update;

	if found then
		if _a.completed then
			raise exception 'This work has already been compensated' using errcode = 'RR021';
		end if;
		if _a.declined_at is not null then
			raise exception 'This request was declined' using errcode = 'RR022';
		end if;
		update public.assignments
		set compensation_requested_at = coalesce(compensation_requested_at, now())
		where id = _a.id;
	else
		if _priority = 0 then
			raise exception 'Editors are compensated by marking a submission done'
				using errcode = 'RR023';
		end if;

		if not exists (
			select 1
			from public.volunteers v
			where v.roleid = _role
				and v.scholarid = _caller
				and v.accepted = 'accepted'
		) then
			raise exception 'Only volunteers in this role can request compensation for it'
				using errcode = 'RR024';
		end if;

		if exists (
			select 1 from public.submissions s
			where s.id = _submission and _caller = any (s.authors)
		) then
			raise exception 'Authors cannot request compensation for their own submission'
				using errcode = 'RR024';
		end if;

		insert into public.assignments (venue, submission, scholar, role, offer, approved, compensation_requested_at)
		values (_venue, _submission, _caller, _role, false, false, now());
	end if;

	-- The scholar seated in the role's approving role on this submission. Which of the three
	-- tiers answered is returned too, so the email can say whether the request is the
	-- recipient's to handle or only fell to them because nobody closer to it was seated.
	_tier := 'approver';
	select coalesce(array_agg(distinct a.scholar), array[]::uuid[]) into _recipients
	from public.assignments a
	join public.roles target on target.id = _role
	where a.submission = _submission and a.approved and a.role = target.approver
		and a.scholar <> _caller
		and not exists (
			select 1 from public.conflicts c
			where c.submissionid = _submission and c.scholarid = a.scholar
		);

	-- Failing that, the submission's editors.
	if cardinality(_recipients) = 0 then
		_tier := 'editors';
		select coalesce(array_agg(distinct a.scholar), array[]::uuid[]) into _recipients
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.approved and r.priority = 0
			and a.scholar <> _caller
			and not exists (
				select 1 from public.conflicts c
				where c.submissionid = _submission and c.scholarid = a.scholar
			);
	end if;

	-- Failing that, the venue's admins.
	if cardinality(_recipients) = 0 then
		_tier := 'admins';
		select coalesce(array_agg(distinct x.scholar), array[]::uuid[]) into _recipients
		from (
			select unnest(v.admins) as scholar
			from public.venues v
			where v.id = _venue
		) x
		where x.scholar <> _caller
			and not exists (
				select 1 from public.conflicts c
				where c.submissionid = _submission and c.scholarid = x.scholar
			);
	end if;

	select s.title into _title from public.submissions s where s.id = _submission;
	select r.name into _role_name from public.roles r where r.id = _role;
	select sc.name into _requester from public.scholars sc where sc.id = _caller;
	select ar.name into _approver_role
	from public.roles r
	join public.roles ar on ar.id = r.approver
	where r.id = _role;

	return jsonb_build_object(
		'submission', _submission,
		'recipients', to_jsonb(_recipients),
		'title', _title,
		'role', _role_name,
		'requester', _requester,
		'tier', _tier,
		'approver_role', _approver_role
	);
end;
$$;
revoke
execute on function public.request_compensation (uuid, text, uuid)
from
	public,
	anon;
grant
execute on function public.request_compensation (uuid, text, uuid) to authenticated;

create or replace function public.decline_offer (
	_assignment uuid,
	_reason text,
	_reason_id uuid default null
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid;
	_a public.assignments;
	_trimmed text;
begin
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	select * into _a from public.assignments where id = _assignment for update;
	if not found then
		raise exception 'Offer not found';
	end if;

	if not public.can_approve_assignment(_a.submission, _a.role)
		or public.isConflicted(_a.submission) then
		raise exception 'You are not authorized to decline this offer';
	end if;

	-- A pending claim (see compensation_requested_at) is answered the same way: it is
	-- also somebody asking an approver for something, and a no needs a reason.
	if not (_a.offer or _a.compensation_requested_at is not null)
		or _a.approved or _a.completed or _a.declined_at is not null then
		raise exception 'This offer is no longer pending' using errcode = 'RR017';
	end if;

	_trimmed := btrim(coalesce(_reason, ''));
	if _reason_id is not null then
		if char_length(_trimmed) > 0 then
			raise exception 'A decline gives the venue''s reason or the approver''s own, not both';
		end if;
		select r.text into _trimmed from public.decline_reasons r
		where r.id = _reason_id and r.venueid = _a.venue;
		if not found then
			raise exception 'That decline reason does not belong to this venue';
		end if;
	else
		if char_length(_trimmed) = 0 then
			raise exception 'A declined offer needs an explanation for the volunteer';
		end if;
		if char_length(_trimmed) > 1000 then
			raise exception 'An explanation must be at most 1000 characters';
		end if;
	end if;

	update public.assignments
	set declined_at = now(), declined_by = _caller, decline_reason = _trimmed,
		decline_reason_id = _reason_id
	where id = _assignment;

	return jsonb_build_object(
		'venue', _a.venue,
		'submission', _a.submission,
		'scholar', _a.scholar,
		'role', _a.role,
		'reason', _trimmed
	);
end;
$$;
revoke
execute on function public.decline_offer (uuid, text, uuid)
from
	public,
	anon;
grant
execute on function public.decline_offer (uuid, text, uuid) to authenticated;

create or replace function public.offer_notice_recipients (_submission uuid, _role uuid) returns setof uuid language plpgsql security definer STABLE
set
	search_path to '' as $$
begin
	return query
	select distinct a.scholar
	from public.assignments a
	join public.roles target on target.id = _role
	where a.submission = _submission
	  and a.approved
	  and a.role = target.approver
	  and a.scholar <> (select auth.uid())
	  and not exists (
		select 1
		from public.conflicts x
		where x.submissionid = _submission and x.scholarid = a.scholar
	  )
	  and exists (
		select 1
		from public.assignments b
		where b.submission = _submission
		  and b.role = _role
		  and b.offer
		  and b.scholar = (select auth.uid())
	  );
end;
$$;
revoke
execute on function public.offer_notice_recipients (uuid, uuid)
from
	public,
	anon;
grant
execute on function public.offer_notice_recipients (uuid, uuid) to authenticated;

create or replace function public.submission_offers_closed (_submission uuid) returns boolean language sql security definer stable
set
	"search_path" to '' as $$
	select coalesce(
		(select s.offers_closed from public.submissions s where s.id = _submission),
		false
	);
$$;
revoke
execute on function public.submission_offers_closed (uuid)
from
	public,
	anon;
grant
execute on function public.submission_offers_closed (uuid) to authenticated;

create or replace function public.set_submission_open_to_volunteers (_submission uuid, _open boolean) returns void language plpgsql security definer
set
	"search_path" to '' as $$
begin
	if (select auth.uid()) is null then
		raise exception 'Authentication required' using errcode = '42501';
	end if;

	if not exists (
		select 1
		from public.submissions s
		join public.roles r on r.venueid = s.venue
		where s.id = _submission
			and r.takes_offers
			and public.can_approve_assignment(_submission, r.id)
	) then
		raise exception 'Only someone who may answer volunteers for this submission may open or close its volunteering'
			using errcode = '42501';
	end if;

	update public.submissions set offers_closed = not _open where id = _submission;
end;
$$;
revoke
execute on function public.set_submission_open_to_volunteers (uuid, boolean)
from
	public,
	anon;
grant
execute on function public.set_submission_open_to_volunteers (uuid, boolean) to authenticated;

create or replace function public.enforce_assignment_updates () RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER
set
	"search_path" to '' as $$
begin
	if new.approved and not old.approved then
		new.declined_at := null;
		new.declined_by := null;
		new.decline_reason := null;
		new.decline_reason_id := null;
	end if;

	if current_user <> 'authenticated' then
		return new;
	end if;

	if (new.scholar, new.role, new.submission, new.venue, new.offer)
		is distinct from (old.scholar, old.role, old.submission, old.venue, old.offer) then
		raise exception 'An assignment''s scholar, role, submission and offer cannot be changed'
			using errcode = 'RR018';
	end if;

	if (new.approved, new.completed, new.declined_at, new.declined_by, new.decline_reason,
			new.decline_reason_id)
		is distinct from (old.approved, old.completed, old.declined_at, old.declined_by, old.decline_reason,
			old.decline_reason_id)
		and not public.can_approve_assignment(old.submission, old.role) then
		raise exception 'Only an approver of this role may approve, complete or decline this assignment'
			using errcode = 'RR018';
	end if;

	return new;
end;
$$;
revoke
execute on function public.enforce_assignment_updates ()
from
	public,
	anon;

create or replace function public.my_offer_budget (_role uuid) returns table (used integer, offer_limit integer) language sql security definer stable
set
	"search_path" to '' as $$
	select b.used, b.offer_limit from public._offer_limit(_role, (select auth.uid())) b;
$$;
revoke
execute on function public.my_offer_budget (uuid)
from
	public,
	anon;
grant
execute on function public.my_offer_budget (uuid) to authenticated;

create or replace function public.enforce_offer_rules () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
declare
	_role public.roles;
	_budget record;
begin
	if not new.offer
		or new.scholar is distinct from (select auth.uid())
		or public.can_approve_assignment(new.submission, new.role) then
		return new;
	end if;

	perform pg_advisory_xact_lock(hashtextextended(new.scholar::text || new.role::text, 0));

	select * into _role from public.roles where id = new.role;

	-- An inactive venue takes no new offers (#42). Approvers' own assignments returned above:
	-- they staff work already in flight.
	if public.isVenueInactive(_role.venueid) then
		raise exception 'This venue is inactive' using errcode = 'RR028';
	end if;

	if not coalesce(_role.takes_offers, false) then
		raise exception 'This role does not take offers' using errcode = 'RR026';
	end if;

	if not exists (
		select 1 from public.submissions where id = new.submission and status = 'reviewing'
	) then
		raise exception 'This submission is not under review' using errcode = 'RR026';
	end if;

	if exists (
		select 1 from public.assignments
		where submission = new.submission and role = new.role and scholar = new.scholar
	) then
		raise exception 'This scholar already has an offer or assignment in this role' using errcode = 'RR026';
	end if;

	if (
		select count(*) from public.assignments
		where submission = new.submission and role = new.role and approved
	) >= _role.desired_assignments then
		raise exception 'This role is already full on this submission' using errcode = 'RR026';
	end if;

	select * into _budget from public._offer_limit(new.role, new.scholar);
	if _budget.offer_limit is not null and _budget.used >= _budget.offer_limit then
		raise exception 'Offer limit reached' using errcode = 'RR025';
	end if;

	return new;
end;
$$;
revoke
execute on function public.enforce_offer_rules ()
from
	public,
	anon;


create or replace function public.can_see_volunteer (_volunteer uuid) returns boolean language plpgsql security definer stable
set
	"search_path" to '' as $$
begin
	return exists (
		select 1
		from public.volunteers v
		join public.roles r on r.id = v.roleid
		where v.id = _volunteer
			and (
				-- Your own record. Load-bearing well beyond courtesy: the submissions
				-- SELECT policy and the assignments INSERT policy each read
				-- public.volunteers inline, so both are gated by this policy. Each
				-- filters to auth.uid(), so this branch is what keeps volunteering and
				-- editor-claiming working at a role that publishes nobody.
				v.scholarid = (select auth.uid())
				-- An invitation is vetting nobody can award themselves, so holding an
				-- invite-only role is earned status and the setting does not apply.
				or r.invited
				-- The venue's editors are its public face rather than its grift
				-- surface. Also load-bearing: emailEditorsOf resolves the editor
				-- mailing list by reading this table with the CALLER's session, and
				-- its callers include authors, volunteers and reviewers.
				or r.priority = 0
				-- The default, and true of every role until an admin opts out. Tested
				-- before the subquery branches below so the common case never runs one.
				or r.volunteer_visibility = 'all'
				-- Whoever staffs the role sees who is available to staff it: the venue's
				-- admins, its editors, and the holders of the role that approves this
				-- one. That last branch is venue-wide, which ARCHITECTURE.md records as
				-- the rule 20260913000000 deliberately removed -- from deciding who may
				-- ACT on a submission. This is a read of the roster and grants no
				-- authority; an approver who cannot see the pool cannot seat anyone from
				-- it.
				or public.isAdmin (r.venueid)
				or public.isPriorityZero (r.venueid)
				or (
					r.approver is not null
					and exists (
						select 1
						from public.volunteers av
						where av.roleid = r.approver
							and av.scholarid = (select auth.uid())
							and av.accepted = 'accepted'
					)
				)
				-- Otherwise the role's own setting decides. 'completed' means completed
				-- anywhere at this venue, not only in this role: contributing to the
				-- venue is what the listing is meant to recognize.
				--
				-- Joined through public.roles rather than read from assignments.venue.
				-- Both columns carry a foreign key, but assignments.venue is a
				-- denormalized copy the client supplies (createAssignment writes it
				-- directly) and nothing constrains it to agree with the venue of
				-- assignments.role -- no check, no trigger, and the INSERT policy never
				-- compares them. roles.venueid is the authoritative answer, and every
				-- other authorization rule in the schema reaches the venue the same way.
				or (
					r.volunteer_visibility = 'completed'
					and exists (
						select 1
						from public.assignments a
						join public.roles ar on ar.id = a.role
						where a.scholar = v.scholarid
							and ar.venueid = r.venueid
							and a.completed
					)
				)
			)
	);
end;
$$;
revoke
execute on function public.can_see_volunteer (_volunteer uuid)
from
	public;
grant
execute on function public.can_see_volunteer (_volunteer uuid) to anon;
grant
execute on function public.can_see_volunteer (_volunteer uuid) to authenticated;

create or replace function public.queue_call_for_volunteers (_role uuid, _note text) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_venueid uuid;
	_takes_offers boolean;
	_role_name text;
	_venue_title text;
	_venue_path text;
	_sender_name text;
	_sender_email text;
	_sender_label text;
	_recipients jsonb := '[]'::jsonb;
begin
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	-- The role, its venue, and whether volunteering is even possible for it. A call for volunteers sent
	-- to a role the submissions page will not show offer buttons to is a message nobody can act
	-- on, so it is refused here rather than merely hidden in the interface.
	select r.venueid, r.takes_offers, r.name into _venueid, _takes_offers, _role_name
	from public.roles r where r.id = _role;
	if _venueid is null then
		raise exception 'Role not found';
	end if;
	if not _takes_offers then
		raise exception 'Volunteering is not enabled for this role';
	end if;

	-- Who may ask. The same union that vets thank-you notes: the venue's admins run it, and
	-- the holders of its priority-0 role are its editors. Note isPriorityZero does not filter
	-- `active` -- it answers a question about authority, and an editor who has paused their
	-- own volunteering is still the venue's editor.
	if not (public.isAdmin(_venueid) or public.isPriorityZero(_venueid)) then
		raise exception 'You are not authorized to write to this venue''s volunteers';
	end if;

	-- An inactive venue asks nobody to volunteer (#42): there is nothing they could volunteer for.
	if public.isVenueInactive(_venueid) then
		raise exception 'This venue is inactive' using errcode = 'RR028';
	end if;

	-- The note. Bounded like a thank-you note, and for the same reason: it is one paragraph of
	-- somebody's prose inside branded mail, not a newsletter.
	if _note is null or char_length(btrim(_note)) = 0 then
		raise exception 'A call for volunteers cannot be empty';
	end if;
	if char_length(_note) > 1000 then
		raise exception 'A call for volunteers must be at most 1000 characters';
	end if;

	-- The sender must have a verified contact address, because Reply-To is resolved to it
	-- below. This is the one notice whose entire point is that a person is asking; a reply
	-- landing in the steward inbox instead of reaching the editor who wrote it would make the
	-- message a lie about itself. Refusing is better than sending a personal letter nobody can
	-- answer, and the hint lets the interface say why rather than showing a generic failure.
	select coalesce(nullif(btrim(s.name), ''), 'An editor'), s.email
	into _sender_name, _sender_email
	from public.scholars s where s.id = _caller;
	if _sender_email is null then
		raise exception 'A call for volunteers replies to you, so it needs a verified contact address'
			using hint = 'unverified';
	end if;

	-- The venue's title for the prose and its path for the link -- its web address once it has
	-- one, its id until then; both resolve.
	select v.title, coalesce(v.slug, v.id::text)
	into _venue_title, _venue_path
	from public.venues v where v.id = _venueid;

	-- The sender's own word for their job here. The venue's name for its top role is data, not
	-- a fixed title -- "Editor", "Area Chair", "Associate Editor" -- and is the same reasoning
	-- NewVolunteer applies. An admin who holds no role falls back to the generic word, since
	-- there is no role name to borrow.
	select coalesce(nullif(btrim(r.name), ''), 'an editor') into _sender_label
	from public.roles r
	join public.volunteers v on v.roleid = r.id
	where r.venueid = _venueid and r.priority = 0
		and v.scholarid = _caller and v.accepted = 'accepted'
	order by r.id
	limit 1;
	_sender_label := coalesce(_sender_label, 'an administrator');

	-- N private copies, never one cc'd thread. NewVolunteer uses cc because a welcome should
	-- converge into one conversation; the opposite is true here -- these recipients are
	-- reviewers who must not learn each other's addresses, and a role that takes offers routinely holds
	-- more than the 50 addresses Resend accepts on a single send.
	--
	-- Skipped: anyone who has stopped volunteering (they said not now), anyone not accepted,
	-- anyone without a verified address, anyone who silenced this notice, anyone who holds a
	-- role at the venue that takes no offers (private.holds_role_without_offers), and the sender.
	insert into public.emails (event, scholar, sender, venue, email, reply_to, subject, message, args)
	select
		'CallForVolunteers', s.id, _caller, _venueid, s.email, _sender_email,
		-- Null so the body is rendered at send time from the registry, which is the invariant
		-- that keeps prose out of the API.
		null, null,
		-- EVERY element must be non-null: the edge function validates args as
		-- z.array(z.string()), so one JSON null makes the whole body fail to parse, the
		-- function answers 400, and pg_net swallows it -- the mail simply never arrives.
		jsonb_build_array(
			coalesce(nullif(btrim(_venue_title), ''), 'a venue'),
			_sender_name,
			_sender_label,
			btrim(_note),
			coalesce(nullif(btrim(_role_name), ''), 'a volunteer'),
			_venue_path
		)
	from public.volunteers v
	join public.scholars s on s.id = v.scholarid
	where v.roleid = _role
		and v.active
		and v.accepted = 'accepted'
		and s.id <> _caller
		and s.email is not null
		and not private.holds_role_without_offers (s.id, _venueid)
		and public.notification_allowed(s.id, 'CallForVolunteers');

	-- The same predicate, because this is what the caller is told it sent.
	select coalesce(jsonb_agg(jsonb_build_object('name', s.name, 'email', s.email)), '[]'::jsonb)
	into _recipients
	from public.volunteers v
	join public.scholars s on s.id = v.scholarid
	where v.roleid = _role
		and v.active
		and v.accepted = 'accepted'
		and s.id <> _caller
		and s.email is not null
		and not private.holds_role_without_offers (s.id, _venueid)
		and public.notification_allowed(s.id, 'CallForVolunteers');

	-- The venue title travels back so the interface can render the subject for its "emailed X
	-- about Y" banners without looking it up again and risking a different answer. The mail
	-- itself is rendered at send time from the row; this is display copy only.
	return jsonb_build_object(
		'recipients', _recipients,
		'venue', coalesce(nullif(btrim(_venue_title), ''), 'a venue')
	);
end;
$function$;
revoke
execute on function public.queue_call_for_volunteers (uuid, text)
from
	public,
	anon;
grant
execute on function public.queue_call_for_volunteers (uuid, text) to authenticated;

create or replace function public.call_for_volunteers_status (_role uuid) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_venueid uuid;
	_eligible integer;
	_last_sent timestamptz;
	_last_sender text;
begin
	if (select auth.uid()) is null then
		raise exception 'Authentication required';
	end if;

	select r.venueid into _venueid from public.roles r where r.id = _role;
	if _venueid is null then
		raise exception 'Role not found';
	end if;

	if not (public.isAdmin(_venueid) or public.isPriorityZero(_venueid)) then
		raise exception 'You are not authorized to read this venue''s call for volunteers';
	end if;

	select count(*) into _eligible
	from public.volunteers v
	join public.scholars s on s.id = v.scholarid
	where v.roleid = _role
		and v.active
		and v.accepted = 'accepted'
		and s.id <> (select auth.uid())
		and s.email is not null
		and not private.holds_role_without_offers (s.id, _venueid)
		and public.notification_allowed(s.id, 'CallForVolunteers');

	-- Venue-wide rather than per-role: a scholar often volunteers for several of a venue's
	-- roles, so "has this venue asked recently" is the question an editor is actually holding,
	-- and emails carries a venue but not a role.
	select e.time_sent, coalesce(nullif(btrim(s.name), ''), 'Someone')
	into _last_sent, _last_sender
	from public.emails e
	left join public.scholars s on s.id = e.sender
	where e.event = 'CallForVolunteers' and e.venue = _venueid
	order by e.time_sent desc
	limit 1;

	return jsonb_build_object(
		'eligible', _eligible,
		'last_sent', _last_sent,
		'last_sender', _last_sender
	);
end;
$function$;
revoke
execute on function public.call_for_volunteers_status (uuid)
from
	public,
	anon;
grant
execute on function public.call_for_volunteers_status (uuid) to authenticated;

create or replace function public._hand_off_editor_on_conflict () returns trigger language plpgsql security definer
set
	search_path='' as $$
declare
	_submission record;
	_removed integer;
	_role_name text;
	_editor uuid;
	_editor_role uuid;
	_caller uuid := (select auth.uid());
begin
	select s.id, s.venue, s.title, s.authors, s.status, v.title as venue_title, coalesce(v.slug, v.id::text) as venue_path, v.admins
	into _submission
	from public.submissions s
	join public.venues v on v.id = s.venue
	where s.id = new.submissionid;

	if _submission.id is null or _submission.status = 'done' then
		return new;
	end if;

	with gone as (
		delete from public.assignments a
		using public.roles r
		where a.submission = new.submissionid
			and a.scholar = new.scholarid
			and r.id = a.role
			and r.priority = 0
			and a.approved
			and not a.completed
		returning r.name
	)
	select count(*), max(gone.name) into _removed, _role_name from gone;

	if _removed = 0 then
		return new;
	end if;

	-- The new conflict row is already visible here, so the departing editor is not eligible.
	select ce.scholar, ce.role into _editor, _editor_role
	from public._choose_editor(_submission.venue, _submission.authors, _submission.id) ce;

	if _editor is not null then
		insert into public.assignments (venue, submission, scholar, role, offer, approved)
		values (_submission.venue, _submission.id, _editor, _editor_role, false, true);

		-- Consequential: an assignment, so never silenced.
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select
			'SubmissionHandedOff',
			sc.id,
			null,
			_submission.venue,
			sc.email,
			null,
			null,
			jsonb_build_array(
				coalesce(nullif(btrim(_submission.title), ''), 'a submission'),
				coalesce(nullif(btrim(_submission.venue_title), ''), 'a venue'),
				_submission.venue_path,
				_submission.id::text
			)
		from public.scholars sc
		where sc.id = _editor and sc.email is not null;
	else
		-- Everyone who could take it on: the venue's editors and admins, except the editor who
		-- stepped down, the authors, and anyone else conflicted with it.
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select
			'SubmissionEditorConflicted',
			sc.id,
			null,
			_submission.venue,
			sc.email,
			null,
			null,
			jsonb_build_array(
				coalesce(nullif(btrim(_submission.title), ''), 'a submission'),
				coalesce(nullif(btrim(_submission.venue_title), ''), 'a venue'),
				_submission.venue_path,
				_submission.id::text
			)
		from public.scholars sc
		where sc.email is not null
			and sc.id in (
				select v.scholarid
				from public.volunteers v
				join public.roles r on r.id = v.roleid
				where r.venueid = _submission.venue and r.priority = 0
					and v.active and v.accepted = 'accepted'
				union
				select unnest(_submission.admins)
			)
			and sc.id <> new.scholarid
			and not (sc.id = any(_submission.authors))
			and not exists (
				select 1 from public.conflicts c
				where c.submissionid = _submission.id and c.scholarid = sc.id
			)
			and public.notification_allowed(sc.id, 'SubmissionEditorConflicted');
	end if;

	-- An admin who records an editor's conflict for them removed them from the submission, and
	-- the editor is told so, as when an admin removes anyone.
	if _caller is not null and _caller <> new.scholarid then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select
			'AssignmentRemoved',
			sc.id,
			null,
			_submission.venue,
			sc.email,
			null,
			null,
			jsonb_build_array(
				coalesce(nullif(btrim(caller.name), ''), 'A venue admin'),
				coalesce(caller.email, ''),
				coalesce(nullif(btrim(_role_name), ''), 'editor'),
				_submission.venue_path,
				_submission.id::text
			)
		from public.scholars sc
		left join public.scholars caller on caller.id = _caller
		where sc.id = new.scholarid and sc.email is not null;
	end if;

	return new;
end;
$$;
revoke
execute on function public._hand_off_editor_on_conflict ()
from
	public,
	anon,
	authenticated;

create or replace function public.match_assignments (
	_venue uuid,
	_name text,
	_role uuid,
	_scholar uuid
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_priority integer;
	_row public.unmatched_assignments;
	_existing uuid;
	_found boolean := false;
	_matched uuid[] := array[]::uuid[];
	_skipped integer := 0;
begin
	if (select auth.uid()) is null then
		raise exception 'Authentication required';
	end if;

	select r.priority into _priority
	from public.roles r
	where r.id = _role and r.venueid = _venue;

	if _priority is null then
		raise exception 'That role does not belong to this venue';
	end if;

	if not exists (
		select 1
		from public.volunteers v
		where v.roleid = _role
			and v.scholarid = _scholar
			and v.active
			and v.accepted = 'accepted'
	) then
		raise exception 'A matched person must already be an accepted, active volunteer in that role'
			using errcode = 'RR019';
	end if;

	for _row in
		select *
		from public.unmatched_assignments u
		where u.venue = _venue and u.role = _role and u.name = _name
			and (public.can_approve_assignment(u.submission, u.role) or public.isPriorityZero(u.venue))
			and not public.isConflicted(u.submission)
		order by u.created_at
		for update
	loop
		_found := true;

		if exists (
			select 1 from public.submissions s
			where s.id = _row.submission and _scholar = any (s.authors)
		)
		or exists (
			select 1 from public.conflicts c
			where c.submissionid = _row.submission and c.scholarid = _scholar
		)
		or exists (
			select 1
			from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = _row.submission
				and a.approved
				and a.scholar <> _scholar
				and (a.role = _role or (_priority = 0 and r.priority = 0))
		) then
			_skipped := _skipped + 1;
			continue;
		end if;

		select a.id into _existing
		from public.assignments a
		where a.submission = _row.submission and a.role = _role and a.scholar = _scholar
		limit 1;

		if found then
			update public.assignments set approved = true where id = _existing;
		else
			insert into public.assignments (venue, submission, scholar, role, offer, approved)
			values (_venue, _row.submission, _scholar, _role, false, true);
		end if;

		delete from public.unmatched_assignments where id = _row.id;
		_matched := _matched || _row.submission;
	end loop;

	if not _found then
		raise exception 'You cannot match any assignments under that name and role';
	end if;

	return jsonb_build_object('matched', to_jsonb(_matched), 'skipped', _skipped);
end;
$$;
revoke
execute on function public.match_assignments (uuid, text, uuid, uuid)
from
	public,
	anon;
grant
execute on function public.match_assignments (uuid, text, uuid, uuid) to authenticated;

create or replace function public.assign_submissions (
	_venue uuid,
	_role uuid,
	_rows jsonb,
	_dry_run boolean
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := (select auth.uid());
	_priority integer;
	_row jsonb;
	_externalid text;
	_person uuid;
	_name text;
	_submission public.submissions;
	_holder uuid;
	_existing uuid;
	_verdict text;
	_seen text[] := array[]::text[];
	_results jsonb := '[]'::jsonb;
	_seated_by jsonb := '{}'::jsonb;
	_seated integer := 0;
	_kept integer := 0;
	_skipped integer := 0;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	-- The same people who may bulk import: they are the ones managing a backlog.
	if not (public.isAdmin(_venue) or public.isPriorityZero(_venue)) then
		raise exception 'Only venue admins and editors can assign from a list'
			using errcode = '42501';
	end if;

	select r.priority into _priority
	from public.roles r
	where r.id = _role and r.venueid = _venue;

	if _priority is null then
		raise exception 'That role does not belong to this venue';
	end if;

	if jsonb_typeof(_rows) is distinct from 'array' or jsonb_array_length(_rows) = 0 then
		raise exception 'No rows provided';
	end if;

	for _row in select * from jsonb_array_elements(_rows)
	loop
		_externalid := btrim(coalesce(_row->>'externalid', ''));
		_person := nullif(_row->>'person', '')::uuid;
		_name := nullif(btrim(coalesce(_row->>'name', '')), '');
		_holder := null;
		_verdict := null;

		if (_person is null) = (_name is null) then
			raise exception 'A row names either a scholar or an unmatched name';
		end if;

		-- Locked, so two people working the same list cannot both seat one paper.
		select s.* into _submission
		from public.submissions s
		where s.venue = _venue and s.externalid = _externalid
		for update;

		if not found then
			_verdict := 'missing';
		elsif _externalid = any(_seen) then
			_verdict := 'duplicate';
		elsif _submission.status <> 'reviewing' then
			_verdict := 'done';
		elsif _caller = any(_submission.authors) or public.isConflicted(_submission.id) then
			_verdict := 'recused';
		elsif _person is not null and not exists (
			select 1 from public.volunteers v
			where v.roleid = _role and v.scholarid = _person and v.active and v.accepted = 'accepted'
		) then
			_verdict := 'not_volunteer';
		elsif _person = any(_submission.authors) then
			_verdict := 'author';
		elsif _person is not null and exists (
			select 1 from public.conflicts c
			where c.submissionid = _submission.id and c.scholarid = _person
		) then
			_verdict := 'conflicted';
		elsif _person is not null and exists (
			select 1 from public.assignments a
			where a.submission = _submission.id and a.role = _role and a.scholar = _person
				and a.approved
		) then
			_verdict := 'already';
		else
			-- One seat per role, and one priority-0 seat per submission, since marking a
			-- submission done pays every approved priority-0 assignment on it.
			select a.scholar into _holder
			from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = _submission.id
				and a.approved
				and a.scholar is distinct from _person
				and (a.role = _role or (_priority = 0 and r.priority = 0))
			order by a.id
			limit 1;

			if _holder is not null then
				_verdict := 'held';
			elsif exists (
				select 1 from public.unmatched_assignments u
				where u.submission = _submission.id and u.role = _role
			) then
				_verdict := 'waiting';
			elsif _person is not null then
				_verdict := 'ready';
			else
				_verdict := 'keep';
			end if;
		end if;

		if _verdict <> 'missing' then
			_seen := _seen || _externalid;
		end if;

		if not _dry_run then
			if _verdict = 'ready' then
				-- An offer or claim by the same person becomes their approved assignment
				-- rather than a duplicate beside it, as match_assignments does.
				select a.id into _existing
				from public.assignments a
				where a.submission = _submission.id and a.role = _role and a.scholar = _person
				order by a.id
				limit 1;

				if _existing is not null then
					update public.assignments set approved = true where id = _existing;
				else
					insert into public.assignments (venue, submission, scholar, role, offer, approved)
					values (_venue, _submission.id, _person, _role, false, true);
				end if;

				_seated_by := jsonb_set(
					_seated_by,
					array[_person::text],
					to_jsonb(coalesce((_seated_by->>_person::text)::integer, 0) + 1)
				);
				_seated := _seated + 1;
				_verdict := 'seated';
			elsif _verdict = 'keep' then
				insert into public.unmatched_assignments (venue, submission, role, name)
				values (_venue, _submission.id, _role, _name);
				_kept := _kept + 1;
				_verdict := 'kept';
			else
				_skipped := _skipped + 1;
			end if;
		end if;

		_results := _results || jsonb_build_object(
			'externalid', _externalid,
			'submission', case when _verdict = 'missing' then null else _submission.id end,
			'title', case when _verdict = 'missing' then null else _submission.title end,
			'verdict', _verdict,
			'holder', _holder
		);
	end loop;

	return jsonb_build_object(
		'rows', _results,
		'seated', _seated,
		'seated_by', _seated_by,
		'kept', _kept,
		'skipped', _skipped
	);
end;
$$;
revoke
execute on function public.assign_submissions (uuid, uuid, jsonb, boolean)
from
	public,
	anon;
grant
execute on function public.assign_submissions (uuid, uuid, jsonb, boolean) to authenticated;

create or replace function public.currency_reserves (_currency uuid) returns table (
	venue uuid,
	title text,
	path text,
	reserve integer,
	owed integer,
	paid_out_90d integer,
	charged_90d integer,
	pending_mints integer,
	pending_mint_tokens integer
) language sql stable security definer
set
	search_path='' as $$
	select
		v.id,
		coalesce(nullif(btrim(v.short_title), ''), v.title),
		coalesce(v.slug, v.id::text),
		(
			select count(*)::integer from public.tokens t
			where t.currency = _currency and t.venue = v.id
		),
		(
			select coalesce(sum(c.amount), 0)::integer
			from public.assignments a
			join public.submissions s on s.id = a.submission
			join public.compensation c on c.submission_type = s.submission_type and c.role = a.role
			where a.venue = v.id
				and a.approved
				and not a.completed
				-- Redundant with `approved` (a declined row is never approved, per
				-- assignments_decline_only_offers_check), but states the intent.
				and a.declined_at is null
				and s.status = 'reviewing'
				and c.amount is not null
		),
		(
			select coalesce(sum(t.amount), 0)::integer from public.transactions t
			where t.currency = _currency and t.from_venue = v.id and t.status = 'approved'
				and t.created_at > now() - interval '90 days'
		),
		(
			select coalesce(sum(t.amount), 0)::integer from public.transactions t
			where t.currency = _currency and t.to_venue = v.id and t.from_scholar is not null
				and t.status = 'approved' and t.created_at > now() - interval '90 days'
		),
		(
			select count(*)::integer from public.transactions t
			where t.currency = _currency and t.to_venue = v.id and t.status = 'proposed'
				and t.from_scholar is null and t.from_venue is null
		),
		(
			select coalesce(sum(t.amount), 0)::integer from public.transactions t
			where t.currency = _currency and t.to_venue = v.id and t.status = 'proposed'
				and t.from_scholar is null and t.from_venue is null
		)
	from public.venues v
	where v.id in (select private.currency_venues (_currency))
	order by 2;
$$;

create or replace function public.queue_currency_digest (_currency uuid, _scholar uuid, _args text[]) returns integer language plpgsql security definer
set
	search_path='' as $$
declare
	_month date := date_trunc('month', now())::date;
	_count integer;
begin
	perform pg_advisory_xact_lock(hashtextextended('currency_digest:' || _currency::text || ':' || _scholar::text, 0));

	if exists (
		select 1 from public.currency_digests d
		where d.currency = _currency and d.scholar = _scholar and d.month = _month
	) then
		return 0;
	end if;

	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'CurrencyDigest', s.id, null, null, s.email, null, null, to_jsonb(_args)
	from public.scholars s
	join public.currencies c on c.id = _currency and s.id = any (c.minters)
	where s.id = _scholar
		and s.email is not null
		and public.notification_allowed (s.id, 'CurrencyDigest');
	get diagnostics _count = row_count;

	if _count > 0 then
		insert into public.currency_digests (currency, scholar, month) values (_currency, _scholar, _month);
	end if;

	return _count;
end;
$$;

create or replace function public.request_token_return (
	_currency uuid,
	_scholar uuid,
	_note text default ''
) returns integer language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_minter_name text;
	_minter_email text;
	_currency_name text;
	_balance integer;
	_count integer;
begin
	if not public.isminter(_caller, _currency) then
		raise exception 'Only this currency''s minters can ask holders to give tokens back';
	end if;
	if _scholar = _caller then
		raise exception 'You cannot ask yourself to give tokens back';
	end if;
	if char_length(coalesce(_note, '')) > 1000 then
		raise exception 'A note must be at most 1000 characters';
	end if;
	if exists (select 1 from public.erasures e where e.subject = _scholar and e.completed_at is not null) then
		raise exception 'This account was erased';
	end if;

	select coalesce(nullif(btrim(s.name), ''), 'A minter'), s.email
	into _minter_name, _minter_email
	from public.scholars s where s.id = _caller;
	if _minter_email is null then
		raise exception 'A request replies to you, so it needs a verified contact address'
			using hint = 'unverified';
	end if;

	select count(*)::integer into _balance
	from public.tokens t where t.currency = _currency and t.scholar = _scholar;
	if _balance = 0 then
		raise exception 'This scholar holds none of this currency';
	end if;

	select c.name into _currency_name from public.currencies c where c.id = _currency;

	perform pg_advisory_xact_lock(hashtextextended('token_return:' || _currency::text || ':' || _scholar::text, 0));

	-- ReturnRequestDays in currencyHealth.ts mirrors this, so the button can say why it is off.
	if exists (
		select 1 from public.token_return_requests r
		where r.currency = _currency and r.scholar = _scholar
			and r.requested_at > now() - interval '90 days'
	) then
		return 0;
	end if;

	insert into public.emails (event, scholar, sender, venue, email, reply_to, subject, message, args)
	select 'TokenReturnRequest', s.id, _caller, null, s.email, _minter_email, null, null,
		to_jsonb(array[_minter_name, _currency_name, _balance::text, s.id::text, btrim(coalesce(_note, ''))])
	from public.scholars s
	where s.id = _scholar and s.email is not null;
	get diagnostics _count = row_count;

	if _count > 0 then
		insert into public.token_return_requests (currency, scholar, requested_by)
		values (_currency, _scholar, _caller);
	end if;

	return _count;
end;
$$;

create or replace function public.isVenueInactive (_venueid uuid) RETURNS boolean LANGUAGE sql SECURITY INVOKER STABLE
set
	"search_path" to '' as $$
	select coalesce((select v.inactive is not null from public.venues v where v.id = _venueid), false);
$$;

create or replace function public.resolve_venue_reply_to () returns trigger language plpgsql
set
	"search_path" to '' as $$
begin
	if new.venue is not null and new.reply_to is null and new.event is distinct from 'NewVolunteer' then
		new.reply_to := public.venue_reply_to(new.venue);
	end if;
	return new;
end;
$$;

create or replace trigger enforce_offer_rules
before insert on public.assignments for each row
execute function public.enforce_offer_rules ();

-- Stored event names. The registry's copy gains the new names first (as
-- supabase/schemas/notification_settings.sql seeds it), so the emails and opt-outs can move
-- onto them; only then are the old names deleted, which would otherwise cascade away
-- everyone's opt-outs.
insert into
	public.notification_preferences (key, default_on)
values
	('AvailabilityReminder', true),
	('VolunteerDigest', true),
	('CallForVolunteers', true),
	('CompensationChanged', true),
	('CompensationRequested', true),
	('ConflictDeclared', false),
	('CurrencyDigest', true),
	('InviteAccepted', true),
	('NewOffer', true),
	('NewVolunteer', true),
	('ProposalSupported', true),
	('SubmissionClaimed', true),
	('SubmissionDone', true),
	('SubmissionsNeedEditors', true),
	('SubmissionsReady', true),
	('ThanksPendingReview', true),
	('ThanksReceived', true),
	('ThanksShared', true),
	('TokensMinted', false),
	('TokensReceived', true),
	('TransactionApproved', true),
	('TransactionsPending', true),
	('UnmatchedNameJoined', true),
	('VenueApproved', true),
	('VenueDeactivated', true),
	('VolunteerPaused', false)
on conflict (key) do update
set
	default_on=excluded.default_on;

insert into
	public.optional_emails (event, preference)
values
	('AvailabilityReminder', 'AvailabilityReminder'),
	('VolunteerDigest', 'VolunteerDigest'),
	('CallForVolunteers', 'CallForVolunteers'),
	('CompensationChanged', 'CompensationChanged'),
	('CompensationPending', 'CompensationRequested'),
	('CompensationRequested', 'CompensationRequested'),
	(
		'CompensationRequestedToAdmins',
		'CompensationRequested'
	),
	(
		'CompensationRequestedToEditors',
		'CompensationRequested'
	),
	('ConflictDeclared', 'ConflictDeclared'),
	('CurrencyDigest', 'CurrencyDigest'),
	('InviteAccepted', 'InviteAccepted'),
	('InviteDeclined', 'InviteAccepted'),
	('NewOffer', 'NewOffer'),
	('NewVolunteer', 'NewVolunteer'),
	('ProposalDeclined', 'VenueApproved'),
	('ProposalSupported', 'ProposalSupported'),
	('SubmissionClaimed', 'SubmissionClaimed'),
	('SubmissionDone', 'SubmissionDone'),
	(
		'SubmissionEditorConflicted',
		'SubmissionsNeedEditors'
	),
	('SubmissionNeedsEditor', 'SubmissionsNeedEditors'),
	(
		'SubmissionsNeedEditors',
		'SubmissionsNeedEditors'
	),
	('SubmissionsReady', 'SubmissionsReady'),
	('ThanksPendingReview', 'ThanksPendingReview'),
	('ThanksReceived', 'ThanksReceived'),
	('ThanksShared', 'ThanksShared'),
	('TokensMinted', 'TokensMinted'),
	('TokensReceived', 'TokensReceived'),
	('TransactionApproved', 'TransactionApproved'),
	('TransactionsPending', 'TransactionsPending'),
	('UnmatchedNameJoined', 'UnmatchedNameJoined'),
	('VenueApproved', 'VenueApproved'),
	('VenueDeactivated', 'VenueDeactivated'),
	('VenueReactivated', 'VenueDeactivated'),
	('VolunteerPaused', 'VolunteerPaused'),
	('VolunteerResumed', 'VolunteerPaused')
on conflict (event) do update
set
	preference=excluded.preference;

update public.emails e set event = m.new from (values ('NewBid', 'NewOffer'), ('BidDeclined', 'OfferDeclined'), ('CallForBids', 'CallForVolunteers'), ('BiddingDigestBacklog', 'VolunteerDigestBacklog'), ('BiddingDigest', 'VolunteerDigest')) as m (old, new) where e.event = m.old;
update public.notification_settings s set event = m.new from (values ('NewBid', 'NewOffer'), ('BidDeclined', 'OfferDeclined'), ('CallForBids', 'CallForVolunteers'), ('BiddingDigestBacklog', 'VolunteerDigestBacklog'), ('BiddingDigest', 'VolunteerDigest')) as m (old, new) where s.event = m.old;

delete from public.optional_emails
where
	event not in (
		'AvailabilityReminder',
		'VolunteerDigest',
		'CallForVolunteers',
		'CompensationChanged',
		'CompensationPending',
		'CompensationRequested',
		'CompensationRequestedToAdmins',
		'CompensationRequestedToEditors',
		'ConflictDeclared',
		'CurrencyDigest',
		'InviteAccepted',
		'InviteDeclined',
		'NewOffer',
		'NewVolunteer',
		'ProposalDeclined',
		'ProposalSupported',
		'SubmissionClaimed',
		'SubmissionDone',
		'SubmissionEditorConflicted',
		'SubmissionNeedsEditor',
		'SubmissionsNeedEditors',
		'SubmissionsReady',
		'ThanksPendingReview',
		'ThanksReceived',
		'ThanksShared',
		'TokensMinted',
		'TokensReceived',
		'TransactionApproved',
		'TransactionsPending',
		'UnmatchedNameJoined',
		'VenueApproved',
		'VenueDeactivated',
		'VenueReactivated',
		'VolunteerPaused',
		'VolunteerResumed'
	);

delete from public.notification_preferences
where
	key not in (
		'AvailabilityReminder',
		'VolunteerDigest',
		'CallForVolunteers',
		'CompensationChanged',
		'CompensationRequested',
		'ConflictDeclared',
		'CurrencyDigest',
		'InviteAccepted',
		'NewOffer',
		'NewVolunteer',
		'ProposalSupported',
		'SubmissionClaimed',
		'SubmissionDone',
		'SubmissionsNeedEditors',
		'SubmissionsReady',
		'ThanksPendingReview',
		'ThanksReceived',
		'ThanksShared',
		'TokensMinted',
		'TokensReceived',
		'TransactionApproved',
		'TransactionsPending',
		'UnmatchedNameJoined',
		'VenueApproved',
		'VenueDeactivated',
		'VolunteerPaused'
	);

-- The weekly digest's cron jobs, under the new names.
select cron.unschedule ('bidding-digest-weekly') where exists (select 1 from cron.job where jobname = 'bidding-digest-weekly');
select cron.unschedule ('bidding-digest-backlog') where exists (select 1 from cron.job where jobname = 'bidding-digest-backlog');

select
	cron.schedule (
		'volunteer-digest-weekly',
		'*/5 12-15 * * 1',
		$$
    select
      net.http_post(
        url:=replace(private.get_secret('supabase_url'), '127.0.0.1', 'host.docker.internal') || '/functions/v1/remind',
        headers:=jsonb_build_object(
            'Content-Type', 'application/json',
            'apikey', private.get_secret('secret_key')
        )::jsonb,
        body:=jsonb_build_object('job', 'volunteer-digest'),
        timeout_milliseconds:=145000
       );
    $$
	);

select
	cron.schedule (
		'volunteer-digest-backlog',
		'0 16 * * 1',
		$$ select public.report_volunteer_digest_backlog(); $$
	);
