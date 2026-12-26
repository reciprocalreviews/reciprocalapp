-- Whether a venue's reviewing happens here or in another system: stewards enable it, admins
-- choose it, and it takes two people who could each handle a paper the other can't.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select plan(31);

select tests.clear_authentication();
select tests.create_scholar('vh_steward@test.local', true) as steward \gset
select tests.create_scholar('vh_admin@test.local') as admin \gset
select tests.create_scholar('vh_editor@test.local') as editor \gset
select tests.create_scholar('vh_reviewer@test.local') as reviewer \gset
select tests.create_scholar('vh_author@test.local') as author \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as lower \gset
select tests.create_submission_type(:'ven') as stype \gset
select tests.create_volunteer(:'reviewer', :'lower');
-- An admin who also volunteers in the top role is still one person.
select tests.create_volunteer(:'admin', :'top');

select is(
	(select array[hosting_enabled, hosts_reviews, review_waits_for_payment] from public.venues where id = :'ven'),
	array[false, false, true],
	'a venue reviews elsewhere until told otherwise, and would wait for unpaid charges'
);

-- ---- Nobody changes the switches directly --------------------------------------
select tests.authenticate_as(:'admin');
select throws_ok(
	format('update public.venues set hosting_enabled = true where id = %L', :'ven'), '42501', null,
	'an admin cannot enable hosting with a direct update'
);
select throws_ok(
	format('update public.venues set hosts_reviews = true where id = %L', :'ven'), '42501', null,
	'nor turn it on with one'
);
select throws_ok(
	format('select public.set_venue_hosting_enabled(%L, true)', :'ven'), 'RR010', null,
	'an admin cannot enable hosting for their venue'
);
select throws_ok(
	format('select public.set_venue_hosts_reviews(%L, true)', :'ven'), 'RR043', null,
	'an admin cannot host reviewing before a steward enables it'
);
select tests.authenticate_as(:'steward');
select throws_ok(
	format('update public.venues set hosts_reviews = true where id = %L', :'ven'), '42501', null,
	'a steward has no direct update either'
);
select lives_ok(
	format('select public.set_venue_hosting_enabled(%L, true)', :'ven'),
	'a steward enables hosting'
);
select is(
	(select array[hosting_enabled, hosts_reviews] from public.venues where id = :'ven'), array[true, false],
	'which lets the venue choose it and does not choose for them'
);
select throws_ok(
	format('select public.set_venue_hosts_reviews(%L, true)', :'ven'), 'RR006', null,
	'the choice is an admin''s, not a steward''s'
);

-- ---- The manuscript ID pattern --------------------------------------------------
select tests.authenticate_as(:'admin');
select throws_ok(
	format('select public.set_venue_hosts_reviews(%L, true)', :'ven'), 'RR044', null,
	'hosting needs a manuscript ID pattern'
);
select throws_ok(
	format('update public.venues set manuscript_id_pattern = %L where id = %L', 'ToK-{year}', :'ven'), '23514', null,
	'a pattern without a number would give every paper the same ID'
);
select throws_ok(
	format('update public.venues set manuscript_id_pattern = %L where id = %L', 'ToK {number}', :'ven'), '23514', null,
	'a pattern has no spaces'
);
select throws_ok(
	format('update public.venues set manuscript_id_pattern = %L where id = %L', '{number}-{number}', :'ven'), '23514', null,
	'a pattern has one number'
);
select lives_ok(
	format('update public.venues set manuscript_id_pattern = %L where id = %L', 'ToK-{year}-{number}', :'ven'),
	'an admin sets the pattern'
);

-- ---- Cover ----------------------------------------------------------------------
select results_eq(
	format('select scholar from public.venue_cover(%L)', :'ven'),
	format('values (%L::uuid)', :'admin'),
	'an admin who is also an editor counts once, and a lower role does not count'
);
select throws_ok(
	format('select public.set_venue_hosts_reviews(%L, true)', :'ven'), 'RR045', null,
	'one person cannot cover for themselves'
);
select tests.clear_authentication();
select tests.create_volunteer(:'editor', :'top', 'invited') as v_editor \gset
select tests.authenticate_as(:'admin');
select is(
	(select count(*)::int from public.venue_cover(:'ven')), 1,
	'an editor who has not accepted is not cover'
);
select tests.clear_authentication();
update public.volunteers set accepted = 'accepted', active = false where id = :'v_editor';
select tests.authenticate_as(:'admin');
select is(
	(select count(*)::int from public.venue_cover(:'ven')), 1,
	'nor is one who has paused'
);
select tests.clear_authentication();
update public.volunteers set active = true where id = :'v_editor';
select tests.authenticate_as(:'reviewer');
select is_empty(
	format('select scholar from public.venue_cover(%L)', :'ven'),
	'a volunteer is not told who could cover'
);
select tests.authenticate_as_anon();
select throws_ok(
	format('select scholar from public.venue_cover(%L)', :'ven'), '42501', null,
	'and a visitor cannot ask'
);

-- ---- Turning it on, and what that changes ----------------------------------------
select tests.authenticate_as(:'author');
select lives_ok(
	format(
		$$ select public.create_submission(%L, 'VH-1', null, null, %L, array[%L]::uuid[], array[0], 'Before', 'E', null, 'P') $$,
		:'ven', :'stype', :'author'
	),
	'while the venue reviews elsewhere, submitting works as it did'
);
select throws_ok(
	format('select public.set_venue_hosts_reviews(%L, true)', :'ven'), 'RR006', null,
	'an author cannot turn hosting on'
);
select tests.authenticate_as(:'admin');
select lives_ok(
	format('select public.set_venue_hosts_reviews(%L, true)', :'ven'),
	'with two people and a pattern, an admin can'
);
select throws_ok(
	format('update public.venues set manuscript_id_pattern = null where id = %L', :'ven'), '23514', null,
	'the pattern cannot be cleared while papers need it'
);
select tests.authenticate_as(:'author');
select throws_ok(
	format(
		$$ select public.create_submission(%L, 'VH-2', null, null, %L, array[%L]::uuid[], array[0], 'After', 'E', null, 'P') $$,
		:'ven', :'stype', :'author'
	),
	'RR046', null,
	'a venue that hosts reviewing takes no submissions recorded from another system'
);
select results_eq(
	$$ select hosted, stage::text, abstract, status::text from public.submissions where externalid = 'VH-1' $$,
	$$ values (false, null::text, null::text, 'reviewing') $$,
	'a paper already under way finishes the way it started'
);
select throws_ok(
	$$ select submitter from public.submissions $$, '42501', null,
	'who submitted a paper cannot be read, since that names an author'
);
select throws_ok(
	$$ update public.submissions set hosted = true where externalid = 'VH-1' $$, '42501', null,
	'an author cannot make a paper hosted'
);

-- Losing cover is a warning, not a shutdown: papers are under way.
select tests.clear_authentication();
update public.volunteers set active = false where id = :'v_editor';
select ok((select hosts_reviews from public.venues where id = :'ven'), 'losing cover turns nothing off');

-- A steward withdrawing hosting ends it.
select tests.authenticate_as(:'steward');
select lives_ok(
	format('select public.set_venue_hosting_enabled(%L, false)', :'ven'), 'a steward can withdraw hosting'
);
select is(
	(select array[hosting_enabled, hosts_reviews] from public.venues where id = :'ven'), array[false, false],
	'which returns new papers to the venue''s own system'
);

select * from finish();
rollback;
