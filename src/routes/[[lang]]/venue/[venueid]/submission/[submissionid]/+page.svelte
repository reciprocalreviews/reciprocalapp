<script lang="ts">
	import type {
		AssignmentID,
		AssignmentRow,
		PublicORCIDProfile,
		RoleID,
		RoleRow,
		ScholarID
	} from '#data/types.js';
	import { page } from '$app/state';
	import { goto, invalidateAll } from '$app/navigation';
	import { venuePath as toVenuePath } from '#lib/data/venuePath.js';
	import { venueBarName } from '#lib/data/venueBarLinks.js';
	import Action from '#lib/components/Action.svelte';
	import Alert from '#lib/components/Alert.svelte';
	import Button from '#lib/components/Button.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import { decidedOn } from '#lib/data/paperDecisions.js';
	import DecisionLetter from '#lib/components/DecisionLetter.svelte';
	import RecommendationView from '#lib/components/RecommendationView.svelte';
	import Conversations from '#lib/components/Conversations.svelte';
	import AskForTime from '#lib/components/AskForTime.svelte';
	import DateField from '#lib/components/DateField.svelte';
	import EditableText from '#lib/components/EditableText.svelte';
	import EmailNotice from '#lib/components/EmailNotice.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import AuthorChanges from './AuthorChanges.svelte';
	import ConfirmAssignment from './ConfirmAssignment.svelte';
	import CorrectionForm from './CorrectionForm.svelte';
	import EditorCheck from './EditorCheck.svelte';
	import Letters from './Letters.svelte';
	import PaperFiles from './PaperFiles.svelte';
	import AnswerReview from './AnswerReview.svelte';
	import { awaitsAnswer } from '#lib/data/review.js';
	import ReviewReminders from './ReviewReminders.svelte';
	import Reviews from './Reviews.svelte';
	import WriteReview from './WriteReview.svelte';
	import Thanks from './Thanks.svelte';
	import {
		EditLabel,
		MessageLabel,
		EmptyLabel,
		ScholarLabel,
		SubmissionLabel,
		TaskLabel,
		UnknownLabel,
		VenueLabel
	} from '#lib/components/Labels.js';
	import Link from '#lib/components/Link.svelte';
	import LoadIndicator from '#lib/components/LoadIndicator.svelte';
	import { opens } from '#lib/components/opens.js';
	import Options from '#lib/components/Options.svelte';
	import Note from '#lib/components/Note.svelte';
	import Page from '#lib/components/Page.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import Radio from '#lib/components/Radio.svelte';
	import Row from '#lib/components/Row.svelte';
	import ORCIDKeywords from '#lib/components/ORCIDKeywords.svelte';
	import VenueExpertise from '#lib/components/VenueExpertise.svelte';
	import ScholarField from '#lib/components/ScholarField.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import ScholarPreview from '#lib/components/ScholarPreview.svelte';
	import { ScholarSearch } from '#lib/components/ScholarSearch.svelte.js';
	import SendEmail from '#lib/components/SendEmail.svelte';
	import Status from '#lib/components/Status.svelte';
	import Subheader from '#lib/components/Subheader.svelte';
	import Table from '#lib/components/Table.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import Tokens from '#lib/components/Tokens.svelte';
	import VenueLink from '#lib/components/VenueLink.svelte';
	import { affiliationLine, worksStat } from '#lib/data/orcidProfileView.js';
	import canApproveAssignment from '#lib/data/canApproveAssignment.js';
	import canClaimEditor from '#lib/data/canClaimEditor.js';
	import canViewSubmission from '#lib/data/canViewSubmission.js';
	import { getDB, NullUUID, type SubmissionPerson } from '#lib/data/CRUD.js';
	import Loads, { atCap, type Load } from '#lib/data/load.js';
	import { dayIn, dayOf, endOfDay, isPast, showDay, validDueDay } from '#lib/data/invitation.js';
	import {
		assignedNotice,
		authorsNotice,
		cancelledNotice,
		changedMessages,
		closingNotices,
		declinedNotice,
		dueNotice,
		type EmailMessages,
		invitationNotice,
		messagesReady,
		type Notice,
		offerNotice,
		paidNotice,
		type PaperMail,
		type PaperNames,
		type PaperWork,
		type Payment,
		readWording,
		refundedNotice,
		removedNotice,
		unassignedNotice
	} from '#lib/data/paperMail.js';
	import { formFor } from '#lib/data/reviewForm.js';
	import { newShare, shareOf, sharers } from '#lib/data/compensationShare.js';
	import {
		sortAssignees as sortAssigneesBy,
		sortOffers as sortOffersBy
	} from '#lib/data/sortAssignees.js';
	import Scholar from '#lib/data/Scholar.svelte.js';
	import type LocaleText from '#lib/locales/Locale.js';
	import type { ButtonText, ConfirmButtonText } from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { validEmail, validORCID } from '#lib/validation.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { addError, addFeedback, handle } from '#routes/feedback.svelte.js';
	import { submissionLabel } from '../../../../../../email/templates';
	import { type PageData } from './$types';

	let { data }: { data: PageData } = $props();
	const {
		/** The submission being viewed */
		submission,
		/** The venue of the submission being viewed */
		venue,
		/** The authors of the submission viewing viewed */
		authors,
		/** Everyone who wrote a paper reviewed here, with or without accounts */
		people,
		/** Its authors' answers to the venue's questions, those the viewer may read */
		answers,
		/** Changes proposed to who wrote it, latest first */
		authorChanges,
		/** The versions of its files the viewer may open, whether files can be added, and the kinds
		 * the venue takes */
		files,
		filesStatus,
		fileKinds,
		/** The latest request for an accessible version of one of its PDFs */
		accessibilityRequest,
		/** Where its editor's check stands, what the venue checks, its editors' letters, and what it can
		 * decide */
		check,
		checkItems,
		letters,
		decisions,
		/** The venue's questions, for an author correcting it */
		questions,
		/** How the venue words its emails about this paper, for whoever sends them */
		mail: wording,
		/** The submitted reviews they may read */
		reviews,
		/** Their own, submitted or not */
		myReviews,
		conversations,
		discussion,
		/** The viewer's part in deciding about it, what was recommended, and what was decided */
		myDecision,
		recommendations,
		released,
		/** What the venue asks its reviewers, which says which roles write a review */
		reviewQuestions,
		/** Whether its review is waiting for its authors to pay */
		awaitingPayment,
		/** The previous submission, if there is one */
		previous,
		/** Transactions related to the submission, if visible */
		transactions,
		/** The roles for this submission */
		roles,
		/** All volunteers for this submission */
		volunteers,
		/** All assignments related to this submission */
		assignments,
		/** People asked to review a paper reviewed here who haven't accepted, for whoever assigns them */
		invitations,
		/** Requests for more time on it: the viewer's own, or those they can answer */
		extensions,
		/** When people with a review to submit are reminded, for whoever can change that */
		reminders,
		/** Whether anyone holds the venue's editor role on this submission */
		submissionHasEditor,
		/** All balances of scholars */
		balances,
		/** The current user */
		scholar,
		/** The submission types for this venue */
		submissionTypes,
		/** Names of scholars referenced by assignments, for stable sorting */
		assignmentScholars,
		/** Contact addresses of accepted assignees, shown only to approvers */
		assigneeEmails,
		/** Venue-defined preference levels, ordered by rank */
		preferenceLevels,
		/** Venue-defined reasons an approver may give for declining, ordered by rank */
		declineReasons,
		/** Candidates' active assignment counts, per role here and in other venues */
		loads,
		/** The viewer's own accepted volunteer records in this venue */
		viewerVolunteering,
		/** Whether the viewer declared a conflict with this submission */
		viewerConflicted,
		/** Thank-you notes for this submission, filtered by RLS to the viewer */
		thanks,
		/** Assignments the import could not match to a scholar, that this viewer could approve */
		unmatched,
		/** What each role is paid for this submission's type */
		compensation
	} = $derived(data);

	/** How this venue is addressed in links from here. Empty when the venue failed to load,
	 * which is the case the two error breadcrumbs below are for — they render a dead link
	 * rather than none so the page keeps its shape. */
	const venuePath = $derived(venue === null ? '' : toVenuePath(venue));
	/** This paper's own address */
	let paperPath = $derived(`/venue/${venuePath}/submission/${submission?.id ?? ''}`);

	function nameOf(scholarID: string): string {
		return assignmentScholars.find((s) => s.id === scholarID)?.name ?? '';
	}

	// Warm the mirror for whoever reads this page next. Never awaited, browser-only, and
	// bounded in the database: the claim stamps a cooldown before any fetch happens, so ten
	// editors opening the same submission produce one refresh between them rather than ten.
	$effect(() => {
		db().requestORCIDRefresh(assignmentScholars.map((s) => s.id));
	});

	/** The mirrored ORCID columns for one assignee, or null when RR has not read them. */
	function profileOf(scholarID: string) {
		return assignmentScholars.find((s) => s.id === scholarID)?.orcid_profiles ?? null;
	}

	/** An assignee's id and name for ScholarPreview, or just the id for it to look up when
	 * the card did not load or has no name. */
	function cardOf(scholarID: string) {
		const card = assignmentScholars.find((s) => s.id === scholarID);
		return card?.name ? card : scholarID;
	}

	/** An assignee's ORCID iD, null when they have none. */
	function orcidOf(scholarID: string) {
		return assignmentScholars.find((s) => s.id === scholarID)?.orcid ?? null;
	}

	/** An assignee's verified address, null when they have none to show. */
	function emailOf(scholarID: string) {
		return assigneeEmails.find((s) => s.id === scholarID)?.email ?? null;
	}

	/** The lookups the assignee/offer sorts need. Declared once so both call sites
	 * agree; the ordering rules themselves live in $lib/data/sortAssignees. */
	const assigneeContext = $derived({
		getBalance,
		nameOf
	});

	/** The offer whose decline form is open, the venue reason chosen for it (a reason's id, or
	 * OWN_REASON), and, under OWN_REASON, the reason being written. Local state rather than
	 * anything derived from load data, so a realtime refetch mid-sentence does not wipe what
	 * the approver has typed. */
	let decliningID = $state<string | null>(null);
	let declineChoice = $state('');
	let declineReason = $state('');
	const OWN_REASON = 'own';

	function openDecline(id: string) {
		decliningID = id;
		declineMessages = {};
		declineChoice = '';
		declineReason = '';
		return undefined;
	}

	/** A venue with no reasons has nothing to choose from, so the approver writes their own. */
	const writingOwnReason = $derived(
		(declineReasons ?? []).length === 0 || declineChoice === OWN_REASON
	);
	const chosenDeclineReason = $derived(
		(declineReasons ?? []).find((reason) => reason.id === declineChoice) ?? null
	);

	function validDeclineReason(text: string) {
		const length = text.trim().length;
		return length === 0 || length > 1000
			? (l: LocaleText) => l.page.submission.field.declineReason.invalid
			: undefined;
	}

	const declineReady = $derived(
		writingOwnReason
			? validDeclineReason(declineReason) === undefined
			: chosenDeclineReason !== null
	);

	function sortAssignees<T extends { scholar: string }>(items: T[]): T[] {
		return sortAssigneesBy(items, assigneeContext);
	}

	function sortOffers<T extends { scholar: string; preferenceid: string | null }>(items: T[]): T[] {
		return sortOffersBy(items, { ...assigneeContext, preferenceLevels });
	}

	type Request = {
		offer: boolean;
		approved: boolean;
		completed: boolean;
		compensation_requested_at: string | null;
	};

	/** A compensation request with no approved assignment behind it: someone did the
	 * work on a submission nobody could seat them on, and asks an approver to pay for it. */
	function isClaim(a: Request): boolean {
		return !a.approved && !a.completed && a.compensation_requested_at !== null;
	}

	/** Something an approver is being asked to answer: a pending offer or a claim. */
	function isRequest(a: Request): boolean {
		return (a.offer && !a.approved) || isClaim(a);
	}

	function preferenceLabelFor(preferenceid: string | null): string | undefined {
		if (preferenceid === null) return undefined;
		return preferenceLevels?.find((l) => l.id === preferenceid)?.label;
	}

	function papersCapFor(scholarID: string, roleID: string): number | null {
		return (
			volunteers?.find((v) => v.scholarid === scholarID && v.roleid === roleID)?.papers ?? null
		);
	}

	const loadIndex = $derived(new Loads(loads));

	function loadOf(scholarID: ScholarID, roleID: RoleID): Load {
		return loadIndex.of(scholarID, roleID, papersCapFor(scholarID, roleID));
	}

	/** Get the database connection */
	const db = getDB();
	const locale = getLocaleContext();

	/** Whether the current scholar is an editor */
	let isAdmin = $derived(venue !== null && scholar !== null && venue.admins.includes(scholar.id));

	let submissionType = $derived(
		(submission !== null && submissionTypes !== null
			? (submissionTypes.find((t) => t.id === submission.submission_type)?.id ??
				submissionTypes[0].id)
			: undefined) ?? NullUUID
	);

	/** Whether the current scholar is recused on this submission: they wrote it, or declared
	 * a conflict with it. A recused scholar takes no part in handling it, whatever else they
	 * are at the venue -- the same line the database draws (public.is_recused). */
	let isRecused = $derived(
		viewerConflicted ||
			(submission !== null && scholar !== null && submission.authors.includes(scholar.id))
	);

	/** Whether a recused viewer would otherwise have handled this submission, and so is owed
	 * an explanation of why its assignments and controls are missing: a venue admin, or a
	 * volunteer in the editor role or in a role that approves another. */
	let recusedFromHandling = $derived(
		isRecused &&
			(isAdmin ||
				(viewerVolunteering ?? []).some(
					(v) =>
						v.accepted === 'accepted' &&
						(roles ?? []).some(
							(r) => (r.id === v.roleid && r.priority === 0) || r.approver === v.roleid
						)
				))
	);

	/** Whether the current scholar has the highest rank role on this submission */
	let isEditor = $derived(
		!isRecused &&
			assignments?.some(
				(a) =>
					roles !== null &&
					a.scholar === scholar?.id &&
					// Only a seat that was approved, as the database requires: a pending offer or
					// claim in the editor role must not get editing controls that silently fail.
					a.approved &&
					roles.some((r) => r.id === a.role && r.priority === 0)
			)
	);

	/** Whether this submission is no longer in review */
	const done = $derived(submission?.status === 'done');

	/** Whether its authors took it out of review, which nothing undoes */
	const withdrawn = $derived(submission?.stage === 'withdrawn');

	/** Whether an editor rejected it without review, which nothing undoes either */
	const rejected = $derived(submission?.stage === 'rejected');

	/** Whether its authors were sent a decision, which ends its review */
	const decided = $derived(submission?.stage === 'decided');

	/** Whether a paper reviewed here is still under review, so that it can be withdrawn and its
	 * authors can change */
	const underReview = $derived(
		submission?.hosted === true && !withdrawn && !rejected && !decided && !done
	);
	/** Whether it has been through review and is waiting for a decision, or the review before one */
	const undecidedPaper = $derived(underReview && submission?.stage === 'checked');

	/** Whether it can be closed out. One reviewed here can't until its authors hear what was decided:
	 * public._undecided. */
	const closable = $derived(
		!done && (submission?.hosted !== true || withdrawn || rejected || decided)
	);

	/** Whether a paper reviewed here still needs its editor's check, or its authors have it back. */
	const unchecked = $derived(underReview && submission?.stage === 'submitted');
	const returned = $derived(underReview && submission?.stage === 'returned');

	/** Whether the viewer may refund and remove this submission: a venue admin or a holder of
	 * its top role, not an author, while nobody has been paid for work on it and an author
	 * was charged. public.refund_submissions decides. */
	let canRefund = $derived(
		submission !== null &&
			scholar !== null &&
			!submission.authors.includes(scholar.id) &&
			!withdrawn &&
			!rejected &&
			!decided &&
			(isAdmin ||
				(viewerVolunteering ?? []).some(
					(v) =>
						v.accepted === 'accepted' &&
						roles?.some((r) => r.id === v.roleid && r.priority === 0) === true
				)) &&
			submission.transactions.some((t) => t !== NullUUID) &&
			!(assignments ?? []).some((a) => a.completed)
	);

	/** The transactions corresponding to each of the authors */
	const authorTransactions = $derived(
		submission === null || transactions === null
			? null
			: submission.transactions.map((id) => transactions.find((t) => t.id === id))
	);

	/** Non-editor assignments that are approved but not yet compensated.
	 * These block marking the submission done, since every level of review
	 * must be evaluated and paid before completion. The editor's own
	 * priority-0 assignment is excluded: it is compensated as part of the
	 * mark-done action itself. */
	let completionBlockers = $derived(
		assignments !== null && roles !== null
			? assignments.filter((a) => {
					const role = roles.find((r) => r.id === a.role);
					return role !== undefined && role.priority > 0 && a.approved && !a.completed;
				})
			: []
	);

	/** Non-editor work already paid, typically because its volunteer requested compensation.
	 * The close-out lists it so the editor sees everyone on the submission, not only those
	 * the close will pay; otherwise paid reviewers look as if they had been left out. */
	let alreadyPaid = $derived(
		assignments !== null && roles !== null
			? assignments.filter((a) => {
					const role = roles.find((r) => r.id === a.role);
					return role !== undefined && role.priority > 0 && a.approved && a.completed;
				})
			: []
	);

	/** What closing this submission out pays each role, or 0 where none is configured. */
	function amountFor(role: RoleID): number {
		return compensation.find((c) => c.role === role)?.amount ?? 0;
	}

	/** Whether the role's holders on one submission share its pay. */
	function sharesPay(role: RoleID): boolean {
		return roles?.find((r) => r.id === role)?.shares_compensation === true;
	}

	/** What this assignment pays: its role's amount, or its share of it when the role's
	 * holders share it. Mirrors public._assignment_pay, which decides. */
	function payFor(assignment: AssignmentRow): number {
		return shareOf(
			amountFor(assignment.role),
			sharesPay(assignment.role),
			assignments ?? [],
			assignment.id
		);
	}

	/** How many share this assignment's pay, when its role shares it and more than one does. */
	function sharedBy(assignment: AssignmentRow): number {
		if (!sharesPay(assignment.role)) return 1;
		return sharers(assignments ?? [], assignment.role, assignment.id).length;
	}

	/** What paying this scholar for missed work in a role would pay: their existing unpaid seat's
	 * share if they hold one (pay_missed_work pays it), or a newcomer's share, which a coin toss
	 * on a not-yet-drawn id may raise by one. */
	function payForNew(role: RoleID, scholar: ScholarID | undefined) {
		return newShare(amountFor(role), sharesPay(role), assignments ?? [], role, scholar);
	}

	/** Whether seating someone new in this role would split a pay already paid in full: its
	 * holders share pay, and one of them has been paid. Pay is sized when it is paid. */
	function wouldSplitPaid(role: RoleID): boolean {
		return (
			sharesPay(role) &&
			(assignments ?? []).some((a) => a.role === role && a.approved && a.completed)
		);
	}

	/** The editor's choice for each outstanding assignment when closing out. Local state, not
	 * derived from the page data, because every write and realtime tick refetches that data
	 * and would reset the choices mid-decision. Strings, because that is what a radio group
	 * binds; closeOutChoice reads them.
	 *
	 * No default. Paying by default let a hurried close pay a reviewer whose review was not
	 * done, which nothing but the reviewer's goodwill could undo; asking about each person
	 * costs a click apiece. */
	let closeOutChoices: Record<AssignmentID, string> = $state({});

	/** Whether someone was asked to write a review here and hasn't submitted one, so there is no work
	 * to pay for. Known only for those the viewer may read reviews of. */
	const owesReview = (assignment: AssignmentRow) =>
		writesReview(assignment.role) && reviewBy(assignment) === undefined;

	function closeOutChoice(id: AssignmentID): 'pay' | 'remove' | undefined {
		// A review that went to the authors with a decision is accepted by paying for it.
		if (decided && completionBlockers.some((a) => a.id === id && unanswered(a))) return 'pay';
		if (completionBlockers.some((a) => a.id === id && owesReview(a))) return 'remove';
		const choice = closeOutChoices[id];
		return choice === 'pay' || choice === 'remove' ? choice : undefined;
	}

	/** Someone's submitted review, as far as the viewer may know. */
	const reviewBy = (assignment: AssignmentRow) =>
		reviews.find((r) => r.assignment === assignment.id);
	/** Whether someone's review is with its editors, rather than still to be written or improved. */
	const hasReviewed = (assignment: AssignmentRow) => {
		const review = reviewBy(assignment);
		return review !== undefined && review.outcome !== 'returned';
	};
	/** Whether a review of someone's is still to be accepted or withheld, which comes before paying
	 * them, taking them off the paper, or closing it. */
	const unanswered = (assignment: AssignmentRow) => {
		const review = reviewBy(assignment);
		return review !== undefined && !assignment.completed && awaitsAnswer(review);
	};

	/** Outstanding assignments the editor has not yet said were done or not. */
	let undecided = $derived(
		completionBlockers.filter((a) => closeOutChoice(a.id) === undefined && !unanswered(a))
	);
	/** Those whose reviews have to be answered before the paper can be closed. */
	let toAnswer = $derived(decided ? [] : completionBlockers.filter(unanswered));

	/** What the editors are paid on closing: every approved, uncompleted top-role assignment. */
	let editorPayout = $derived(
		(assignments ?? [])
			.filter(
				(a) => a.approved && !a.completed && roles?.some((r) => r.id === a.role && r.priority === 0)
			)
			.reduce((sum, a) => sum + payFor(a), 0)
	);

	let closeOutTotal = $derived(
		editorPayout +
			completionBlockers
				.filter((a) => closeOutChoice(a.id) === 'pay')
				.reduce((sum, a) => sum + payFor(a), 0)
	);

	/** Arrived by the decision-letter link, which asks for the close-out. */
	const closeRequested = page.url.searchParams.has('close');
	let closeOutView: HTMLElement | undefined = $state(undefined);
	$effect(() => {
		if (closeRequested && closeOutView) closeOutView.scrollIntoView({ block: 'center' });
	});

	/** Whether the current scholar is an author of the submission */
	let isAuthor = $derived(
		submission !== null && scholar !== null && submission.authors.includes(scholar.id)
	);

	/** The viewer's own place in the authors of a paper reviewed here. */
	let ownEntry = $derived(
		scholar === null ? undefined : people.find((person) => person.scholar === scholar.id)
	);

	/** What its editors have to settle about its authors: people who say they aren't, and
	 * authors who are assigned to it. */
	let handlesAuthors = $derived(isEditor === true || (isAdmin && !isRecused));
	let disowned = $derived(people.filter((person) => person.disowned));
	/** The authors who were charged, whom no change can remove. */
	let charged = $derived(
		submission === null ? [] : submission.authors.filter((_, i) => submission.payments[i] > 0)
	);
	let assignedAuthorNames = $derived(
		submission === null
			? ''
			: submission.authors
					.filter((author) => (assignments ?? []).some((a) => a.approved && a.scholar === author))
					.map(authorName)
					.join(', ')
	);

	/** What became of the link emailed to someone without an account. */
	function invitation(person: SubmissionPerson): string {
		const cell = locale().page.submission.cell;
		if (person.disowned) return cell.disowned;
		if (person.invited_at === null) return cell.notInvited;
		if (person.delivery === 'failed') return cell.inviteFailed;
		return (person.invitation_expired ? cell.inviteExpired : cell.invited).replace(
			'{date}',
			new Date(person.invited_at).toLocaleDateString()
		);
	}

	function authorName(id: ScholarID | null): string {
		return authors?.find((a) => a.id === id)?.name ?? locale().page.authorship.someone;
	}

	/** Who may correct the submission's details -- its manuscript IDs, title, expertise and
	 * note: its authors while it is under review, and its seated editor always. The same line
	 * the database draws (enforce_submission_author_edits). The authors of a returned paper have
	 * CorrectionForm instead. */
	let canCorrect = $derived(
		isEditor === true || (isAuthor && !done && !returned && !(submission?.hosted && !underReview))
	);
	/** An author correcting a returned paper has everything written about it in CorrectionForm, so
	 * the page doesn't repeat it below. */
	let correcting = $derived(isAuthor && returned && check !== null);

	/** Assignment if the authenticated scholar to this submission */
	let scholarAssignments = $derived(
		scholar !== null && assignments !== null
			? assignments.filter((a) => a.scholar === scholar.id && a.approved)
			: undefined
	);

	/** Whether the current scholar holds an approved assignment on this
	 * submission. This asks whether the list has anything in it — it used to ask
	 * only whether the list EXISTED, which is true for any signed-in scholar once
	 * the page's data has loaded, so every check built on it was vacuous. */
	let isAssigned = $derived(scholarAssignments !== undefined && scholarAssignments.length > 0);

	/** Whether the current scholar still has work to finish on this submission. */
	let awaitingWork = $derived(!done && (scholarAssignments ?? []).some((a) => !a.completed));

	/** Whether the current scholar may see this submission at all, mirroring the
	 * submissions SELECT policy. RLS is the enforcing layer — a row the viewer
	 * may not see never arrives — and this is the second layer, so an unexpected
	 * row produces the confidentiality notice rather than a half-rendered page. */
	let canView = $derived(
		submission !== null &&
			venue !== null &&
			canViewSubmission(submission, {
				uid: scholar?.id ?? null,
				venueAdmins: venue.admins,
				roles,
				viewerVolunteering,
				assignments,
				// Mirrors the isApprover() SQL helper: an accepted volunteer on the
				// approver OF this role, venue-wide rather than submission-scoped.
				approvesRole: (roleID) => {
					const approver = roles?.find((r) => r.id === roleID)?.approver ?? null;
					return (
						approver !== null &&
						(viewerVolunteering ?? []).some(
							(v) => v.accepted === 'accepted' && v.roleid === approver
						)
					);
				}
			})
	);

	/** The venue's editor role, if it has one. Claiming is only ever about this role —
	 * priority 0 is what the database checks when deciding who edits a submission. */
	let editorRole = $derived((roles ?? []).find((r) => r.priority === 0));

	/** On a paper reviewed here, everyone below the top role is invited, or offers, rather than
	 * being assigned. public.reviewers_agree decides. */
	const invites = (role: RoleRow | undefined) =>
		submission?.hosted === true && !done && role !== undefined && role.priority > 0;

	/** Whether the viewer's offer to review was accepted, and they still have to say that they have
	 * no conflict before its files open to them. */
	const unconfirmed = (assignment: AssignmentRow) =>
		assignment.approved &&
		!assignment.completed &&
		assignment.confirmed_at === null &&
		invites(roles?.find((r) => r.id === assignment.role));
	let toConfirm = $derived(
		underReview && !isRecused && (scholarAssignments ?? []).some(unconfirmed)
	);

	/** Reviews the viewer has yet to submit: for each role they hold here that has a form, once they
	 * have said they have no conflict. _may_review() decides. */
	let owed = $derived(
		submission === null || !underReview || isRecused || submission.stage !== 'checked'
			? []
			: (scholarAssignments ?? []).flatMap((assignment) => {
					const role = roles?.find((r) => r.id === assignment.role);
					if (role === undefined || role.priority === 0 || assignment.confirmed_at === null)
						return [];
					const review = myReviews.find((r) => r.assignment === assignment.id);
					if (review ? review.submitted_at !== null : !writesReview(role.id)) return [];
					return [{ assignment, role, started: review !== undefined }];
				})
	);
	/** Those they started and can no longer submit. */
	let unsent = $derived(myReviews.filter((r) => r.submitted_at === null && !r.open));

	/** Whether people in a role are asked to write a review of this paper. */
	const writesReview = (role: RoleID) =>
		submission !== null &&
		formFor(
			reviewQuestions.filter((q) => q.roleid === role),
			submission.submission_type
		).length > 0;

	/** The viewer's own that they were asked to improve. */
	let improving = $derived(myReviews.filter((r) => r.outcome === 'returned' && r.open));

	/** Roles for which the current scholar can approve assignments on this
	 * submission, computed via the shared canApproveAssignment helper. */
	let rolesScholarCanApprove = $derived(
		submission !== null && roles !== null
			? roles.filter((r) =>
					canApproveAssignment(
						submission.id,
						r,
						roles,
						scholar?.id ?? null,
						isAdmin,
						assignments,
						isRecused
					)
				)
			: []
	);

	/** Whether the scholar may answer offers here — approve or decline them in some takes_offers
	 * role — which is also who may open and close the submission's volunteering. */
	let canAnswerOffers = $derived(rolesScholarCanApprove.some((r) => r.takes_offers));

	let scholarAssignmentRoles = $derived(
		scholarAssignments !== undefined && roles !== null
			? scholarAssignments
					.map((a) => roles.find((r) => r.id === a.role))
					.filter((r): r is RoleRow => r !== undefined)
			: []
	);

	/** State for the assignment form */
	let newAssignmentRole = $state<RoleID | undefined>(undefined);
	let newAssignmentScholar = $state<string>('');
	/** What to call someone invited by address, who has no account to say. */
	let newAssignmentName = $state('');
	let newRole = $derived(roles?.find((role) => role.id === newAssignmentRole));
	/** When their work would be due: what the role usually has, unless another day is chosen. */
	/** Apart from the role, which every reload replaces, so that one doesn't reset the day chosen. */
	let dueDays = $derived(newRole?.due_days ?? 28);
	let newAssignmentDue = $derived(dayIn(dueDays));
	/** Owned here rather than left inside the field, because the Add button is enabled by
	 * whether the text resolved to somebody and the duplicate check needs their id. That
	 * resolution now happens on blur, so the form can say "no scholar with that email or
	 * ORCID" while it is still the field's fault, instead of accepting the text and
	 * reporting it only after the button is pressed. */
	const newAssignmentSearch = new ScholarSearch(getDB());

	/** The address typed, when it has no account and the role is by invitation, so they can be
	 * emailed a link instead. */
	const inviteAddress = $derived(
		!done &&
			invites(newRole) &&
			newAssignmentSearch.notFound &&
			validEmail(newAssignmentScholar.trim())
			? newAssignmentScholar.trim()
			: undefined
	);
	/** What the emails about this paper take, and how the venue appears in them. */
	const paperNames = $derived<PaperNames>({
		paper: submission?.title ?? '',
		venue: venue?.title ?? '',
		origin: page.url.origin
	});
	const mail = $derived<PaperMail | null>(
		wording === null ? null : { ...wording, paymentFree: venue?.payment_free === true }
	);
	const work = $derived<PaperWork>({
		id: submission?.id ?? '',
		title: submission?.title ?? '',
		label: submission === null ? '' : submissionLabel(submission.externalid, submission.title),
		venue: venue?.title ?? '',
		path: venuePath,
		by: { name: scholar?.name ?? '', email: scholar?.email ?? '' }
	});
	const roleName = (role: RoleID) => roles?.find((r) => r.id === role)?.name ?? '';
	const paymentOf = (assignment: AssignmentRow): Payment => ({
		scholar: assignment.scholar,
		role: roleName(assignment.role),
		amount: payFor(assignment)
	});
	/** What finishing this paper sends, given the choices about any work not yet paid. */
	const finishing = $derived(
		closingNotices(
			work,
			[
				...completionBlockers.filter((a) => closeOutChoice(a.id) === 'pay').map(paymentOf),
				// Its editors are only told when they are paid something.
				...(editorPayout > 0
					? (assignments ?? [])
							.filter(
								(a) =>
									a.approved &&
									!a.completed &&
									roles?.some((r) => r.id === a.role && r.priority === 0)
							)
							.map(paymentOf)
					: [])
			],
			completionBlockers
				.filter((a) => closeOutChoice(a.id) === 'remove' && a.scholar !== scholar?.id)
				.map((a) => ({ scholar: a.scholar, role: roleName(a.role) })),
			submission?.authors ?? []
		)
	);
	/** What refunding this paper sends, to each author with a charge that isn't declined. */
	const refunding = $derived(
		submission === null
			? []
			: refundedNotice(
					work,
					submission.externalid,
					submission.authors.flatMap((scholar, index) =>
						submission.transactions[index] !== NullUUID &&
						authorTransactions?.[index]?.status !== 'declined'
							? [{ scholar, amount: submission.payments[index] }]
							: []
					)
				)
	);
	/** Whether finishing or refunding the paper is being confirmed, with the emails it sends. */
	let confirming = $state<'finish' | 'refund'>();
	/** The email declining an offer or request, if it was changed */
	let declineMessages = $state<EmailMessages>({});
	const emailVenue = $derived({
		title: venue?.short_title || venue?.title || '',
		url: `${page.url.origin}/venue/${venuePath}`
	});

	/** The invitation about to be sent, if it was changed: for whoever is chosen, and nobody else. */
	let inviteMessages = $state<EmailMessages>({});
	const invitee = $derived(newAssignmentSearch.id ?? inviteAddress);
	$effect(() => {
		void invitee;
		void newAssignmentRole;
		inviteMessages = {};
	});

	const changedHere = () => (mail === null ? {} : changedMessages(mail, inviteMessages));

	/** The row whose email is being shown before it is sent, and what sends it. */
	let sending = $state<{
		id: string;
		what:
			| 'cancel'
			| 'again'
			| 'reminder'
			| 'remove'
			| 'accept'
			| 'due'
			| 'decline'
			| 'ask'
			| 'due_soon'
			| 'overdue'
			| 'assign'
			| 'unassign'
			| 'pay';
	}>();
	/** The day being chosen while changing when someone's work is due. */
	let changedDue = $state('');
	const send = (id: string, what: NonNullable<typeof sending>['what']) => {
		sending = { id, what };
	};
	/** Assigning someone who has agreed, here or in the venue's own reviewing system */
	const assignStrings = (overCap: boolean) => (l: LocaleText) =>
		submission?.hosted
			? overCap
				? l.page.submission.button.assignHereOverCap
				: l.page.submission.button.assignHere
			: overCap
				? l.page.submission.button.approveAnywayAgreed
				: l.page.submission.button.approve;
	const doneSending = () => {
		sending = undefined;
	};

	const validInviteeName = (name: string) => name.trim() !== '' && name.trim().length <= 200;

	/** The mirrored record for whoever the field has just resolved to.
	 *
	 * This is the one surface where the cache is genuinely likely to be COLD: an editor can
	 * type the iD of somebody nobody on this platform has ever looked at. So unlike the
	 * table, which renders what it has and moves on, this asks and then looks again once.
	 *
	 * It deliberately does NOT gate the Add button. Assigning has to work when ORCID is
	 * unreachable, when the record is private, and when it simply has not been read yet. */
	let newAssignmentProfile = $state<PublicORCIDProfile | null>(null);

	/** What each volunteer said they could evaluate in this submission when they offered, by
	 * assignment. Readable only by the volunteer and whoever may answer the offer, so for
	 * anyone else this stays empty rather than failing. */
	let offerAnswers = $state<Map<string, string>>(new Map());
	const offerIDs = $derived((assignments ?? []).filter((a) => a.offer).map((a) => a.id));
	$effect(() => {
		const ids = offerIDs;
		let live = true;
		db()
			.getOfferExpertise(ids)
			.then(({ data }) => {
				if (live && data) offerAnswers = data;
			});
		return () => {
			live = false;
		};
	});

	$effect(() => {
		const id = newAssignmentSearch.id;
		newAssignmentProfile = null;
		if (id === undefined) return;

		// Cancelled on teardown and whenever the field resolves to somebody else, so a slow
		// answer cannot land in a form that has moved on -- the same discipline
		// ScholarSearch keeps with its own sequence counter.
		let live = true;
		let timer: ReturnType<typeof setTimeout> | undefined;

		const read = async () => {
			const { data } = await db().getORCIDProfile(id);
			if (!live) return;
			if (data) newAssignmentProfile = data;
			return data;
		};

		void read().then((found) => {
			if (!live || (found && found.fetch_status !== 'pending')) return;
			// Nothing cached, or a claim still in flight. Ask, then look once more rather
			// than polling: if it is still not there, the ORCID link alone is the honest
			// answer and the editor has lost nothing.
			db().requestORCIDRefresh([id]);
			timer = setTimeout(() => void read(), 2500);
		});

		return () => {
			live = false;
			clearTimeout(timer);
		};
	});
	/** How busy whoever the field resolved to already is, in the role chosen: the same
	 * indicator as the table's, before the editor assigns them rather than after. It was
	 * the missing half — an editor typing an address had no way to see a cap until the
	 * row appeared. 'not-volunteer' when they have not volunteered for the role, and so
	 * have set no cap for it; undefined until both are chosen, or for oneself. */
	let newAssignmentLoad = $state<Load | 'not-volunteer' | undefined>(undefined);

	$effect(() => {
		const id = newAssignmentSearch.id;
		const roleID = newAssignmentRole;
		newAssignmentLoad = undefined;
		if (id === undefined || roleID === undefined || id === scholar?.id || venue === null) return;

		// As with the profile above: a slow answer must not land on a form that has moved on.
		let live = true;
		void Promise.all([
			db().getAssignmentLoads(venue.id, [id]),
			db().getScholarAcceptedVolunteering(id, [roleID])
		]).then(([counts, volunteering]) => {
			if (!live || counts.data === null || volunteering.data === null) return;
			const volunteer = volunteering.data[0];
			newAssignmentLoad =
				volunteer === undefined
					? 'not-volunteer'
					: new Loads(counts.data).of(id, roleID, volunteer.papers);
		});
		return () => {
			live = false;
		};
	});

	let newAssignmentSubmitting = $state(false);
	let newAssignmentError: ((l: LocaleText) => string) | undefined = $state(undefined);

	/** Surface feedback for the mark-done action that isn't already
	 * delivered by the notification facility (e.g., insufficient tokens). */
	let completionFeedback: ((l: LocaleText) => string) | undefined = $state(undefined);

	/** Say so when marking done or closing out was refused for want of tokens. */
	function noteCompletion(outcome: unknown) {
		completionFeedback =
			typeof outcome === 'object' &&
			outcome !== null &&
			'status' in outcome &&
			outcome.status === 'insufficient'
				? (l) => l.page.submission.feedback.completionInsufficient
				: undefined;
	}

	function getVolunteer(role: RoleID, scholar: ScholarID) {
		return volunteers?.find((v) => v.roleid === role && v.scholarid === scholar);
	}

	// A map, built once, rather than a linear scan per lookup. getBalance is the
	// body of the sortAssignees/sortOffers comparators, so a `.find()` here made
	// ordering a candidate list O(n^2 log n) — and on a venue whose roster is the
	// whole community, that list is the whole community. Its neighbours
	// Loads indexes its counts the same way; this one was the exception.
	let balanceByScholar = $derived(
		new Map((balances ?? []).map((balance) => [balance.scholar, balance.count]))
	);

	/** Whether this viewer may see other scholars' balances on this page.
	 *
	 * Balances are private (#109). The audience is the people who run and staff the
	 * reviewing — those who can approve an assignment here — and the database agrees:
	 * scholar_balances returns an outsider nothing but their own row. This exists so
	 * the page does not render a column of confident zeroes for everyone else; it
	 * matches the server rather than replacing it.
	 *
	 * canViewSubmission admits authors and fellow volunteers to this page, and they are
	 * deliberately NOT in the audience: seeing who reviews your manuscript is not the
	 * same as seeing what they are paid. */
	let canSeeBalances = $derived(rolesScholarCanApprove.length > 0);

	function getBalance(scholar: ScholarID) {
		// Withheld, not merely hidden. Removing the column alone would leave the ROW
		// ORDER as a balance oracle, because sortAssignees/sortOffers sort ascending by
		// this value. Returning a constant makes the comparator fall through to
		// family name — which is exactly what that injection point is for.
		if (!canSeeBalances) return 0;
		return balanceByScholar.get(scholar) ?? 0;
	}
