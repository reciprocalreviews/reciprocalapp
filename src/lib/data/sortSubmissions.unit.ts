import { describe, expect, test } from 'vitest';
import {
	NULL_TRANSACTION,
	submissionsView,
	type SubmissionsViewContext,
	type ViewSubmission
} from './sortSubmissions';

function sub(over: Partial<ViewSubmission> & { id: string }): ViewSubmission {
	return {
		title: 'Title',
		externalid: 'EXT',
		authors: [],
		status: 'reviewing',
		created_at: '2026-01-01T00:00:00Z',
		transactions: [],
		...over
	};
}

function view(over: Partial<SubmissionsViewContext> = {}) {
	return submissionsView({
		uid: 'viewer',
		isAdmin: false,
		assignments: [],
		rolesById: new Map(),
		isVenueApprover: false,
		submissionsWithEditor: new Set<string>(),
		scholarName: new Map(),
		conflicts: [],
		transactions: [],
		filter: '',
		needsEditorOnly: false,
		attentionOnly: null,
		idList: null,
		idListMode: 'only',
		statusOnly: null,
		sortOrder: ['payment', 'title', 'id', 'created'],
		paymentSortPendingFirst: true,
		titleSortIncreasing: true,
		idSortIncreasing: true,
		createdSortLatestFirst: true,
		...over
	});
}

const ids = (rows: ViewSubmission[]) => rows.map((r) => r.id);

describe('canSeeAuthors', () => {
	const target = sub({ id: 's1', authors: ['author'] });

	test('an admin always can', () => {
		expect(view({ isAdmin: true, assignments: null }).canSeeAuthors(target)).toBe(true);
	});

	test('an author of the submission always can', () => {
		expect(view({ uid: 'author' }).canSeeAuthors(target)).toBe(true);
	});

	test('an unassigned scholar cannot', () => {
		expect(view({ assignments: [] }).canSeeAuthors(target)).toBe(false);
	});

	test('an assigned reviewer in an open role can', () => {
		expect(
			view({
				assignments: [{ submission: 's1', scholar: 'viewer', role: 'r1' }],
				rolesById: new Map([['r1', { anonymous_authors: false, priority: 1 }]])
			}).canSeeAuthors(target)
		).toBe(true);
	});

	test('an assigned reviewer in an anonymous-authors role cannot', () => {
		expect(
			view({
				assignments: [{ submission: 's1', scholar: 'viewer', role: 'r1' }],
				rolesById: new Map([['r1', { anonymous_authors: true, priority: 1 }]])
			}).canSeeAuthors(target)
		).toBe(false);
	});

	// Any anonymous role the viewer holds on this submission closes the gate,
	// even if they hold an open role too.
	test('one anonymous-authors role is enough to close the gate', () => {
		expect(
			view({
				assignments: [
					{ submission: 's1', scholar: 'viewer', role: 'open' },
					{ submission: 's1', scholar: 'viewer', role: 'anon' }
				],
				rolesById: new Map([
					['open', { anonymous_authors: false, priority: 1 }],
					['anon', { anonymous_authors: true, priority: 1 }]
				])
			}).canSeeAuthors(target)
		).toBe(false);
	});

	test('an assignment on a different submission does not count', () => {
		expect(
			view({
				assignments: [{ submission: 'other', scholar: 'viewer', role: 'r1' }],
				rolesById: new Map([['r1', { anonymous_authors: false, priority: 1 }]])
			}).canSeeAuthors(target)
		).toBe(false);
	});

	test('unloaded assignments close the gate rather than opening it', () => {
		expect(view({ assignments: null }).canSeeAuthors(target)).toBe(false);
	});
});

describe('canSeeExternalID', () => {
	const target = sub({ id: 's1', authors: ['author'] });

	// Looser than canSeeAuthors on purpose: gating the manuscript ID on author
	// visibility took it away from every editor and associate editor at a venue
	// whose roles are anonymized, which is the default.
	test('an approver at an anonymized venue can, though they cannot see authors', () => {
		const v = view({
			isVenueApprover: true,
			assignments: [{ submission: 's1', scholar: 'viewer', role: 'anon' }],
			rolesById: new Map([['anon', { anonymous_authors: true, priority: 1 }]])
		});
		expect(v.canSeeAuthors(target)).toBe(false);
		expect(v.canSeeExternalID(target)).toBe(true);
	});

	test('a scholar who is only volunteering cannot', () => {
		expect(view({ isVenueApprover: false }).canSeeExternalID(target)).toBe(false);
	});

	test('an author of the submission can', () => {
		expect(view({ uid: 'author' }).canSeeExternalID(target)).toBe(true);
	});
});

