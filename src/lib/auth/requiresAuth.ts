import { isEmailedKey } from '#lib/data/invitation.js';

/**
 * The pages anyone may use signed out. Exported so the email renderer's copy (PUBLIC_PATHS in
 * supabase/functions/_shared/templates.ts, which an edge function cannot import from here) can
 * be tested against it.
 *
 * Every page the footer links to belongs here. `/help`, `/contact` and `/brand` were
 * missing, so a visitor holding a stale or revoked cookie was redirected away from
 * them — including from `/contact`, the support front door, which is precisely where
 * someone whose session has broken needs to arrive. The omission was invisible for
 * `/help` while it was prerendered, because the redirect below never ran for a page
 * served from the filesystem; it is rendered per request now.
 */
export const PUBLIC_PREFIXES = [
	'/login',
	'/about',
	'/help',
	'/contact',
	'/brand',
	'/terms',
	'/updates',
	'/verify',
	'/authorship'
];

/**
 * Whether a route requires an authenticated session. Public routes — the landing page,
 * login, the marketing pages, and the email-verification and authorship links (followed while
 * logged out) — return false; everything else returns true. An invitation to review is public only
 * by an emailed link, whose reader may have no account; one to an account is read signed in. A leading `/<lang>` locale prefix is
 * ignored. Used to decide whether a lost/expired session should bounce the scholar to the
 * login page (see src/routes/+layout.ts and +layout.svelte).
 */
export function requiresAuth(pathname: string): boolean {
	const path = pathname.replace(/^\/[a-z]{2}(?=\/|$)/, '') || '/';
	if (path === '/') return false;
	const invitation = path.match(/^\/invitation\/([^/]+)$/);
	if (invitation && isEmailedKey(invitation[1])) return false;
	return !PUBLIC_PREFIXES.some((prefix) => path === prefix || path.startsWith(`${prefix}/`));
}