</script>

<!-- Under a row, the email its button is about to send. -->
{#snippet sendRow(
	notices: Notice[],
	strings: (l: LocaleText) => ButtonText | ConfirmButtonText,
	action: (messages: EmailMessages) => Promise<unknown>,
	testid: string
)}
	<tr>
		<td colspan={canSeeBalances ? 6 : 5}>
			<SendEmail
				{notices}
				{mail}
				venue={emailVenue}
				{strings}
				{action}
				close={doneSending}
				{testid}
			/>
		</td>
	</tr>
{/snippet}

{#snippet assignRow(
	assignment: AssignmentRow,
	role: RoleRow,
	strings: (l: LocaleText) => ButtonText | ConfirmButtonText,
	testid: string
)}
	{@render sendRow(
		[assignedNotice(work, role.name, assignment.scholar)],
		strings,
		(messages) =>
			handle(db().approveAssignment(assignment, true, role, scholar?.id ?? '', messages)),
		testid
	)}
{/snippet}

{#snippet payRow(
	assignment: AssignmentRow,
	strings: (l: LocaleText) => ButtonText | ConfirmButtonText,
	testid: string
)}
	{@render sendRow(
		paidNotice(work, [paymentOf(assignment)]),
		strings,
		(messages) => handle(db().completeAssignment(assignment.id, scholar?.id ?? '', messages)),
		testid
	)}
{/snippet}

