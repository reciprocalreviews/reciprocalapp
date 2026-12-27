import { execSync } from 'node:child_process';
import { sql } from './test-utils';

/**
 * Prepare the local Supabase database for the suite.
 *
 * Three things happen here.
 *
 * 1. Unschedule the `reconcile-email-delivery` cron job. This runs in CI too, and must.
 *    The suite is served by `start:test`, whose functions don't accept the database's
 *    key, so every send_email() post to the `resend` function is refused. That used to be invisible —
 *    the post was best effort and swallowed its own failure — but delivery is recorded
 *    now (#27), so the reconciler would truthfully mark each of those emails `failed`,
 *    and any test touching the verification UI would start seeing the "we couldn't
 *    deliver" notice depending on whether the job happened to fire mid-run. That is a
 *    nondeterministic failure caused by a monitoring job doing its job correctly, which
 *    is the worst kind to debug. The delivery-failure surface is tested deterministically
 *    instead, by writing `delivery` directly — see emailVerification.end.ts.
 *
 * 2. Reset the database to the seed state. Unlike CI — which spins up a fresh, freshly-
 *    seeded Supabase instance for every run — the local stack persists data between runs.
 *    Mutations a test makes (spent tokens, accepted reviewer offers, edited submission
 *    costs, approved venue proposals, …) therefore accumulate across runs and eventually
 *    break tests that assume the seed values. Re-applying the seed restores the invariant
 *    every test relies on, so `npm run test:end` is reliable no matter how many times it
 *    has been run before. Skipped in CI, where `supabase start` already brings up a fresh
 *    seeded DB and a reset would only add time. We intentionally run `supabase db reset`
 *    directly rather than `npm run reset` so we don't regenerate the checked-in
 *    `src/data/database.ts` types on every test run.
 *
 * 3. Swap the database's key to the edge functions for one they refuse. The suite needs the
 *    `files` function, so the others are served too, and with a key they accept they would call
 *    Resend and ORCID for every email and profile a test touches. global-teardown.ts puts the
 *    key back, and fails the run if any call was accepted.
 *
 * The unschedule comes first, and outside the CI early return, because the reset re-runs
 * the migrations — which re-create the job.
 */
export default function globalSetup() {
	if (process.env.CI) {
		unscheduleDeliveryReconciler();
		refuseFunctionCalls();
		return;
	}
	console.log('[global-setup] Resetting local Supabase DB to seed state…');
	execSync('supabase db reset', { stdio: 'inherit' });
	unscheduleDeliveryReconciler();
	refuseFunctionCalls();
}

/** Stop the delivery reconciler for the duration of the suite. Guarded, because
 * cron.unschedule raises on a job that isn't there. */
function unscheduleDeliveryReconciler() {
	console.log('[global-setup] Unscheduling reconcile-email-delivery for the test run…');
	sql(
		`select cron.unschedule('reconcile-email-delivery') where exists (select 1 from cron.job where jobname = 'reconcile-email-delivery')`
	);
}

/** Keep the database's key to the edge functions aside, and give it one they don't accept. */
function refuseFunctionCalls() {
	console.log("[global-setup] Refusing the database's calls to edge functions for the test run…");
	sql(
		`select vault.update_secret(id, null, 'secret_key_paused') from vault.secrets where name = 'secret_key'`
	);
	sql(`select vault.create_secret('refused-during-tests', 'secret_key')`);
	awaitRefusals();
	sql(`delete from net._http_response`);
}

/** Wait until every edge function refuses the database. One still starting answers with a gateway
 * error, which global-teardown could not tell from a call that got through. */
function awaitRefusals() {
	const functions = ['resend', 'orcid', 'files'];
	const url = `replace(private.get_secret('supabase_url'), '127.0.0.1', 'host.docker.internal') || '/functions/v1/'`;
	for (let attempt = 0; attempt < 30; attempt++) {
		sql(`delete from net._http_response`);
		sql(
			`select net.http_post(url := ${url} || f, headers := jsonb_build_object('Content-Type', 'application/json', 'apikey', 'refused-during-tests'), body := jsonb_build_object('action', 'remove')) from unnest(array['${functions.join("','")}']) f`
		);
		execSync('sleep 2');
		if (
			sql(`select count(*) from net._http_response where status_code = 403`) ===
			functions.length.toString()
		)
			return;
	}
	const answers = sql(
		`select string_agg(coalesce(status_code::text, error_msg, '?'), ', ') from net._http_response`
	);
	throw new Error(
		`[global-setup] Not every edge function refused the database after a minute. They answered: ${answers || 'nothing'}`
	);
}
