<script lang="ts">
	import { goto, invalidateAll } from '$app/navigation';
	import { navigating, page } from '$app/state';
	import { untrack } from 'svelte';
	import Action from '#lib/components/Action.svelte';
	import Button from '#lib/components/Button.svelte';
	import OfferAnswer from './OfferAnswer.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import {
		DownLabel,
		EmptyLabel,
		PrivateLabel,
		UnknownLabel,
		UpLabel
	} from '#lib/components/Labels.js';
	import Page from '#lib/components/Page.svelte';
	import Column from '#lib/components/Row.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import Status from '#lib/components/Status.svelte';
	import SubmissionPreview from '#lib/components/SubmissionLink.svelte';
	import Table from '#lib/components/Table.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import Radio from '#lib/components/Radio.svelte';
	import LoadIndicator from '#lib/components/LoadIndicator.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import { opens } from '#lib/components/opens.js';
	import VenueSend from '#lib/components/VenueSend.svelte';
	import Options from '#lib/components/Options.svelte';
	import type Locale from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { validEmail, validORCID } from '#lib/validation.js';
	import { getDB } from '#lib/data/CRUD.js';
	import { alreadyAssigned } from '#lib/data/assignees.js';
	import Loads, { atCap, type Load } from '#lib/data/load.js';
	import canApproveAssignment from '#lib/data/canApproveAssignment.js';
	import canClaimEditor from '#lib/data/canClaimEditor.js';
	import { eligibleEditors, presetEditor } from '#lib/data/chooseEditor.js';
	import isRoleApprover from '#lib/data/isRoleApprover.js';
	import venueApprover from '#lib/data/isVenueApprover.js';
	import { describeNeed, needsByPaper } from '#lib/data/attention.js';
	import { submissionsView } from '#lib/data/sortSubmissions.js';
	import { pastedSearch, readSearch } from '#lib/data/searchQuery.js';
	import {
		actionable,
		listIDs,
		rowID,
		skippedRows,
		succeededRows
	} from '#lib/data/bulkSubmissions.js';
	import type { BulkEmail, BulkSubmissionRow } from '#lib/data/CRUD.js';
	import { assignedNotice, type EmailMessages, type Notice } from '#lib/data/paperMail.js';
	import { assignedNotices, bulkNotices, tally, type VenueNames } from '#lib/data/venueMail.js';
	import { submissionLabel } from '../../../../../email/templates';
	import { reloadOnChanges } from '#lib/data/SupabaseRealtime.js';
	import { getAuth } from '#routes/Auth.svelte.js';
	import { venueBarName } from '#lib/data/venueBarLinks.js';
	import { venuePath } from '#lib/data/venuePath.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { addFeedback, handle } from '#routes/feedback.svelte.js';
	import type { RoleID, ScholarID, SubmissionID } from '#data/types.js';
	import { type PageData } from './$types';

	let { data }: { data: PageData } = $props();
	const {
		/** The venue of this route */
		venue,
		/** Whether the list shows done submissions rather than active ones */
		done,
		/** Whether the load read both states for a search, ignoring `done` */
		searching,
		/** The venue's submissions in the chosen state, active or done, or both when searching */
		submissions,
		/** All volunteers for this venue (if an editor) and all accepted, active volunteers for everyone else */
		volunteering,
		/** The viewer's offer limit per role that takes offers they volunteer for */
		offerBudgets,
		/** All roles in this venue */
		roles,
		/** If an editor, all submission assignments; otherwise, all of the current scholar's assignments. */
		assignments,
		/** Per submission, whether anyone holds the venue's editor role on it */
		submissionEditors,
		/** All transctions for all submissions in this venue */
		transactions,
		/** The conflicts for the current scholar */
		conflicts,
		/** The venue's editors, for those who may assign them in bulk (else empty) */
		editors,
		/** Every conflict those editors have declared */
		editorConflicts,
		/** Venue-defined preference levels (empty if not configured) */
		preferenceLevels,
		/** Names of scholars referenced as authors or assigned reviewers, for the filter */
		scholars,
		/** How many assignments from imports this viewer could match */
		unmatchedCount,
		/** What papers reviewed here need, that this viewer can act on */
		attention
	} = $derived(data);

	/** A payment-free venue has no currency, so its submissions have nothing to
	 * report and the column asks a question that does not apply. Every other
	 * payment-aware page already derives this; this one never did, which is how it
	 * came to show a green "paid" badge on every submission at a venue that
	 * charges nothing. */
	const showPayment = $derived(venue ? !venue.payment_free : true);

	/** Lowercase name lookup for use in the submissions filter. */
	const scholarName = $derived(
		new Map((scholars ?? []).map((s) => [s.id, (s.name ?? '').toLowerCase()]))
	);

	/** The scholars the load already named, so each link in the table can render without
	 * a lookup of its own. That was a request per author and assignee on every render. */
	const scholarsById = $derived(new Map((scholars ?? []).map((s) => [s.id, s])));

	/** A scholar the load named, for a link to render directly, or the bare id to look up. */
	function named(id: ScholarID) {
		const scholar = scholarsById.get(id);
		return scholar !== undefined && scholar.name !== null && scholar.name !== '' ? scholar : id;
	}

	/** Role lookup so we can honor `role.anonymous_authors` when deciding
	 * whether to include author names in the search blob. */
	const rolesById = $derived(new Map((roles ?? []).map((r) => [r.id, r])));

	/** The venue's editor role, if it has one. Claiming is only ever about this role —
	 * priority 0 is what the database checks when deciding who edits a submission. */
	const editorRole = $derived((roles ?? []).find((r) => r.priority === 0));
	/** The venue's own name for that role ("Editor", "Program Chair", …), which the strings
	 * about claiming it use instead of assuming the word "editor". */
	const editorRoleName = $derived(editorRole?.name ?? '');

	/** The submissions someone is already editing. Null until it loads, so the flag stays
	 * off rather than briefly claiming every submission needs an editor. */
	const submissionsWithEditor = $derived(
		submissionEditors === null
			? null
			: new Set(submissionEditors.filter((s) => s.has_editor).map((s) => s.submission))
	);

	/** The viewer's offer limit for a role, or undefined if the role sets none. */
	function offerBudget(role: RoleID): { used: number; limit: number } | undefined {
		const budget = offerBudgets[role];
		return budget === undefined || budget === null || budget.offer_limit === null
			? undefined
			: { used: budget.used, limit: budget.offer_limit };
	}

	/** Whether the viewer has used their whole offer limit for a role. Offers placed before
	 * the budget existed can leave someone past it; they still may not volunteer again. */
	function offerLimitReached(role: RoleID) {
		const budget = offerBudget(role);
		return budget !== undefined && budget.used >= budget.limit;
	}

	const sortedLevels = $derived([...(preferenceLevels ?? [])].sort((a, b) => a.rank - b.rank));

	/** Get the current database connection */
	const db = getDB();

	/** The offer being made, while the volunteer says what they can evaluate in the submission.
	 * Local, so a realtime refetch cannot close the form under them. */
	let offering = $state<{
		submission: string;
		role: string;
		preference: string | null;
	} | null>(null);

	/** Get the current auth state */
	const auth = getAuth();

	// Reload when the venue or its related data changes.
	reloadOnChanges('conflict_changes', [
		{ table: 'conflicts', filter: `scholarid=eq.${auth().getUserID()}` }
	]);

	/** Get the current user ID state */
	const uid = $derived(auth().getUserID());

	/** True if the current user is an admin of this venue */
	const isAdmin = $derived(uid !== null && venue !== null && venue.admins.includes(uid));

	/** Whether the viewer is recused on a submission: they wrote it, or declared a conflict
	 * with it. The same line the database draws (public.is_recused); a recused viewer
	 * approves nothing on it and cannot claim it, whatever else they are at the venue. */
	function isRecusedOn(submission: { id: SubmissionID; authors: ScholarID[] }): boolean {
		return (
			uid !== null &&
			(submission.authors.includes(uid) ||
				(conflicts ?? []).some((c) => c.scholarid === uid && c.submissionid === submission.id))
		);
	}

	/** True if the current user holds the venue's priority-0 role, which lets them bulk
	 * import alongside its admins and see manuscript IDs. For importing, an affordance
	 * only: bulk_import_submissions re-checks with public.isPriorityZero. Non-admins' `volunteering` is active rows only, so an
	 * editor who has paused volunteering won't see the link but can still use the page. */
	const isEditor = $derived(
		uid !== null &&
			(volunteering ?? []).some(
				(v) =>
					v.scholarid === uid &&
					v.accepted === 'accepted' &&
					(roles ?? []).some((r) => r.id === v.roleid && r.priority === 0)
			)
	);

	/** The roles to show, filtered by the which role the current scholar has */
	const visibleRoles = $derived(
		roles === null || volunteering === null
			? []
			: roles
					.toSorted((a, b) => a.priority - b.priority)
					.map((role) => {
						// See if this scholar has accepted this role.
						const hasRole = volunteering.some(
							(v) => v.scholarid === uid && v.roleid === role.id && v.accepted === 'accepted'
						);
						// Venue-wide check: could this scholar approve assignments for this
						// role on some submission? Used only for column visibility — the
						// per-submission gate below decides whether offer counts and approve
						// buttons actually render in each cell.
						const couldApprove =
							uid !== null && (isAdmin || isRoleApprover(role, volunteering, uid));

						return {
							...role,
							isVisible: isAdmin || role.takes_offers || hasRole || couldApprove,
							hasRole,
							couldApprove
						};
					})
					.filter((r) => r.isVisible)
	);

	/** Whether this scholar helps run the venue's reviewing — a venue admin, one of
	 * its editors, or the approver of some role — as opposed to a scholar who is only
	 * volunteering here. The manuscript ID is gated on this rather than on author visibility,
	 * because an editor at an anonymized venue still needs the ID to find the
	 * submission in the system it came from. */
	const isVenueApprover = $derived(venueApprover(venue, roles ?? [], volunteering ?? [], uid));

	/** State of sorting and filtering */
	let paymentSortPendingFirst = $state(true);
	let titleSortIncreasing = $state(true);
	let idSortIncreasing = $state(true);
	/** Default to newest-first (descending). */
	let createdSortLatestFirst = $state(true);
	let sortOrder = $state<('payment' | 'title' | 'id' | 'created')[]>([
		'payment',
		'title',
		'id',
		'created'
	]);
	// `close` is the decision-letter link, here only when it matched no single submission.
	// svelte-ignore state_referenced_locally
	let filter = $state(
		page.url.searchParams.get('filter') ?? page.url.searchParams.get('close') ?? ''
	);
	/** Narrow the list to submissions nobody is editing yet — the editorial round's
	 * first question, and the one the list could not answer before. */
	let needsEditorOnly = $state(false);
	/** Narrow it to papers that need something. */
	let attentionOnly = $state(false);
	const needs = $derived(needsByPaper(attention));

	/** Active or done submissions. The mode lives in the URL, so the load fetches only
	 * that state and the choice survives a reload or a shared link; this follows it,
	 * and choosing a mode navigates. */
	let mode = $derived(done ? 'done' : 'active');

	function setMode(choice: string) {
		const url = new URL(page.url.href);
		if (choice === 'done') url.searchParams.set('done', '');
		else url.searchParams.delete('done');
		goto(url, { replace: true, reset: false });
	}

	/** Whether the search box has anything in it. A search covers active and done
	 * submissions alike, so the load has to read both; the mode only picks the list
	 * when nothing is being searched for. */
	const hasSearch = $derived(filter.trim() !== '');

	/** Ask the load for both states when a search starts, and for one again when it is
	 * cleared. Only the change between empty and not reloads: the search itself runs
	 * here, on every keystroke, over what was loaded. */
	$effect(() => {
		if (hasSearch === searching) return;
		const url = new URL(untrack(() => page.url.href));
		if (hasSearch) url.searchParams.set('search', '');
		else {
			url.searchParams.delete('search');
			// A `?filter=` or decision-letter link counts as a search in the load, so
			// clearing the box has to drop those too.
			url.searchParams.delete('filter');
			url.searchParams.delete('close');
		}
		goto(url, { replace: true, reset: false });
	});

	/** True while this list's own data is reloading: after a mode switch, or while the
	 * rest of a search's submissions arrive. The rows on screen until then belong to the
	 * previous choice, and showing them under the new one is how a done submission once
	 * looked absent from the done list. */
	const loading = $derived(
		hasSearch !== searching ||
			(navigating.to !== null && navigating.to.url.pathname === page.url.pathname)
	);
	const locale = getLocaleContext();

	/** How the search box reads: words to look for, or a pasted list of manuscript IDs. */
	const reading = $derived(readSearch(filter));
	/** For a list: only these, or everything except these. */
	let idListMode = $state('only');
	/** "All except these" keeps to the state the radio shows, where a search reads both. */
	const exceptList = $derived(reading.kind === 'ids' && idListMode === 'except');

	/** The submissions-list view logic — search matching, the author-visibility
	 * gate, payment status, and the sort/filter pipeline — lives in
	 * $lib/data/sortSubmissions so its ordering and privacy rules are testable. */
	const view = $derived(
		submissionsView({
			uid,
			isAdmin,
			assignments,
			rolesById,
			isVenueApprover,
			submissionsWithEditor,
			scholarName,
			conflicts,
			transactions,
			filter: reading.kind === 'text' ? filter : '',
			// Done submissions never need an editor, so the filter only applies to active ones.
			needsEditorOnly: needsEditorOnly && !done,
			attentionOnly: attentionOnly && needs.size > 0 ? new Set(needs.keys()) : null,
			idList: reading.kind === 'ids' ? new Set(reading.ids) : null,
			idListMode: exceptList ? 'except' : 'only',
			statusOnly: exceptList ? (done ? 'done' : 'reviewing') : null,
			sortOrder,
			paymentSortPendingFirst,
			titleSortIncreasing,
			idSortIncreasing,
			createdSortLatestFirst
		})
	);

	function formatDate(iso: string): string {
		return new Date(iso).toLocaleDateString();
	}

	// ---- Batch assignment ----------------------------------------------------
	// Assigning one scholar to several submissions (the monthly AE round, or an
	// editor self-assigning) otherwise meant opening each submission in turn.
	// Resolve the scholar and role once here, then assign per row below.

	/** The roles this scholar could assign someone to somewhere in this venue. */
	const assignableRoles = $derived(
		isAdmin ? visibleRoles : visibleRoles.filter((role) => role.couldApprove)
	);

	let batchRole = $state<string | undefined>(undefined);
	let batchScholar = $state('');
	/** The resolved scholar id; null until the text above is looked up. */
	let batchScholarID = $state<string | null>(null);
	let batchResolving = $state(false);
	let batchError = $state<((l: Locale) => string) | undefined>(undefined);

	/** Re-resolving is required whenever the text changes, so a stale id can't
	 * be assigned to someone the editor no longer has on screen. */
	$effect(() => {
		batchScholar;
		batchScholarID = null;
	});

	/** How busy the scholar found already is in the chosen role, so the editor sees their
	 * cap before assigning them across many submissions rather than after. Refetched as
	 * the assignments change, so each assignment made here moves it. 'not-volunteer' when
	 * they have not volunteered for the role, and so have set no cap for it. */
	let batchLoad = $state<Load | 'not-volunteer' | undefined>(undefined);

	$effect(() => {
		const id = batchScholarID;
		const roleID = batchRole;
		// Read so that an assignment made below refetches the count.
		void assignments;
		if (id === null || roleID === undefined || id === uid || !venue) {
			batchLoad = undefined;
			return;
		}

		let live = true;
		void Promise.all([
			db().getAssignmentLoads(venue.id, [id]),
			db().getScholarAcceptedVolunteering(id, [roleID])
		]).then(([counts, volunteering]) => {
			if (!live || counts.data === null || volunteering.data === null) return;
			const volunteer = volunteering.data[0];
			batchLoad =
				volunteer === undefined
					? 'not-volunteer'
					: new Loads(counts.data).of(id, roleID, volunteer.papers);
		});
		return () => {
			live = false;
		};
	});

	const batchAtCap = $derived(
		batchLoad !== undefined && batchLoad !== 'not-volunteer' && atCap(batchLoad)
	);

	// ---- Assigning editors in bulk ---------------------------------------------
	// A venue with several editors gets every new submission unassigned unless it has a
	// default editor, and choosing one per submission meant opening each in turn. Each
	// submission with no editor gets a choice below, starting on whoever
	// public._choose_editor would seat, and one button assigns them all through
	// public.assign_submissions, which re-checks every choice and lets the venue's editors
	// seat someone other than themselves.

	/** Whether the viewer may assign editors here: an admin or editor, on active submissions. */
	const canAssignEditors = $derived((isAdmin || isEditor) && !done && editorRole !== undefined);

	/** Choices the viewer made, by submission: a scholar, or null for "choose later". Kept
	 * apart from the data, so that a reload after any write does not reset them. */
	let editorPicks = $state<Record<SubmissionID, ScholarID | null>>({});

	/** The editors who could take this submission. */
	function editorsFor(submission: { id: SubmissionID; authors: ScholarID[] }) {
		return eligibleEditors(editors, submission, editorConflicts);
	}

	/** Who this submission will be assigned: the viewer's choice, else the preset. */
	function pickFor(submission: { id: SubmissionID; authors: ScholarID[] }): ScholarID | null {
		if (submission.id in editorPicks) return editorPicks[submission.id];
		return presetEditor(venue?.default_editor ?? null, editorsFor(submission)) ?? null;
	}

	async function resolveBatchScholar() {
		batchResolving = true;
		batchError = undefined;
		const { data } = await db().findScholar(batchScholar);
		if (data === undefined) batchError = (l) => l.page.submissions.feedback.scholarNotFound;
		else batchScholarID = data;
		batchResolving = false;
	}

	// ---- Acting on many submissions at once ------------------------------------
	// Every many-at-once tool is an action on the selected rows, in one bar above the table:
	// assigning editors and assigning someone in a role used to be standing forms of their
	// own, and with the bulk actions beside them the controls buried the list. The selection
	// is kept apart from the page data, so the reload after every write cannot clear it.

	type BulkAction =
		| 'assignEditors'
		| 'assignRole'
		| 'closePayEditors'
		| 'closePayNobody'
		| 'closeToVolunteers'
		| 'openToVolunteers'
		| 'refund'
		| 'delete';

	/** What this viewer may do to selected rows. Admins and top-role holders may do anything,
	 * which the RPCs re-check; an approver who is neither may assign in the roles they
	 * approve, as the per-row buttons this replaced allowed. A done submission can only be
	 * deleted. */
	const bulkActions = $derived.by((): BulkAction[] => {
		if (uid === null) return [];
		const venueWide = isAdmin || isEditor;
		if (done) return venueWide ? ['refund', 'delete'] : [];
		const actions: BulkAction[] = [];
		if (canAssignEditors) actions.push('assignEditors');
		if (assignableRoles.length > 0) actions.push('assignRole');
		if (venueWide)
			actions.push(
				'closePayEditors',
				'closePayNobody',
				'closeToVolunteers',
				'openToVolunteers',
				'refund',
				'delete'
			);
		return actions;
	});

	/** Whether the list offers checkboxes at all. */
	const canSelect = $derived(bulkActions.length > 0);

	/** The submissions on screen, in order. */
	const shown = $derived(submissions === null ? [] : view.sortedAndFiltered(submissions));

	let selected = $state<Set<SubmissionID>>(new Set());

	/** What an action applies to: selected and still shown. */
	const chosen = $derived(actionable(selected, shown));

	const allShownSelected = $derived(
		shown.length > 0 && shown.every((submission) => selected.has(submission.id))
	);

	function setSelected(id: SubmissionID, on: boolean) {
		const next = new Set(selected);
		if (on) next.add(id);
		else next.delete(id);
		selected = next;
	}

	function setAllShown(on: boolean) {
		selected = on ? new Set(shown.map((submission) => submission.id)) : new Set();
	}

	let bulkChoice = $state('');
	const bulkAction = $derived<BulkAction | undefined>(
		bulkActions.find((action) => action === bulkChoice) ?? bulkActions[0]
	);

	/** One line of what an action did, with the values it names. */
	type BulkLine = { text: (l: Locale) => string; inputs: Record<string, string> };
	/** What the last action did, what it left alone and why, and whether that needs attention. */
	type BulkResult = {
		lines: BulkLine[];
		skipped: { id: string; reason: string }[];
		warning: boolean;
	};
	let bulkResult = $state<BulkResult | null>(null);

	/** The IDs an action touched, ready for a sentence. */
	function idsText(ids: string[]): string {
		return listIDs(ids, (count) =>
			locale().page.submissions.bulk.result.more.replace('{count}', count.toString())
		);
	}

	const nothing: BulkLine = { text: (l) => l.page.submissions.bulk.result.none, inputs: {} };

	function skipsOf(rows: BulkSubmissionRow[]) {
		return skippedRows(rows).map((row) => ({
			id: rowID(row),
			reason: locale().page.submissions.bulk.verdict[row.verdict]
		}));
	}

	/** Each action returns the submissions it changed and what to say about it. */
	type BulkOutcome = { changed: SubmissionID[]; result: BulkResult } | null;

	async function closeOut(
		ids: SubmissionID[],
		pay: boolean,
		messages: EmailMessages
	): Promise<BulkOutcome> {
		if (venue === null || uid === null) return null;
		const result = await handle(db().closeSubmissions(venue.id, ids, pay, messages));
		if (typeof result !== 'object') return null;
		if (result.status === 'insufficient')
			return {
				changed: [],
				result: {
					warning: true,
					skipped: [],
					lines: [
						{
							text: (l) => l.page.submissions.bulk.feedback.insufficient,
							inputs: { shortfall: result.shortfall.toString() }
						}
					]
				}
			};
		const closed = succeededRows(result.rows);
		const lines: BulkLine[] = [];
		if (closed.length === 0) lines.push(nothing);
		else {
			const ids = idsText(closed.map(rowID));
			lines.push(
				!pay
					? { text: (l) => l.page.submissions.bulk.result.closedUnpaid, inputs: { ids } }
					: result.paid.people === 0
						? { text: (l) => l.page.submissions.bulk.result.closedNoEditors, inputs: { ids } }
						: {
								text: (l) => l.page.submissions.bulk.result.closedPaid,
								inputs: { ids, tokens: result.paid.tokens.toString() }
							}
			);
			if (result.removed > 0)
				lines.push({
					text: (l) =>
						result.removed === 1
							? l.page.submissions.bulk.result.removedOne
							: l.page.submissions.bulk.result.removed,
					inputs: { count: result.removed.toString() }
				});
		}
		return {
			changed: closed.map((row) => row.submission),
			result: { lines, skipped: skipsOf(result.rows), warning: false }
		};
	}

	async function setOpenToVolunteers(ids: SubmissionID[], open: boolean): Promise<BulkOutcome> {
		if (venue === null) return null;
		const rows = await handle(db().setSubmissionsOpenToVolunteers(venue.id, ids, open));
		if (typeof rows !== 'object') return null;
		const updated = succeededRows(rows);
		return {
			changed: updated.map((row) => row.submission),
			result: {
				warning: false,
				skipped: skipsOf(rows),
				lines: [
					updated.length === 0
						? nothing
						: {
								text: (l) =>
									open
										? l.page.submissions.bulk.result.openedToVolunteers
										: l.page.submissions.bulk.result.offersClosed,
								inputs: { ids: idsText(updated.map(rowID)) }
							}
				]
			}
		};
	}

	async function refundChosen(ids: SubmissionID[], messages: EmailMessages): Promise<BulkOutcome> {
		if (venue === null) return null;
		const rows = await handle(db().refundSubmissions(venue.id, ids, messages));
		if (typeof rows !== 'object') return null;
		const refunded = succeededRows(rows);
		return {
			changed: refunded.map((row) => row.submission),
			result: {
				warning: false,
				skipped: skipsOf(rows),
				lines: [
					refunded.length === 0
						? nothing
						: {
								text: (l) => l.page.submissions.bulk.result.refunded,
								inputs: { ids: idsText(refunded.map(rowID)) }
							}
				]
			}
		};
	}

	async function deleteChosen(ids: SubmissionID[]): Promise<BulkOutcome> {
		if (venue === null) return null;
		const rows = await handle(db().deleteSubmissions(venue.id, ids));
		if (typeof rows !== 'object') return null;
		const deleted = succeededRows(rows);
		return {
			changed: deleted.map((row) => row.submission),
			result: {
				warning: false,
				skipped: skipsOf(rows),
				lines: [
					deleted.length === 0
						? nothing
						: {
								text: (l) => l.page.submissions.bulk.result.deleted,
								inputs: { ids: idsText(deleted.map(rowID)) }
							}
				]
			}
		};
	}

	/** The selected submissions with an editor chosen, and why the others are left alone. */
	function editorRows(ids: SubmissionID[]) {
		const skipped: BulkResult['skipped'] = [];
		const rows: { externalid: string; person: ScholarID }[] = [];
		for (const id of ids) {
			const submission = submissions?.find((s) => s.id === id);
			if (submission === undefined) continue;
			const person = pickFor(submission);
			if (submission.status === 'done')
				skipped.push({
					id: submission.externalid,
					reason: locale().page.submissions.bulk.verdict.done
				});
			else if (!view.needsEditor(submission))
				skipped.push({
					id: submission.externalid,
					reason: locale().page.submissions.bulk.skip.hasEditor.replaceAll('{role}', editorRoleName)
				});
			else if (person === null)
				skipped.push({
					id: submission.externalid,
					reason: locale().page.submissions.bulk.skip.noPick.replaceAll('{role}', editorRoleName)
				});
			else rows.push({ externalid: submission.externalid, person });
		}
		return { rows, skipped };
	}

	/** Seat each selected submission's chosen editor, through public.assign_submissions,
	 * which re-checks every choice. */
	async function assignEditors(ids: SubmissionID[], messages: EmailMessages): Promise<BulkOutcome> {
		if (venue === null || editorRole === undefined || submissions === null) return null;
		const { rows, skipped } = editorRows(ids);
		if (rows.length === 0)
			return { changed: [], result: { lines: [nothing], skipped, warning: false } };

		const result = await handle(
			db().assignFromList(venue.id, editorRole.id, rows, false, uid, messages)
		);
		if (typeof result !== 'object') return null;
		const seated = result.rows.filter((row) => row.verdict === 'seated');
		for (const row of result.rows)
			if (row.verdict !== 'seated')
				skipped.push({ id: row.externalid, reason: locale().page.assignList.verdict[row.verdict] });
		const changed = seated.flatMap((row) => (row.submission === null ? [] : [row.submission]));
		// Seated submissions no longer need an editor; forget their choices.
		editorPicks = Object.fromEntries(
			Object.entries(editorPicks).filter(([submission]) => !changed.includes(submission))
		);
		return {
			changed,
			result: {
				warning: false,
				skipped,
				lines: [
					seated.length === 0
						? nothing
						: {
								text: (l) => l.page.submissions.bulk.result.editorsAssigned,
								inputs: { role: editorRoleName, ids: idsText(seated.map((row) => row.externalid)) }
							}
				]
			}
		};
	}

	/** The selected submissions the scholar found above can be assigned in the chosen role, which
	 * are those the viewer may approve that role on, and why the others are left alone. */
	function roleRows(ids: SubmissionID[]) {
		const role = assignableRoles.find((r) => r.id === batchRole);
		const person = batchScholarID;
		if (role === undefined || person === null || uid === null || submissions === null) return null;
		const skipped: BulkResult['skipped'] = [];
		const papers: (typeof submissions)[number][] = [];
		for (const id of ids) {
			const submission = submissions.find((s) => s.id === id);
			if (submission === undefined) continue;
			if (submission.status === 'done')
				skipped.push({
					id: submission.externalid,
					reason: locale().page.submissions.bulk.verdict.done
				});
			else if (
				!canApproveAssignment(
					submission.id,
					role,
					roles,
					uid,
					isAdmin,
					assignments,
					isRecusedOn(submission)
				)
			)
				skipped.push({
					id: submission.externalid,
					reason: locale().page.submissions.bulk.skip.notYours
				});
			else if (alreadyAssigned(assignments, submission.id, person, role.id))
				skipped.push({
					id: submission.externalid,
					reason: locale().page.submissions.bulk.skip.already
				});
			else papers.push(submission);
		}
		return { role, person, papers, skipped };
	}

	/** Seat them, as the per-row buttons this replaced did. One reload at the end rather than one
	 * per submission. */
	async function assignInRole(ids: SubmissionID[], messages: EmailMessages): Promise<BulkOutcome> {
		const found = roleRows(ids);
		if (found === null) return null;
		const { role, person, papers, skipped } = found;
		const seated: string[] = [];
		const changed: SubmissionID[] = [];
		for (const submission of papers) {
			const { error } = await db().createAssignment(
				submission.id,
				person,
				role.id,
				true,
				null,
				uid,
				messages
			);
			if (error) skipped.push({ id: submission.externalid, reason: error.message });
			else {
				seated.push(submission.externalid);
				changed.push(submission.id);
			}
		}
		await invalidateAll();
		const scholar = await db().getScholar(person);
		const name = scholar?.getName() ?? batchScholar;
		return {
			changed,
			result: {
				warning: false,
				skipped,
				lines: [
					seated.length === 0
						? nothing
						: {
								text: (l) => l.page.submissions.bulk.result.roleAssigned,
								inputs: { name, role: role.name, ids: idsText(seated) }
							}
				]
			}
		};
	}

	/** Returns false when nothing was done, which leaves the email open. */
	async function applyBulk(messages: EmailMessages = {}) {
		const ids = chosen;
		if (ids.length === 0 || bulkAction === undefined) return false;
		let outcome: BulkOutcome = null;
		switch (bulkAction) {
			case 'assignEditors':
				outcome = await assignEditors(ids, messages);
				break;
			case 'assignRole':
				outcome = await assignInRole(ids, messages);
				break;
			case 'closePayEditors':
			case 'closePayNobody':
				outcome = await closeOut(ids, bulkAction === 'closePayEditors', messages);
				break;
			case 'closeToVolunteers':
			case 'openToVolunteers':
				outcome = await setOpenToVolunteers(ids, bulkAction === 'openToVolunteers');
				break;
			case 'refund':
				outcome = await refundChosen(ids, messages);
				break;
			case 'delete':
				outcome = await deleteChosen(ids);
				break;
		}
		if (outcome === null) return false;
		bulkResult = outcome.result;
		// What was acted on leaves the selection; what was skipped stays, to try again.
		const changed = new Set(outcome.changed);
		selected = new Set([...selected].filter((id) => !changed.has(id)));
		return true;
	}

	/** Exactly what an action would do now, so an email opened for one selection is never sent
	 * for another. */
	const bulkKey = $derived(JSON.stringify([bulkAction, batchRole, batchScholarID, ...chosen]));
	/** The action whose emails are showing, before they are sent. `emails` are those only the
	 * database can count, since they go to people this viewer may not be able to see. */
	let bulkSending = $state.raw<{ key: string; emails: BulkEmail[] }>();
	$effect(() => {
		// Closed for good once anything changes, rather than returning with the old counts if it
		// changes back.
		if (bulkSending !== undefined && bulkSending.key !== bulkKey) bulkSending = undefined;
	});

	async function startBulk() {
		if (venue === null) return;
		const key = bulkKey;
		if (
			bulkAction === 'closePayEditors' ||
			bulkAction === 'closePayNobody' ||
			bulkAction === 'refund'
		) {
			const { data, error } = await db().getBulkEmails(venue.id, chosen, bulkAction);
			if (error) addFeedback(error.message, 'error');
			else bulkSending = { key, emails: data ?? [] };
		} else if (bulkAction === 'assignEditors' || bulkAction === 'assignRole')
			bulkSending = { key, emails: [] };
		// The rest email nobody.
		else await applyBulk();
	}

	const emailsPeople = (action: BulkAction) =>
		action !== 'closeToVolunteers' && action !== 'openToVolunteers' && action !== 'delete';

	function bulkEmails(names: VenueNames): Notice[] {
		if (bulkAction === 'assignEditors')
			return assignedNotices(
				'SubmissionsAssigned',
				names,
				tally(editorRows(chosen).rows.map(({ person }) => person))
			);
		if (bulkAction === 'assignRole') {
			const found = roleRows(chosen);
			// Nobody is told about assigning themselves.
			if (found === null || found.papers.length === 0 || found.person === uid) return [];
			const [{ id, title, externalid }] = found.papers;
			const paper = {
				id,
				title,
				label: submissionLabel(externalid, title),
				venue: names.title,
				path: names.path,
				by: names.by
			};
			return [
				{
					...assignedNotice(paper, found.role.name, found.person),
					copies: found.papers.length
				}
			];
		}
		return bulkNotices(bulkSending?.emails ?? []);
	}

	function bulkText(l: Locale) {
		const action = bulkAction ?? 'delete';
		const text =
			action === 'assignRole'
				? batchScholarID === uid
					? l.page.submissions.bulk.button.assignRoleSelf
					: batchAtCap
						? l.page.submissions.bulk.button.assignRoleOverCap
						: l.page.submissions.bulk.button.assignRole
				: l.page.submissions.bulk.button[action];
		const roleName =
			action === 'assignRole'
				? (assignableRoles.find((role) => role.id === batchRole)?.name ?? '')
				: editorRoleName;
		const fill = (template: string) =>
			template.replaceAll('{count}', chosen.length.toString()).replaceAll('{role}', roleName);
		return {
			tip: fill(text.tip),
			label: fill(text.label),
			warn: text.warn === undefined ? undefined : fill(text.warn)
		};
	}

	/** Whether the chosen action has what it needs: a role and a scholar found, to assign. */
	const bulkReady = $derived(
		chosen.length > 0 &&
			bulkAction !== undefined &&
			(bulkAction !== 'assignRole' || (batchRole !== undefined && batchScholarID !== null))
	);
