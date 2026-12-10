<script lang="ts">
	import { goto } from '$app/navigation';
	import { navigating, page } from '$app/state';
	import { untrack } from 'svelte';
	import Action from '#lib/components/Action.svelte';
	import Button from '#lib/components/Button.svelte';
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
	import Form from '#lib/components/Form.svelte';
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
	import type { AssignFromListResult } from '#lib/data/CRUD.js';
	import isRoleApprover from '#lib/data/isRoleApprover.js';
	import venueApprover from '#lib/data/isVenueApprover.js';
	import { submissionsView } from '#lib/data/sortSubmissions.js';
	import { reloadOnChanges } from '#lib/data/SupabaseRealtime.js';
	import { getAuth } from '#routes/Auth.svelte.js';
	import { venueBarName } from '#lib/data/venueBarLinks.js';
	import { venuePath } from '#lib/data/venuePath.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';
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
		/** The viewer's bid budget per biddable role they volunteer for */
		bidBudgets,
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
		unmatchedCount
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

	/** The viewer's bid budget for a role, or undefined if the role sets none. */
	function bidBudget(role: RoleID): { used: number; limit: number } | undefined {
		const budget = bidBudgets[role];
		return budget === undefined || budget === null || budget.bid_limit === null
			? undefined
			: { used: budget.used, limit: budget.bid_limit };
	}

	/** Whether the viewer has used their whole bid budget for a role. Bids placed before
	 * the budget existed can leave someone past it; they still may not bid again. */
	function bidLimitReached(role: RoleID) {
		const budget = bidBudget(role);
		return budget !== undefined && budget.used >= budget.limit;
	}

	const sortedLevels = $derived([...(preferenceLevels ?? [])].sort((a, b) => a.rank - b.rank));

	/** Get the current database connection */
	const db = getDB();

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
						// per-submission gate below decides whether bid counts and approve
						// buttons actually render in each cell.
						const couldApprove =
							uid !== null && (isAdmin || isRoleApprover(role, volunteering, uid));

						return {
							...role,
							isVisible: isAdmin || role.biddable || hasRole || couldApprove,
							hasRole,
							couldApprove
						};
					})
					.filter((r) => r.isVisible)
	);

	/** Whether this scholar helps run the venue's reviewing — a venue admin, one of
	 * its editors, or the approver of some role — as opposed to a scholar who is only
	 * bidding here. The manuscript ID is gated on this rather than on author visibility,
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
			filter,
			// Done submissions never need an editor, so the filter only applies to active ones.
			needsEditorOnly: needsEditorOnly && !done,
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

	/** The submissions shown that need an editor and have one chosen: what the button assigns. */
	const editorAssignments = $derived(
		!canAssignEditors || submissions === null
			? []
			: view
					.sortedAndFiltered(submissions)
					.filter((submission) => view.needsEditor(submission))
					.flatMap((submission) => {
						const person = pickFor(submission);
						return person === null ? [] : [{ externalid: submission.externalid, person }];
					})
	);

	/** What the last bulk assignment did, to report it. */
	let editorAssignResult = $state<AssignFromListResult | null>(null);

	async function assignEditors() {
		if (!venue || !editorRole || editorAssignments.length === 0) return;
		const result = await handle(
			db().assignFromList(venue.id, editorRole.id, editorAssignments, false)
		);
		if (typeof result !== 'object') return;
		editorAssignResult = result;
		// Seated submissions leave the list of those needing an editor; forget their choices.
		const seated = new Set(
			result.rows.filter((row) => row.verdict === 'seated').map((row) => row.submission)
		);
		editorPicks = Object.fromEntries(
			Object.entries(editorPicks).filter(([submission]) => !seated.has(submission))
		);
	}

	async function resolveBatchScholar() {
		batchResolving = true;
		batchError = undefined;
		const { data } = await db().findScholar(batchScholar);
		if (data === undefined) batchError = (l) => l.page.submissions.feedback.scholarNotFound;
		else batchScholarID = data;
		batchResolving = false;
	}
</script>

