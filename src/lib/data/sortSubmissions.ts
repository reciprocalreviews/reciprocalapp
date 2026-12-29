/** The submissions-list view logic: search matching, the author-visibility gate
 * that search has to honor, payment status, and the sort/filter pipeline.
 *
 * Extracted from the submissions page so the ordering and the privacy gate can
 * be tested directly. Everything here is pure — the page's reactive reads are
 * passed in as a context object. The list holds one status at a time (active or
 * done, chosen by the page's mode and filtered by the load), so nothing here
 * separates the two. */

import { charges, NULL_TRANSACTION, type ChargeStatus } from './submissionPayment';

/** Only the submission fields the view logic reads. */
export type ViewSubmission = {
	id: string;
	title: string;
	externalid: string;
	authors: string[];
	status: string;
	created_at: string;
	transactions: string[];
};

/** Only the assignment fields the view logic reads. */
export type ViewAssignment = { submission: string; scholar: string; role: string };

export type SortColumn = 'payment' | 'title' | 'id' | 'created';

export type SubmissionsViewContext = {
	/** The signed-in scholar, or null. */
	uid: string | null;
	/** Whether that scholar administers this venue. */
	isAdmin: boolean;
	/** Assignments visible to the viewer (RLS has already filtered these). */
	assignments: ViewAssignment[] | null;
	/** Role lookup, for the anonymous_authors gate. */
	rolesById: Map<string, { anonymous_authors: boolean; priority: number }>;
	/** Whether the viewer can approve assignments for any role at this venue —
	 * a venue admin, an editor, or the approver of some role. This is the line
	 * between someone running the venue's reviewing and someone only volunteering in
	 * it, and it is what the manuscript ID is gated on. */
	isVenueApprover: boolean;
	/** Which submissions already have someone in the venue's editor role, from
	 * `public.venue_submission_editors`. Not derived from `assignments`: a venue editor
	 * who is not a venue admin can see the venue's submissions and none of its
	 * assignments, so inferring it from visible rows called every submission unclaimed.
	 * Null when it hasn't loaded. */
	submissionsWithEditor: Set<string> | null;
	/** Scholar display names, ALREADY LOWERCASED, for name matching. */
	scholarName: Map<string, string>;
	/** The viewer's declared conflicts. */
	conflicts: { submissionid: string }[] | null;
	/** Transactions visible to the viewer, with their status: only an approved
	 * charge counts as paid. */
	transactions: { id: string; status: ChargeStatus }[] | null;
	/** The raw search box contents; trimmed and lowercased here. */
	filter: string;
	/** When true, show only submissions still waiting for an editor. */
	needsEditorOnly: boolean;
	/** Papers waiting on something the viewer can act on, or null to show the rest too. */
	attentionOnly: ReadonlySet<string> | null;
	/** Manuscript IDs pasted from the venue's reviewing system, or null for no list. With
	 * `idListMode` 'only' the list shows just these; with 'except', everything else. */
	idList: ReadonlySet<string> | null;
	idListMode: 'only' | 'except';
	/** Only submissions in this state, or null for both. A search reads both states; a
	 * list of IDs to leave out keeps to the state the list shows, so "all except the ones
	 * still open there" means those still under review here. */
	statusOnly: 'reviewing' | 'done' | null;
	/** Sort state, in precedence order: the LAST column listed is dominant,
	 * because each pass is applied in turn over a stable sort. */
	sortOrder: SortColumn[];
	paymentSortPendingFirst: boolean;
	titleSortIncreasing: boolean;
	idSortIncreasing: boolean;
	createdSortLatestFirst: boolean;
};

export { NULL_TRANSACTION };

/** What a submission's payment column has to say.
 *
 * These used to be one number, where zero meant "nothing outstanding" — which is
 * true both of a submission whose authors paid and of one that was never charged
 * at all, and the column said "paid" for both. It was wrong for every imported
 * submission (bulk_import_submissions writes no transactions) and for every
 * submission at a payment-free venue (every author's charge is zero, so every
 * slot is a placeholder). Neither had been paid for; in the imported case the
 * tokens did not even exist yet. Splitting the states apart is what makes the
 * claim checkable. */
export type PaymentState =
	/** Transactions have not loaded, so nothing can be said. */
	| { state: 'unknown' }
	/** Nothing was ever charged for this submission. */
	| { state: 'free' }
	/** There were charges, and each has a transaction. */
	| { state: 'paid' }
	/** Charges not yet approved, including any the viewer cannot see. */
	| { state: 'pending'; count: number };