describe('matchesFilter', () => {
	const target = sub({ id: 's1', title: 'Deep Learning', externalid: 'EXT-42', authors: ['a1'] });

	test('matches title case-insensitively, for everyone', () => {
		expect(view({ filter: 'deep' }).matchesFilter(target)).toBe(true);
	});

	test('matches an external id the viewer may see, case-insensitively', () => {
		expect(view({ filter: 'ext-4', isAdmin: true }).matchesFilter(target)).toBe(true);
	});

	// The manuscript ID is gated for the same reason the column hides it: it is
	// the key the paper is filed under in the venue's own reviewing system, so
	// matching it here would let a volunteer confirm a guessed ID one query at a
	// time and walk from it back to the authors.
	test('does not match an external id the viewer may not see', () => {
		expect(
			view({
				filter: 'ext-4',
				assignments: [{ submission: 's1', scholar: 'viewer', role: 'anon' }],
				rolesById: new Map([['anon', { anonymous_authors: true, priority: 1 }]])
			}).matchesFilter(target)
		).toBe(false);
	});

	test('does match an external id for an author of the submission', () => {
		expect(view({ filter: 'ext-4', uid: 'a1' }).matchesFilter(target)).toBe(true);
	});

	test('does match an external id for a venue approver', () => {
		expect(view({ filter: 'ext-4', isVenueApprover: true }).matchesFilter(target)).toBe(true);
	});

	test('does not match unrelated text', () => {
		expect(view({ filter: 'zzz' }).matchesFilter(target)).toBe(false);
	});

	test('matches an assigned reviewer name', () => {
		expect(
			view({
				filter: 'baker',
				assignments: [{ submission: 's1', scholar: 'rev', role: 'r1' }],
				scholarName: new Map([['rev', 'bob baker']])
			}).matchesFilter(target)
		).toBe(true);
	});

	// The privacy point: search must not become a side channel for author
	// identity that the Authors column itself would hide.
	test('does not match an author name the viewer may not see', () => {
		expect(
			view({
				filter: 'adams',
				scholarName: new Map([['a1', 'alice adams']]),
				assignments: [{ submission: 's1', scholar: 'viewer', role: 'anon' }],
				rolesById: new Map([['anon', { anonymous_authors: true, priority: 1 }]])
			}).matchesFilter(target)
		).toBe(false);
	});

	test('does match an author name the viewer may see', () => {
		expect(
			view({
				filter: 'adams',
				scholarName: new Map([['a1', 'alice adams']]),
				isAdmin: true
			}).matchesFilter(target)
		).toBe(true);
	});
});

describe('paymentStatus', () => {
	test('is unknown until transactions load', () => {
		expect(view({ transactions: null }).paymentStatus(sub({ id: 's1' }))).toEqual({
			state: 'unknown'
		});
	});

	test('counts charges with no visible transaction', () => {
		const target = sub({ id: 's1', transactions: ['t1', 't2'] });
		expect(
			view({ transactions: [{ id: 't1', status: 'approved' }] }).paymentStatus(target)
		).toEqual({
			state: 'pending',
			count: 1
		});
	});

	test('is paid when every charge is approved', () => {
		const target = sub({ id: 's1', transactions: ['t1'] });
		expect(
			view({ transactions: [{ id: 't1', status: 'approved' }] }).paymentStatus(target)
		).toEqual({
			state: 'paid'
		});
	});

	// A venue admin can see every charge to the venue, including a co-author's that is
	// still waiting for their approval. Counting a visible transaction as paid showed
	// that submission as paid to exactly the people who would chase it.
	test('counts a visible but unapproved charge as pending', () => {
		const target = sub({ id: 's1', transactions: ['t1', 't2', 't3'] });
		expect(
			view({
				transactions: [
					{ id: 't1', status: 'approved' },
					{ id: 't2', status: 'proposed' },
					{ id: 't3', status: 'declined' }
				]
			}).paymentStatus(target)
		).toEqual({ state: 'pending', count: 2 });
	});

	// The bug this type exists to prevent. A bulk-imported submission has no
	// transactions at all, and the old arithmetic reported that as zero
	// outstanding — indistinguishable from paid, so the list showed a green
	// "paid" badge on submissions nobody had paid for and whose tokens had not
	// even been minted. This case ran through every test in this file as the
	// fixture default and was asserted by none of them.
	test('is free when there were never any charges', () => {
		const target = sub({ id: 's1', transactions: [] });
		expect(view({ transactions: [] }).paymentStatus(target)).toEqual({ state: 'free' });
	});

	// The same conflation reached payment-free venues by another route: every
	// author's charge is zero, so every slot is a placeholder.
	test('is free when every slot is a non-paying co-author placeholder', () => {
		const target = sub({ id: 's1', transactions: [NULL_TRANSACTION, NULL_TRANSACTION] });
		expect(view({ transactions: [] }).paymentStatus(target)).toEqual({ state: 'free' });
	});

	test('ignores placeholder slots when tallying real charges', () => {
		const target = sub({ id: 's1', transactions: [NULL_TRANSACTION, 't1'] });
		expect(view({ transactions: [] }).paymentStatus(target)).toEqual({
			state: 'pending',
			count: 1
		});
	});
});