{#if venue && conflicts}
	<Page title={(l) => l.page.submissions.title} context={venueBarName(venue)}>
		{#snippet actions()}
			<!-- An inactive venue takes no new or imported submissions (#42). -->
			{#if venue.inactive === null}
				<Action
					to="/venue/{venuePath(venue)}/submissions/new"
					label={(l) =>
						showPayment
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

		<!-- One prompt for bidding, however many roles take bids, with each limited role's
		     budget beneath it. One per role said the same sentence over again for an admin
		     who can see every role. -->
		{#if uid && !done && venue.inactive === null}
			{@const biddable = visibleRoles.filter((r) => r.biddable)}
			{#if biddable.length > 0}
				<Tip>
					<Text path={(l) => l.page.submissions.tip.bid} />
					{#if biddable.some((role) => bidBudget(role.id) !== undefined)}
						<ul class="budgets">
							{#each biddable as role (role.id)}
								{@const budget = bidBudget(role.id)}
								{#if budget !== undefined}
									<li data-testid="budget-{role.name}">
										<strong>
											<Text
												path={(l) => l.page.submissions.tip.bidBudget}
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
						<Text path={(l) => l.page.submissions.tip.bidBudgetNote} />
					{/if}
				</Tip>
			{/if}
		{/if}

		<!-- Active by default: that is what bidders and editors act on, and the done list
		     only grows. Done submissions are one click away rather than mixed in. -->
		<div class="modes" onchange={() => setMode(mode)}>
			<Radio
				bind:group={mode}
				value="active"
				active={!hasSearch}
				label={(l) => l.page.submissions.mode.active}
				testid="submissions-mode-active"
			/>
			<Radio
				bind:group={mode}
				value="done"
				active={!hasSearch}
				label={(l) => l.page.submissions.mode.done}
				testid="submissions-mode-done"
			/>
			{#if hasSearch}
				<span class="note" data-testid="submissions-searches-all">
					<Text path={(l) => l.page.submissions.note.searchesAll} />
				</span>
			{/if}
		</div>

		<TextField
			testid="submissions-filter"
			strings={(l) => l.page.submissions.field.filter}
			bind:text={filter}
		></TextField>

		<!-- Signed in only: a submission waiting for an editor is something an editor
		     volunteer can claim, and nothing a signed-out reader can act on. -->
		{#if uid && !done}
			<Checkbox
				testid="submissions-needs-editor-filter"
				label={(l) => l.page.submissions.checkbox.needsEditor.replace('{role}', editorRoleName)}
				bind:on={needsEditorOnly}
			/>
		{/if}

		<!-- Assign an editor to every submission shown that needs one, choosing each below. -->
		{#if canAssignEditors && editorRole && submissions?.some( (submission) => view.needsEditor(submission) )}
			<Form>
				<Tip>
					<Text
						path={(l) => l.page.submissions.tip.assignEditors.replaceAll('{role}', editorRoleName)}
					/>
				</Tip>
				<Button
					testid="assign-editors"
					active={editorAssignments.length > 0}
					strings={(l) => ({
						tip: l.page.submissions.button.assignEditors.tip.replaceAll('{role}', editorRoleName),
						label: l.page.submissions.button.assignEditors.label
							.replaceAll('{role}', editorRoleName)
							.replaceAll('{count}', editorAssignments.length.toString()),
						warn: l.page.submissions.button.assignEditors.warn.replaceAll(
							'{count}',
							editorAssignments.length.toString()
						)
					})}
					action={assignEditors}
				/>
				{#if editorAssignResult !== null}
					<Feedback
						testid="editors-assigned"
						text={(l) =>
							l.page.submissions.feedback.editorsAssigned
								.replaceAll('{role}', editorRoleName)
								.replaceAll('{count}', (editorAssignResult?.seated ?? 0).toString())}
					/>
					{@const skipped = editorAssignResult.rows.filter((row) => row.verdict !== 'seated')}
					{#if skipped.length > 0}
						<Feedback
							warning
							testid="editors-skipped"
							text={(l) => l.page.submissions.feedback.editorsSkipped}
						/>
						<ul data-testid="editors-skipped-list">
							{#each skipped as row (row.externalid)}
								<li>{row.externalid}: {locale().page.assignList.verdict[row.verdict]}</li>
							{/each}
						</ul>
					{/if}
				{/if}
			</Form>
		{/if}

		<!-- Assign one scholar across many submissions without opening each one. -->
		{#if uid && !done && assignableRoles.length > 0}
			<Form>
				<Tip><Text path={(l) => l.page.submissions.tip.batchAssign} /></Tip>
				<!-- The same reminder as above a submission's assignments: this only records the
				     work for compensation. -->
				<Feedback
					testid="compensation-only"
					text={(l) =>
						venue.review_system_url
							? l.page.submission.feedback.compensationOnlyLinked
							: l.page.submission.feedback.compensationOnly}
					inputs={{ venue: venueBarName(venue), system: venue.review_system_url ?? '' }}
				/>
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
			</Form>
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
				<!-- Show a full-width table of all submissions, metadata about each, and bidding buttons if the current scholar is a volunteer. -->
				<Table full>
					{#snippet header()}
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
						<!-- If bidding is enabled, add column for each of the scholar's volunteer roles -->
						{#each visibleRoles as role}
							<th>{role.name}</th>
						{/each}
					{/snippet}
					{#each sorted as submission, index}
						{@const status = view.paymentStatus(submission)}
						<tr data-testid="submission-{index}">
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
							<!-- Expertise is what a bidder reads to decide whether to bid, and it
							     is nullable — the detail page writes null back for empty input. An
							     empty cell looked broken rather than unanswered. -->
							<td>{submission.expertise?.trim() ? submission.expertise : EmptyLabel}</td>
							{#if view.canSeeExternalID(submission)}
								<td class:highlight={view.matches(submission.externalid)}>
									{submission.externalid}
								</td>
							{:else}
								<!-- Withheld from a scholar who is only bidding: the ID is the key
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
									{#if submission.status === 'done'}
										<Status label={(l) => l.page.submissions.status.done} />
									{:else}
										<Status good={false} label={(l) => l.page.submissions.status.reviewing} />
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
											{#if editorRole && canClaimEditor(editorRole, uid, volunteering, submissionsWithEditor?.has(submission.id))}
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
														handle(
															db().createAssignment(submission.id, uid!, editorRole.id, false, true)
														)}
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
							<!-- If we have all the information, show metadata about bidding. -->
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
											{@const bids =
												roleAssignments?.filter(
													(a) => a.bid && !a.approved && a.declined_at === null
												) ?? []}
											{@const scholarsBid = bids?.find((a) => a.scholar === uid)}
											<!-- A declined bid is answered, so it is not counted among the
											     bids waiting on an approver, and its bidder sees the answer
											     in place of the bid buttons. -->
											{@const scholarsDeclinedBid = roleAssignments?.find(
												(a) => a.scholar === uid && a.bid && !a.approved && a.declined_at !== null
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
												assignments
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

												<!-- Batch assign: one confirmed click per submission once the scholar
												     and role are resolved above. The confirmation asks whether they
												     agreed; seating yourself needs no such question. Hidden where they already hold this
												     role, since a duplicate would just add a second row. -->
												{#if batchScholarID !== null && batchRole === role.id && !alreadyAssigned(assignments, submission.id, batchScholarID, role.id)}
													<Button
														testid={`batch-assign-${index}-${roleIndex}`}
														strings={batchScholarID === uid
															? (l) => l.page.submissions.button.batchAssignSelf
															: batchAtCap
																? (l) => l.page.submissions.button.batchAssignOverCap
																: (l) => l.page.submissions.button.batchAssign}
														action={() =>
															handle(
																db().createAssignment(
																	submission.id,
																	batchScholarID!,
																	role.id,
																	false,
																	true,
																	null,
																	uid
																)
															)}
													/>
												{/if}
											{/if}

											<!-- Show bidding if the role is biddable. Bidding closes when the
											     number of *approved* assignments reaches the role's desired count
											     (pending bids don't count toward closure), when the submission is
											     done, or when its editor has closed bidding on it. -->
											{#if role.biddable && !scholarAlreadyAssigned}
												<!-- An inactive venue takes no bids (#42); it reads as closed. -->
												{@const biddingOpen =
													venue.inactive === null &&
													!submission.bidding_closed &&
													submission.status !== 'done' &&
													approvedAssignments.length < role.desired_assignments}

												<!-- Approvers always see the pending bid count, regardless of whether
												     bidding is open or closed, so they can act on outstanding bids. -->
												{#if isApproverHere}
													<div>
														<strong>{bids.length}</strong>
														{locale().page.submissions.cell.bids}
													</div>
												{/if}

												{#if scholarsDeclinedBid !== undefined}
													<div data-testid={`bid-declined-${index}-${roleIndex}`}>
														<strong>{locale().page.submissions.cell.declined}</strong>
														<blockquote class="decline-reason">
															{scholarsDeclinedBid.decline_reason}
														</blockquote>
													</div>
												{:else if submission.authors.includes(uid) || conflicts.some((c) => c.scholarid === uid && c.submissionid === submission.id)}
													<!-- Can't bid if conflicted -->
													<div><strong>{locale().page.submissions.cell.conflicted}</strong></div>
												{:else if scholarsBid !== undefined && submission.status !== 'done'}
													<!-- The preference and unbid. A pending bid counts against the
													     bidder's budget until it is withdrawn, so it stays withdrawable
													     after bidding closes. -->
													{#if sortedLevels.length > 0}
														{@const currentLabel = sortedLevels.find(
															(l) => l.id === scholarsBid.preferenceid
														)?.label}
														{#if currentLabel !== undefined}
															<div data-testid={`bid-preference-${index}-${roleIndex}`}>
																<em>{currentLabel}</em>
															</div>
														{/if}
													{/if}
													<Button
														testid={`unbid-${index}-${roleIndex}`}
														strings={(l) => ({
															tip: l.page.submissions.button.unbid.tip.replace(
																'{role}',
																role?.description ?? 'in this role'
															),
															label: l.page.submissions.button.unbid.label
														})}
														action={() => handle(db().deleteAssignment(scholarsBid.id))}
													/>
													{#if submission.bidding_closed}
														<div data-testid={`not-open-for-bidding-${index}-${roleIndex}`}>
															<strong>{locale().page.submissions.cell.notOpenForBidding}</strong>
														</div>
													{:else if !biddingOpen}
														<div>
															<strong>{locale().page.submissions.cell.biddingClosed}</strong>
														</div>
													{/if}
												{:else if biddingOpen}
													{#if bidLimitReached(role.id)}
														<div data-testid={`limit-reached-${index}-${roleIndex}`}>
															<strong>{locale().page.submissions.cell.bidLimitReached}</strong>
														</div>
													{:else}
														{#if sortedLevels.length === 0}
															<!-- No preference levels: legacy yes/no bid -->
															<Button
																testid={`bid-${index}-${roleIndex}`}
																strings={(l) => ({
																	tip: l.page.submissions.button.bid.tip.replace(
																		'{role}',
																		role?.description ?? 'in this role'
																	),
																	label: l.page.submissions.button.bid.label
																})}
																action={() =>
																	handle(db().createAssignment(submission.id, uid, role.id, true))}
															/>
														{:else}
															<!-- Preference levels defined: one bid button per level -->
															{#each sortedLevels as level}
																<Button
																	testid={`bid-${index}-${roleIndex}-${level.rank}`}
																	strings={(l) => ({
																		tip: l.page.submissions.button.bid.tip.replace(
																			'{role}',
																			role?.description ?? 'in this role'
																		),
																		label: level.label
																	})}
																	action={() =>
																		handle(
																			db().createAssignment(
																				submission.id,
																				uid,
																				role.id,
																				true,
																				false,
																				level.id
																			)
																		)}
																/>
															{/each}
														{/if}
													{/if}
												{:else if submission.bidding_closed}
													<div data-testid={`not-open-for-bidding-${index}-${roleIndex}`}>
														<strong>{locale().page.submissions.cell.notOpenForBidding}</strong>
													</div>
												{:else}
													<div><strong>{locale().page.submissions.cell.biddingClosed}</strong></div>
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
