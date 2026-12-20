-- Privileges in public match production's (20261223000000_tighten_grants.sql).
--
-- Production has no default privileges in public, so a new object there is granted only what
-- a migration writes out. Local, CI and staging used to grant anon, authenticated and
-- service_role everything on every new object, and so tested against looser permissions than
-- production enforces. These checks keep that from coming back.
begin;

create extension if not exists pgtap
with
	schema extensions;

select plan(4);

select is(
	(
		select count(*)::int
		from pg_default_acl d
		join pg_namespace n on n.oid = d.defaclnamespace
		cross join lateral aclexplode(d.defaclacl) a
		where n.nspname = 'public'
			and d.defaclrole = 'postgres'::regrole
			and a.grantee in ('anon'::regrole, 'authenticated'::regrole, 'service_role'::regrole)
	),
	0,
	'postgres grants nothing by default in public to anon, authenticated or service_role'
);

create table public.default_privileges_probe (id int);
create function public.default_privileges_probe () returns int language sql as $$ select 1 $$;

select ok(
	not has_table_privilege('anon', 'public.default_privileges_probe', 'SELECT')
	and not has_table_privilege('authenticated', 'public.default_privileges_probe', 'SELECT')
	and not has_table_privilege('service_role', 'public.default_privileges_probe', 'SELECT'),
	'a new table is granted to no client role'
);

select is(
	(
		select count(*)::int
		from pg_proc p
		cross join lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
		where p.oid = 'public.default_privileges_probe()'::regprocedure
			and a.grantee in ('anon'::regrole, 'authenticated'::regrole, 'service_role'::regrole)
	),
	0,
	'a new function is granted to no client role by name'
);

-- PostgreSQL still grants EXECUTE on a new function to PUBLIC, which every role inherits, so
-- a function closed to signed-out visitors still needs `revoke execute ... from public, anon`.
select ok(
	has_function_privilege('anon', 'public.default_privileges_probe()', 'EXECUTE'),
	'PUBLIC still executes a new function until it is revoked'
);

select * from finish();

rollback;