describe('payment sorting', () => {
	// The invariant that splitting "nothing outstanding" into free and paid must
	// not break: neither displaces the other, so the list does not silently
	// reorder. Only a submission with charges still outstanding moves.
	//
	// Deliberately asserts the tie and the separation rather than which end
	// pending lands on: `paymentSortPendingFirst` maps to an ASCENDING sort, so
	// with its default of true the list actually puts pending last. That
	// inversion predates this change and is preserved by it exactly.
	test('free and paid tie, and pending sorts apart from both', () => {
		const rows = [
			sub({ id: 'free', transactions: [] }),
			sub({ id: 'pending', transactions: ['t1'] }),
			sub({ id: 'paid', transactions: ['t2'] })
		];
		const sorted = ids(
			view({
				transactions: [{ id: 't2', status: 'approved' }],
				sortOrder: ['payment'],
				paymentSortPendingFirst: true
			}).sortedAndFiltered(rows)
		);
		expect(sorted.slice(0, 2).sort()).toEqual(['free', 'paid']);
		expect(sorted[2]).toBe('pending');
	});
});

describe('sortedAndFiltered', () => {
	test('hides submissions the viewer has a conflict on', () => {
		const rows = [sub({ id: 's1' }), sub({ id: 's2' })];
		expect(ids(view({ conflicts: [{ submissionid: 's1' }] }).sortedAndFiltered(rows))).toEqual([
			's2'
		]);
	});

	test('the last column in sortOrder is the dominant key', () => {
		const rows = [
			sub({ id: 'a', title: 'B', created_at: '2026-01-02T00:00:00Z' }),
			sub({ id: 'b', title: 'A', created_at: '2026-01-01T00:00:00Z' })
		];
		// created is last, and latest-first, so the newer one leads despite title.
		expect(ids(view().sortedAndFiltered(rows))).toEqual(['a', 'b']);
	});

	// The regression this module exists for. `sort` then `reverse` inverted the
	// tie-break established by the previous pass, so with the default
	// newest-first setting, same-day submissions came back Z..A by title.
	test('breaks a created_at tie by ASCENDING title even when created is descending', () => {
		const rows = [
			sub({ id: 'b', title: 'B', created_at: '2026-01-01T00:00:00Z' }),
			sub({ id: 'a', title: 'A', created_at: '2026-01-01T00:00:00Z' }),
			sub({ id: 'c', title: 'C', created_at: '2026-01-02T00:00:00Z' })
		];
		expect(
			ids(
				view({ sortOrder: ['title', 'created'], createdSortLatestFirst: true }).sortedAndFiltered(
					rows
				)
			)
		).toEqual(['c', 'a', 'b']);
	});

	test('created ascending still breaks ties by ascending title', () => {
		const rows = [
			sub({ id: 'b', title: 'B', created_at: '2026-01-02T00:00:00Z' }),
			sub({ id: 'a', title: 'A', created_at: '2026-01-02T00:00:00Z' }),
			sub({ id: 'c', title: 'C', created_at: '2026-01-01T00:00:00Z' })
		];
		expect(
			ids(
				view({ sortOrder: ['title', 'created'], createdSortLatestFirst: false }).sortedAndFiltered(
					rows
				)
			)
		).toEqual(['c', 'a', 'b']);
	});

	test('descending title is a real reversal of the title order', () => {
		const rows = [sub({ id: 'a', title: 'A' }), sub({ id: 'b', title: 'B' })];
		expect(
			ids(view({ sortOrder: ['title'], titleSortIncreasing: false }).sortedAndFiltered(rows))
		).toEqual(['b', 'a']);
	});

	test('an empty filter keeps everything', () => {
		const rows = [sub({ id: 's1', title: 'X' }), sub({ id: 's2', title: 'Y' })];
		expect(ids(view({ filter: '   ' }).sortedAndFiltered(rows))).toEqual(['s1', 's2']);
	});

	test('a filter narrows to matches', () => {
		const rows = [sub({ id: 's1', title: 'Alpha' }), sub({ id: 's2', title: 'Beta' })];
		expect(ids(view({ filter: 'alph' }).sortedAndFiltered(rows))).toEqual(['s1']);
	});
});