</script>

{#if venue && conflicts}
	<Page title={(l) => l.page.submissions.title} context={venueBarName(venue)}>
		{#snippet actions()}
			<!-- An inactive venue takes no new or imported submissions (#42). -->
			{#if venue.inactive === null}
				<Action
					to="/venue/{venuePath(venue)}/submissions/new"
					label={(l) =>
						venue.hosts_reviews
							? l.page.venue.action.submitPaper
							: showPayment
								? l.page.submissions.action.newSubmission
								: l.page.submissions.action.newSubmissionFree}
					testid="submissions-new"
				/>
			{/if}
			{#if (isAdmin || isEditor) && venue.inactive === null}
				<Action
					to="/venue/{venuePath(venue)}/submissions/import"
					label={(l) => l.page.submissions.action.import}
					group={isAdmin ? 'admin' : 'editor'}
					testid="submissions-import"
				/>
			{/if}
			<!-- Not gated on the venue being active: these are submissions it already has, and
			     an inactive venue still lets work under way finish (#42). -->
			{#if isAdmin || isEditor}
				<Action
					to="/venue/{venuePath(venue)}/submissions/assign"
					label={(l) => l.page.submissions.action.assignList}
					group={isAdmin ? 'admin' : 'editor'}
					testid="submissions-assign-list"
				/>
			{/if}
			<!-- Admins only: only they can read the charges made to the venue. -->
			{#if isAdmin && showPayment}
				<Action
					to="/venue/{venuePath(venue)}/submissions/payments"
					label={(l) => l.page.submissions.action.checkPayments}
					group="admin"
					testid="submissions-check-payments"
				/>
			{/if}
			<!-- Offered only while there is something to match: the list is on its own page,
			     since it and the submissions below can each run to hundreds of rows. -->
			{#if unmatchedCount > 0}
				<Action
					to="/venue/{venuePath(venue)}/submissions/unmatched"
					label={(l) => l.page.submissions.action.match}
					group="editor"
					count={unmatchedCount}
					testid="unmatched-notice"
				/>
			{/if}
		{/snippet}

		<!-- One prompt to volunteers, however many roles take offers, with each limited role's
		     budget beneath it, for those who volunteer in a role that takes offers: an editor
		     or admin who volunteers for nothing doesn't need it above their tools. -->
		{#if uid && !done && venue.inactive === null}
			{@const offerRoles = visibleRoles.filter((r) => r.takes_offers && r.hasRole)}
			{#if offerRoles.length > 0}
				<Tip>
					<Text path={(l) => l.page.submissions.tip.offer} />
					{#if offerRoles.some((role) => offerBudget(role.id) !== undefined)}
						<ul class="budgets">
							{#each offerRoles as role (role.id)}
								{@const budget = offerBudget(role.id)}
								{#if budget !== undefined}
									<li data-testid="budget-{role.name}">
										<strong>
											<Text
												path={(l) => l.page.submissions.tip.offerBudget}
												inputs={{
													role: role.name,
													used: budget.used.toString(),
													limit: budget.limit.toString()
												}}
											/>
										</strong>
									</li>
								{/if}
							{/each}
						</ul>
						<Text path={(l) => l.page.submissions.tip.offerBudgetNote} />
					{/if}
				</Tip>
			{/if}
		{/if}

		<!-- One toolbar: which state, what to look for, and whether to see only submissions
		     waiting for an editor. Everything done to many submissions at once is an action on
		     the selected rows, in the bar beneath, so the list stays near the top. -->
		<div class="toolbar">
			<!-- Active by default: that is what volunteers and editors act on, and the done list
			     only grows. Done submissions are one click away rather than mixed in. A search
			     reads both, except "all except these", which keeps to the state chosen. -->
			<div class="modes" onchange={() => setMode(mode)}>
				<Radio
					bind:group={mode}
					value="active"
					active={!hasSearch || exceptList}
					label={(l) => l.page.submissions.mode.active}
					testid="submissions-mode-active"
				/>
				<Radio
					bind:group={mode}
					value="done"
					active={!hasSearch || exceptList}
					label={(l) => l.page.submissions.mode.done}
					testid="submissions-mode-done"
				/>
				{#if hasSearch && !exceptList}
					<span class="note" data-testid="submissions-searches-all">
						<Text path={(l) => l.page.submissions.note.searchesAll} />
					</span>
				{/if}
			</div>

			<!-- Words search titles, IDs and names; a pasted list of manuscript IDs, from a
			     reviewing system's export, is reformatted one per line so the box shows how it
			     was read, and grows to a few lines before it scrolls. -->
			<div class="search">
				<TextField
					testid="submissions-filter"
					strings={(l) => l.page.submissions.field.filter}
					inline={false}
					stretch
					maxLines={6}
					paste={pastedSearch}
					bind:text={filter}
				></TextField>
				{#if reading.kind === 'ids'}
					{@const notFound = submissions === null ? [] : view.unmatchedIDs(submissions)}
					<div class="reading" data-testid="submissions-id-list">
						<span class="note">
							<Text
								path={(l) => l.page.submissions.search.list}
								inputs={{
									count: reading.ids.length.toString(),
									found: (reading.ids.length - notFound.length).toString()
								}}
							/>
						</span>
						<div class="modes">
							<Radio
								bind:group={idListMode}
								value="only"
								label={(l) => l.page.submissions.search.only}
								testid="submissions-id-list-only"
							/>
							<Radio
								bind:group={idListMode}
								value="except"
								label={(l) => l.page.submissions.search.except}
								testid="submissions-id-list-except"
							/>
						</div>
						{#if notFound.length > 0}
							<Feedback
								warning
								testid="submissions-id-list-unmatched"
								text={(l) => l.page.submissions.search.notFound}
								inputs={{ count: notFound.length.toString(), ids: notFound.join(', ') }}
							/>
						{/if}
					</div>
				{/if}
			</div>

			<!-- Signed in only: a submission waiting for an editor is something an editor
			     volunteer can claim, and nothing a signed-out reader can act on. -->
			{#if uid && !done}
				<Checkbox
					testid="submissions-needs-editor-filter"
					label={(l) => l.page.submissions.checkbox.needsEditor.replace('{role}', editorRoleName)}
					bind:on={needsEditorOnly}
				/>
				{#if needs.size > 0}
					<Checkbox
						testid="submissions-attention-filter"
						label={(l) =>
							l.page.submissions.checkbox.attention.replace('{count}', String(needs.size))}
						bind:on={attentionOnly}
					/>
				{/if}
			{/if}
		</div>

		<!-- The selection bar, directly above the table: a hint until rows are selected, then
		     what to do with them and what the last action did. -->
		{#if canSelect && submissions !== null && submissions.length > 0}
			<section class="selection" data-testid="bulk-bar" aria-live="polite">
				{#if chosen.length === 0}
					<span class="note" data-testid="bulk-hint">
						<Text path={(l) => l.page.submissions.bulk.hint} />
					</span>
				{:else}
					<div class="row">
						<strong data-testid="bulk-selected">
							<Text
								path={(l) => l.page.submissions.bulk.selected}
								inputs={{ count: chosen.length.toString() }}
							/>
						</strong>
						<Options
							strings={(l) => l.page.submissions.bulk.options}
							bind:value={() => bulkAction, (choice) => (bulkChoice = choice ?? '')}
							testid="bulk-action"
							options={bulkActions.map((action) => ({
								label: locale().page.submissions.bulk.action[action].replaceAll(
									'{role}',
									editorRoleName
								),
								value: action
							}))}
						/>
					</div>

					{#if bulkAction === 'assignEditors'}
						<span class="note">
							<Text
								path={(l) =>
									l.page.submissions.bulk.assignEditorsNote.replaceAll('{role}', editorRoleName)}
							/>
						</span>
					{:else if bulkAction === 'assignRole'}
						<!-- The same reminder as above a submission's assignments: this only records
						     the work for compensation. -->
						<Feedback
							testid="compensation-only"
							text={(l) =>
								venue.review_system_url
									? l.page.submission.feedback.compensationOnlyLinked
									: l.page.submission.feedback.compensationOnly}
							inputs={{ venue: venueBarName(venue), system: venue.review_system_url ?? '' }}
						/>
						<div class="row">
							<Options
								strings={(l) => l.page.submissions.options.batchRole}
								bind:value={batchRole}
								options={assignableRoles.map((role) => ({ label: role.name, value: role.id }))}
							/>
							<TextField
								testid="batch-assign-scholar"
								strings={(l) => l.page.submissions.field.batchAssign}
								bind:text={batchScholar}
								valid={(emailOrORCID) =>
									emailOrORCID.length > 0 && !validEmail(emailOrORCID) && !validORCID(emailOrORCID)
										? (l) => l.page.submissions.field.batchAssign.invalid
										: undefined}
							/>
							<Button
								testid="batch-assign-find"
								strings={(l) => l.page.submissions.button.batchFind}
								active={!batchResolving &&
									batchScholarID === null &&
									batchRole !== undefined &&
									(validEmail(batchScholar) || validORCID(batchScholar))}
								action={resolveBatchScholar}
							/>
						</div>
						{#if batchError !== undefined}
							<Feedback error text={batchError} />
						{:else if batchScholarID !== null}
							<Feedback text={(l) => l.page.submissions.feedback.batchReady} />
							{#if batchLoad === 'not-volunteer'}
								<Feedback testid="batch-load" text={(l) => l.view.load.notVolunteer} />
							{:else if batchLoad !== undefined}
								<div data-testid="batch-load"><LoadIndicator load={batchLoad} /></div>
								{#if batchLoad.cap !== null && atCap(batchLoad)}
									<Feedback
										warning
										testid="batch-over-cap"
										text={(l) => l.view.load.warning}
										inputs={{ used: batchLoad.used.toString(), cap: batchLoad.cap.toString() }}
									/>
								{/if}
							{/if}
						{/if}
					{/if}

					{#if bulkAction !== undefined}
						{#if bulkReady && bulkSending?.key === bulkKey}
							<VenueSend
								{venue}
								notices={bulkEmails}
								strings={bulkText}
								action={applyBulk}
								close={() => (bulkSending = undefined)}
								testid="bulk-apply"
							/>
						{:else}
							<Button
								testid="bulk-apply"
								active={bulkReady}
								strings={emailsPeople(bulkAction) ? opens(bulkText) : bulkText}
								action={startBulk}
							/>
						{/if}
					{/if}
				{/if}

				{#if bulkResult !== null}
					<div class="result" data-testid="bulk-result">
						{#each bulkResult.lines as line, index (index)}
							<Feedback
								warning={bulkResult.warning}
								testid="bulk-result-line"
								text={line.text}
								inputs={line.inputs}
							/>
						{/each}
						{#if bulkResult.skipped.length > 0}
							<Feedback
								warning
								testid="bulk-skipped"
								text={(l) => l.page.submissions.bulk.feedback.skipped}
							/>
							<ul data-testid="bulk-skipped-list">
								{#each bulkResult.skipped as row, index (index)}
									<li>{row.id}: {row.reason}</li>
								{/each}
							</ul>
						{/if}
					</div>
				{/if}
			</section>
		{/if}

		{#if loading}
			<Feedback testid="submissions-loading" text={(l) => l.page.submissions.feedback.loading}
			></Feedback>
		{:else if submissions === null}
			<Feedback error text={(l) => l.page.submissions.feedback.notLoaded}></Feedback>
		{:else if submissions.length === 0}
			<!-- Signed out, every venue looks empty, so say what would change that. -->
			<Feedback
				text={(l) =>
					uid === null
						? l.page.submissions.feedback.logIn
						: done
							? l.page.submissions.feedback.noneDone
							: l.page.submissions.feedback.noSubmissions}
			></Feedback>
		{:else}
			{@const sorted = view.sortedAndFiltered(submissions)}
			{#if sorted.length === 0}
				<Feedback
					text={(l) =>
						searching
							? l.page.submissions.feedback.noneMatch
							: l.page.submissions.feedback.noneFiltered}
				></Feedback>
			{:else}
				<!-- Show a full-width table of all submissions, metadata about each, and volunteering buttons if the current scholar is a volunteer. -->
				<Table full>
					{#snippet header()}
						{#if canSelect}
							<th>
								<Checkbox
									hideLabel
									testid="bulk-select-all"
									label={(l) => l.page.submissions.bulk.selectAll}
									on={allShownSelected}
									toggle={setAllShown}
								/>
							</th>
						{/if}
						{#if showPayment}
							<th>
								{locale().page.submissions.headers.payment}
								<Button
									small
									background={false}
									strings={(l) =>
										paymentSortPendingFirst
											? l.page.submissions.button.sortPaymentLast
											: l.page.submissions.button.sortPaymentFirst}
									action={() => {
										paymentSortPendingFirst = !paymentSortPendingFirst;
										sortOrder = [...sortOrder.filter((o) => o !== 'payment'), 'payment'];
									}}
								>
									{paymentSortPendingFirst ? DownLabel : UpLabel}
								</Button>
							</th>
						{/if}
						<th>
							{locale().page.submissions.headers.title}
							<Button
								small
								background={false}
								strings={(l) =>
									titleSortIncreasing
										? l.page.submissions.button.sortTitleDesc
										: l.page.submissions.button.sortTitleAsc}
								action={() => {
									titleSortIncreasing = !titleSortIncreasing;
									sortOrder = [...sortOrder.filter((o) => o !== 'title'), 'title'];
								}}
							>
								{titleSortIncreasing ? DownLabel : UpLabel}
							</Button>
						</th>
						<th>{locale().page.submissions.headers.authors}</th>
						<th>{locale().page.submissions.headers.expertise}</th>
						<th>
							{locale().page.submissions.headers.id}
							<Button
								small
								background={false}
								strings={(l) =>
									idSortIncreasing
										? l.page.submissions.button.sortIDDesc
										: l.page.submissions.button.sortIDAsc}
								action={() => {
									idSortIncreasing = !idSortIncreasing;
									sortOrder = [...sortOrder.filter((o) => o !== 'id'), 'id'];
								}}
							>
								{idSortIncreasing ? DownLabel : UpLabel}
							</Button>
						</th>
						<th>
							{locale().page.submissions.headers.created}
							<Button
								small
								background={false}
								strings={(l) =>
									createdSortLatestFirst
										? l.page.submissions.button.sortCreatedOldest
										: l.page.submissions.button.sortCreatedNewest}
								action={() => {
									createdSortLatestFirst = !createdSortLatestFirst;
									sortOrder = [...sortOrder.filter((o) => o !== 'created'), 'created'];
								}}
							>
								{createdSortLatestFirst ? DownLabel : UpLabel}
							</Button>
						</th>
						<th>{locale().page.submissions.headers.progress}</th>
						<!-- If volunteering is enabled, add column for each of the scholar's volunteer roles -->
						{#each visibleRoles as role}
							<th>{role.name}</th>
						{/each}
					{/snippet}
					{#each sorted as submission, index}
						{@const status = view.paymentStatus(submission)}
						<tr data-testid="submission-{index}">
							{#if canSelect}
								<td>
									<Checkbox
										hideLabel
										testid="bulk-select-{index}"
										label={(l) =>
											l.page.submissions.bulk.selectRow.replace(
												'{id}',
												view.canSeeExternalID(submission) ? submission.externalid : submission.title
											)}
										on={selected.has(submission.id)}
										toggle={(on) => setSelected(submission.id, on)}
									/>
								</td>
							{/if}
							{#if showPayment}
								<td>
									{#if status.state === 'unknown'}
										<!-- Couldn't load transactions. -->
										{PrivateLabel}
									{:else if status.state === 'free'}
										<!-- Nothing was ever charged: imported, or a zero-cost type. Neither
										     colour of the good/bad pair fits, because this is a fact about the
										     submission rather than a verdict on anybody. -->
										<Status
											neutral
											testid="submission-{index}-payment"
											label={(l) => l.page.submissions.status.free}
										/>
									{:else if status.state === 'paid'}
										<Status
											testid="submission-{index}-payment"
											label={(l) => l.page.submissions.status.paid}
										/>
									{:else}
										<Status
											good={false}
											testid="submission-{index}-payment"
											label={(l) =>
												l.page.submissions.status.pending.replace(
													'{count}',
													status.count.toString()
												)}
										/>
									{/if}
								</td>
							{/if}
							<td class:highlight={view.matches(submission.title)}>
								<Column>
									<SubmissionPreview {submission} venueSlug={venuePath(venue)} />
									{#if uid && conflicts !== null && !conflicts.some((c) => c.scholarid === uid && c.submissionid === submission.id) && !submission.authors.includes(uid) && assignments !== null && !assignments.some((a) => a.submission === submission.id && a.scholar === uid)}
										<Button
											strings={(l) => l.page.submissions.button.declareConflict}
											testid="declare-conflict"
											action={() =>
												handle(db().declareConflict(uid, submission.id, 'Scholar declared'))}
										/>
									{/if}
								</Column>
							</td>
							<td
								class:highlight={view.canSeeAuthors(submission) &&
									view.anyScholarMatches(submission.authors)}
							>
								{#if view.canSeeAuthors(submission)}
									{#each submission.authors as authorID, i}
										{#if i > 0},
										{/if}<ScholarLink id={named(authorID)} />
									{/each}
								{:else}
									<!-- Deliberately withheld, which is a different fact from the
									     "couldn't load" and "not signed in" cases that also use
									     PrivateLabel on this page. The lock says which one this is;
									     the title carries the word for anyone who can't read the
									     glyph. -->
									<span title={locale().page.submissions.cell.anonymized}>{UnknownLabel}</span>
								{/if}
							</td>
							<!-- Expertise is what a volunteer reads to decide whether to volunteer, and it
							     is nullable — the detail page writes null back for empty input. An
							     empty cell looked broken rather than unanswered. -->
							<td>{submission.expertise?.trim() ? submission.expertise : EmptyLabel}</td>
							{#if view.canSeeExternalID(submission)}
								<td class:highlight={view.matches(submission.externalid)}>
									{submission.externalid}
								</td>
							{:else}
								<!-- Withheld from a scholar who is only volunteering: the ID is the key
								     this paper is filed under in the venue's own reviewing system,
								     so it leads back to the authors the column above is hiding.
								     Editors and role approvers keep it — it is how they find the
								     submission in the system it came from. -->
								<td>
									<span title={locale().page.submissions.cell.anonymized}>{UnknownLabel}</span>
								</td>
							{/if}
							<td>{formatDate(submission.created_at)}</td>
							<td>
								<!-- A column, not inline tags: in this narrow cell the tags wrap, and
								     wrapped inline tags touch with no space between them. -->
								<Column>
									{#if submission.stage === 'withdrawn'}
										<Status neutral label={(l) => l.page.submissions.status.withdrawn} />
									{:else if submission.stage === 'rejected'}
										<Status neutral label={(l) => l.page.submissions.status.rejected} />
									{:else if submission.stage === 'decided'}
										<Status neutral label={(l) => l.page.submissions.status.decided} />
									{/if}
									{#if submission.status === 'done'}
										<Status label={(l) => l.page.submissions.status.done} />
									{:else}
										<Status
											good={false}
											label={(l) =>
												submission.stage === 'withdrawn' ||
												submission.stage === 'rejected' ||
												submission.stage === 'decided'
													? l.page.submissions.status.toClose
													: l.page.submissions.status.reviewing}
										/>
										{#if submission.stage === 'submitted'}
											<Status
												good={false}
												label={(l) => l.page.submissions.status.unchecked}
												testid="needs-check-{index}"
											/>
										{:else if submission.stage === 'returned'}
											<Status neutral label={(l) => l.page.submissions.status.returned} />
										{/if}
										{#each needs.get(submission.id) ?? [] as need (need.need + need.role)}
											<!-- What its stage says already is said above. -->
											{#if need.role !== null}
												<Status
													good={false}
													testid="need-{need.need}"
													label={(l) => describeNeed(need, l)}
												/>
											{/if}
										{/each}
										<!-- Nobody holds the editor role on this one, so no assignment on it can
										     be approved and it cannot be marked done. Shown next to the status
										     because it is a fact about the submission's progress, not about the
										     viewer's own work. -->
										{#if view.needsEditor(submission)}
											<Status
												good={false}
												testid="needs-editor-{index}"
												label={(l) =>
													l.page.submissions.status.needsEditor.replace('{role}', editorRoleName)}
											/>
											{#if editorRole && canClaimEditor(editorRole, uid, volunteering, submissionsWithEditor?.has(submission.id), isRecusedOn(submission))}
												<Button
													small
													testid="claim-editor-{index}"
													strings={(l) => ({
														tip: l.page.submissions.button.claimEditor.tip.replace(
															'{role}',
															editorRole.name
														),
														label: l.page.submissions.button.claimEditor.label.replace(
															'{role}',
															editorRole.name
														)
													})}
													action={() =>
														handle(db().createAssignment(submission.id, uid!, editorRole.id, true))}
												/>
											{/if}
											{#if canAssignEditors}
												{@const candidates = editorsFor(submission)}
												<Options
													testid="editor-pick-{index}"
													value={pickFor(submission) ?? undefined}
													options={[
														{
															label: locale().page.submissions.options.editorPick.later,
															value: undefined
														},
														...candidates.map((editor) => ({
															label:
																editor.id === venue.default_editor
																	? locale().page.submissions.options.editorPick.default.replace(
																			'{name}',
																			editor.name ?? ''
																		)
																	: (editor.name ?? ''),
															value: editor.id
														}))
													]}
													onChange={(value) => {
														editorPicks = { ...editorPicks, [submission.id]: value ?? null };
													}}
												/>
											{/if}
										{/if}
									{/if}
								</Column>
							</td>
							<!-- If we have all the information, show metadata about volunteering. -->
							{#each visibleRoles as role, roleIndex}
								<!-- This cell should show all actions available for this role and submission, based on the current scholar's role. -->
								{@const roleScholarIDs =
									assignments
										?.filter((a) => a.submission === submission.id && a.role === role.id)
										.map((a) => a.scholar) ?? []}
								<td class:highlight={view.anyScholarMatches(roleScholarIDs)}>
									<Column>
										{#if uid}
											{@const roleAssignments = assignments?.filter(
												(a) => a.submission === submission.id && a.role === role.id
											)}
											{@const approvedAssignments =
												roleAssignments?.filter((a) => a.approved) ?? []}
											{@const offers =
												roleAssignments?.filter(
													(a) => a.offer && !a.approved && a.declined_at === null
												) ?? []}
											{@const scholarsOffer = offers?.find((a) => a.scholar === uid)}
											<!-- A declined offer is answered, so it is not counted among the
											     offers waiting on an approver, and its volunteer sees the answer
											     in place of the offer buttons. -->
											{@const scholarsDeclinedOffer = roleAssignments?.find(
												(a) => a.scholar === uid && a.offer && !a.approved && a.declined_at !== null
											)}
											{@const scholarAlreadyAssigned = approvedAssignments.some(
												(a) => a.scholar === uid
											)}
											{@const isApproverHere = canApproveAssignment(
												submission.id,
												role,
												roles,
												uid,
												isAdmin,
												assignments,
												isRecusedOn(submission)
											)}
											<!-- If the current scholar is an approver of this submission, show the current assignemnts -->
											{#if isApproverHere}
												<!-- Approver? Show the people assigned. -->
												{#each approvedAssignments as assignment}
													{#if assignment.scholar === uid}{locale().page.submissions.cell
															.you}{:else}<ScholarLink id={named(assignment.scholar)} />{/if}
												{:else}
													<span><strong>0</strong> {locale().page.submissions.cell.assigned}</span>
												{/each}
											{/if}

											<!-- Show volunteering if the role takes offers. Volunteering closes when the
											     number of *approved* assignments reaches the role's desired count
											     (pending offers don't count toward closure), when the submission is
											     done, or when its editor has closed volunteering for it. -->
											{#if role.takes_offers && !scholarAlreadyAssigned}
												<!-- An inactive venue takes no offers (#42); it reads as closed. -->
												{@const openToVolunteers =
													venue.inactive === null &&
													!submission.offers_closed &&
													submission.status !== 'done' &&
													approvedAssignments.length < role.desired_assignments}

												<!-- Approvers always see the pending offer count, regardless of whether
												     it is open to volunteers or closed, so they can act on outstanding offers. -->
												{#if isApproverHere}
													<div>
														<strong>{offers.length}</strong>
														{locale().page.submissions.cell.offers}
													</div>
												{/if}

												{#if scholarsDeclinedOffer !== undefined}
													<div data-testid={`offer-declined-${index}-${roleIndex}`}>
														<strong>{locale().page.submissions.cell.declined}</strong>
														<blockquote class="decline-reason">
															{scholarsDeclinedOffer.decline_reason}
														</blockquote>
													</div>
												{:else if submission.authors.includes(uid) || conflicts.some((c) => c.scholarid === uid && c.submissionid === submission.id)}
													<!-- Can't offer if conflicted -->
													<div><strong>{locale().page.submissions.cell.conflicted}</strong></div>
												{:else if scholarsOffer !== undefined && submission.status !== 'done'}
													<!-- The preference and withdraw. A pending offer counts against the
													     volunteer's budget until it is withdrawn, so it stays withdrawable
													     after volunteering closes. -->
													{#if sortedLevels.length > 0}
														{@const currentLabel = sortedLevels.find(
															(l) => l.id === scholarsOffer.preferenceid
														)?.label}
														{#if currentLabel !== undefined}
															<div data-testid={`offer-preference-${index}-${roleIndex}`}>
																<em>{currentLabel}</em>
															</div>
														{/if}
													{/if}
													<Button
														testid={`withdraw-${index}-${roleIndex}`}
														strings={(l) => ({
															tip: l.page.submissions.button.withdraw.tip.replace(
																'{role}',
																role?.description ?? 'in this role'
															),
															label: l.page.submissions.button.withdraw.label
														})}
														action={() => handle(db().deleteAssignment(scholarsOffer.id))}
													/>
													{#if submission.offers_closed}
														<div data-testid={`not-open-to-volunteers-${index}-${roleIndex}`}>
															<strong>{locale().page.submissions.cell.notOpenToVolunteers}</strong>
														</div>
													{:else if !openToVolunteers}
														<div>
															<strong>{locale().page.submissions.cell.offersClosed}</strong>
														</div>
													{/if}
												{:else if openToVolunteers}
													{#if offerLimitReached(role.id)}
														<div data-testid={`limit-reached-${index}-${roleIndex}`}>
															<strong>{locale().page.submissions.cell.offerLimitReached}</strong>
														</div>
													{:else}
														{#if offering !== null && offering.submission === submission.id && offering.role === role.id}
															{@const preference = offering.preference}
															<OfferAnswer
																prompt={venue.offer_expertise_prompt}
																role={role.name}
																testid={`offer-answer-${index}-${roleIndex}`}
																cancel={() => (offering = null)}
																submit={async (expertise) => {
																	if (
																		await handle(
																			db().placeOffer(submission.id, role.id, expertise, preference)
																		)
																	)
																		offering = null;
																}}
															/>
														{:else if sortedLevels.length === 0}
															<!-- No preference levels: one offer button, which asks what they can
															     evaluate before the offer is made. -->
															<Button
																testid={`offer-${index}-${roleIndex}`}
																strings={(l) => ({
																	tip: l.page.submissions.button.offer.tip.replace(
																		'{role}',
																		role?.description ?? 'in this role'
																	),
																	label: l.page.submissions.button.offer.label
																})}
																action={() =>
																	(offering = {
																		submission: submission.id,
																		role: role.id,
																		preference: null
																	})}
															/>
														{:else}
															<!-- Preference levels defined: one offer button per level -->
															{#each sortedLevels as level}
																<Button
																	testid={`offer-${index}-${roleIndex}-${level.rank}`}
																	strings={(l) => ({
																		tip: l.page.submissions.button.offer.tip.replace(
																			'{role}',
																			role?.description ?? 'in this role'
																		),
																		label: level.label
																	})}
																	action={() =>
																		(offering = {
																			submission: submission.id,
																			role: role.id,
																			preference: level.id
																		})}
																/>
															{/each}
														{/if}
													{/if}
												{:else if submission.offers_closed}
													<div data-testid={`not-open-to-volunteers-${index}-${roleIndex}`}>
														<strong>{locale().page.submissions.cell.notOpenToVolunteers}</strong>
													</div>
												{:else}
													<div><strong>{locale().page.submissions.cell.offersClosed}</strong></div>
												{/if}
											{/if}
										{:else}
											<!-- Not logged in? Don't show any information. -->
											{PrivateLabel}
										{/if}
									</Column>
								</td>
							{/each}
						</tr>
					{/each}
				</Table>
			{/if}
		{/if}
	</Page>
{/if}

<style>
	.toolbar {
		display: flex;
		flex-wrap: wrap;
		align-items: flex-start;
		gap: var(--spacing) var(--spacing-twice);
	}

	.search {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
		flex: 1 1 18em;
		min-width: 0;
	}

	.reading {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
	}

	.selection {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
		padding: var(--spacing);
		border-radius: var(--roundedness);
		background: var(--alternating-color);
		border: var(--border-width) solid var(--border-color);
	}

	.selection .row {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: var(--spacing);
	}

	.selection ul {
		margin: 0;
	}

	.result {
		display: flex;
		flex-direction: column;
		align-items: flex-start;
		gap: var(--spacing-half);
	}

	.reading .note {
		align-self: flex-start;
	}

	.modes {
		display: flex;
		flex-direction: row;
		flex-wrap: wrap;
		gap: var(--spacing);
	}

	.note {
		font-size: var(--small-font-size);
		color: var(--inactive-color);
		align-self: center;
	}

	.budgets {
		margin-block: var(--spacing-half);
		padding-inline-start: var(--spacing);
	}

	.highlight {
		background: var(--salient-color-faded);
	}

	.decline-reason {
		margin: 0;
		padding-inline-start: var(--spacing-half);
		border-inline-start: 3px solid var(--inactive-color);
		font-size: var(--small-font-size);
		font-style: italic;
	}
</style>
