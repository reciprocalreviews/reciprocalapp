-- Offer budgets and the rules on placing an offer (public.enforce_offer_rules).
--
-- A volunteer's budget for a role is the role's max_offers. Every volunteer for a submission
-- under review counts -- pending, approved or declined. Offers already placed are never
-- removed; a scholar over budget just cannot volunteer again. Under test:
--   * max_offers, raising and lowering it, that papers no longer caps it, the check
--     constraint, and turning the limit off
--   * done submissions give their offers back; declined and approved offers do not
--   * RR026 for a role that takes no offers, a done submission, a second offer, a full role
--   * whoever may approve the assignment is exempt
--   * who may read a budget

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(25);

-- ---- Fixtures (owner context) -------------------------------------------------
select tests.clear_authentication();

select tests.create_scholar('bb_minter@test.local') as minter \gset
select tests.create_scholar('bb_admin@test.local') as admin \gset
select tests.create_scholar('bb_offerer@test.local') as volunteer \gset
select tests.create_scholar('bb_other@test.local') as other \gset
select tests.create_scholar('bb_author@test.local') as author \gset

select tests.create_currency(array[:'minter']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset

select tests.create_role(:'ven', 0, null, false, false) as editor \gset
select tests.create_role(:'ven', 1, :'editor', true, false) as reviewer \gset
select tests.create_role(:'ven', 2, :'editor', false, false) as no_offers \gset

select tests.create_volunteer(:'volunteer', :'reviewer', 'accepted') as v_offerer \gset
select tests.create_volunteer(:'volunteer', :'no_offers', 'accepted') as v_no_offers \gset

update public.roles set max_offers = 3 where id = :'reviewer';

select tests.create_submission_type(:'ven') as stype \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as s1 \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as s2 \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as s3 \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as s4 \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as s5 \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as s6 \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as s7 \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as s8 \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as s9 \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as s10 \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as s11 \gset
select tests.create_submission(:'ven', :'stype', array[:'author']::uuid[]) as s12 \gset

-- Place an offer as whoever is authenticated, the one way an offer is made: through
-- public.place_offer, with an answer. p_venue and p_scholar are kept so the calls below
-- read as before; the offer is always the caller's own.
create function tests.offer (p_venue uuid, p_submission uuid, p_scholar uuid, p_role uuid)
returns uuid language sql as $$
	select public.place_offer(p_submission, p_role, 'peer review');
$$;

-- ---- Max offers ------------------------------------------------------------------
select tests.authenticate_as(:'volunteer');
select lives_ok(
	format('select tests.offer(%L, %L, %L, %L)', :'ven', :'s1', :'volunteer', :'reviewer'),
	'a first offer fits the budget'
);
select lives_ok(
	format('select tests.offer(%L, %L, %L, %L); select tests.offer(%L, %L, %L, %L)',
		:'ven', :'s2', :'volunteer', :'reviewer', :'ven', :'s3', :'volunteer', :'reviewer'),
	'offers up to max offers fit the budget'
);
select results_eq(
	format('select used, offer_limit from public.my_offer_budget(%L)', :'reviewer'),
	$$ values (3, 3) $$,
	'my_offer_budget reports three of three used'
);
select throws_ok(
	format('select tests.offer(%L, %L, %L, %L)', :'ven', :'s4', :'volunteer', :'reviewer'),
	'RR025',
	null,
	'an offer past max offers is refused'
);

-- ---- Raising the limit --------------------------------------------------------
select tests.clear_authentication();
update public.roles set max_offers = 6 where id = :'reviewer';
select tests.authenticate_as(:'volunteer');
select results_eq(
	format('select offer_limit from public.my_offer_budget(%L)', :'reviewer'),
	$$ values (6) $$,
	'raising max offers raises the limit'
);
select lives_ok(
	format('select tests.offer(%L, %L, %L, %L)', :'ven', :'s4', :'volunteer', :'reviewer'),
	'an offer within the raised limit fits'
);

-- ---- Over budget already -------------------------------------------------------
-- Back to a limit of 3 with four offers placed: the offers stay, and no more may be placed.
select tests.clear_authentication();
update public.roles set max_offers = 3 where id = :'reviewer';
select tests.authenticate_as(:'volunteer');
select results_eq(
	format('select count(*)::integer from public.assignments where scholar = %L and role = %L', :'volunteer', :'reviewer'),
	$$ values (4) $$,
	'lowering the limit leaves offers already placed'
);
select throws_ok(
	format('select tests.offer(%L, %L, %L, %L)', :'ven', :'s5', :'volunteer', :'reviewer'),
	'RR025',
	null,
	'a scholar over budget cannot volunteer again'
);

-- ---- Done submissions give their offers back ------------------------------------
-- Two done: two offers still count against a limit of 3.
select tests.clear_authentication();
update public.submissions set status = 'done' where id in (:'s1', :'s2');
select tests.authenticate_as(:'volunteer');
select results_eq(
	format('select used, offer_limit from public.my_offer_budget(%L)', :'reviewer'),
	$$ values (2, 3) $$,
	'volunteers for done submissions do not count'
);
select lives_ok(
	format('select tests.offer(%L, %L, %L, %L)', :'ven', :'s5', :'volunteer', :'reviewer'),
	'a done submission frees room for another offer'
);

-- ---- Declined and approved offers still count -----------------------------------
select tests.clear_authentication();
update public.assignments
set declined_at = now(), declined_by = :'admin', decline_reason = 'Not a fit'
where scholar = :'volunteer' and submission = :'s5';
update public.assignments set approved = true where scholar = :'volunteer' and submission = :'s3';
select tests.authenticate_as(:'volunteer');
select results_eq(
	format('select used from public.my_offer_budget(%L)', :'reviewer'),
	$$ values (3) $$,
	'declined and approved offers still count against the budget'
);
select throws_ok(
	format('select tests.offer(%L, %L, %L, %L)', :'ven', :'s6', :'volunteer', :'reviewer'),
	'RR025',
	null,
	'a declined offer does not free room for another'
);

-- ---- Papers no longer caps offers ------------------------------------------------
-- The papers a volunteer offers to review once capped their offers at three times it.
select tests.clear_authentication();
update public.roles set max_offers = 10 where id = :'reviewer';
update public.volunteers set papers = 1 where id = :'v_offerer';
select tests.authenticate_as(:'volunteer');
select results_eq(
	format('select offer_limit from public.my_offer_budget(%L)', :'reviewer'),
	$$ values (10) $$,
	'a volunteer''s papers do not change the limit'
);
select lives_ok(
	format('select tests.offer(%L, %L, %L, %L)', :'ven', :'s6', :'volunteer', :'reviewer'),
	'a volunteer may volunteer past three times their papers'
);

-- ---- Max offers is at least one --------------------------------------------------
select tests.clear_authentication();
select throws_ok(
	format('update public.roles set max_offers = 0 where id = %L', :'reviewer'),
	'23514',
	null,
	'max offers of zero is refused; turning the limit off is null'
);

-- ---- Turning the budget off ----------------------------------------------------
select tests.clear_authentication();
update public.roles set max_offers = null where id = :'reviewer';
select tests.authenticate_as(:'volunteer');
select results_eq(
	format('select offer_limit from public.my_offer_budget(%L)', :'reviewer'),
	$$ values (null::integer) $$,
	'a role without max offers has no budget'
);
select lives_ok(
	format('select tests.offer(%L, %L, %L, %L); select tests.offer(%L, %L, %L, %L)',
		:'ven', :'s7', :'volunteer', :'reviewer', :'ven', :'s8', :'volunteer', :'reviewer'),
	'a role without a budget takes any number of offers'
);

-- ---- RR026: offers the submissions page never offered ---------------------------
select throws_ok(
	format('select tests.offer(%L, %L, %L, %L)', :'ven', :'s9', :'volunteer', :'no_offers'),
	'RR026',
	null,
	'a volunteer cannot volunteer for a role that takes no offers'
);
select throws_ok(
	format('select tests.offer(%L, %L, %L, %L)', :'ven', :'s1', :'volunteer', :'reviewer'),
	'RR026',
	null,
	'a volunteer cannot volunteer for a done submission'
);
select throws_ok(
	format('select tests.offer(%L, %L, %L, %L)', :'ven', :'s7', :'volunteer', :'reviewer'),
	'RR026',
	null,
	'a volunteer cannot volunteer twice on one submission in one role'
);
select tests.clear_authentication();
select tests.create_assignment(:'ven', :'s9', :'other', :'reviewer', true, false) as seated \gset
select tests.authenticate_as(:'volunteer');
select throws_ok(
	format('select tests.offer(%L, %L, %L, %L)', :'ven', :'s9', :'volunteer', :'reviewer'),
	'RR026',
	null,
	'a volunteer cannot volunteer for a role already full on the submission'
);

-- ---- Approvers are exempt ------------------------------------------------------
select tests.authenticate_as(:'admin');
select lives_ok(
	format(
		'insert into public.assignments (venue, submission, scholar, role, offer) values (%L, %L, %L, %L, true)',
		:'ven', :'s10', :'admin', :'no_offers'
	),
	'whoever may approve the assignment is not held to the offer rules'
);

-- ---- Who may read a budget -----------------------------------------------------
select tests.authenticate_as(:'other');
select results_eq(
	format('select used from public.my_offer_budget(%L)', :'reviewer'),
	$$ values (0) $$,
	'my_offer_budget answers only for the caller'
);
select tests.clear_authentication();
select ok(
	not has_function_privilege('authenticated', 'public._offer_limit(uuid, uuid)', 'execute'),
	'a client cannot read another scholar''s budget through _offer_limit'
);
select ok(
	not has_function_privilege('anon', 'public.my_offer_budget(uuid)', 'execute'),
	'anon cannot call my_offer_budget'
);

select * from finish();

rollback;