// A submission with no priority-0 assignment is stalled: nothing can be approved on it
// and it cannot be marked done until someone holds the editor role. These cases have to
// agree with public.can_claim_editor_role (pinned in
// supabase/tests/rpc/editor_on_submission.sql), because a flag the database would refuse
// a claim on is a button that fails when pressed.
describe('needsEditor', () => {
	test('a submission nobody is editing needs an editor', () => {
		expect(view({ submissionsWithEditor: new Set<string>() }).needsEditor(sub({ id: 's1' }))).toBe(
			true
		);
	});

	test('a submission someone is editing does not', () => {
		expect(view({ submissionsWithEditor: new Set(['s1']) }).needsEditor(sub({ id: 's1' }))).toBe(
			false
		);
	});

	test('an editor on another submission does not count', () => {
		expect(view({ submissionsWithEditor: new Set(['s2']) }).needsEditor(sub({ id: 's1' }))).toBe(
			true
		);
	});

	// A finished paper is not waiting for anyone.
	test('a done submission is never flagged', () => {
		expect(
			view({ submissionsWithEditor: new Set<string>() }).needsEditor(
				sub({ id: 's1', status: 'done' })
			)
		).toBe(false);
	});

	// Unloaded data must not render a flag on every row.
	test('unloaded editor data denies rather than flags', () => {
		expect(view({ submissionsWithEditor: null }).needsEditor(sub({ id: 's1' }))).toBe(false);
	});

	test('the filter narrows to submissions waiting for an editor', () => {
		const rows = [sub({ id: 's1' }), sub({ id: 's2' })];
		expect(
			ids(
				view({ submissionsWithEditor: new Set(['s2']), needsEditorOnly: true }).sortedAndFiltered(
					rows
				)
			)
		).toEqual(['s1']);
	});

	test('the attention filter keeps only the papers it is given', () => {
		const rows = [sub({ id: 's1' }), sub({ id: 's2' })];
		expect(ids(view({ attentionOnly: new Set(['s2']) }).sortedAndFiltered(rows))).toEqual(['s2']);
		expect(ids(view({ attentionOnly: new Set() }).sortedAndFiltered(rows))).toEqual([]);
	});
});

describe('the manuscript ID list', () => {
	const rows = [
		sub({ id: 's1', externalid: 'A-1' }),
		sub({ id: 's2', externalid: 'A-2' }),
		sub({ id: 's3', externalid: 'A-3' })
	];
	const list = new Set(['A-1', 'A-3', 'A-9']);

	test('no list filters nothing', () => {
		expect(ids(view({ isVenueApprover: true }).sortedAndFiltered(rows))).toHaveLength(3);
	});

	test('"only" keeps the listed submissions', () => {
		expect(
			ids(view({ isVenueApprover: true, idList: list }).sortedAndFiltered(rows)).sort()
		).toEqual(['s1', 's3']);
	});

	// The reviewing system's open list, pasted: whatever is left was decided there.
	test('"except" keeps everything not listed', () => {
		expect(
			ids(
				view({ isVenueApprover: true, idList: list, idListMode: 'except' }).sortedAndFiltered(rows)
			)
		).toEqual(['s2']);
	});

	test('pasted IDs matching nothing here are reported', () => {
		expect(view({ isVenueApprover: true, idList: list }).unmatchedIDs(rows)).toEqual(['A-9']);
	});

	// Otherwise pasting guesses and watching which rows survive confirms them.
	test('an ID the viewer may not see is never matched', () => {
		const volunteer = view({ idList: list });
		expect(ids(volunteer.sortedAndFiltered(rows))).toEqual([]);
		expect(ids(view({ idList: list, idListMode: 'except' }).sortedAndFiltered(rows))).toHaveLength(
			3
		);
		expect(volunteer.unmatchedIDs(rows)).toEqual(['A-1', 'A-3', 'A-9']);
	});
});

describe('statusOnly', () => {
	test('keeps to one state when set', () => {
		const rows = [sub({ id: 's1' }), sub({ id: 's2', status: 'done' })];
		expect(ids(view({ statusOnly: 'reviewing' }).sortedAndFiltered(rows))).toEqual(['s1']);
		expect(ids(view({ statusOnly: null }).sortedAndFiltered(rows))).toHaveLength(2);
	});
});
