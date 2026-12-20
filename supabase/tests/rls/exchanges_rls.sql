-- RLS tests for public.exchanges.
--
-- Authorization model under test:
--   SELECT  anyone (anon + authenticated) may view exchanges.
--   INSERT  nobody, directly. An exchange is an agreement between every minter of
--   UPDATE  two currencies, so no single one of them may write it; the definer
--   DELETE  functions that record it (#34, #35) count the approvals themselves.
--
-- These used to admit a minter of either currency, which let one minter insert a
-- row already marked approved, or rewrite or delete one the others had agreed.

\ir ../_helpers/helpers.sql.inc

begin;
create extension if not exists pgtap with schema extensions;
select plan(9);

-- ---- Fixtures (owner context) -------------------------------------------------
select tests.clear_authentication();
select tests.create_scholar('xch_minter_from@test.local') as minter_from \gset
select tests.create_scholar('xch_minter_to@test.local') as minter_to \gset
select tests.create_scholar('xch_outsider@test.local') as outsider \gset
select tests.create_currency(array[:'minter_from']::uuid[]) as cur_from \gset
select tests.create_currency(array[:'minter_to']::uuid[]) as cur_to \gset

-- An exchange between cur_from and cur_to (inserted in owner context).
insert into public.exchanges (currency_from, currency_to, amount_from, amount_to, proposer)
values (:'cur_from', :'cur_to', 2, 1, :'minter_from')
returning id as xch \gset

-- ---- Policy shape -------------------------------------------------------------
select policies_are(
	'public', 'exchanges',
	array[
		'anyone can view exchanges',
		'exchanges are only created by definer rpcs',
		'exchanges are only updated by definer rpcs',
		'exchanges cannot be deleted'
	]
);

-- ---- SELECT -------------------------------------------------------------------
select tests.authenticate_as(:'minter_from');
select isnt_empty(
	$$ select 1 from public.exchanges where id = $$ || quote_literal(:'xch'),
	'a minter of currency_from can see the exchange'
);

select tests.authenticate_as(:'outsider');
select isnt_empty(
	$$ select 1 from public.exchanges where id = $$ || quote_literal(:'xch'),
	'an unrelated authenticated scholar can see the exchange (public read)'
);

select tests.authenticate_as_anon();
select isnt_empty(
	$$ select 1 from public.exchanges where id = $$ || quote_literal(:'xch'),
	'anonymous visitors can see the exchange (public read)'
);

-- ---- Writes: refused for everyone, minters included ------------------------------
select tests.authenticate_as(:'minter_from');
select throws_ok(
	$$ insert into public.exchanges (currency_from, currency_to, amount_from, amount_to, proposer, status)
	   values ($$ || quote_literal(:'cur_to') || $$, $$ || quote_literal(:'cur_from') || $$, 1, 1, $$
		|| quote_literal(:'minter_from') || $$, 'active') $$,
	'42501', null,
	'a minter cannot insert an exchange directly, approved or otherwise'
);
select throws_ok(
	$$ update public.exchanges set amount_to = 7 where id = $$ || quote_literal(:'xch'),
	'42501', null,
	'a minter of currency_from cannot rewrite the exchange'
);

select tests.authenticate_as(:'minter_to');
select throws_ok(
	$$ update public.exchanges set status = 'active' where id = $$ || quote_literal(:'xch'),
	'42501', null,
	'a minter of currency_to cannot approve the exchange on their own'
);
select throws_ok(
	$$ delete from public.exchanges where id = $$ || quote_literal(:'xch'),
	'42501', null,
	'a minter cannot delete the exchange'
);

select tests.authenticate_as_anon();
select throws_ok(
	$$ insert into public.exchanges (currency_from, currency_to, amount_from, amount_to, proposer)
	   values ($$ || quote_literal(:'cur_from') || $$, $$ || quote_literal(:'cur_to') || $$, 1, 1, $$
		|| quote_literal(:'outsider') || $$) $$,
	'42501', null,
	'an anonymous visitor cannot create an exchange'
);

select * from finish();
rollback;
