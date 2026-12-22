-- Tests for erasure and export.
--
-- Erasure has to satisfy two things that pull against each other: destroy
-- everything that identifies a person, and leave the records other people depend
-- on intact. The tests below check both directions, because getting either wrong
-- is a failure — one is a broken promise, the other is a corrupted database.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(24);

select tests.clear_authentication();
select tests.create_scholar('era_subject@test.local') as subject \gset
select tests.create_scholar('era_other@test.local') as other \gset
select tests.create_scholar('era_minter@test.local') as minter \gset
select tests.create_scholar('era_admin@test.local') as admin \gset
select tests.create_scholar('era_steward@test.local', true) as steward \gset
select tests.create_currency(array[:'minter']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset

-- Give the subject some history: tokens, a transaction, and a volunteer record.
select tests.authenticate_as(:'minter');
select public.mint_tokens(:'cur', 4, :'ven', 'erasure fixture') as _m \gset
select tests.clear_authentication();

select tests.authenticate_as(:'admin');
select public.transfer_tokens(:'cur', :'ven', 'venueid', :'subject', 'scholarid', 2, 'payout', null) as _t \gset
select tests.clear_authentication();

select tests.create_role(:'ven', 0) as role \gset
select tests.create_volunteer(:'subject', :'role') as vol \gset

-- Free text the subject wrote about what they can evaluate: on the profile, and in an offer.
update public.scholars set topics = 'era topics', methods = 'era methods' where id = :'subject';
select tests.create_submission_type(:'ven') as stype \gset
select tests.create_submission(:'ven', :'stype', array[:'other']::uuid[]) as sub \gset
insert into public.assignments (submission, scholar, role, venue, offer, approved)
values (:'sub', :'subject', :'role', :'ven', true, false) returning id as offer_id \gset
insert into public.offer_expertise (assignment, expertise) values (:'offer_id', 'era offer answer');

-- Mail about SOMEBODY ELSE that merely copied the subject, and named them as the address a
-- reply should reach. Neither `scholar` nor `sender` is the subject, so neither branch of
-- the scrub matches this row -- which is exactly why the address-keyed pass exists. The
-- send trigger posts to the Resend function via a vault secret the RLS CI job doesn't set,
-- and none of this depends on delivery, so it is disabled for this rolled-back test.
alter table public.emails disable trigger send_on_email_insert;
insert into public.emails (event, scholar, sender, venue, email, cc, reply_to, args)
values ('NewVolunteer', :'other', null, :'ven', 'era_other@test.local',
        array['era_subject@test.local'], 'era_subject@test.local', '[]'::jsonb);

-- The venue sends replies to the subject's own address, in a different case, among others.
update public.venues set reply_emails = array['office@example.org', 'Era_Subject@example.org', 'z@example.org'] where id = :'ven';
update public.scholars set email = 'era_subject@example.org' where id = :'subject';
update public.emails set cc = array['era_subject@example.org'], reply_to = 'era_subject@example.org'
where event = 'NewVolunteer' and venue = :'ven';
insert into public.emails (event, scholar, sender, venue, email, args)
values ('SubmissionCharged', :'other', null, :'ven', 'era_other@test.local', '[]'::jsonb);

-- ---- Export ---------------------------------------------------------------------
-- The ORCID mirror, seeded as the owner so there is something for erasure to destroy.
-- Inserted before the subject erases themselves, below.
insert into public.orcid_profiles (scholar, orcid, employment_organization, keywords, fetch_status)
values (:'subject', '0000-0001-9999-9999', 'University of Test', array['testing'], 'ok');

select tests.authenticate_as(:'subject');

select isnt(
	(public.export_scholar_data() -> 'scholar' ->> 'email'),
	null,
	'a scholar can export their own data'
);

select is(
	(public.export_scholar_data() -> 'offer_expertise' -> 0 ->> 'expertise'),
	'era offer answer',
	'the export includes what they said they could evaluate when offering'
);

select is(
	(select jsonb_array_length(public.export_scholar_data() -> 'transactions')),
	1,
	'the export includes their transactions'
);

-- Only possible because of token_events: before the ledger there was no record of
-- where a scholar's tokens had been.
select cmp_ok(
	(select jsonb_array_length(public.export_scholar_data() -> 'token_history')),
	'>=', 2,
	'the export includes their token history'
);

-- ---- Export authorization -------------------------------------------------------
select throws_ok(
	$$ select public.export_scholar_data( $$ || quote_literal(:'other') || $$ ) $$,
	'RR006',
	null,
	'a scholar cannot export someone else''s data'
);

select tests.authenticate_as(:'steward');
select lives_ok(
	$$ select public.export_scholar_data( $$ || quote_literal(:'subject') || $$ ) $$,
	'a steward can export on a scholar''s behalf'
);

-- ---- Erasure authorization ------------------------------------------------------
select tests.authenticate_as(:'other');
select throws_ok(
	$$ select public.erase_scholar( $$ || quote_literal(:'subject') || $$ ) $$,
	'RR006',
	null,
	'a scholar cannot erase someone else'
);

-- ---- Erasure --------------------------------------------------------------------
select tests.authenticate_as(:'subject');
select lives_ok(
	'select public.erase_scholar()',
	'a scholar can erase themselves'
);
select tests.clear_authentication();

select is(
	(select coalesce(name, '') || coalesce(email, '') || coalesce(orcid, '') || status
		from public.scholars where id = :'subject'),
	'',
	'every identifying field on the scholar is gone'
);

select is(
	(select topics || methods from public.scholars where id = :'subject'),
	'',
	'the topics and methods they wrote are gone'
);

select is(
	(select count(*)::int from public.offer_expertise where assignment = :'offer_id'),
	0,
	'what they wrote when offering is gone'
);

select is(
	(select count(*)::int from auth.users
		where id = :'subject' and (email like 'erased-%@invalid') and encrypted_password is null),
	1,
	'the auth identity is destroyed but the row survives, so the foreign keys hold'
);

-- An erased address must not survive in mail about other people. It did, until `cc` and
-- `reply_to` existed to hold it and nothing looked for it there.
select is(
	(select cc from public.emails
		where event = 'NewVolunteer' and venue = :'ven' and email = 'era_other@test.local'),
	null,
	'the erased scholar is no longer copied on mail about someone else'
);

select is(
	(select reply_to from public.emails
		where event = 'NewVolunteer' and venue = :'ven' and email = 'era_other@test.local'),
	null,
	'the erased scholar is no longer the address replies to that mail would reach'
);

select is(
	(select reply_emails from public.venues where id = :'ven'),
	array['office@example.org', 'z@example.org'],
	'nor one of the addresses a venue sends its replies to, and the others stay'
);
select is(
	(select reply_to from public.emails where event = 'SubmissionCharged' and venue = :'ven'),
	'office@example.org, z@example.org',
	'mail that replied to several addresses keeps only the others'
);

-- Only the erased scholar's address leaves. The rest of the row belongs to other people.
select is(
	(select email from public.emails
		where event = 'NewVolunteer' and venue = :'ven' and email = 'era_other@test.local'),
	'era_other@test.local',
	'the other recipient of that mail keeps their own address'
);

-- ---- What must NOT be destroyed --------------------------------------------------
-- The transaction belongs to the venue's records as much as to the scholar; the
-- tokens are currency. Losing either would corrupt other people's history.
select is(
	(select count(*)::int from public.transactions where to_scholar = :'subject'),
	1,
	'their transactions survive as records of what the venue paid'
);

select is(
	(select count(*)::int from public.tokens where scholar = :'subject'),
	2,
	'their tokens are not destroyed — they are currency, not personal data'
);

-- The property an earlier design would have broken: nulling token_events.scholar
-- would leave every one of those tokens claiming no owner, and the ledger would
-- no longer reconstruct.
select is(
	((public.reconcile_ledger() -> 'invariants' ->> 'replay_mismatches')::int),
	0,
	'the ledger still reconstructs after erasure'
);

-- ---- The record that survives a restore -------------------------------------------
select is(
	(select count(*)::int from public.erasures where subject = :'subject' and completed_at is not null),
	1,
	'the erasure is recorded so it can be re-applied after a restore'
);

-- ---- Erasure destroys the privilege with the identity ----------------------------
-- A tombstone that is still a steward appears on the public /about list as
-- "anonymous", still satisfies isSteward(), and would satisfy set_steward's
-- last-steward guard on behalf of a uuid nobody can sign into — letting the last
-- real steward be demoted while nobody is left who can act.
select tests.authenticate_as(:'steward');
select public.erase_scholar() as _erased_steward \gset

select tests.clear_authentication();
select is(
	(select steward from public.scholars where id = :'steward'),
	false,
	'erasing a steward revokes their stewardship'
);

-- ---- The ORCID mirror goes with the identity --------------------------------------
-- The foreign key is ON DELETE CASCADE, and that is not what removes this: erasure
-- anonymises the scholar row in place rather than deleting it, so no cascade fires. If
-- the explicit delete in forget_scholar were dropped, this row would survive with the
-- erased scholar's affiliation and publication history still attached to their uuid.
select is(
	(select count(*)::int from public.orcid_profiles where scholar = :'subject'),
	0,
	'erasure destroys the ORCID mirror, which no cascade would have removed'
);

-- The iD is nulled too, so nothing can re-fetch the row back: claim_orcid_refresh skips a
-- scholar with no iD, which is the guard that makes the delete above stick.
select is(
	(select orcid from public.scholars where id = :'subject'),
	null,
	'the erased scholar has no iD left to re-fetch a mirror with'
);

select * from finish();
rollback;
