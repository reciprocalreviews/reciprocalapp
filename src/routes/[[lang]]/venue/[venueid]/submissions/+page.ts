import { redirect } from '@sveltejs/kit';
import { NO_VENUE_ID } from '#lib/data/venuePath.js';
import type { PageLoad } from './$types.js';

export const load: PageLoad = async ({ parent, params, url }) => {
	const { db, venue, scholar } = await parent();

	const uid = scholar?.id ?? null;

	// The URL segment may be the venue's web address, so the id comes from the venue the
	// layout resolved, never from the param — every query below is keyed on a uuid column.
	const venueid = venue?.id ?? NO_VENUE_ID;

	// The decision-letter snippet links here by manuscript ID, which is all a reviewing
	// platform knows, so send the editor on to that submission's close-out. A manuscript
	// this viewer can't see, or that two submissions share, stays on the list, filtered to it.
	const close = url.searchParams.get('close');
	if (close !== null && close.length > 0 && venue !== null) {
		const { data: matches } = await db.getPreviousSubmissionByExternalID(venue.id, close);
		if (matches !== null && matches.length === 1)
			redirect(
				303,
				url.pathname.replace(/\/submissions\/?$/, `/submission/${matches[0].id}`) + '?close'
			);
	}

	// The list shows one state at a time: active submissions by default, done ones with
	// `?done`. Filtered here rather than on the page, so the active list a volunteer reads,
	// and every read below keyed on it, doesn't grow with the venue's history.
	const done = url.searchParams.has('done');

	// A search covers both states: someone looking for a manuscript shouldn't have to know
	// whether it is finished, and a done one searched for from the default list was simply
	// absent. The page sets `?search` while its search box has text; a `?filter=` link and the
	// decision-letter fallback above arrive with text already in it.
	const searching =
		url.searchParams.has('search') ||
		(url.searchParams.get('filter') ?? '').trim() !== '' ||
		(close ?? '').trim() !== '';

	const admin = venue !== null && uid !== null && venue.admins.includes(uid);

	// Reads that depend on nothing else here run together: run one after another, they made
	// switching between active and done slow enough to look broken.
	const [
		{ data: submissions },
		{ data: roles },
		{ data: assignments },
		{ data: submissionEditors },
		{ data: conflicts },
		{ data: submissionTypes },
		{ data: preferenceLevels },
		{ data: unmatchedCount }
	] = await Promise.all([
		// The venue's submissions in the chosen state, or both when searching.
		db.getVenueSubmissions(venueid, searching ? null : done ? 'done' : 'reviewing'),
		// All roles; missing data? Return nothing.
		uid === null ? { data: [] } : db.getVenueRoles(venueid),
		// All selectable assignments for the venue, according to the RLS policy.
		uid === null ? { data: [] } : db.getVenueAssignments(venueid),
		// Which submissions already have an editor. A boolean per submission rather than a
		// read of `assignments`: the venue's editors can see its submissions but none of its
		// assignments, so the list would otherwise call every submission unclaimed for exactly
		// the people the flag is for.
		uid === null ? { data: [] } : db.getVenueSubmissionEditors(venueid),
		// All conflicts for the current user.
		uid === null ? { data: [] } : db.getScholarConflicts(uid),
		// The submission types for the venue.
		db.getVenueSubmissionTypes(venueid),
		// The venue's preference levels (may be empty).
		db.getVenuePreferenceLevels(venueid),
		// How many assignments from imports this viewer could match, for the notice that links
		// to the page listing them. RLS counts only the rows the viewer could approve.
		uid === null ? { data: 0 } : db.countUnmatchedAssignments(venueid)
	]);

	const roleids = roles?.map((role) => role.id) ?? [];

	// Fetch names of scholars referenced as authors or assigned reviewers so
	// the submissions filter can match against them. Assignment rows are
	// already RLS-gated, so reviewer-name visibility follows the same rules
	// as the rest of the page; author-name visibility is enforced client-side
	// per role.anonymous_authors.
	const scholarIDs = [
		...new Set([
			...(submissions ?? []).flatMap((s) => s.authors),
			...(assignments ?? []).map((a) => a.scholar)
		])
	];

	// Whoever may assign editors in bulk needs the venue's editors, and who that is depends on
	// the volunteering read below. Asked for alongside it rather than after, whenever the
	// viewer might turn out to be one, and dropped if they don't: the venue's editors are
	// readable to everyone signed in, so this shows nothing the answer wouldn't.
	const mightAssignEditors = !done && uid !== null;

	const [
		{ data: volunteering },
		{ data: transactions },
		{ data: scholars },
		{ data: venueEditors },
		{ data: attention }
	] = await Promise.all([
		// Admin? Get all the volunteers. Non-admin? Get all commitments that are active,
		// approved, and a role for this venue.
		uid === null
			? { data: [] }
			: admin
				? db.getVolunteersByRoles(roleids)
				: db.getScholarActiveVolunteering(uid, roleids),
		// The submissions' charges. Only the id and status, to preserve confidentiality: the
		// status is what says whether a charge was paid.
		submissions === null
			? { data: null }
			: db.getSubmissionCharges(submissions.map((submission) => submission.id)),
		scholarIDs.length === 0 ? { data: [] } : db.getScholarNames(scholarIDs),
		mightAssignEditors ? db.getVenueEditors(venueid) : { data: [] },
		// What the papers reviewed here need. The database says so only to those who can act on it.
		uid !== null && !done && (submissions ?? []).some((submission) => submission.hosted)
			? db.getPapersNeedingAttention(venueid)
			: { data: [] }
	]);

	// The viewer's offer limit in each role that takes offers they volunteer for, keyed by role.
	const offerRoles = (roles ?? []).filter(
		(role) =>
			role.takes_offers &&
			(volunteering ?? []).some(
				(v) => v.roleid === role.id && v.scholarid === uid && v.active && v.accepted === 'accepted'
			)
	);

	// Whoever may assign editors in bulk -- the venue's admins and editors, while the list
	// shows active submissions -- gets the venue's editors and their conflicts, so each
	// submission's choice of editor can start on whoever the venue would assign itself.
	// public.assign_submissions checks every choice again.
	const assignsEditors =
		!done &&
		uid !== null &&
		(admin ||
			(volunteering ?? []).some(
				(v) =>
					v.scholarid === uid &&
					v.accepted === 'accepted' &&
					(roles ?? []).some((r) => r.id === v.roleid && r.priority === 0)
			));

	const editors = assignsEditors ? venueEditors : [];

	const [budgets, { data: editorConflicts }] = await Promise.all([
		Promise.all(
			offerRoles.map(async (role) => [role.id, (await db.getOfferBudget(role.id)).data] as const)
		),
		assignsEditors ? db.getConflictsOf((editors ?? []).map((editor) => editor.id)) : { data: [] }
	]);
	const offerBudgets = Object.fromEntries(budgets);

	return {
		venue,
		done,
		searching,
		submissions,
		unmatchedCount,
		volunteering,
		offerBudgets,
		roles,
		assignments,
		submissionEditors,
		transactions,
		conflicts,
		editors: editors ?? [],
		attention: attention ?? [],
		editorConflicts: editorConflicts ?? [],
		submissionTypes,
		preferenceLevels,
		scholars
	};
};