<!-- Under any row whose buttons include Assign: the same reminder as above the table, in
     brief, where the approver's eye is when they click. -->
{#snippet assignNote()}
	{#if !submission?.hosted}
		<p class="assign-note" data-testid="assign-note">
			<Text path={(l) => l.page.submission.cell.compensationOnly} />
		</p>
	{/if}
{/snippet}

<!--
	An assignee or volunteer, with the address and ORCID iD approvers need to ask them about a
	offer or invite them in a venue's own reviewing system. Anyone else sees only the name:
	`undefined` keeps ScholarPreview from rendering either. The address waits on acceptance
	for a row that is not an offer, as it always has; the iD is public on the profile anyway.
	The ORCID affiliation and works line shows to anyone who sees the row, as it always has.
-->
{#snippet assignee(scholarID: string, contact: boolean, withEmail = true)}
	<ScholarPreview
		scholar={cardOf(scholarID)}
		email={contact && withEmail ? emailOf(scholarID) : undefined}
		orcid={contact ? orcidOf(scholarID) : undefined}
		profile={profileOf(scholarID)}
		testid="assignee"
	/>
{/snippet}

<!--
	The venue's own expertise statement first, then ORCID's keywords, marked as ORCID's.
	The order is the point: `volunteers.expertise` is what this scholar wrote FOR THIS
	VENUE about reviewing, and it is the claim a reviewing table should lead with. The
	ORCID keywords describe a research career, written for a different audience and
	possibly years ago, so they follow and say whose they are — see ORCIDKeywords for
	why the mark is on the chips rather than on a rule above them.
-->
<!-- What the volunteer said, on offering, they could evaluate in THIS submission: the closest
     thing to a reason to choose them, so it sits first in the expertise cell. -->
{#snippet offerAnswer(assignmentID: string)}
	{@const answer = offerAnswers.get(assignmentID)}
	<div class="offer-answer" data-testid="offer-answer">
		{#if answer !== undefined}
			<Text path={(l) => l.view.expertisePrompts.offer.answer} inputs={{ expertise: answer }} />
		{:else}
			<em>{locale().view.expertisePrompts.offer.none}</em>
		{/if}
	</div>
{/snippet}

{#snippet expertiseCell(scholarID: string, expertise: string | undefined)}
	{@const topics = profileOf(scholarID)?.keywords ?? []}
	<!-- Each side labelled by whose claim it is: the platform's own mark on what the
	     volunteer told THIS venue, ORCID's on what their public record says. Either can
	     therefore stand alone without being read as the other, which is what lets a missing
	     side simply not render rather than needing a placeholder to explain itself.
	     EmptyLabel survives for the cell with neither, where it is the honest answer. -->
	{#if expertise}<VenueExpertise>{expertise}</VenueExpertise>{/if}
	<ORCIDKeywords keywords={topics} />
	{#if !expertise && topics.length === 0}{EmptyLabel}{/if}
{/snippet}

<!-- Only for those choosing whom to assign: the counts come from an RPC that answers no one
     else, so for anyone else they would read as a confident zero. -->
<!-- What an assignment pays, and with how many it shares that, when its role's holders share. -->
{#snippet pay(assignment: AssignmentRow)}
	{@const by = sharedBy(assignment)}
	<Tokens amount={payFor(assignment)} />{#if by > 1}{' '}<em
			data-testid="shared-by"
			title={locale().view.roles.feedback.sharedPay}
		>
			{locale().page.submission.feedback.sharedBy.replace('{count}', by.toString())}
		</em>{/if}
{/snippet}

{#snippet loadIndicator(scholarID: string, roleID: string, invitedHere = false)}
	{@const load = loadOf(scholarID, roleID)}
	<!-- An invitation's own row counts only their others. -->
	{#if canSeeBalances}<LoadIndicator
			load={{ ...load, invited: load.invited - (invitedHere ? 1 : 0) }}
		/>{/if}
{/snippet}

<!-- Signed out, nothing here loads: submissions are readable only by the people they involve.
     Say so rather than "does not exist", since this is usually someone following an email. -->
{#if scholar === null}
	<Page title={(l) => l.page.submission.title}>
		<Feedback text={(l) => l.page.submission.feedback.logIn}></Feedback>
	</Page>
{:else if submission === null || venue === null || roles === null || scholar === null || assignments === null || authors === null || volunteers === null || submissionTypes === null}
	<Page title={(l) => l.page.submission.title}>
		<Feedback error text={(l) => l.page.submission.feedback.notLoaded}></Feedback>
	</Page>
{:else if !canView}
	<Page title={(l) => l.page.submission.title}>
		<Feedback error text={(l) => l.page.submission.feedback.confidential}></Feedback>
	</Page>
{:else}
	<Page
		title={submission.title}
		edit={// Authors while it is under review, and its editor.
		canCorrect
			? {
					placeholder: (l) => l.page.venue.field.name.placeholder,
					valid: (text) =>
						text.trim().length === 0 ? (l) => l.page.venue.field.name.invalid : undefined,
					update: (text) => db().updateSubmissionTitle(submission.id, text)
				}
			: undefined}
	>
		{#snippet subtitle()}
			{#if isEditor}
				<Options
					strings={(l) => l.page.submission.options.submissionType}
					bind:value={submissionType}
					options={submissionTypes.map((type) => ({ value: type.id, label: type.name }))}
					onChange={(typeID) =>
						typeID !== undefined ? db().updateSubmissionType(submission.id, typeID) : undefined}
				></Options>
			{:else if submissionType}{submissionTypes.find((t) => t.id === submissionType)
					?.name}{:else}<Text path={(l) => l.page.submission.subtitle} />{/if}
		{/snippet}
		{#snippet details()}
			{#if previous}
				<Link to="/venue/{venuePath}/submission/{previous.id}">{previous.externalid}</Link>→
			{/if}
			{submission.externalid}
			{#if withdrawn}
				<Status
					neutral
					label={(l) => l.page.submission.status.withdrawn}
					testid="submission-withdrawn-status"
				/>
			{/if}
			{#if rejected}
				<Status
					neutral
					label={(l) => l.page.submission.status.rejected}
					testid="submission-rejected-status"
				/>
			{/if}
			{#if decided}
				<Status
					neutral
					label={(l) => l.page.submission.status.decided}
					testid="submission-decided-status"
				/>
			{/if}
			{#if done}
				<!-- Neutral: done is where a submission is meant to end up, not a problem. -->
				<Status neutral label={(l) => l.page.submission.status.done} />
			{:else if decided && !isAdmin && !isEditor}
				<!-- Closing it out is nothing to do with anyone else. -->
			{:else}
				<Status
					label={(l) =>
						l.page.submission.status[withdrawn || rejected || decided ? 'toClose' : 'reviewing']}
				/>
				{#if unchecked || returned}
					<Status
						neutral
						label={(l) => l.page.submission.status[returned ? 'returned' : 'unchecked']}
						testid="submission-stage-status"
					/>
				{/if}
				{#if submission.offers_closed && !withdrawn && !rejected && !decided}
					<Status
						neutral
						label={(l) => l.page.submission.status.offersClosed}
						testid="submission-offers-closed-status"
					/>
				{/if}
			{/if}
		{/snippet}

		<!-- The editor's tools for this submission. Only editors (priority-0) see the
		     mark-done flow: the button compensates every editor on this submission and flips
		     the status to done in one atomic action, and reopening is forbidden. It stays
		     inactive until every non-editor assignment is compensated; the alert below says
		     what is left. Anyone who may answer offers here may open or close it to volunteers.
		     Unchecking closes it while the submission stays under review, e.g. when every
		     seat has a reviewer but some haven't registered yet. Volunteers then no longer see
		     the submission at all. -->
		{#snippet actions()}
			{#if canAnswerOffers && !done && !withdrawn && !rejected && !decided}
				<!-- An inactive venue may close it to volunteers but not reopen it (#42). -->
				<Checkbox
					on={!submission.offers_closed}
					active={!submission.offers_closed ||
						(venue?.inactive === null && !awaitingPayment && !unchecked && !returned)}
					change={(on) => db().updateSubmissionOffersClosed(submission.id, !on)}
					label={(l) => l.page.submission.checkbox.openToVolunteers}
					testid="submission-open-to-volunteers"
				/>
			{/if}
			<!-- With work still uncompensated, closing happens in the alert below instead, where
			     the editor says what to do about each assignment. -->
			{#if isEditor && closable && completionBlockers.length === 0}
				<Button
					strings={opens((l) => l.page.submission.button.markDone)}
					testid="mark-submission-done"
					active={confirming !== 'finish'}
					action={() => {
						confirming = 'finish';
					}}
				/>
			{/if}
			<!-- For a submission that should not be here but was paid for: authors get their
			     payments back and it is deleted, as the submissions list's bulk action does. -->
			{#if canRefund}
				<Button
					testid="refund-submission"
					strings={opens((l) => l.page.submission.button.refund)}
					active={confirming !== 'refund'}
					action={() => {
						confirming = 'refund';
					}}
				/>
			{/if}
			<!-- An author's way out. What happens to the tokens depends on whether anyone had been
			     assigned, which an author may not know, so the warning gives both cases. -->
			{#if isAuthor && underReview}
				<Button
					testid="withdraw-submission"
					strings={(l) => l.page.submission.button.withdraw}
					action={async () => {
						const { data: tokens, error } = await db().withdrawSubmission(submission.id);
						if (error) return addError(error);
						if (tokens) addFeedback(locale().page.submission.feedback.withdrew[tokens], 'success');
						await invalidateAll();
					}}
				/>
			{/if}
			<!-- The seated editor's way out of a submission they turn out to be conflicted with.
			     Declaring the conflict steps them down, and the database hands the submission to
			     whoever public._choose_editor names. -->
			{#if isEditor && !done && scholar && editorRole}
				<Button
					testid="step-down-editor"
					strings={(l) => ({
						tip: l.page.submission.button.stepDown.tip.replaceAll('{role}', editorRole.name),
						label: l.page.submission.button.stepDown.label,
						warn: l.page.submission.button.stepDown.warn.replaceAll('{role}', editorRole.name)
					})}
					action={() =>
						handle(
							db().declareConflict(scholar.id, submission.id, ''),
							locale().page.submission.feedback.steppedDown
						)}
				/>
			{/if}
			{#if confirming === 'finish' && isEditor && closable && completionBlockers.length === 0}
				<SendEmail
					notices={finishing}
					{mail}
					venue={emailVenue}
					strings={(l) => l.page.submission.button.markDone}
					action={async (messages) => {
						const outcome = await handle(db().markSubmissionDone(submission.id, messages));
						noteCompletion(outcome);
						return outcome;
					}}
					close={() => (confirming = undefined)}
					testid="mark-submission-done"
				/>
			{:else if confirming === 'refund' && canRefund}
				<SendEmail
					notices={refunding}
					{mail}
					venue={emailVenue}
					strings={(l) => l.page.submission.button.refund}
					action={async (messages) => {
						// Not through handle(): it reloads the page's data after a write, and this
						// submission no longer exists, so the page flashed "not found" before leaving.
						const { data: rows, error } = await db().refundSubmissions(
							venue.id,
							[submission.id],
							messages
						);
						if (error) {
							addError(error);
							return false;
						}
						const row = rows?.[0];
						if (row?.verdict === 'refunded') {
							addFeedback(locale().page.submission.feedback.refunded, 'success');
							await goto(`/venue/${venuePath}/submissions`);
						} else if (row !== undefined)
							addFeedback(locale().page.submissions.bulk.verdict[row.verdict], 'error');
					}}
					close={() => (confirming = undefined)}
					testid="refund-submission"
				/>
			{/if}
		{/snippet}

		{#snippet alerts()}
			<!-- Assignees arrive from an email expecting the manuscript, which is never here. Until
			     their work is finished, say where it is. -->
			{#if awaitingWork && !isRecused && venue !== null && !submission.hosted}
				<Alert
					tone="info"
					text={(l) =>
						venue.payment_free
							? venue.review_system_url
								? l.page.submission.feedback.manuscriptElsewhereUnpaidLinked
								: l.page.submission.feedback.manuscriptElsewhereUnpaid
							: venue.review_system_url
								? l.page.submission.feedback.manuscriptElsewhereLinked
								: l.page.submission.feedback.manuscriptElsewhere}
					inputs={{ venue: venueBarName(venue), system: venue.review_system_url ?? '' }}
					testid="manuscript-elsewhere"
				/>
			{/if}

			<!-- A paper reviewed here waits for its authors to pay, so say why nobody can be assigned. -->
			{#if toConfirm}
				<ConfirmAssignment submission={submission.id} policies={venue.reviewing_policies} />
			{/if}
			{#each owed as { assignment, role, started } (assignment.id)}
				<WriteReview
					assignment={assignment.id}
					role={role.name}
					due={assignment.due_at}
					{started}
					paper={paperPath}
				/>
			{/each}
			{#each improving as review (review.id)}
				{@const due = assignments?.find((a) => a.id === review.assignment)?.due_at}
				<Alert
					tone="attention"
					text={(l) => l.page.submission.reviews[due ? 'improveDue' : 'improve']}
					inputs={{ role: review.role_name, date: due ? showDay(due) : '' }}
					testid="review-to-improve"
				>
					{#snippet action()}
						<Button
							strings={(l) => l.page.submission.reviews.button.revise}
							testid="improve-review"
							action={() => goto(`${paperPath}/review/${review.id}`)}
						/>
					{/snippet}
				</Alert>
			{/each}
			{#each unsent as review (review.id)}
				<Alert
					tone="info"
					text={(l) => l.page.submission.reviews.unsent}
					inputs={{ role: review.role_name }}
					testid="review-unsent"
				>
					{#snippet action()}
						<Button
							strings={(l) => l.page.submission.reviews.button.read}
							action={() => goto(`${paperPath}/review/${review.id}`)}
						/>
					{/snippet}
				</Alert>
			{/each}

			{#if awaitingPayment}
				<Alert
					tone="attention"
					text={(l) =>
						isAuthor
							? l.page.submission.feedback.awaitingPaymentAuthor
							: l.page.submission.feedback.awaitingPayment}
					testid="awaiting-payment"
				/>
			{/if}

			{#if isAuthor && returned}
				<Alert
					tone="attention"
					text={(l) => l.page.submission.feedback.returned}
					testid="paper-returned"
				/>
			{/if}

			{#if ownEntry?.disowned}
				<Alert
					tone="info"
					text={(l) => l.page.submission.feedback.youDisowned}
					testid="you-disowned"
				/>
			{/if}
			{#if handlesAuthors && underReview && disowned.length > 0}
				<Alert
					tone="attention"
					text={(l) => l.page.submission.feedback.disowned}
					testid="author-disowned"
				>
					<ul class="blockers">
						{#each disowned as person (person.id)}
							<li>
								<span>{person.name || authorName(person.scholar)}</span>
								<span class="choices">
									{#if person.scholar !== null && charged.includes(person.scholar)}
										<em>{locale().page.submission.feedback.disownedCharged}</em>
									{:else}
										<Button
											small
											strings={opens((l) => l.page.submission.button.removeDisowned)}
											active={sending?.id !== person.id}
											testid="remove-disowned"
											action={() => send(person.id, 'remove')}
										/>
									{/if}
									<Button
										small
										strings={(l) => l.page.submission.button.keepDisowned}
										testid="keep-disowned"
										action={async () => {
											await handle(db().settleDisowned(person.id, false));
										}}
									/>
								</span>
								{#if sending?.id === person.id}
									<SendEmail
										notices={[authorsNotice('AuthorChangeApproved', paperNames)]}
										{mail}
										venue={emailVenue}
										strings={(l) => l.page.submission.button.removeDisowned}
										action={(messages) => handle(db().settleDisowned(person.id, true, messages))}
										close={doneSending}
										testid="remove-disowned"
									/>
								{/if}
							</li>
						{/each}
					</ul>
				</Alert>
			{/if}
			{#if handlesAuthors && underReview && authorChanges.some((c) => c.status === 'proposed')}
				<Alert
					tone="attention"
					text={(l) => l.page.submission.feedback.authorChange}
					testid="author-change-alert"
				/>
			{/if}
			{#if withdrawn}
				<Alert
					tone={isEditor && !done ? 'attention' : 'info'}
					text={(l) =>
						isEditor && !done
							? l.page.submission.feedback.withdrawnToClose
							: l.page.submission.feedback.withdrawn}
					testid="withdrawn"
				/>
			{/if}
			{#if rejected}
				<Alert
					tone={isEditor && !done ? 'attention' : 'info'}
					text={(l) =>
						isEditor && !done
							? l.page.submission.feedback.rejectedToClose
							: l.page.submission.feedback.rejected}
					testid="rejected"
				/>
			{/if}
			{#if decided && isEditor && !done && completionBlockers.length === 0}
				<Alert
					tone="attention"
					text={(l) => l.page.submission.feedback.decidedToClose}
					testid="decided-to-close"
				/>
			{/if}
			{#if handlesAuthors && !done && assignedAuthorNames !== ''}
				<Alert
					tone="attention"
					text={(l) => l.page.submission.feedback.authorsAssigned}
					inputs={{ names: assignedAuthorNames }}
					testid="author-assigned"
				/>
			{/if}

			{#if completionFeedback}
				<Alert tone="problem" text={completionFeedback} testid="completion-insufficient" />
			{/if}

			<!-- An admin or editor who wrote this submission, or declared a conflict with it, sees
			     none of who is handling it and none of the controls. Say why, so the page does not
			     read as broken. -->
			{#if recusedFromHandling}
				<Alert tone="info" text={(l) => l.page.submission.feedback.recused} testid="recused" />
			{/if}

			<!-- Nobody is editing this submission yet, and this viewer is one of the venue's
			     editors, so offer to take it. Until someone does, only venue admins can approve
			     work on it and it cannot be marked done — and before can_claim_editor_role only
			     a venue admin could seat the first editor. -->
			{#if editorRole && canClaimEditor(editorRole, scholar?.id ?? null, viewerVolunteering, submissionHasEditor, isRecused)}
				<Alert
					tone="attention"
					text={(l) => l.page.submission.feedback.needsEditor}
					inputs={{ role: editorRole.name }}
					testid="needs-editor"
				>
					{#snippet action()}
						<Button
							testid="claim-editor"
							strings={(l) => ({
								tip: l.page.submission.button.claimEditor.tip.replace('{role}', editorRole.name),
								label: l.page.submission.button.claimEditor.label.replace('{role}', editorRole.name)
							})}
							action={() =>
								handle(db().createAssignment(submission.id, scholar!.id, editorRole.id, true))}
						/>
					{/snippet}
				</Alert>
			{/if}

			<!-- Closing out: the editor says, for each assignment still uncompensated, whether
			     its work was done. Done work is paid and the rest removed, and the submission is
			     marked done, in one step. It used to wait for every reviewer to request
			     compensation first, and one who never did held the submission open with nobody
			     prompted to close it. -->
			{#if isEditor && closable && completionBlockers.length > 0}
				<Alert
					tone="attention"
					text={(l) => l.page.submission.feedback.completionBlocked}
					inputs={{ count: completionBlockers.length.toString() }}
					testid="completion-blocked"
				>
					<ul class="blockers" bind:this={closeOutView}>
						{#each completionBlockers as blocker (blocker.id)}
							{@const role = roles.find((r) => r.id === blocker.role)}
							<li data-testid="close-out-assignment">
								<span>
									<strong>{role?.name ?? '?'}</strong>: <ScholarLink id={blocker.scholar} />
									{#if !venue.payment_free}{@render pay(blocker)}{/if}
								</span>
								<span class="choices">
									{#if decided && unanswered(blocker)}
										<span data-testid="close-out-released">
											<Text path={(l) => l.page.submission.closeOut.released} />
										</span>
									{:else if unanswered(blocker)}
										<a href="#review-{reviewBy(blocker)?.id}" data-testid="close-out-unanswered">
											<Text path={(l) => l.page.submission.closeOut.unanswered} />
										</a>
									{:else if owesReview(blocker)}
										<span data-testid="close-out-no-review">
											<Text path={(l) => l.page.submission.closeOut.noReview} />
										</span>
									{:else}
										<Radio
											bind:group={closeOutChoices[blocker.id]}
											value="pay"
											label={(l) => l.page.submission.closeOut.pay}
											testid="close-out-pay"
										/>
										<Radio
											bind:group={closeOutChoices[blocker.id]}
											value="remove"
											label={(l) => l.page.submission.closeOut.remove}
											testid="close-out-remove"
										/>
									{/if}
								</span>
							</li>
						{/each}
						{#each alreadyPaid as paid (paid.id)}
							{@const role = roles.find((r) => r.id === paid.role)}
							<li data-testid="close-out-paid">
								<span>
									<strong>{role?.name ?? '?'}</strong>: <ScholarLink id={paid.scholar} />
									{#if !venue.payment_free}{@render pay(paid)}{/if}
								</span>
								<span class="paid"><Text path={(l) => l.page.submission.closeOut.paid} /></span>
							</li>
						{/each}
					</ul>
					{#if toAnswer.length > 0}
						<p data-testid="close-out-answer-first">
							<Text path={(l) => l.page.submission.closeOut.answerFirst} />
						</p>
					{/if}
					{#if undecided.length > 0}
						<p data-testid="close-out-undecided">
							<Text path={(l) => l.page.submission.closeOut.undecided} />
						</p>
					{/if}
					{#if !venue.payment_free}
						<p class="close-out-sums">
							<Text path={(l) => l.page.submission.closeOut.editors} />: <Tokens
								amount={editorPayout}
							/><br />
							<Text path={(l) => l.page.submission.closeOut.total} />:
							<strong data-testid="close-out-total"><Tokens amount={closeOutTotal} /></strong>
						</p>
					{/if}
					{#snippet action()}
						{#if confirming === 'finish'}
							<SendEmail
								notices={finishing}
								{mail}
								venue={emailVenue}
								strings={(l) => l.page.submission.button.closeOut}
								ready={undecided.length === 0 && toAnswer.length === 0}
								action={async (messages) => {
									const outcome = await handle(
										db().closeSubmission(
											submission.id,
											completionBlockers
												.filter((a) => closeOutChoice(a.id) === 'pay')
												.map((a) => a.id),
											completionBlockers
												.filter((a) => closeOutChoice(a.id) === 'remove')
												.map((a) => a.id),
											messages
										)
									);
									noteCompletion(outcome);
									return outcome;
								}}
								close={() => (confirming = undefined)}
								testid="close-out"
							/>
						{:else}
							<Button
								strings={opens((l) => l.page.submission.button.closeOut)}
								testid="close-out"
								active={undecided.length === 0 && toAnswer.length === 0}
								action={() => {
									confirming = 'finish';
								}}
							/>
						{/if}
					{/snippet}
				</Alert>
			{/if}

			<!-- People the import named who have not joined yet, in one alert. They are matched
			     from the venue's unmatched assignments page once each person joins. -->
			{#if unmatched.length > 0}
				<Alert
					tone="attention"
					testid="unmatched-on-submission"
					text={(l) =>
						l.page.submission.feedback.unmatched.replaceAll(
							'{list}',
							unmatched
								.map((u) => `**${u.name}** (${roles.find((r) => r.id === u.role)?.name ?? ''})`)
								.join(', ')
						)}
				>
					{#snippet action()}
						<Action
							to="/venue/{venuePath}/submissions/unmatched"
							label={(l) => l.page.submissions.action.match}
							group="editor"
						/>
					{/snippet}
				</Alert>
			{/if}
		{/snippet}

		<!-- First, because until it's done nothing below it can go further. The database gives the
		     ticks only to the people editing this paper. -->
		{#if check !== null && check.ticked !== null && underReview}
			<Subheader icon={TaskLabel} text={(l) => l.page.submission.check.header}></Subheader>
			<EditorCheck
				{submission}
				{check}
				items={checkItems}
				refund={venue.desk_reject_refund}
				template={decisions.find(({ outcome }) => outcome === 'desk_reject')?.letter ?? ''}
				returnable={completionBlockers.length === 0 && alreadyPaid.length === 0}
				invited={invitations.filter((i) => i.status === 'invited').length}
				{mail}
				venue={emailVenue}
				names={paperNames}
			/>
		{/if}
		{#if released.length > 0 || myDecision?.open}
			<Subheader icon={TaskLabel} id="decision" text={(l) => l.page.submission.decision.header}
			></Subheader>
			{#each released as decision, index (decision.id)}
				<p data-testid="decision-released">
					<Text
						path={(l) => l.page.submission.decision[index === 0 ? 'released' : 'replaced']}
						markdown
						inputs={{ decision: decision.name, date: decidedOn(decision.released_at) }}
					/>
					{#if decision.decider !== null}
						<small>
							<Text path={(l) => l.page.submission.decision.by} />
							<ScholarLink id={decision.decider} />
						</small>
					{/if}
				</p>
				{#if decision.letter !== null}
					{#snippet letter(text: string)}
						<DecisionLetter
							letter={text}
							reason={decision.reason}
							revision={decision.outcome === 'revise'
								? { due: decision.due_at, cost: decision.revision_cost ?? 0 }
								: null}
							reviews={index === 0 ? decision.reviews : null}
							under={2}
						/>
					{/snippet}
					<!-- Its editors have the reviews in full below, and its reviewers theirs. -->
					{#if index > 0}
						<details data-testid="decision-replaced">
							<summary><Text path={(l) => l.page.submission.decision.earlierLetter} /></summary>
							{@render letter(decision.letter)}
						</details>
					{:else if isAuthor || decision.reviews === null}
						{@render letter(decision.letter)}
					{:else}
						<details data-testid="decision-authors-read">
							<summary><Text path={(l) => l.page.submission.decision.authorsRead} /></summary>
							{@render letter(decision.letter)}
						</details>
					{/if}
				{/if}
			{/each}
			{#each recommendations as recommendation (recommendation.id)}
				<RecommendationView {recommendation} under={2} />
			{/each}
			{#if myDecision?.open}
				<Row>
					<Button
						strings={(l) => {
							const {
								decide,
								recommend,
								change,
								continue: resume,
								correct,
								continueCorrection
							} = l.page.submission.decision.button;
							if (decided) return myDecision.revision > 0 ? continueCorrection : correct;
							if (myDecision.part === 'decides') return myDecision.revision > 0 ? resume : decide;
							return recommendations.length > 0 ? change : recommend;
						}}
						testid="write-decision"
						action={() => goto(`${paperPath}/decision`)}
					/>
				</Row>
			{/if}
		{/if}
		{#if letters.length > 0}
			<Subheader icon={EditLabel} text={(l) => l.page.submission.letters.header}></Subheader>
			<Letters {letters} />
		{/if}
		{#if correcting && check !== null}
			<Subheader icon={EditLabel} text={(l) => l.page.submission.corrections.header}></Subheader>
			<CorrectionForm
				{submission}
				revision={check.revision}
				{answers}
				{questions}
				kinds={fileKinds}
				{files}
			/>
		{/if}

		<Subheader icon={ScholarLabel} text={(l) => l.page.submission.header.authors}></Subheader>

		<!-- An element of its own because a snippet directly inside a component is passed to it. -->
		<div class="people">
			{#snippet authorRow(author: ScholarID, idx: number, entry?: SubmissionPerson)}
				{@const authorIndex = authors.findIndex((a) => a.id === author)}
				<!-- Payments and charges line up with submission.authors, so index them by idx.
			     authorIndex is a position in the loaded scholar rows, whose order is not. -->
				{@const payment = submission.payments[idx]}
				{@const transactionId = submission.transactions[idx]}
				{@const transaction = authorTransactions === null ? undefined : authorTransactions[idx]}
				{@const scholar = authorIndex > -1 ? new Scholar(authors[authorIndex]) : undefined}
				<Row>
					{#if authorIndex === undefined}
						<Feedback error text={(l) => l.page.submission.feedback.missingAuthors}></Feedback>
					{:else if isEditor || isAuthor || (isAssigned && !scholarAssignmentRoles.some((r) => r.anonymous_authors))}
						<ScholarLink id={scholar ?? author}></ScholarLink>
						{#if payment !== undefined}
							{#if transactionId === NullUUID}
								{locale().page.submission.cell.nonPaying}
							{:else if transaction === undefined}
								<Status good={false} label={(l) => l.page.submission.status.unknownTransaction} />
							{:else}
								{#if transaction.status === 'proposed'}
									{locale().page.submission.cell.proposesToPay}
								{:else if transaction.status === 'approved'}
									{locale().page.submission.cell.paid}
								{:else if transaction.status === 'declined'}
									{locale().page.submission.cell.declinedToPay}
								{/if}
								<Tokens amount={payment} />
							{/if}
						{/if}
					{:else}
						<!-- The same lock the submissions list uses, so both views mark a withheld
					     author the same way. The word stays: there is room for it here, and a
					     bare glyph would otherwise be the only signal. -->
						<em>{UnknownLabel} {locale().page.submission.cell.anonymized}</em>
					{/if}
					{#if entry?.disowned}
						<em data-testid="author-says-not">{locale().page.submission.cell.disowned}</em>
					{:else if entry && entry === ownEntry && !entry.submitted && underReview}
						<Button
							small
							testid="disclaim-authorship"
							strings={(l) => l.page.submission.button.disclaim}
							action={async () => {
								await handle(db().disclaimAuthorship(submission.id));
							}}
						/>
					{/if}
				</Row>
			{/snippet}

			<!-- A paper reviewed here lists everyone who wrote it, in order; submissions.authors has only
		     those with accounts, who are the ones with a charge to show. -->
			{#each people as person (person.position)}
				{#if person.scholar !== null}
					{@render authorRow(person.scholar, submission.authors.indexOf(person.scholar), person)}
				{:else}
					<Row>
						<span data-testid="author-without-account">
							{person.name}{#if person.affiliation}, {person.affiliation}{/if}
							{#if person.email}(<a href="mailto:{person.email}">{person.email}</a>){/if}
							<em>
								{locale().page.submission.cell.noAccount}{#if person.disowned !== null}, {invitation(
										person
									)}{/if}
							</em>
						</span>
						{#if isAuthor && underReview && !person.disowned && person.email}
							<Button
								small
								testid="invite-author"
								strings={(l) => l.page.submission.button.inviteAuthor}
								action={async () => {
									await handle(
										db().inviteAuthor(person.id),
										locale().page.submission.feedback.invitedAuthor
									);
								}}
							/>
						{/if}
					</Row>
				{/if}
			{/each}
			{#each people.length > 0 ? [] : submission.authors as author, idx}
				{@render authorRow(author, idx)}
			{:else}
				<!-- An empty list is either a submission with no authors on record (an import not yet
			     matched) or one whose authors the database withholds from this viewer (#254). Only
			     those who run the submission can tell the two apart, and only they can fix the first. -->
				{#if people.length > 0}<!-- Listed above. -->{:else if isEditor || isAuthor || isAdmin}
					<Feedback error text={(l) => l.page.submission.feedback.noAuthors} />
				{:else}
					<Row><em>{UnknownLabel} {locale().page.submission.cell.anonymized}</em></Row>
				{/if}
			{/each}
			{#if submission.hosted && (isAuthor || handlesAuthors)}
				<AuthorChanges
					submission={submission.id}
					{people}
					changes={authorChanges}
					{charged}
					viewer={scholar.id}
					{isAuthor}
					decides={handlesAuthors}
					open={underReview}
					nameOf={authorName}
					{mail}
					venue={emailVenue}
					names={paperNames}
				/>
			{/if}
		</div>

		{#if submission.hosted}
			{#if !correcting}
				<Subheader icon={EditLabel} text={(l) => l.page.submission.header.abstract}></Subheader>
				<p class="written" data-testid="submission-abstract">{submission.abstract}</p>
			{/if}

			{#if files.length > 0 || filesStatus === 'open' || filesStatus === 'allowed'}
				<Subheader icon={SubmissionLabel} text={(l) => l.page.submission.header.files}></Subheader>
				<PaperFiles
					submission={submission.id}
					{files}
					status={filesStatus}
					kinds={fileKinds}
					request={accessibilityRequest}
					canAsk={isAssigned && !isRecused && underReview}
					{isAuthor}
					decides={handlesAuthors}
					reports={venue.pdf_reports}
					{mail}
					venue={emailVenue}
					names={paperNames}
					authors={[...(authors ?? []), ...people].map(({ name }) => name ?? '')}
				/>
			{/if}

			{#if answers.length > 0 && !correcting}
				<Subheader icon={EditLabel} text={(l) => l.page.submission.header.answers}></Subheader>
				<dl data-testid="submission-answers">
					{#each answers as answer (answer.id)}
						<dt>{answer.prompt}</dt>
						<dd>
							<span class="written">
								{#if answer.kind === 'statement'}
									{locale().page.submission.answers.agreed}
								{:else}{answer.answer}{/if}
							</span>
							<!-- Anyone who can read every answer should know who else reads each. -->
							{#if isAuthor || isEditor || isAdmin}
								<small>{locale().page.submission.answers.audience[answer.audience]}</small>
							{/if}
						</dd>
					{/each}
				</dl>
			{/if}
		{/if}

		<!-- The IDs are in the details above for everyone. Here, those who may correct them
		     can: a scholar who finds the original manuscript's ID only after paying has
		     nowhere else to put it. -->
		{#if canCorrect && !submission.hosted}
			<Subheader icon={EditLabel} text={(l) => l.page.submission.header.manuscript}></Subheader>
			<EditableText
				strings={(l) => l.page.submission.field.externalID}
				text={submission.externalid}
				valid={(text) =>
					text.trim().length > 0
						? undefined
						: (l) => l.page.submission.field.externalID.invalid ?? ''}
				edit={(text) => db().updateSubmissionExternalID(submission.id, text)}
				testid="submission-externalid"
			/>
			<EditableText
				strings={(l) => l.page.submission.field.previousID}
				text={previous?.externalid ?? submission.previousid ?? ''}
				edit={(text) => db().updateSubmissionPrevious(submission.id, submission.venue, text)}
				testid="submission-previousid"
			/>
		{/if}

		<Subheader icon={VenueLabel} text={(l) => l.page.submission.header.venue}></Subheader>
		<VenueLink id={venue.id} name={venue.title} slug={venue.slug} />

		{#if !correcting}
			<Subheader icon={EditLabel} text={(l) => l.page.submission.header.expertise}></Subheader>
			<!-- Editors as well as authors, because an imported submission has no authors
		     at all and this was therefore editable by nobody — while expertise is
		     exactly what reviewers read when deciding what to volunteer for. Not admins:
		     the update policy admits the seated priority-0 editor and the authors,
		     so offering an admin the control would show them one the database
		     refuses. -->
			{#if canCorrect}
				<EditableText
					strings={(l) => ({
						label: 'Expertise',
						placeholder: 'Keywords and phrases describing your expertise.'
					})}
					text={submission.expertise ?? ''}
					edit={(text) =>
						db().updateSubmissionExpertise(submission.id, text.trim().length === 0 ? null : text)}
				/>
			{:else if submission.expertise}
				{submission.expertise}
			{:else}
				<Feedback text={(l) => l.page.submission.feedback.noExpertise} />
			{/if}

			<Subheader icon={EditLabel} text={(l) => l.page.submission.header.note}></Subheader>
			{#if canCorrect}
				<EditableText
					strings={(l) => l.page.submission.field.note}
					text={submission.note ?? ''}
					edit={(text) =>
						db().updateSubmissionNote(submission.id, text.trim().length === 0 ? null : text)}
				/>
			{:else if submission.note}
				{submission.note}
			{:else}
				<Feedback text={(l) => l.page.submission.feedback.noNote} />
			{/if}
		{/if}

		{#if conversations.length > 0}
			<Subheader icon={MessageLabel} id="messages" text={(l) => l.page.messages.list.header}
			></Subheader>
			<Conversations {conversations} paper={paperPath} />
			<!-- Only for its editors, until there is one among the reviewers. -->
			{#if discussion !== null && discussion !== 'never'}
				<div data-testid="discussion-state">
					<Note
						path={(l) => {
							const { ready, waiting, separate } = l.page.messages.discussion;
							if (discussion === 'ready') return ready;
							if (discussion === 'separate') return separate;
							return venue.discussion_opens === 'never' ? '' : waiting[venue.discussion_opens];
						}}
					/>
					{#if discussion === 'ready'}
						<Button
							strings={(l) => l.page.messages.button.openDiscussion}
							action={async () => {
								await handle(db().openDiscussion(submission.id));
							}}
							testid="open-discussion"
						/>
					{/if}
				</div>
			{/if}
		{/if}

		{#if reviews.length > 0}
			<Subheader icon={EditLabel} text={(l) => l.page.submission.reviews.header}></Subheader>
			<Reviews
				{reviews}
				mine={myReviews}
				viewer={scholar.id}
				paper={paperPath}
				pays={!venue.payment_free}
				separate={venue.reviews_separate}
				{decided}
			>
				{#snippet answer(review)}
					{@const seat = assignments?.find((a) => a.id === review.assignment)}
					{#if rolesScholarCanApprove.some((r) => r.id === review.role)}
						<AnswerReview
							{review}
							owed={seat === undefined || seat.completed ? undefined : paymentOf(seat)}
							pays={!venue.payment_free}
							open={undecidedPaper || ((decided || withdrawn) && !done)}
							{decided}
							{withdrawn}
							{mail}
							venue={emailVenue}
							names={paperNames}
							{work}
						/>
					{/if}
				{/snippet}
			</Reviews>
		{/if}

		<Subheader icon={EditLabel} text={(l) => l.page.submission.header.assignments}></Subheader>

		<!-- Assigning here only records the work for compensation. Approvers kept assuming it
		     was the whole job, so whoever can assign here is reminded, above every control that
		     does it, to assign the person in the venue's own reviewing system too. -->
		{#if rolesScholarCanApprove.length > 0 && done}
			<!-- The review is over, so "also assign them in the reviewing system" no longer
			     applies. What can still happen is paying someone whose work was missed when the
			     submission was closed, in one step: pay_missed_work. -->
			<Feedback testid="missed-work" text={(l) => l.page.submission.feedback.missedWork} />
		{:else if rolesScholarCanApprove.length > 0 && venue !== null && !submission.hosted}
			<Feedback
				testid="compensation-only"
				text={(l) =>
					venue.review_system_url
						? l.page.submission.feedback.compensationOnlyLinked
						: l.page.submission.feedback.compensationOnly}
				inputs={{ venue: venueBarName(venue), system: venue.review_system_url ?? '' }}
			/>
		{/if}

		<!-- If the authenticated scholar can approve any role on this submission, permit them to create new assignments. -->
		{#if rolesScholarCanApprove.length > 0}
			<Form>
				{#if !done}<Tip>
						<Text
							path={(l) =>
								invites(newRole)
									? l.page.submission.tip.invite
									: l.page.submission.tip.newAssignment}
						/>
					</Tip>{/if}
				<Options
					strings={(l) => l.page.submission.options.assignmentRole}
					bind:value={newAssignmentRole}
					testid="new-assignment-role"
					options={[
						...(isAdmin ? roles : rolesScholarCanApprove)
							// Editors are paid by marking a submission done, not afterwards, and reviewers
							// here by their review being accepted.
							.filter((role) => !done || (role.priority > 0 && !writesReview(role.id)))
							.map((role) => ({
								label: role.name,
								value: role.id
							}))
					]}
				/>
				<ScholarField
					bind:text={newAssignmentScholar}
					search={newAssignmentSearch}
					strings={(l) => l.page.submission.field.newAssignment}
					testid="new-assignment-scholar"
					valid={(emailOrORCID) =>
						emailOrORCID.length > 0 && !validEmail(emailOrORCID) && !validORCID(emailOrORCID)
							? (l) => l.page.submission.field.newAssignment.invalid
							: undefined}
				/>
				<!--
					Who you just named, before you commit to assigning them. The field itself
					already resolves to a ScholarLink; this adds the part an editor previously
					had to open orcid.org for. Absent silently when RR has nothing.
				-->
				{#if newAssignmentSearch.id !== undefined}
					{@const affiliation = affiliationLine(newAssignmentProfile)}
					{@const stat = worksStat(newAssignmentProfile)}
					{@const topics = newAssignmentProfile?.keywords ?? []}
					{#if affiliation || stat || topics.length > 0}
						<div class="assignment-orcid" data-testid="new-assignment-orcid">
							{#if affiliation}<span>{affiliation}</span>{/if}
							{#if stat}<span class="works">{stat}</span>{/if}
							<ORCIDKeywords keywords={topics} />
						</div>
					{/if}
				{/if}
				<!-- How loaded someone is matters when asking them to take on work, not when paying
				     for work they already did. -->
				{#if done}{:else if newAssignmentLoad === 'not-volunteer'}
					<Feedback testid="new-assignment-load" text={(l) => l.view.load.notVolunteer} />
				{:else if newAssignmentLoad !== undefined}
					<div data-testid="new-assignment-load">
						<LoadIndicator load={newAssignmentLoad} />
					</div>
					{#if newAssignmentLoad.cap !== null && atCap(newAssignmentLoad)}
						<Feedback
							warning
							testid="new-assignment-over-cap"
							text={(l) => l.view.load.warning}
							inputs={{
								used: newAssignmentLoad.used.toString(),
								cap: newAssignmentLoad.cap.toString()
							}}
						/>
					{/if}
				{/if}
				{#if newAssignmentRole !== undefined && wouldSplitPaid(newAssignmentRole)}
					<Feedback
						warning
						testid="split-paid"
						text={(l) => l.page.submission.feedback.splitPaid}
					/>
				{/if}
				{#if done}
					{#if newRole !== undefined && newAssignmentSearch.id !== undefined}
						<EmailNotice
							notices={paidNotice(work, [
								{
									scholar: newAssignmentSearch.id,
									role: newRole.name,
									amount: payForNew(newRole.id, newAssignmentSearch.id).min
								}
							])}
							{mail}
							venue={emailVenue}
							bind:messages={inviteMessages}
						/>
					{/if}
					<Row>
						<Button
							testid="pay-missed-work"
							strings={venue.payment_free
								? (l) => l.page.submission.button.recordMissedWork
								: (l) => l.page.submission.button.payMissedWork}
							active={!newAssignmentSubmitting &&
								messagesReady(inviteMessages) &&
								newAssignmentRole !== undefined &&
								newAssignmentSearch.id !== undefined}
							action={async () => {
								const roleID = newAssignmentRole;
								const scholarID = newAssignmentSearch.id;
								if (roleID === undefined || scholarID === undefined) return undefined;
								newAssignmentSubmitting = true;
								return handle(
									db().payMissedWork(submission.id, roleID, scholarID, changedHere())
								).then(() => {
									inviteMessages = {};
									newAssignmentRole = undefined;
									newAssignmentScholar = '';
									newAssignmentSearch.reset();
									newAssignmentError = undefined;
									newAssignmentSubmitting = false;
								});
							}}
						>
							{#if venue.payment_free}
								<Text path={(l) => l.page.submission.button.recordMissedWork.label} />
							{:else}
								<Text path={(l) => l.page.submission.button.payMissedWork.label} />
							{/if}
						</Button>
						{#if !venue.payment_free && newAssignmentRole !== undefined}
							{@const pay = payForNew(newAssignmentRole, newAssignmentSearch.id)}
							{#if pay.min === pay.max}<Tokens amount={pay.min} />{:else}<Text
									path={(l) => l.page.submission.feedback.payRange}
									inputs={{ min: String(pay.min), max: String(pay.max) }}
								/>{/if}
						{/if}
					</Row>
				{:else if invites(newRole)}
					{#if inviteAddress !== undefined}
						<Feedback
							testid="invite-by-email"
							text={(l) => l.page.submission.feedback.inviteByEmail}
							inputs={{ email: inviteAddress }}
						/>
						<TextField
							bind:text={newAssignmentName}
							strings={(l) => l.page.submission.field.inviteeName}
							valid={(name) =>
								validInviteeName(name)
									? undefined
									: (l) => l.page.submission.field.inviteeName.invalid}
							testid="invite-name"
						/>
					{/if}
					<DateField
						bind:day={newAssignmentDue}
						strings={(l) => l.page.submission.field.due}
						valid={validDueDay}
						min={dayIn(1)}
						max={dayIn(365)}
						testid="invite-due"
					/>
					{#if invitee !== undefined && validDueDay(newAssignmentDue)}
						<EmailNotice
							notices={[
								invitationNotice(
									'ReviewInvited',
									paperNames,
									newRole?.name ?? '',
									newAssignmentSearch.id === undefined,
									endOfDay(newAssignmentDue),
									endOfDay(dayIn(venue.reply_days))
								)
							]}
							{mail}
							venue={emailVenue}
							bind:messages={inviteMessages}
						/>
					{/if}
					<Button
						testid="invite-reviewer"
						strings={(l) => l.page.submission.button.invite}
						active={(newAssignmentSearch.id !== undefined ||
							(inviteAddress !== undefined && validInviteeName(newAssignmentName))) &&
							validDueDay(newAssignmentDue) &&
							messagesReady(inviteMessages) &&
							!awaitingPayment &&
							!unchecked &&
							!returned &&
							underReview}
						action={async () => {
							if (newRole === undefined) return;
							const due = endOfDay(newAssignmentDue);
							const messages = changedHere();
							const inviting =
								newAssignmentSearch.id !== undefined
									? db().inviteToReview(
											submission.id,
											newRole.id,
											newAssignmentSearch.id,
											due,
											messages
										)
									: inviteAddress !== undefined
										? db().inviteByEmail(
												submission.id,
												newRole.id,
												newAssignmentName,
												inviteAddress,
												due,
												messages
											)
										: undefined;
							if (inviting === undefined) return;
							const invited = await handle(inviting, locale().page.submission.feedback.invited);
							// On failure what was typed stays. The role stays either way, to invite another.
							if (invited === false) return;
							newAssignmentScholar = '';
							newAssignmentName = '';
							inviteMessages = {};
							newAssignmentSearch.reset();
						}}
					/>
				{:else}
					{#if newRole !== undefined && newAssignmentSearch.id !== undefined && newAssignmentSearch.id !== scholar.id}
						<EmailNotice
							notices={[assignedNotice(work, newRole.name, newAssignmentSearch.id)]}
							{mail}
							venue={emailVenue}
							bind:messages={inviteMessages}
						/>
					{/if}
					<Button
						testid="new-assignment"
						strings={submission.hosted
							? newAssignmentLoad !== undefined &&
								newAssignmentLoad !== 'not-volunteer' &&
								atCap(newAssignmentLoad)
								? (l) => l.page.submission.button.assignHereOverCap
								: (l) => l.page.submission.button.assignHere
							: newAssignmentSearch.id !== undefined && newAssignmentSearch.id === scholar?.id
								? (l) => l.page.submission.button.createAssignmentSelf
								: newAssignmentLoad !== undefined &&
									  newAssignmentLoad !== 'not-volunteer' &&
									  atCap(newAssignmentLoad)
									? (l) => l.page.submission.button.createAssignmentOverCap
									: (l) => l.page.submission.button.createAssignment}
						active={!newAssignmentSubmitting &&
							messagesReady(inviteMessages) &&
							newAssignmentRole !== undefined &&
							newAssignmentSearch.id !== undefined}
						action={async () => {
							newAssignmentSubmitting = true;
							const role = roles.find((role) => role.id === newAssignmentRole);

							// Already resolved, on blur. The button cannot be pressed until it is,
							// so this is a narrowing rather than a lookup.
							const scholarID = newAssignmentSearch.id;

							if (role === undefined) {
								newAssignmentError = (l) => l.page.submission.feedback.invalidRole;
								newAssignmentSubmitting = false;
								return undefined;
							} else if (scholarID === undefined) {
								newAssignmentError = (l) => l.page.submission.feedback.scholarNotFound;
								newAssignmentSubmitting = false;
								return undefined;
							} else if (
								assignments.some((v) => v.scholar === scholarID && v.role === newAssignmentRole)
							) {
								newAssignmentError = (l) => l.page.submission.feedback.alreadyAssigned;
								newAssignmentSubmitting = false;
								return undefined;
							}

							return handle(
								db().createAssignment(
									submission.id,
									scholarID,
									role.id,
									true,
									null,
									scholar?.id ?? null,
									changedHere()
								)
							).then(() => {
								inviteMessages = {};
								newAssignmentRole = undefined;
								newAssignmentScholar = '';
								// Otherwise the field clears but stays resolved to the scholar just
								// added, leaving the Add button live over an empty box.
								newAssignmentSearch.reset();
								newAssignmentError = undefined;
								newAssignmentSubmitting = false;
							});
						}}
					>
						+ assignee
					</Button>
				{/if}
				{#if newAssignmentSearch.notFound && inviteAddress === undefined}
					<!-- ScholarMatches shows "no matches" only for an empty NAME search; a
					     well-formed iD or address that matches nobody renders as nothing at
					     all there, which reads as though the field accepted it. -->
					<Feedback error text={(l) => l.page.submission.feedback.scholarNotFound} />
				{:else if newAssignmentError !== undefined}<Feedback error text={newAssignmentError} />{/if}
			</Form>
		{/if}

		<Table full>
			{#snippet header()}
				<th>{locale().page.submission.headers.role}</th>
				<th>{locale().page.submission.headers.scholar}</th>
				<th>{locale().page.submission.headers.expertise}</th>
				{#if canSeeBalances}<th>{locale().page.submission.headers.balance}</th>{/if}
				<th>{locale().page.submission.headers.load}</th>
				<th>{locale().page.submission.headers.action}</th>
			{/snippet}

			<!-- Sort roles by priority -->
			{#each roles.toSorted((a, b) => a.priority - b.priority) as role}
				<!-- An assignment is "assigned" if it's anything other than a pending offer or
				     claim: directly admin-assigned (offer=false), or an offer that's been approved
				     (offer=true, approved=true). Approving an offer only flips `approved`;
				     `offer` stays true, so we can't filter on `!offer` alone. -->
				{@const assigned = sortAssignees(
					assignments.filter((a) => role.id === a.role && !isRequest(a))
				)}
				<!-- Pending offers and claims match this role and are neither approved nor declined.
				     A claim is a compensation request with no approved assignment behind it, filed
				     on a submission nobody could seat its claimant on. Declined ones are listed
				     apart: they have been answered, so they are not asking for anything, but an
				     approver may still change their mind. -->
				{@const volunteered = sortOffers(
					assignments.filter((a) => role.id === a.role && isRequest(a) && a.declined_at === null)
				)}
				{@const declined = assignments.filter(
					(a) => role.id === a.role && isRequest(a) && a.declined_at !== null
				)}
				{@const invitees = invitations.filter(
					(i) =>
						i.role === role.id &&
						i.status !== 'accepted' &&
						// Once they are on the paper, how they answered before is no longer news.
						!assignments.some((a) => a.role === role.id && a.scholar === i.scholar && a.approved)
				)}
				{@const isApprover = canApproveAssignment(
					submission.id,
					role,
					roles,
					scholar?.id ?? null,
					isAdmin,
					assignments,
					isRecused
				)}
				{#each assigned as assignment}
					{@const volunteer = getVolunteer(role.id, assignment.scholar)}
					{@const overCap = atCap(loadOf(assignment.scholar, role.id))}
					{@const request = extensions.find((e) => e.assignment === assignment.id)}
					{@const hasDueDate =
						assignment.approved &&
						!assignment.completed &&
						invites(role) &&
						!done &&
						!hasReviewed(assignment)}
					<tr>
						<td>{role.name}</td>
						<td class={!assignment.approved ? 'unapproved' : undefined}>
							<div class="scholar-cell">
								{#if assignment.scholar === scholar.id}{locale().page.submission.cell
										.you}{:else}{@render assignee(
										assignment.scholar,
										isApprover,
										assignment.approved
									)}{/if}
								{#if assignment.completed}
									<Status
										testid="assignment-completed"
										label={(l) =>
											venue.payment_free
												? l.page.submission.status.completed
												: l.page.submission.status.compensated}
									/>
								{:else if assignment.approved}
									<Status label={(l) => l.page.submission.status.assigned} />
									{#if isApprover && unconfirmed(assignment)}
										<Status
											good={false}
											testid="unconfirmed"
											label={(l) => l.page.submission.status.unconfirmed}
										/>
									{/if}
									{@const sentTo = invitations.find(
										(i) =>
											i.status === 'accepted' &&
											i.role === role.id &&
											i.scholar === assignment.scholar
									)}
									{#if sentTo && isApprover}
										<!-- Links get forwarded, so say who this one was meant for. -->
										<em data-testid="invited-as">
											<Text
												path={(l) => l.page.submission.cell.invitedAs}
												inputs={{ name: sentTo.name }}
											/>
										</em>
									{/if}
									{#if assignment.due_at !== null && !done && !hasReviewed(assignment)}
										<!-- Between whoever is late and whoever can do something about it. -->
										{#if isPast(assignment.due_at) && (isApprover || assignment.scholar === scholar.id)}
											<Status
												good={false}
												testid="past-due"
												label={(l) => l.page.submission.status.pastDue}
											/>
										{/if}
										<em data-testid="assignment-due">
											<Text
												path={(l) => l.page.submission.cell.dueBy}
												inputs={{ date: showDay(assignment.due_at) }}
											/>
										</em>
									{/if}
									{#if request !== undefined}
										<div data-testid="extension-request">
											<Status
												good={false}
												neutral={request.status === 'declined'}
												label={(l) =>
													request.status === 'open'
														? l.page.submission.status.askedForTime
														: l.page.submission.status.timeDeclined}
											/>
											<em>
												<Text
													path={(l) => l.page.submission.cell.askedUntil}
													inputs={{ date: showDay(request.due_at) }}
												/>
											</em>
											{#if request.reason !== ''}
												<blockquote class="decline-reason">{request.reason}</blockquote>
											{/if}
										</div>
									{/if}
									<!-- None goes out while a request for more time is waiting for an answer. -->
									{#if request?.status !== 'open'}
										<ReviewReminders
											reminders={reminders.filter((r) => r.assignment === assignment.id)}
											busy={sending?.id === assignment.id}
											edit={(kind) => {
												if (kind !== 'editors') send(assignment.id, kind);
											}}
										/>
									{/if}
									<!-- The notice that they asked to be paid links here, so the row says so. Only
									     to those it concerns: whoever can answer it, and whoever asked. -->
									{#if assignment.compensation_requested_at !== null && (isApprover || assignment.scholar === scholar.id)}
										<Status
											good={false}
											testid="compensation-requested"
											label={(l) =>
												hasReviewed(assignment)
													? l.page.submission.status.reviewSubmitted
													: l.page.submission.status.claim}
										/>
									{/if}
									{#if reviewBy(assignment)?.outcome === 'returned'}
										<Status
											neutral
											testid="review-returned"
											label={(l) => l.page.submission.status.reviewReturned}
										/>
									{/if}
								{:else if reviewBy(assignment)?.outcome === 'withheld'}
									<Status
										neutral
										testid="assignment-withheld"
										label={(l) => l.page.submission.status.reviewWithheld}
									/>
								{:else}
									<Status good={false} label={(l) => l.page.submission.status.unassigned} />
								{/if}
							</div>
						</td>
						<td>{@render expertiseCell(assignment.scholar, volunteer?.expertise)}</td>
						{#if canSeeBalances}<td>
								<Tokens amount={getBalance(assignment.scholar)} balance />
							</td>{/if}
						<td>{@render loadIndicator(assignment.scholar, role.id)}</td>
						<td>
							<Row>
								{#if isApprover}
									{#if !assignment.completed}
										{#if assignment.approved}
											{#if hasDueDate}
												{#if request?.status === 'open'}
													<Button
														testid="decline-extension"
														strings={opens((l) => l.page.submission.button.declineExtension)}
														active={sending?.id !== assignment.id}
														action={() => send(assignment.id, 'decline')}
													/>
												{/if}
												<Button
													testid="change-due"
													strings={opens((l) => l.page.submission.button.changeDue)}
													active={sending?.id !== assignment.id}
													action={() => {
														// What they asked for, or what it is now, unless that has gone by.
														const from =
															request?.status === 'open' ? request.due_at : assignment.due_at;
														changedDue = from === null || isPast(from) ? dayIn(7) : dayOf(from);
														send(assignment.id, 'due');
													}}
												/>
											{/if}
											{#if unanswered(assignment)}
												<a href="#review-{reviewBy(assignment)?.id}" data-testid="answer-review">
													<Text path={(l) => l.page.submission.reviews.answerIt} />
												</a>
											{:else if invites(role)}
												<Button
													testid="remove-from-paper"
													strings={opens((l) => l.page.submission.button.removeFromPaper)}
													active={sending?.id !== assignment.id}
													action={() => send(assignment.id, 'remove')}
												/>
											{:else}
												<Button
													testid="unassign"
													strings={opens((l) => l.page.submission.button.unassign)}
													active={sending?.id !== assignment.id}
													action={() => send(assignment.id, 'unassign')}
												/>
											{/if}
											{#if !unanswered(assignment) && !owesReview(assignment)}
												<Button
													strings={opens((l) => l.page.submission.button.complete)}
													testid="complete-assignment"
													active={sending?.id !== assignment.id}
													action={() => send(assignment.id, 'pay')}
												/>
											{/if}
										{:else if reviewBy(assignment)?.outcome !== 'withheld'}
											<Button
												testid="approve-assignment"
												strings={opens(assignStrings(overCap))}
												active={sending?.id !== assignment.id}
												action={() => send(assignment.id, 'assign')}
											/>
										{/if}
									{/if}
								{:else if assignment.scholar === scholar.id && hasDueDate && assignment.due_at !== null}
									<Button
										testid="ask-for-time"
										strings={(l) =>
											request?.status === 'open'
												? l.page.submission.button.changeAskForTime
												: l.page.submission.button.askForTime}
										active={sending?.id !== assignment.id}
										action={() => send(assignment.id, 'ask')}
									/>
								{:else}
									{EmptyLabel}
								{/if}
							</Row>
							{#if isApprover && !assignment.completed && !assignment.approved}
								{@render assignNote()}
							{/if}
						</td>
					</tr>
					{#if sending?.id === assignment.id && sending.what === 'ask' && assignment.due_at !== null}
						<tr>
							<td colspan={canSeeBalances ? 6 : 5}>
								<AskForTime
									due={assignment.due_at}
									request={request?.status === 'open' ? request : undefined}
									ask={(due, reason) =>
										handle(
											db().requestExtension(assignment.id, due, reason),
											locale().page.submission.feedback.askedForTime
										)}
									close={doneSending}
								/>
							</td>
						</tr>
					{:else if sending?.id === assignment.id && sending.what === 'due' && hasDueDate}
						<tr>
							<td colspan={canSeeBalances ? 6 : 5}>
								<SendEmail
									notices={validDueDay(changedDue)
										? [dueNotice('DueDateChanged', paperNames, role.name, endOfDay(changedDue))]
										: []}
									{mail}
									venue={emailVenue}
									strings={(l) => l.page.submission.button.changeDue}
									ready={validDueDay(changedDue)}
									action={(messages) =>
										handle(db().setDueDate(assignment.id, endOfDay(changedDue), messages))}
									close={doneSending}
									testid="change-due"
								>
									<DateField
										bind:day={changedDue}
										strings={(l) => l.page.submission.field.newDue}
										valid={validDueDay}
										min={dayIn(1)}
										max={dayIn(365)}
										testid="change-due-day"
									/>
								</SendEmail>
							</td>
						</tr>
					{:else if sending?.id === assignment.id && sending.what === 'decline' && request?.status === 'open' && assignment.due_at !== null}
						<tr>
							<td colspan={canSeeBalances ? 6 : 5}>
								<SendEmail
									notices={[
										dueNotice('ExtensionDeclined', paperNames, role.name, assignment.due_at)
									]}
									{mail}
									venue={emailVenue}
									strings={(l) => l.page.submission.button.declineExtension}
									action={(messages) => handle(db().declineExtension(request.id, messages))}
									close={doneSending}
									testid="decline-extension"
								/>
							</td>
						</tr>
					{:else if sending?.id === assignment.id && (sending.what === 'due_soon' || sending.what === 'overdue') && assignment.due_at !== null}
						{@const kind = sending.what}
						{@const event = kind === 'due_soon' ? 'ReviewDueSoon' : 'ReviewOverdue'}
						{@const written = readWording(
							reminders.find((r) => r.assignment === assignment.id && r.kind === kind)?.message
						)}
						<tr>
							<td colspan={canSeeBalances ? 6 : 5}>
								<SendEmail
									notices={[dueNotice(event, paperNames, role.name, assignment.due_at)]}
									{mail}
									venue={emailVenue}
									strings={(l) => l.page.submission.button.saveReminder}
									start={written === null ? {} : { [event]: written }}
									action={(messages) =>
										handle(
											db().setReviewReminder(assignment.id, kind, true, messages[event] ?? null)
										)}
									close={doneSending}
									testid="save-reminder"
								/>
							</td>
						</tr>
					{/if}
					{#if sending?.id === assignment.id && sending.what === 'pay'}
						{@render payRow(
							assignment,
							(l) => l.page.submission.button.complete,
							'complete-assignment'
						)}
					{:else if sending?.id === assignment.id && sending.what === 'assign'}
						{@render assignRow(assignment, role, assignStrings(overCap), 'approve-assignment')}
					{:else if sending?.id === assignment.id && sending.what === 'unassign'}
						{@render sendRow(
							[unassignedNotice(work, role.name, assignment.scholar)],
							(l) => l.page.submission.button.unassign,
							(messages) =>
								handle(db().approveAssignment(assignment, false, role, scholar.id, messages)),
							'unassign'
						)}
					{/if}
					{#if sending?.id === assignment.id && sending.what === 'remove'}
						<tr>
							<td colspan={canSeeBalances ? 6 : 5}>
								<SendEmail
									notices={[removedNotice(paperNames, role.name)]}
									{mail}
									venue={emailVenue}
									strings={(l) => l.page.submission.button.removeFromPaper}
									action={(messages) => handle(db().removeFromPaper(assignment.id, messages))}
									close={doneSending}
									testid="remove-from-paper"
								/>
							</td>
						</tr>
					{/if}
				{:else}
					{#if volunteered.length === 0 && invitees.length === 0 && (declined.length === 0 || !isApprover)}
						<tr><td>{role.name}</td><td colspan="5">{EmptyLabel}</td></tr>
					{/if}
				{/each}

				<!-- People asked to take this role on a paper reviewed here who haven't accepted. Only
				     whoever assigns the role is told of them. -->
				{#each invitees as invitation (invitation.id)}
					{@const state = invitation.status}
					{@const reminder = readWording(invitation.reminder)}
					<tr
						data-testid="invitee"
						data-status={state}
						class={state !== 'invited' ? 'declined' : undefined}
					>
						<td>{role.name}</td>
						<td>
							<div class="scholar-cell">
								{#if invitation.scholar !== null}
									{@render assignee(invitation.scholar, true)}
								{:else}
									<span data-testid="invitee-without-account">
										{invitation.name}{' '}
										(<a href="mailto:{invitation.email}">{invitation.email}</a>)
										<em>{locale().page.submission.cell.noAccount}</em>
									</span>
								{/if}
								<Status
									neutral={state === 'invited'}
									good={false}
									label={(l) =>
										l.page.submission.status[
											state === 'invited'
												? 'invited'
												: state === 'conflicted'
													? 'conflicted'
													: 'cantReview'
										]}
								/>
								{#if state === 'invited'}
									{#if isPast(invitation.reply_by)}
										<Status
											good={false}
											testid="no-answer"
											label={(l) => l.page.submission.status.noAnswer}
										/>
									{/if}
									<em>
										<Text
											path={(l) => l.page.submission.cell.answerBy}
											inputs={{ date: showDay(invitation.reply_by) }}
										/>{#if invitation.reminded_at !== null}, <span data-testid="reminded">
												<Text
													path={(l) => l.page.submission.cell.reminded}
													inputs={{ date: showDay(invitation.reminded_at) }}
												/>
											</span>{:else if invitation.remind_at !== null}, <span data-testid="reminder">
												{invitation.reminder_off
													? locale().page.submission.cell.remindOff
													: locale().page.submission.cell.remindOn.replace(
															'{date}',
															showDay(invitation.remind_at)
														)}{#if !invitation.reminder_off && reminder !== null}{' '}({locale()
														.page.submission.cell.reworded}){/if}
											</span>{/if}
									</em>
									{#if invitation.reminded_at === null && invitation.remind_at !== null}
										<Row>
											{#if !invitation.reminder_off}
												<Button
													small
													background={false}
													testid="edit-reminder"
													strings={(l) => l.page.submission.button.editReminder}
													active={sending?.id !== invitation.id}
													action={() => send(invitation.id, 'reminder')}
												/>
											{/if}
											<Button
												small
												background={false}
												testid="toggle-reminder"
												strings={(l) =>
													invitation.reminder_off
														? l.page.submission.button.sendReminder
														: l.page.submission.button.stopReminder}
												active={sending?.id !== invitation.id}
												action={async () => {
													await handle(
														db().setReminder(invitation.id, invitation.reminder_off, reminder)
													);
												}}
											/>
										</Row>
									{/if}
									{#if invitation.delivery === 'failed'}
										<Status
											good={false}
											testid="invite-undelivered"
											label={(l) => l.page.submission.status.undelivered}
										/>
									{/if}
								{/if}
							</div>
						</td>
						<td>
							{#if invitation.scholar !== null}
								{@render expertiseCell(
									invitation.scholar,
									getVolunteer(role.id, invitation.scholar)?.expertise
								)}
							{:else}{EmptyLabel}{/if}
						</td>
						{#if canSeeBalances}<td>
								{#if invitation.scholar !== null}
									<Tokens amount={getBalance(invitation.scholar)} balance />
								{:else}{EmptyLabel}{/if}
							</td>{/if}
						<td>
							{#if invitation.scholar !== null}
								{@render loadIndicator(invitation.scholar, role.id, state === 'invited')}
							{:else}{EmptyLabel}{/if}
						</td>
						<td>
							{#if state === 'invited'}
								<Row>
									{#if invitation.email !== null}
										<Button
											testid="invite-again"
											strings={opens((l) => l.page.submission.button.inviteAgain)}
											active={sending?.id !== invitation.id}
											action={() => send(invitation.id, 'again')}
										/>
									{/if}
									<Button
										testid="cancel-invitation"
										strings={opens((l) => l.page.submission.button.cancelInvitation)}
										active={sending?.id !== invitation.id}
										action={() => send(invitation.id, 'cancel')}
									/>
								</Row>
							{:else}{EmptyLabel}{/if}
						</td>
					</tr>
					{#if sending?.id === invitation.id && state === 'invited'}
						{@const { what } = sending}
						{@const byEmail = invitation.email !== null}
						<tr>
							<td colspan={canSeeBalances ? 6 : 5}>
								<SendEmail
									notices={[
										what === 'cancel'
											? cancelledNotice(paperNames, role.name)
											: invitationNotice(
													what === 'reminder' ? 'ReviewReminder' : 'ReviewInvited',
													paperNames,
													role.name,
													byEmail,
													invitation.due_at,
													invitation.reply_by
												)
									]}
									{mail}
									venue={emailVenue}
									strings={(l) =>
										l.page.submission.button[
											what === 'cancel'
												? 'cancelInvitation'
												: what === 'reminder'
													? 'saveReminder'
													: 'inviteAgain'
										]}
									start={what === 'reminder' && reminder !== null
										? { ReviewReminder: reminder }
										: {}}
									action={(messages) =>
										what === 'cancel'
											? handle(db().cancelInvitation(invitation.id, messages))
											: what === 'reminder'
												? handle(
														db().setReminder(invitation.id, true, messages.ReviewReminder ?? null)
													)
												: handle(
														db().inviteAgain(invitation.id, messages),
														locale().page.submission.feedback.invitedAgain
													)}
									close={doneSending}
									testid={what === 'cancel'
										? 'cancel-invitation'
										: what === 'reminder'
											? 'save-reminder'
											: 'invite-again'}
								/>
							</td>
						</tr>
					{/if}
					{#if invitation.note}
						<tr class="declined-reason-row" data-testid="invitee-note">
							<td></td>
							<td colspan={canSeeBalances ? 5 : 4}>
								<blockquote class="decline-reason">{invitation.note}</blockquote>
							</td>
						</tr>
					{/if}
				{/each}

				<!-- Is the current scholar an approver of this role? The offers so they can be approved. -->
				{#if volunteered.length > 0 && isApprover}
					{#each volunteered as assignment}
						{@const volunteer = getVolunteer(role.id, assignment.scholar)}
						{@const offerLabel = preferenceLabelFor(assignment.preferenceid)}
						{@const overCap = atCap(loadOf(assignment.scholar, role.id))}
						<tr>
							<td>{role.name}</td>
							<td>
								<div class="scholar-cell">
									{@render assignee(assignment.scholar, assignment.scholar !== scholar.id)}
									{#if isClaim(assignment)}
										<Status
											good={false}
											testid="claim"
											label={(l) => l.page.submission.status.claim}
										/>
									{:else}
										<Status good={false} label={(l) => l.page.submission.status.volunteer} />
									{/if}
									{#if offerLabel !== undefined}
										<em data-testid="offer-preference-label">{offerLabel}</em>
									{/if}
								</div>
							</td>
							<td>
								{#if assignment.offer}{@render offerAnswer(assignment.id)}{/if}
								{@render expertiseCell(assignment.scholar, volunteer?.expertise)}
							</td>
							{#if canSeeBalances}<td>
									<Tokens amount={getBalance(assignment.scholar)} balance />
								</td>{/if}
							<td>{@render loadIndicator(assignment.scholar, role.id)}</td>
							<td>
								<Row>
									{#if isClaim(assignment)}
										<!-- The claimant says the work is done, so approving and paying
										     are one decision. -->
										<Button
											testid="pay-claim"
											strings={opens((l) => l.page.submission.button.payClaim)}
											active={sending?.id !== assignment.id}
											action={() => {
												decliningID = null;
												send(assignment.id, 'pay');
											}}
										/>
										<Button
											testid="decline-offer"
											strings={(l) => l.page.submission.button.declineClaim}
											active={decliningID !== assignment.id}
											action={() => {
												doneSending();
												return openDecline(assignment.id);
											}}
										/>
									{:else if assignment.offer}
										<Button
											testid="accept-offer"
											strings={opens((l) =>
												invites(role)
													? overCap
														? l.page.submission.button.acceptOfferOverCap
														: l.page.submission.button.acceptOffer
													: overCap
														? l.page.submission.button.approveAnyway
														: l.page.submission.button.approveOffer
											)}
											active={sending?.id !== assignment.id}
											action={() => {
												if (!scholar) return null;
												decliningID = null;
												send(assignment.id, invites(role) ? 'accept' : 'assign');
											}}
										/>
										<Button
											testid="decline-offer"
											strings={(l) => l.page.submission.button.declineOffer}
											active={decliningID !== assignment.id}
											action={() => {
												doneSending();
												return openDecline(assignment.id);
											}}
										/>
									{/if}
								</Row>
								{#if !isClaim(assignment) && assignment.offer}
									{@render assignNote()}
								{/if}
							</td>
						</tr>
						{#if sending?.id === assignment.id && sending.what === 'accept'}
							<tr>
								<td colspan={canSeeBalances ? 6 : 5}>
									<SendEmail
										notices={[offerNotice(paperNames, role.name)]}
										{mail}
										venue={emailVenue}
										strings={(l) =>
											l.page.submission.button[overCap ? 'acceptOfferOverCap' : 'acceptOffer']}
										action={(messages) => handle(db().acceptOffer(assignment.id, messages))}
										close={doneSending}
										testid="accept-offer"
									/>
								</td>
							</tr>
						{:else if sending?.id === assignment.id && sending.what === 'assign'}
							{@render assignRow(
								assignment,
								role,
								(l) => l.page.submission.button[overCap ? 'approveAnyway' : 'approveOffer'],
								'accept-offer'
							)}
						{:else if sending?.id === assignment.id && sending.what === 'pay'}
							{@render payRow(assignment, (l) => l.page.submission.button.payClaim, 'pay-claim')}
						{/if}
						{#if decliningID === assignment.id}
							<tr>
								<td colspan={canSeeBalances ? 6 : 5}>
									<Form>
										<Paragraph
											text={(l) =>
												isClaim(assignment)
													? l.page.submission.declineClaimPrompt
													: l.page.submission.declineOfferPrompt}
										/>
										{#if (declineReasons ?? []).length > 0}
											<div class="decline-choices" role="radiogroup" data-testid="decline-reasons">
												{#each declineReasons ?? [] as reason, index (reason.id)}
													<Radio
														bind:group={declineChoice}
														value={reason.id}
														label={() => reason.text}
														testid="decline-reason-{index}"
													/>
												{/each}
												<Radio
													bind:group={declineChoice}
													value={OWN_REASON}
													label={(l) => l.page.submission.declineOwnReason}
													testid="decline-reason-own"
												/>
											</div>
										{/if}
										<!-- Forms align their children to the start, which shrinks a field to
										     its content; an explanation needs room, so this one spans the form.
										     Only for writing one's own: a venue reason is sent as it is. -->
										{#if writingOwnReason}
											<div class="decline-reason-field">
												<TextField
													bind:text={declineReason}
													strings={(l) => l.page.submission.field.declineReason}
													testid="decline-offer-reason"
													inline={false}
													stretch
													valid={validDeclineReason}
												></TextField>
											</div>
										{/if}
										{#if declineReady}
											<EmailNotice
												notices={[
													declinedNotice(
														isClaim(assignment) ? 'ClaimDeclined' : 'OfferDeclined',
														work,
														role.name,
														assignment.scholar,
														writingOwnReason
															? declineReason.trim()
															: (chosenDeclineReason?.text ?? '')
													)
												]}
												{mail}
												venue={emailVenue}
												bind:messages={declineMessages}
											/>
										{/if}
										<Button
											testid="decline-offer-confirm"
											strings={(l) =>
												isClaim(assignment)
													? l.page.submission.button.confirmDeclineClaim
													: l.page.submission.button.confirmDecline}
											active={declineReady && messagesReady(declineMessages)}
											action={async () => {
												const result = await handle(
													db().declineOffer(
														assignment,
														writingOwnReason || chosenDeclineReason === null
															? declineReason
															: chosenDeclineReason,
														role,
														scholar.id,
														mail === null ? {} : changedMessages(mail, declineMessages)
													)
												);
												if (result !== false) {
													decliningID = null;
													declineChoice = '';
													declineReason = '';
												}
											}}
										/>
									</Form>
								</td>
							</tr>
						{/if}
					{/each}
				{/if}

				<!-- Declined offers, for approvers: who declined and why, so a second approver does
				     not answer the same offer again, and a way to assign the volunteer after all. -->
				{#if declined.length > 0 && isApprover}
					{#each declined as assignment}
						{@const volunteer = getVolunteer(role.id, assignment.scholar)}
						<tr class="declined" data-testid="declined-offer">
							<td>{role.name}</td>
							<td class="unapproved">
								<div class="scholar-cell">
									{@render assignee(assignment.scholar, assignment.scholar !== scholar.id)}
									<Status good={false} label={(l) => l.page.submission.status.declined} />
								</div>
							</td>
							<td>
								{#if assignment.offer}{@render offerAnswer(assignment.id)}{/if}
								{@render expertiseCell(assignment.scholar, volunteer?.expertise)}
							</td>
							{#if canSeeBalances}<td>
									<Tokens amount={getBalance(assignment.scholar)} balance />
								</td>{/if}
							<td>{@render loadIndicator(assignment.scholar, role.id)}</td>
							<td>
								<Row>
									{#if isClaim(assignment)}
										<!-- The claimant said the work is done, so changing one's mind means
										     paying for it, not just assigning them. -->
										<Button
											testid="pay-declined-claim"
											strings={opens((l) => l.page.submission.button.approveDeclinedClaim)}
											active={sending?.id !== assignment.id}
											action={() => send(assignment.id, 'pay')}
										/>
									{:else}
										<Button
											testid="approve-declined-offer"
											strings={opens((l) =>
												invites(role)
													? l.page.submission.button.acceptDeclined
													: l.page.submission.button.approveDeclined
											)}
											active={sending?.id !== assignment.id}
											action={() => send(assignment.id, invites(role) ? 'accept' : 'assign')}
										/>
									{/if}
								</Row>
								{#if !isClaim(assignment)}
									{@render assignNote()}
								{/if}
							</td>
						</tr>
						{#if sending?.id === assignment.id && sending.what === 'accept'}
							<tr>
								<td colspan={canSeeBalances ? 6 : 5}>
									<SendEmail
										notices={[offerNotice(paperNames, role.name)]}
										{mail}
										venue={emailVenue}
										strings={(l) => l.page.submission.button.acceptDeclined}
										action={(messages) => handle(db().acceptOffer(assignment.id, messages))}
										close={doneSending}
										testid="approve-declined-offer"
									/>
								</td>
							</tr>
						{:else if sending?.id === assignment.id && sending.what === 'assign'}
							{@render assignRow(
								assignment,
								role,
								(l) => l.page.submission.button.approveDeclined,
								'approve-declined-offer'
							)}
						{:else if sending?.id === assignment.id && sending.what === 'pay'}
							{@render payRow(
								assignment,
								(l) => l.page.submission.button.approveDeclinedClaim,
								'pay-declined-claim'
							)}
						{/if}
						<!-- The reason gets a row of its own, spanning the table, so a long
						     explanation doesn't widen the Scholar column and reflow every row. -->
						<tr class="declined-reason-row" data-testid="declined-offer-reason">
							<td></td>
							<td colspan={canSeeBalances ? 5 : 4}>
								<div class="decline-explanation">
									{#if assignment.declined_by !== null}
										<span class="declined-by">
											{locale().page.submission.cell.declinedBy}
											<ScholarLink id={assignment.declined_by} />
										</span>
									{/if}
									<blockquote class="decline-reason">{assignment.decline_reason}</blockquote>
								</div>
							</td>
						</tr>
					{/each}
				{/if}
			{/each}
		</Table>

		<!-- Author thanks to reviewers (#22). Encapsulated in its own component so
		     the page stays lean; it renders the author / vetter / recipient views
		     off the RLS-filtered thanks list. -->
		{#if !withdrawn && !rejected}
			<Thanks
				{submission}
				{thanks}
				{isAuthor}
				{isAssigned}
				isVetter={isAdmin || (isEditor ?? false)}
				{mail}
				venue={emailVenue}
				{work}
				{done}
			/>
		{/if}
	</Page>
{/if}

<style>
	.people {
		display: contents;
	}

	/* As the author typed it, line breaks included. */
	.written {
		white-space: pre-line;
		overflow-wrap: anywhere;
	}

	dl {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
		margin: 0;
	}

	dt {
		font-weight: bold;
	}

	dd {
		margin: 0 0 var(--spacing) 0;
		display: flex;
		flex-direction: column;
	}

	.offer-answer {
		margin-block-end: var(--spacing);
	}

	.unapproved {
		font-style: italic;
	}

	.decline-reason-field {
		width: 100%;
	}

	.decline-choices {
		display: flex;
		flex-direction: column;
		align-items: flex-start;
		gap: var(--spacing-half);
	}

	.decline-explanation {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
		max-width: 65ch;
	}

	/* The reason row belongs to the declined row above it, so it takes that row's stripe
	   rather than its own, and drops the gap between them. The pair is always two rows,
	   so the striping of every row after it is unchanged. */
	tr.declined:nth-child(even) + tr.declined-reason-row {
		background: var(--alternating-color);
	}

	tr.declined:nth-child(odd) + tr.declined-reason-row {
		background: none;
	}

	tr.declined-reason-row td {
		padding-top: 0;
	}

	.declined-by {
		font-size: var(--small-font-size);
		color: var(--inactive-color);
	}

	.decline-reason {
		margin: calc(var(--spacing) / 2) 0 0;
		padding-inline-start: var(--spacing);
		border-inline-start: 3px solid var(--inactive-color);
		font-size: var(--small-font-size);
	}

	.assignment-orcid {
		display: flex;
		flex-direction: column;
		align-items: flex-start;
		gap: var(--spacing-half);
		font-size: var(--small-font-size);
		color: var(--inactive-color);
	}

	.assign-note {
		margin: var(--spacing-half) 0 0 0;
		max-width: 22ch;
		font-size: var(--small-font-size);
		color: var(--inactive-color);
	}

	.scholar-cell {
		display: flex;
		flex-direction: column;
		align-items: flex-start;
		gap: var(--spacing-half);
	}

	.blockers {
		margin-block: var(--spacing-half);
		padding-inline-start: var(--spacing);
	}

	/* Who and what on one line, the choice always below it, so every row has the same shape
	   whatever the name's length. */
	.blockers li {
		display: flex;
		flex-direction: column;
		align-items: flex-start;
		gap: var(--spacing-half);
		margin-block-end: var(--spacing);
	}

	.choices {
		display: flex;
		flex-wrap: wrap;
		gap: var(--spacing-half);
	}

	.paid {
		font-style: italic;
	}

	.close-out-sums {
		margin: 0;
	}

	.blockers :global(.token),
	.close-out-sums :global(.token) {
		white-space: nowrap;
	}
</style>