export function submissionsView(context: SubmissionsViewContext) {
	/** Each visible transaction's status, looked up once rather than per charge. */
	const transactionStatus =
		context.transactions === null
			? null
			: new Map(context.transactions.map((t) => [t.id, t.status]));

	const trimmedFilter = context.filter.trim().toLowerCase();

	/** True if the given text contains the active filter term (case-insensitive). */
	function matches(text: string | undefined | null): boolean {
		return trimmedFilter !== '' && text !== undefined && text !== null
			? text.toLowerCase().includes(trimmedFilter)
			: false;
	}

	/** True if any of the given scholar IDs has a name matching the filter. */
	function anyScholarMatches(ids: string[]): boolean {
		if (trimmedFilter === '') return false;
		for (const id of ids) {
			const name = context.scholarName.get(id);
			if (name && name.includes(trimmedFilter)) return true;
		}
		return false;
	}

	/** Whether the current viewer can see the identifying details of a given
	 * submission, mirroring the role.anonymous_authors gate on the submission
	 * detail page.
	 *
	 * That means the author list AND the manuscript ID. The ID is not merely a
	 * label: it is the key the paper is filed under in the venue's real reviewing
	 * system, so anyone who can look it up there can walk from it straight to the
	 * author list this gate is withholding. Showing one while hiding the other
	 * protects nothing.
	 *
	 * Used by the filter (to decide which fields may be matched) and by the
	 * Authors and ID columns (to decide whether to render them). */
	function canSeeAuthors(sub: ViewSubmission): boolean {
		if (context.isAdmin) return true;
		if (context.uid !== null && sub.authors.includes(context.uid)) return true;
		const viewerAssignmentsHere = context.assignments?.filter(
			(a) => a.submission === sub.id && a.scholar === context.uid
		);
		return (
			!!viewerAssignmentsHere &&
			viewerAssignmentsHere.length > 0 &&
			!viewerAssignmentsHere.some((a) => context.rolesById.get(a.role)?.anonymous_authors)
		);
	}

	/** Whether the viewer may see this submission's manuscript ID.
	 *
	 * A looser gate than canSeeAuthors on purpose. The ID is the key the paper is
	 * filed under in the venue's own reviewing system, so it leads back to the
	 * authors — but the people who can perform that lookup are the ones running
	 * the venue's reviewing, and the ID is how they cross-reference a submission
	 * with the system it came from. Gating it on canSeeAuthors took it away from
	 * every editor and associate editor at a venue whose roles are anonymized,
	 * which is the default and, in practice, most of them.
	 *
	 * So the line is drawn at volunteering rather than at author visibility. A scholar
	 * choosing what to volunteer for has no editorial access to look the ID up with, and
	 * that is who this withholds it from. An anonymized editor still cannot see
	 * the author list here — that is what anonymous_authors is for — and whatever
	 * they could learn by taking the ID to the external system, they could learn
	 * before this change too. */
	function canSeeExternalID(sub: ViewSubmission): boolean {
		return context.isVenueApprover || canSeeAuthors(sub);
	}

	/** True if the search term matches the submission's title, or any of the
	 * identifying details this viewer is allowed to see.
	 *
	 * Reviewer-name matches honor `venue.anonymous_assignments` automatically:
	 * RLS already filters which assignment rows arrive. Author-name and
	 * manuscript-ID matches honor `role.anonymous_authors` explicitly, so a
	 * reviewer in an anonymous-authors role cannot discover either via search.
	 *
	 * The ID is gated by canSeeExternalID, the same predicate its column uses.
	 * Matching it here regardless would hand back what the column withholds: type
	 * a guessed ID and watch whether a row survives, and the guess is confirmed
	 * one query at a time. Titles stay searchable — they are shown to everyone. */
	function matchesFilter(sub: ViewSubmission): boolean {
		if (matches(sub.title)) return true;
		if (canSeeExternalID(sub) && matches(sub.externalid)) return true;

		const subAssignments = context.assignments?.filter((a) => a.submission === sub.id) ?? [];
		if (anyScholarMatches(subAssignments.map((a) => a.scholar))) return true;

		if (canSeeAuthors(sub) && anyScholarMatches(sub.authors)) return true;

		return false;
	}

	/** What this submission's payment column should say.
	 *
	 * NullUUID slots represent non-paying co-authors — no transaction is expected
	 * for them, so they neither count toward the pending tally nor make a
	 * submission look charged. A submission with nothing expected of anyone was
	 * never charged, which is a different fact from having been paid for and is
	 * reported as its own state rather than borrowing "paid". */
	function paymentStatus(sub: ViewSubmission): PaymentState {
		if (transactionStatus === null) return { state: 'unknown' };
		const expected = charges(sub, transactionStatus);
		if (expected.length === 0) return { state: 'free' };
		const outstanding = expected.filter((charge) => charge.status !== 'approved').length;
		return outstanding === 0 ? { state: 'paid' } : { state: 'pending', count: outstanding };
	}

	/** How many charges are outstanding, for ordering only. Free and paid tie at
	 * zero: neither is waiting on anybody, and the sort is "pending first". */
	function outstandingCharges(sub: ViewSubmission): number {
		const status = paymentStatus(sub);
		return status.state === 'pending' ? status.count : status.state === 'unknown' ? -1 : 0;
	}

	/** True if nobody is editing this submission yet.
	 *
	 * A submission with no priority-0 assignment is stalled: its author has paid, but
	 * until someone holds the editor role on it, no assignment can be approved and it
	 * cannot be marked done. `create_submission` seats the venue's editor when there is
	 * exactly one, so this is the venue with several editors, or none.
	 *
	 * Done submissions are never flagged — whoever edited them has moved on, and a
	 * finished paper is not waiting for anyone. Otherwise this is deliberately the same
	 * test `can_claim_editor_role` makes, so the flag and the claim button it carries
	 * agree with what the database will actually allow. */
	function needsEditor(sub: ViewSubmission): boolean {
		if (sub.status === 'done') return false;
		if (context.submissionsWithEditor === null) return false;
		return !context.submissionsWithEditor.has(sub.id);
	}

	/** Whether this submission passes the pasted ID list. An ID the viewer may not see is
	 * never matched, as in matchesFilter: otherwise pasting guesses and watching which rows
	 * survive would confirm them. Under 'only' such a row is hidden, under 'except' kept. */
	function inIDList(sub: ViewSubmission): boolean {
		if (context.idList === null) return true;
		const listed = canSeeExternalID(sub) && context.idList.has(sub.externalid);
		return context.idListMode === 'only' ? listed : !listed;
	}

	/** The pasted IDs that match no submission here whose ID the viewer may see, so a
	 * mistyped or partial paste shows itself rather than quietly listing everything. */
	function unmatchedIDs(submissions: ViewSubmission[]): string[] {
		if (context.idList === null) return [];
		const here = new Set(
			submissions.filter((sub) => canSeeExternalID(sub)).map((sub) => sub.externalid)
		);
		return [...context.idList].filter((id) => !here.has(id));
	}

	/** Ascending comparators. Direction is applied by the caller rather than by
	 * reversing the array: `reverse()` after a stable sort also reverses the ties
	 * the PREVIOUS pass established, so the default newest-first list was
	 * breaking created_at ties by descending title instead of ascending. */
	const ascending: Record<SortColumn, (a: ViewSubmission, b: ViewSubmission) => number> = {
		payment: (a, b) => outstandingCharges(a) - outstandingCharges(b),
		title: (a, b) => a.title.localeCompare(b.title),
		id: (a, b) => a.externalid.localeCompare(b.externalid),
		created: (a, b) => a.created_at.localeCompare(b.created_at)
	};

	/** +1 to sort ascending, -1 to sort descending. Note `created`'s flag has the
	 * opposite polarity to the other three: it is named "latest first". */
	function direction(column: SortColumn): number {
		switch (column) {
			case 'payment':
				return context.paymentSortPendingFirst ? 1 : -1;
			case 'title':
				return context.titleSortIncreasing ? 1 : -1;
			case 'id':
				return context.idSortIncreasing ? 1 : -1;
			case 'created':
				return context.createdSortLatestFirst ? -1 : 1;
		}
	}

	/** Sort and filter submissions: the search term, the needs-editor filter, the pasted
	 * ID list, and the viewer's conflicts, then the active sort. */
	function sortedAndFiltered<T extends ViewSubmission>(submissions: T[]): T[] {
		const subs = submissions
			.filter((sub) => trimmedFilter === '' || matchesFilter(sub))
			.filter((sub) => !context.needsEditorOnly || needsEditor(sub))
			.filter((sub) => context.attentionOnly === null || context.attentionOnly.has(sub.id))
			.filter((sub) => inIDList(sub))
			.filter((sub) => context.statusOnly === null || sub.status === context.statusOnly)
			.filter(
				(sub) =>
					context.conflicts !== null && !context.conflicts.some((c) => c.submissionid === sub.id)
			);

		for (const column of context.sortOrder) {
			const compare = ascending[column];
			const sign = direction(column);
			subs.sort((a, b) => sign * compare(a, b));
		}

		return subs;
	}

	return {
		matches,
		anyScholarMatches,
		canSeeAuthors,
		canSeeExternalID,
		matchesFilter,
		paymentStatus,
		needsEditor,
		inIDList,
		unmatchedIDs,
		sortedAndFiltered
	};
}
