import type {
	DecisionPreview,
	ReleaseOutcome,
	DecisionText,
	PaperDecision,
	Recommendation,
	WrittenDecision
} from './paperDecisions.js';
import type { MyReview, ReviewVersion, SubmittedReview } from './review.js';
import type { Database } from '#data/database.js';
import type {
	CurrencyFlow,
	CurrencyHealth,
	CurrencyReserve,
	LargestHolder,
	Reciprocity
} from './currencyHealth';
import type { MergerPreview } from './exchange';
import {
	type CurrencyID,
	type CurrencyRow,
	type ExchangeID,
	type ExchangeRow,
	type ConflictRow,
	type ProposalID,
	type ProposalRow,
	type RoleID,
	type ScholarID,
	type ScholarRow,
	type ORCIDProfileRow,
	type PublicORCIDProfile,
	type SupporterID,
	type VenueID,
	type VolunteerID,
	type VolunteerVisibility,
	type VolunteerRow,
	type Response,
	type TokenID,
	type TransactionStatus,
	type TransactionRow,
	type AssignmentID,
	type RoleRow,
	type AssignmentRow,
	type VenueRow,
	type SubmissionID,
	type SubmissionRow,
	type SubmissionStatus,
	type TransactionID,
	type SubmissionTypeID,
	type SubmissionType,
	type CompensationRow,
	type UnmatchedAssignmentID,
	type UnmatchedAssignmentRow,
	type PreferenceLevelID,
	type PreferenceLevelRow,
	type DeclineReasonID,
	type SubmissionAnswerRow,
	type SubmissionDraftID,
	type SubmissionFileID,
	type SubmissionDraftRow,
	type FileFormat,
	type DraftFile,
	type FileKindID,
	type FileKindRow,
	type FileDownload,
	type PaperFile,
	type PaperFilesStatus,
	type DeskRejectRefund,
	type ReviewerLabelSet,
	type AttentionRow,
	type DiscussionOpening,
	type DiscussionState,
	type PaperConversation,
	type PaperMessage,
	type ReviewRevision,
	type ReviewReminder,
	type ReviewReminderKind,
	type ExtensionRequest,
	type PaperInvitation,
	type PendingInvitation,
	type ReviewInvitationID,
	type ReviewInvitationStatus,
	type PDFReportSetting,
	type CheckItemID,
	type CheckItemRow,
	type VenueEmailTemplateRow,
	type PaperCheck,
	type PaperLetter,
	type ReviewQuestionID,
	type ReviewQuestionRow,
	type DecisionOutcome,
	type DecisionPart,
	type DecisionSharing,
	type VenueDecisionID,
	type VenueDecisionRow,
	type SubmissionQuestionID,
	type SubmissionQuestionKind,
	type SubmissionQuestionRow,
	type DeclineReasonRow,
	type VisibleThanks,
	type ThanksID,
	type NotificationSettingRow,
	type ThanksStatus,
	type AccessibilityRequest
} from '../../data/types';
import { getContext, setContext } from 'svelte';
import type Scholar from './Scholar.svelte';
import type {
	AuthError,
	PostgrestError,
	PostgrestResponse,
	PostgrestSingleResponse
} from '@supabase/supabase-js';
import type { EmailType, OptionalEmailType, VenueEmailType, Wording } from '../../email/templates';
import type { EmailMessages, PaperMail } from './paperMail.js';
import type { ORCIDWorkJournal } from './orcidProfile';
import type { NewReviewQuestion } from './reviewForm.js';
import type { Corrections, DraftFields, DraftPerson } from './submissionDraft.js';
import type SupabaseCRUD from './SupabaseCRUD.svelte';
import type {
	AssignmentAwaitingCompensation,
	AssignmentForApproval,
	DevScholar,
	CurrencyHolderCounts,
	ProposalSupporter,
	ScholarInvitee,
	ScholarMatch,
	ScholarTask,
	ScholarVolunteering,
	TokenBalance,
	TransactionListRow,
	VenueCommitment,
	VenueEditor,
	VenueSettingsVolunteer,
	VenueVolunteer,
	DraftSummary
} from './SupabaseCRUD.svelte';

export const DatabaseSymbol = Symbol('database');
export const NullUUID = '00000000-0000-0000-0000-000000000000';

export function getDB(): () => SupabaseCRUD {
	return getContext<() => SupabaseCRUD>(DatabaseSymbol);
}

export function setDB(db: () => SupabaseCRUD) {
	setContext(DatabaseSymbol, db);
}

export type DBError = { message: string; details?: PostgrestError | AuthError };

/** A descriptor of a notification side effect. Carries a pre-localized
 * message so the feedback layer can render it without needing locale
 * access. The CRUD layer (which has locale via this.locale) is responsible
 * for formatting. */
export type Notification = {
	message: string;
	/** Entries sharing a key are one piece of news. When more than a few arrive at once, the
	 * feedback layer posts one banner for the group and counts the rest rather than one banner
	 * each — a call for volunteers to a three-hundred-volunteer role is one thing that happened, not
	 * three hundred. Absent means the entry always stands alone, so a producer that has not
	 * thought about batching behaves exactly as it did before. See
	 * [notifications.ts](./notifications.ts). */
	group?: string;
	/** `message` said of the whole batch, for when this entry's group collapses.
	 *
	 * Still carrying its `{count}` placeholder, which the feedback layer fills once it knows how
	 * many entries the group turned out to have — the producer often cannot know: `inviteToRole`
	 * emits one single-recipient send per invitee, so each entry is built believing it is alone.
	 * The count is the REST of the batch, so 307 recipients read as one name and 306 others.
	 *
	 * Written by the producer rather than assembled by the feedback layer because a plural is
	 * not a suffix: "was emailed" has to become "were emailed", and a producer is also the only
	 * place with locale. Optional — a group without one still collapses, but falls back to
	 * appending a count to the singular message. */
	collapsed?: string;
};

export type Result<Type = undefined> = {
	data?: Type;
	error?: DBError;
	/** Optional notifications produced by the action — emails queued, etc.
	 * The feedback layer renders one banner per entry, except that entries sharing a `group`
	 * collapse into one once there are more than a few of them. */
	notified?: Notification[];
};

/** The result of a read method used by page load functions (#137). Unlike
 * {@link Result}, `data` is always present (it carries the rows, or null when
 * the row is missing or the query failed) so callers can destructure `data`
 * with the same nullability the raw query builder used to give them.
 *
 * Read failures are logged by the implementation AND reported here. Most callers
 * only want `data`, but the two reasons it can be null are not the same answer: a
 * `.maybeSingle()` that finds nothing yields null with no `error`, while a failed
 * query yields null with one. A route that renders "not found" for the first and
 * "something went wrong" for the second needs to tell them apart. */
export type ReadResult<Type> = { data: Type; error?: DBError };

/** What the caller is currently waiting to verify, if anything (#27) — the shape of
 * `public.pending_email_verification`'s jsonb.
 *
 * Deliberately carries no token, no `emails` row id, and no delivery detail; see that
 * function's comment for why each is withheld. `delivery` is the coarse status of the
 * message that carried the link, so the interface can say it never left the building
 * rather than leaving a scholar waiting on mail that was never sent. */
export type PendingEmailVerification =
	| { pending: false }
	| {
			pending: true;
			email: string;
			created_at: string;
			expires_at: string;
			expired: boolean;
			/** When the database's one-minute cooldown lifts, as an instant, so a countdown
			 * targets the same moment the RPC starts accepting again rather than re-deriving
			 * "one minute" here and disagreeing with the database by a second. */
			resend_after: string;
			delivery: 'queued' | 'sent' | 'failed' | 'unknown' | null;
	  };

/** What the call-for-volunteers form knows before it sends anything.
 *
 * `eligible` is how many volunteers would actually receive the message — the same predicate
 * the fan-out uses, which the client cannot reproduce because it cannot see who has a
 * verified address or who has silenced the notice. Counting a role's volunteers here instead
 * would promise a number the feedback banners then contradict.
 *
 * `last_sent` / `last_sender` answer "has a colleague already done this?". There is
 * deliberately no rate limit — an editor decides when their community needs asking — so these
 * inform that judgment rather than gating it. Null when the venue has never asked. */
export type CallForVolunteersStatus = {
	eligible: number;
	last_sent: string | null;
	last_sender: string | null;
};

/** The caller's offer limit for a role: how many of their offers are on submissions still
 * under review, and how many they may have. `offer_limit` is null when the role has no
 * budget. See public._offer_limit. */
export type OfferBudget = { used: number; offer_limit: number | null };

/** What a scholar answers on joining a role: what they can evaluate in it, and the most
 * assignments in it they will take at a time. */
export type RoleAnswers = { expertise: string; papers: number };

/** One row of public.assignment_loads: how many approved, uncompleted assignments a
 * scholar has in a role at a venue, or, when `role` is null, in every other venue
 * (editor seats excluded). Counts are true ones, not limited by what the viewer may
 * see; only the venue's admins and approvers get any rows. */
export type AssignmentLoad = {
	scholar: ScholarID;
	role: RoleID | null;
	count: number;
	/** Invitations to review that they haven't answered, at this venue only. */
	invited: number;
};

/** How many approved assignments a scholar has completed at a venue, in any role. Only
 * the venue's admins and approvers get any rows; see completed_counts. */
export type CompletedCount = { scholar: ScholarID; count: number };

/** The journal titles in a volunteer's ORCID record, for matching against a venue's
 * relevant venues. See src/lib/data/trackRecord.ts. */
export type VolunteerJournals = { scholar: ScholarID; journals: ORCIDWorkJournal[] };

/** What `ensure_scholar` found when asked to repair the caller's own scholar row.
 * `orcid_conflict` is the one that needs a person: another scholar row already holds
 * this account's ORCID iD, so two accounts are claiming one researcher. */
/** A scholar as a list renders them: who they are, plus the mirrored ORCID columns that
 * fit in a table cell. `orcid_profiles` is null when RR has not read their record, which
 * is the common case on a cold cache and must render as nothing. */
export type ScholarCard = Pick<ScholarRow, 'id' | 'name' | 'orcid'> & {
	orcid_profiles: Pick<
		ORCIDProfileRow,
		| 'employment_role'
		| 'employment_organization'
		| 'keywords'
		| 'work_count'
		| 'work_first_year'
		| 'work_last_year'
		| 'fetched_at'
	> | null;
};

/** The mirror's operational state.
 *
 * `rate_limited` counts the last seven days and is the number that matters: ORCID's
 * anonymous budget is 25k reads a day shared across an egress IP, and a non-zero count here
 * is the signal to register an API client (#173). `failed` cannot answer that on its own,
 * because it counts 500s and timeouts too. */
export type ORCIDMirrorHealth = {
	/** Scholars who have an ORCID iD at all — the denominator. */
	scholars: number;
	read: number;
	never_read: number;
	pending: number;
	not_found: number;
	failed: number;
	rate_limited: number;
	/** The least recently refreshed profile, or null when none has been read. */
	oldest_read: string | null;
};

export type EnsureScholarOutcome = 'exists' | 'created' | 'orcid_conflict' | 'no_account';

export type Charge = { scholar: string; payment: number | undefined };

export type ImportedSubmission = {
	title: string;
	externalID: string;
	previousID: string | null;
	expertise: string | null;
	submission_type: SubmissionTypeID;
	note: string | null;
	/** Who to seat on this submission and in which role, already resolved from
	 * whatever names the CSV wrote — one entry per role that named somebody.
	 * Empty when the row names nobody.
	 *
	 * At most one entry per role, and at most one in a priority-0 role: both are
	 * refused by the database, not merely by the form. The keys are the RPC's own,
	 * so this passes through without re-mapping.
	 *
	 * A name that matched nobody is passed as `name` instead of `person`, and kept
	 * as an unmatched assignment for an approver to match once that person joins. */
	people: ({ person: ScholarID; person_role: RoleID } | { name: string; person_role: RoleID })[];
};

export type BulkImportResult = {
	submissionIDs: SubmissionID[];
	transactionID: TransactionID | null;
	mintAmount: number;
	/** How many of the submitted rows were already at the venue and so were not
	 * written. Counted by the database rather than the form, so it also covers rows
	 * the form did not know about -- a page left open while somebody else imported. */
	skipped: number;
	/** How many submissions each scholar was seated on, so the import can tell
	 * each of them what they now hold in one message rather than one per row.
	 * Distinct submissions, not assignments: one row can seat the same person twice --
	 * the venue's sole editor, also named in the file for another role -- and the
	 * message this feeds counts papers, not seats (#181). */
	seatedBy: Record<ScholarID, number>;
	/** How many named people matched nobody and are kept as unmatched assignments. */
	unmatched: number;
};

/** An email a bulk action would send: how many of it, and the details of the first. */
export type BulkEmail = { event: VenueEmailType; count: number; args: string[] };

/** What matchAssignments did: the submissions the scholar is now assigned to, and how
 * many of the name's rows were left alone because the scholar is an author of, or
 * conflicted on, the submission, or because someone else already holds the role. */
/** What the batch payment check reads for a list of manuscript IDs: the submissions
 * found, the status of each of their charges, and the authors who were charged, so
 * whoever has not paid can be named and written to. */
export type SubmissionPayments = {
	submissions: Pick<
		SubmissionRow,
		'id' | 'venue' | 'externalid' | 'title' | 'imported' | 'authors' | 'transactions'
	>[];
	transactions: Pick<TransactionRow, 'id' | 'status'>[];
	authors: Pick<ScholarRow, 'id' | 'name' | 'email'>[];
};

export type MatchAssignmentsResult = { matched: SubmissionID[]; skipped: number };

/** One line of an assign-from-a-list: a manuscript ID, and either the scholar the form
 * resolved the written name or email to, or the written name when it matched nobody. */
export type ListAssignment = { externalid: string } & ({ person: ScholarID } | { name: string });

/** What public.assign_submissions said about one line. See the function for each verdict. */
export type ListAssignmentVerdict =
	| 'missing'
	| 'duplicate'
	| 'done'
	| 'recused'
	| 'not_volunteer'
	| 'author'
	| 'conflicted'
	| 'already'
	| 'held'
	| 'unpaid'
	| 'unchecked'
	| 'invite'
	| 'waiting'
	| 'ready'
	| 'keep'
	| 'seated'
	| 'kept';

export type ListAssignmentRow = {
	externalid: string;
	submission: SubmissionID | null;
	title: string | null;
	verdict: ListAssignmentVerdict;
	/** Who already holds the seat, when the verdict is `held`. */
	holder: ScholarID | null;
};

/** What assign_submissions did, or with a dry run would do: a verdict per line, in order,
 * how many were seated and kept, and how many submissions each scholar was seated on. */
export type AssignFromListResult = {
	rows: ListAssignmentRow[];
	seated: number;
	seatedBy: Record<ScholarID, number>;
	kept: number;
	skipped: number;
};

/** A scholar who may be the person an import named, with what tells same-named people
 * apart. `email` is their verified address, if any. */
export type UnmatchedNameScholar = {
	id: ScholarID;
	name: string | null;
	orcid: string | null;
	email: string | null;
};

/** A non-editor assignment that is approved but not yet completed, returned
 * by markSubmissionDone when the submission can't be completed yet. */
export type SubmissionBlocker = {
	assignment_id: AssignmentID;
	role_id: RoleID;
	role_name: string;
	scholar_id: ScholarID;
};

/** Who gets what if a paper is rejected without review: each author who paid, what they paid and
 * how much of it a partial refund keeps; and its editor, and what they are paid. */
export type RejectionShare = {
	/** Null for an author whose name the viewer may not see. */
	scholar: ScholarID | null;
	is_editor: boolean;
	/** Null for an editor whose pay isn't set, which has to be fixed first. */
	amount: number | null;
	kept: number | null;
};

/** What rejecting a paper did: where the authors' tokens went, and whether the venue lacked the
 * tokens to pay its editor, who then closes it out later. */
export type RejectionOutcome = { tokens: WithdrawnTokens; unpaid: boolean };

/** The three branches of the mark_submission_done RPC outcome. */
export type MarkSubmissionDoneOutcome =
	| { status: 'completed'; total_amount: number; recipients: ScholarID[] }
	| { status: 'blocked'; blockers: SubmissionBlocker[] }
	| { status: 'insufficient'; shortfall: number; total_amount: number };

/** What a bulk action said about one submission. See public.close_submissions,
 * public.set_submissions_open_to_volunteers and public.delete_submissions for each. */
/** One of the authors of a paper reviewed here. Someone without an account has no `scholar`. */
export type SubmissionPerson = {
	position: number;
	scholar: ScholarID | null;
	name: string;
	email: string | null;
	affiliation: string;
	id: SubmissionPersonID;
	/** They said they didn't write it. This and the rest are null for a viewer who is neither an
	 * author nor an editor. */
	disowned: boolean | null;
	/** Whether they are who submitted the paper. */
	submitted: boolean | null;
	/** When someone without an account was last emailed a link to join, whether it has expired, and
	 * what became of that email. */
	invited_at: string | null;
	invitation_expired: boolean | null;
	delivery: string | null;
};
export type SubmissionPersonID = string;

/** What became of the tokens paid for a withdrawn paper: returned, waiting for an admin to approve
 * the refund, kept by the venue because someone had been assigned, or none were paid. */
export type WithdrawnTokens = 'returned' | 'waiting' | 'kept' | 'none';

/** A change to a paper's authors, proposed after it was submitted. */
export type AuthorChange = {
	id: AuthorChangeID;
	/** Null for an author when an editor made the change, since that names the editor. */
	proposer: ScholarID | null;
	reason: string;
	previous: ListedAuthor[];
	people: ListedAuthor[];
	status: Database['public']['Enums']['author_change_status'];
	response: string;
	created_at: string;
	decided_at: string | null;
};
export type AuthorChangeID = string;

/** An author on a proposed list. `id` is their entry on the paper now, if they have one. */
export type ListedAuthor = Omit<DraftPerson, 'payment'> & { id: SubmissionPersonID | null };

/** What a link inviting a co-author can still do. */
export type AuthorshipState = 'open' | 'linked' | 'declined' | 'expired' | 'invalid' | 'already';

/** What the page such a link opens says. The paper is named only while the link is open. */
export type AuthorshipInvitation = {
	state: AuthorshipState;
	title: string | null;
	venue: string | null;
	/** The name they were listed under */
	name: string | null;
	submitter: string | null;
};

/** What an invitation to review says to the person invited. Once it isn't open, only `state` and,
 * if they accepted, `path`. */
export type ReviewInvitation = {
	/** `invalid` and `already` are only of an emailed link: one we don't know, and one that someone
	 * already on the paper tried to accept. */
	state: ReviewInvitationStatus | 'invalid' | 'already';
	/** To the paper, for the account that accepted */
	path: string | null;
	/** Who an emailed link was sent to */
	name: string | null;
	title: string;
	abstract: string;
	expertise: string | null;
	venue: string;
	/** Markdown, or empty when the venue has written none */
	policies: string;
	role: string;
	role_description: string;
	reply_by: string;
	due_at: string;
	/** In tokens. Null when the venue pays nobody or hasn't said. */
	pay: number | null;
	/** Whether those in this role share that pay */
	shares_pay: boolean;
	/** Null when the role isn't told who they are */
	authors: string[] | null;
};

export type BulkSubmissionVerdict =
	| 'missing'
	| 'unpaid'
	| 'unchecked'
	| 'recused'
	| 'done'
	| 'unpriced'
	/** A review of it is still to be accepted or withheld */
	| 'unanswered'
	/** It is reviewed here, and its authors haven't been sent a decision */
	| 'undecided'
	| 'closed'
	| 'updated'
	| 'charged'
	| 'paid'
	| 'deleted'
	| 'short'
	| 'withdrawn'
	| 'rejected'
	| 'decided'
	| 'refunded';

export type BulkSubmissionRow = {
	submission: SubmissionID;
	/** Null when the submission is not at the venue. */
	externalid: string | null;
	verdict: BulkSubmissionVerdict;
};

/** The outcome of a bulk close: every row's verdict, or, when the reserve could not cover
 * the editors' pay, the shortfall and nothing closed. */
export type CloseSubmissionsOutcome =
	| {
			status: 'completed';
			rows: BulkSubmissionRow[];
			/** How many payouts were made, and how many tokens they came to. */
			paid: { people: number; tokens: number };
			/** How many unpaid seats were removed; each person was told. */
			removed: number;
	  }
	| { status: 'insufficient'; shortfall: number; total_amount: number; rows: BulkSubmissionRow[] };

/** What an admin can change about a kind of file. */
export type FileKindChange = Partial<
	Pick<FileKindRow, 'name' | 'guidance' | 'formats' | 'max_mb' | 'required' | 'audience'>
>;

/** This abstract class defines an interface for database access. It's useful for defining mocks as well as enables us to change databases if necessary. */
export default abstract class CRUD {
	/** Insert a new submission in the database and return a list of transaction ids that paid for it. */
	abstract createSubmission(
		creator: ScholarID,
		title: string,
		expertise: string,
		venue: VenueID,
		externalID: string,
		previousID: string | null,
		previous: SubmissionID | null,
		submission_type: SubmissionTypeID,
		charges: Charge[],
		note: string | null
	): Promise<Result<SubmissionID>>;

	/** Atomically insert a batch of free imported submissions and a single proposed
	 * mint transaction sized to the sum of each submission's type cost. The
	 * minter approves the transaction separately to fund reviewer compensation. */
	abstract bulkImportSubmissions(
		venue: VenueID,
		submissions: ImportedSubmission[],
		importNote: string | null,
		/** Whoever is assigning, named in the notice as the person to ask. */
		assigner: ScholarID | null,
		messages?: EmailMessages
	): Promise<Result<BulkImportResult>>;

	abstract updateSubmissionType(
		submissionID: SubmissionID,
		submissionTypeID: SubmissionTypeID
	): Promise<Result>;

	/** Given a submission ID, update it's data. */
	abstract updateSubmissionExpertise(
		submissionID: SubmissionID,
		expertise: string | null
	): Promise<Result>;

	abstract updateSubmissionTitle(submissionID: SubmissionID, title: string | null): Promise<Result>;

	abstract updateSubmissionNote(submissionID: SubmissionID, note: string | null): Promise<Result>;
	/** Correct a submission's manuscript ID, trimmed. One another submission at the venue
	 * already has is refused. */
	abstract updateSubmissionExternalID(
		submissionID: SubmissionID,
		externalID: string
	): Promise<Result>;
	/** Correct a submission's previous manuscript ID, blank for none. When it names a
	 * submission at the same venue, that submission becomes its on-platform predecessor;
	 * otherwise any earlier link is cleared, so it never outlives a corrected ID. */
	abstract updateSubmissionPrevious(
		submissionID: SubmissionID,
		venue: VenueID,
		previousID: string
	): Promise<Result>;

	/** Close or reopen volunteering for a submission that is still under review. Authorized for
	 * anyone who may approve volunteers for the submission: a venue admin, its editor, or the
	 * holder of an offer-approving role seated on it. Existing offers are untouched; closing
	 * only blocks new ones. */
	abstract updateSubmissionOffersClosed(
		submissionID: SubmissionID,
		closed: boolean
	): Promise<Result>;

	/** Mark a submission as done. Authorized for priority-0 editors only.
	 * Validates that every non-editor approved assignment is already
	 * compensated, then atomically compensates every uncompleted priority-0
	 * editor assignment on the submission and flips the status. Returns
	 * structured information about blockers, insufficient funds, or success
	 * via the notification facility. Reopening is forbidden by design. */
	abstract markSubmissionDone(
		submissionID: SubmissionID,
		/** Emails to send in other words, this once */
		messages?: EmailMessages
	): Promise<Result<MarkSubmissionDoneOutcome>>;

	/** Close a submission out: pay each assignment in `pay`, remove each in `remove`, and
	 * mark it done, atomically. Authorized for priority-0 editors only. Together the two
	 * lists must name exactly the approved, uncompensated non-editor assignments, so the
	 * editor decides about each one rather than waiting for its scholar to request
	 * compensation. A short reserve pays nobody and proposes one mint for the whole
	 * shortfall, as markSubmissionDone does. Each scholar removed is emailed, naming the
	 * caller, so they can say so if the work was in fact done. */
	abstract closeSubmission(
		submissionID: SubmissionID,
		pay: AssignmentID[],
		remove: AssignmentID[],
		/** Emails to send in other words, this once */
		messages?: EmailMessages
	): Promise<Result<MarkSubmissionDoneOutcome>>;

	/** Close many submissions out at once, for a venue's admins and top-role holders,
	 * seated or not. Every approved, unpaid non-editor seat is removed; with `payEditors`
	 * the editor seats are paid as markSubmissionDone pays them, otherwise they are removed
	 * too and nobody is paid. A short reserve closes nothing and proposes one mint for the
	 * batch. Everyone paid or removed, and each paper's authors, are told, as a single
	 * close-out tells them. */
	abstract closeSubmissions(
		venue: VenueID,
		submissions: SubmissionID[],
		payEditors: boolean,
		messages?: EmailMessages
	): Promise<Result<CloseSubmissionsOutcome>>;

	/** Open or close it to volunteers on many submissions under review. Admins and top-role holders. */
	abstract setSubmissionsOpenToVolunteers(
		venue: VenueID,
		submissions: SubmissionID[],
		open: boolean
	): Promise<Result<BulkSubmissionRow[]>>;

	/** Return what authors paid for these submissions and delete them, skipping any someone
	 * has been paid for work on. Admins and top-role holders. */
	abstract refundSubmissions(
		venue: VenueID,
		submissions: SubmissionID[],
		/** Emails to send in other words, this once */
		messages?: EmailMessages
	): Promise<Result<BulkSubmissionRow[]>>;

	/** Delete submissions nothing has been charged or paid on. Admins and top-role holders. */
	abstract deleteSubmissions(
		venue: VenueID,
		submissions: SubmissionID[]
	): Promise<Result<BulkSubmissionRow[]>>;

	/** Check that every charge names a scholar, and that the submitter holds enough of the
	 * currency for their own. True if so, false if the submitter is short, and an error if
	 * somebody can't be found.
	 *
	 * Says nothing about whether a co-author can pay. Balances are private (#109), and any
	 * answer about somebody else's, asked often enough, gives it away. Nor does submitting
	 * need one: a co-author's charge waits for their approval. */
	abstract verifyCharges(
		charges: Charge[],
		currency: CurrencyID,
		submitter: ScholarID
	): Promise<Result<boolean>>;

	abstract registerScholar(scholar: ScholarRow): Scholar;

	abstract findScholar(emailOrORCID: string): Promise<Result<ScholarID | undefined>>;
	/** Of the given email addresses, those that belong to no scholar. Matches on the
	 * verified contact email alone, exactly as approve_venue_proposal does, so what a
	 * proposal form reports and what approval will actually resolve cannot disagree. */
	abstract findUnknownAddresses(addresses: string[]): Promise<ReadResult<string[]>>;
	/** Which scholar, if any, each of the given email addresses or ORCID iDs names,
	 * keyed by the exact text that was given. One query for the whole list, so a form
	 * can say who it is about to invite — and which entries name nobody — before
	 * anything is sent.
	 *
	 * Unlike findUnknownAddresses, this matches ORCID iDs as well as verified contact
	 * addresses, because the invite field offers a scholar found either way and
	 * create_volunteer cares only which scholar was chosen. It used to be inviteToRole's
	 * own lookup, so that a preview and the invitation could not disagree about who an
	 * address named; the invitation now takes scholars rather than text, so there is
	 * nothing left to disagree with — this resolves the field, and the field's answer is
	 * what gets sent.
	 *
	 * Matching is exact, including case, for the reason addresses.ts gives: the
	 * invitation matches exactly too, so folding case here would report an address as
	 * known that the invitation would then reject. An entry that matched nobody is
	 * absent from the map rather than present with a null. */
	abstract findScholarsByAddresses(
		emailsOrORCIDs: string[]
	): Promise<ReadResult<Map<string, ScholarInvitee>>>;
	/** Up to three scholars whose name contains the query, for picking a
	 * co-author whose ORCID the submitter doesn't know. */
	abstract findScholarsByName(query: string): Promise<ReadResult<ScholarMatch[]>>;
	/** Every scholar, for the local-only sign-in list on /login. */
	abstract getScholarsForDevSignIn(): Promise<ReadResult<DevScholar[] | null>>;

	/** Given a scholar ID, get information about the scholar, except the scholar's transactions */
	abstract getScholar(scholarID: ScholarID): Promise<Scholar | null>;

	/** Update scholar's name */
	abstract updateScholarName(id: ScholarID, name: string): Promise<Result>;

	/** Update scholar's availabilty */
	abstract updateScholarAvailability(id: ScholarID, available: boolean): Promise<Result>;

	/** Update scholar's reviewing status. */
	abstract updateScholarStatus(id: ScholarID, status: string): Promise<Result>;
	/** Set the topics or methods the scholar says they can evaluate. Either restarts the
	 * reminder clock, as editing the status does, since both are their reviewing profile. */
	abstract updateScholarExpertise(
		id: ScholarID,
		field: 'topics' | 'methods',
		text: string
	): Promise<Result>;

	/** Which optional notices this scholar has silenced. Only their own rows are readable,
	 * so this returns nothing for anyone else's profile — the preference is deliberately
	 * private, unlike the rest of a scholar's metadata. An absent row means the default,
	 * which is on. */
	abstract getNotificationSettings(
		scholar: ScholarID
	): Promise<ReadResult<NotificationSettingRow[] | null>>;

	/** Turn one optional notice on or off for this scholar. Only templates marked
	 * `optional` in the email registry can be silenced; consequential mail — a charge, a
	 * decline, a verification — carries no such flag and has no setting. */
	abstract updateNotificationSetting(
		scholar: ScholarID,
		event: OptionalEmailType,
		enabled: boolean
	): Promise<Result>;

	/** Begin/resend/change contact-email verification for the current scholar (#27).
	 * Records a pending candidate + token and queues a verification link to `email`,
	 * entirely inside the database — the raw token is never returned to the client, and
	 * the caller supplies neither the message body nor the link's origin. The link is
	 * valid for 24 hours. Token consumption happens in the verify route's server load
	 * (see src/routes/[[lang]]/verify/[token]) via the anon-callable verify_email RPC.
	 *
	 * This is also the resend path: the database upserts on the scholar's primary key,
	 * so calling it again with the same address replaces the token and restarts the
	 * clock. It refuses a second call within a minute of the last one. */
	abstract requestEmailVerification(email: string): Promise<Result>;

	/** What, if anything, the current scholar is waiting to verify (#27). Used by load
	 * functions to render the pending notice and the resend button; the database is the
	 * only place this state exists, since email_verifications is unreadable directly. */
	abstract getPendingEmailVerification(): Promise<ReadResult<PendingEmailVerification | null>>;

	/** Export everything the platform holds about a scholar, as one JSON document.
	 * A scholar may export themselves; a steward may export on their behalf for a
	 * request that arrives out of band. Fulfils the portability half of the terms
	 * (page.terms.paragraph.rights). */
	abstract exportScholarData(scholar: ScholarID): Promise<Result<unknown>>;

	/** Erase a scholar: destroy every field that identifies them, keeping the row
	 * as an anonymous tombstone. Deletion is not possible — fourteen tables
	 * reference scholars(id), including transactions.creator, which is NOT NULL —
	 * and would in any case destroy records belonging to other people. The erasure
	 * is recorded in `erasures` so it can be re-applied after a restore. */
	abstract eraseScholar(scholar: ScholarID): Promise<Result>;

	/** Promote or demote a steward. `steward` is privilege-bearing and no client role
	 * may write it — the UPDATE grant on `scholars` omits the column — so this goes
	 * through the set_steward RPC, which is SECURITY DEFINER and gated on isSteward().
	 * Resolves to `false` when the scholar already had the requested status, which is
	 * reported rather than raised. Nobody may demote themselves, and the last steward
	 * may not be demoted at all: with the RPC as the only path to the column, a
	 * platform with no stewards could never appoint one again. */
	abstract setSteward(scholar: ScholarID, steward: boolean): Promise<Result<boolean>>;

	/** Promote whoever holds this email address or ORCID iD, resolving them first so a
	 * steward can type an address rather than a uuid — the same shape as adding a
	 * currency minter. There is no `removeSteward(emailOrORCID)` twin: demotion
	 * happens from a list that already carries the scholar's id. */
	abstract addSteward(emailOrORCID: string): Promise<Result<ScholarID>>;

	/** Propose a venue */
	abstract proposeVenue(
		scholar: ScholarID,
		venue: string,
		url: string,
		editors: string[],
		currency: CurrencyID | null,
		minters: string[],
		size: number,
		message: string,
		paymentFree?: boolean
	): Promise<Result<ProposalID>>;

	abstract editVenueProposalTitle(venue: ProposalID, title: string): Promise<Result>;
	abstract editVenueProposalCensus(venue: ProposalID, census: number): Promise<Result>;
	abstract editVenueProposalEditors(venue: ProposalID, editors: string[]): Promise<Result>;
	abstract editVenueProposalURL(venue: ProposalID, url: string): Promise<Result>;

	/** Delete a proposal venue */
	abstract deleteVenueProposal(proposal: ProposalID): Promise<Result>;

	/** Approval a venue proposal */
	abstract approveVenueProposal(proposal: ProposalID): Promise<Result<string>>;

	/** Add support for a proposal */
	abstract addVenueProposalSupporter(
		scholar: ScholarID,
		proposal: ProposalID,
		message: string
	): Promise<Result>;

	abstract editVenueProposalSupport(support: SupporterID, message: string): Promise<Result>;
	abstract deleteVenueProposalSupport(support: SupporterID): Promise<Result>;

	abstract updateCurrencyName(id: CurrencyID, name: string): Promise<Result>;
	abstract updateCurrencyDescription(id: CurrencyID, description: string): Promise<Result>;
	/** Set the healthy range of submissions affordable per active scholar. Minters only. */
	abstract updateCurrencyTargets(id: CurrencyID, min: number, max: number): Promise<Result>;

	abstract editVenueDescription(id: VenueID, description: string): Promise<Result>;
	/** Reword one of the venue's expertise questions, or restore the default with null. */
	abstract editVenueExpertisePrompt(
		id: VenueID,
		which: 'role' | 'offer',
		prompt: string | null
	): Promise<Result>;
	abstract editVenueAdmins(
		id: VenueID,
		admins: string[],
		messages?: EmailMessages
	): Promise<Result>;
	abstract addVenueAdmin(
		id: VenueID,
		emailOrORCID: string,
		messages?: EmailMessages
	): Promise<Result>;
	abstract editVenueTitle(id: VenueID, title: string): Promise<Result>;
	/** Set or change the venue's short display name — the one the venue bar shows when the
	 * full title would not fit. Empty means the venue has not chosen one, and the title is
	 * shown instead; nothing about it is unique, so unlike an address it cannot be taken. */
	abstract editVenueShortTitle(id: VenueID, shortTitle: string): Promise<Result>;
	abstract editVenueURL(id: VenueID, url: string): Promise<Result>;
	/** Set or clear (null) the address of the venue's reviewing system. */
	abstract editVenueReviewSystemURL(id: VenueID, url: string | null): Promise<Result>;
	/** Set where replies to email about the venue go. With none, they go to its first admin with
	 * a verified address. */
	abstract editVenueReplyEmails(id: VenueID, emails: string[]): Promise<Result>;
	/** Set the venues whose publications signal fit here: one per element, each a
	 * comma-separated list of that venue's names. See src/lib/data/trackRecord.ts. */
	abstract editVenueRelevantVenues(id: VenueID, venues: string[]): Promise<Result>;
	/** Set or clear (null) the venue's default editor, who is seated on each new submission
	 * when several editors could take it. Must be an accepted, active volunteer in the venue's
	 * top-priority role; see public._choose_editor. */
	abstract editVenueDefaultEditor(id: VenueID, scholar: ScholarID | null): Promise<Result>;
	/** Set or change the venue's web address. Changing one releases the old address
	 * immediately: nothing reserves it, nothing redirects from it, and every link that
	 * used it breaks. The interface warns before doing it. */
	abstract editVenueSlug(id: VenueID, slug: string, messages?: EmailMessages): Promise<Result>;
	abstract editVenueInactive(
		id: VenueID,
		inactive: string | null,
		messages?: EmailMessages
	): Promise<Result>;
	abstract editVenueAnonymousAssignments(id: VenueID, anonymous: boolean): Promise<Result>;
	/** Toggle whether author thank-you notes to reviewers require vetting. */
	abstract editVenueVetThanks(id: VenueID, vet: boolean): Promise<Result>;
	abstract editVenueWelcomeAmount(id: VenueID, amount: number): Promise<Result>;
	abstract editVenuePaymentFree(id: VenueID, paymentFree: boolean): Promise<Result>;
	/** Let a venue host reviewing here, or stop it (#59). Stewards only. Stopping also turns
	 * hosting off for the venue's new papers. */
	abstract setVenueHostingEnabled(id: VenueID, enabled: boolean): Promise<Result>;
	/** Choose whether a venue's new papers are reviewed here or in its own system. Admins only,
	 * and only once a steward has enabled it, a manuscript ID pattern is set, and two people
	 * could cover for each other. */
	abstract setVenueHostsReviews(id: VenueID, hosts: boolean): Promise<Result>;
	/** The people who could handle any paper at a venue: its admins and active editors. Empty
	 * for anyone but the venue's admins and stewards. */
	abstract getVenueCover(
		id: VenueID
	): Promise<ReadResult<Pick<ScholarRow, 'id' | 'name'>[] | null>>;
	/** Set or clear (null) how hosted papers are numbered; see validManuscriptIDPattern. */
	abstract editVenueManuscriptIDPattern(id: VenueID, pattern: string | null): Promise<Result>;
	/** What reports on authors' PDFs ask of them. */
	abstract editVenuePDFReports(id: VenueID, reports: PDFReportSetting): Promise<Result>;
	/** What authors get back when a paper is rejected without review, unless its editor says otherwise. */
	abstract editVenueDeskRejectRefund(id: VenueID, refund: DeskRejectRefund): Promise<Result>;
	/** Where the labels that stand in for reviewers' names come from. */
	abstract editVenueReviewerLabelSet(id: VenueID, set: ReviewerLabelSet): Promise<Result>;
	/** Whether reviewers see each other's names. */
	abstract editVenueReviewersNamed(id: VenueID, named: boolean): Promise<Result>;
	/** Whether reviewers see each other's reviews only after a decision. */
	abstract editVenueReviewsSeparate(id: VenueID, separate: boolean): Promise<Result>;
	/** When a paper's reviewers can talk to each other. */
	abstract editVenueDiscussionOpens(id: VenueID, opens: DiscussionOpening): Promise<Result>;
	/** What a paper's reviewers can read once it's decided. */
	abstract editVenueDiscussAfterDecision(id: VenueID, on: boolean): Promise<Result>;
	abstract editVenueReviewersSee(id: VenueID, sharing: DecisionSharing): Promise<Result>;
	/** How many days people have to answer an invitation to review. */
	abstract editVenueReplyDays(id: VenueID, days: number): Promise<Result>;
	/** What reviewers agree to, in Markdown. */
	abstract editVenueReviewingPolicies(id: VenueID, policies: string): Promise<Result>;
	/** Whether review of a hosted paper waits until every author has paid. */
	abstract editVenueReviewWaitsForPayment(id: VenueID, waits: boolean): Promise<Result>;
	abstract editVenueTransactionReminderFrequency(id: VenueID, days: number): Promise<Result>;

	abstract createRole(id: VenueID, name: string): Promise<Result<RoleRow>>;
	abstract editRoleName(id: RoleID, name: string): Promise<Result>;
	abstract editRoleDescription(id: RoleID, description: string): Promise<Result>;
	abstract editRoleInvited(id: RoleID, on: boolean): Promise<Result>;
	abstract editRoleTakesOffers(id: RoleID, volunteering: boolean): Promise<Result>;
	abstract editRoleAnonymousAuthors(id: RoleID, anonymous: boolean): Promise<Result>;
	/** Whether the role's holders on one submission share its compensation. */
	abstract editRoleSharesCompensation(id: RoleID, shares: boolean): Promise<Result>;
	abstract editRoleApprover(id: RoleID, approver: RoleID | null): Promise<Result>;
	abstract editRoleDesiredAssignments(id: RoleID, desired: number): Promise<Result>;
	/** The most submissions each volunteer may volunteer for in this role, or null for no limit. */
	abstract editRoleMaxOffers(id: RoleID, max: number | null): Promise<Result>;
	/** How many days someone in this role usually has to review a paper reviewed here. */
	abstract editRoleDueDays(id: RoleID, days: number): Promise<Result>;
	/** How many people a paper reviewed here needs in this role, below which its editors are told. */
	abstract editRolePeopleNeeded(id: RoleID, people: number): Promise<Result>;
	/** What people in a role do about the decision on a paper reviewed here. */
	abstract editRoleDecisionPart(id: RoleID, part: DecisionPart): Promise<Result>;
	/** Who may see this role's volunteers. Inert while the role is invite-only or at
	 * priority 0 — see the volunteers SELECT policy for why those are exempt. */
	abstract editRoleVolunteerVisibility(
		id: RoleID,
		visibility: VolunteerVisibility
	): Promise<Result>;
	abstract reorderRole(
		role: RoleRow,
		roles: RoleRow[],
		direction: -1 | 1,
		messages?: EmailMessages
	): Promise<Result>;
	abstract deleteRole(id: RoleID, messages?: EmailMessages): Promise<Result>;

	abstract createSubmissionType(
		venue: VenueID,
		name: string,
		description: string,
		revision: SubmissionTypeID | null,
		cost?: number
	): Promise<Result<SubmissionType>>;

	abstract editSubmissionType(
		id: SubmissionTypeID,
		name: string,
		description: string,
		revision: SubmissionTypeID | null
	): Promise<Result>;

	/** Set the cost, in the venue's currency, to submit a manuscript of this type. */
	abstract editSubmissionTypeCost(id: SubmissionTypeID, cost: number): Promise<Result>;

	abstract deleteSubmissionType(id: SubmissionTypeID): Promise<Result>;

	abstract createCompensation(
		submission_type: SubmissionTypeID,
		role: RoleID,
		amount: number | null,
		rationale: string
	): Promise<Result<CompensationRow>>;

	abstract editCompensation(
		submission_type: SubmissionTypeID,
		role: RoleID,
		amount: number | null,
		rationale: string
	): Promise<Result>;

	abstract createVolunteer(
		inviter: ScholarID,
		scholarid: ScholarID,
		roleid: RoleID,
		accepted: boolean,
		compensate: boolean,
		papers: number | null,
		/** What the scholar can evaluate in the role. Required, with papers, when a scholar
		 * joins themselves; staff seating someone else leave both for them to answer. */
		expertise?: string | null
	): Promise<Result<string>>;

	abstract updateVolunteerActive(id: VolunteerID, active: boolean): Promise<Result>;
	/** Mark ANOTHER scholar's accepted volunteer record inactive, for a venue admin or a
	 * holder of the venue's top-priority role. Deactivates rather than deletes, as stopping
	 * does, because the record is what keeps the welcome grant one-time; the volunteer may
	 * resume afterwards. The volunteer is emailed, and the venue told as for a pause. */
	abstract removeVolunteer(id: VolunteerID, messages?: EmailMessages): Promise<Result>;
	abstract updateVolunteerExpertise(id: VolunteerID, expertise: string): Promise<Result>;
	abstract updateVolunteerPapers(id: VolunteerID, papers: number | null): Promise<Result>;

	/** Create a new preference level for a venue. New levels are appended after the
	 * highest current rank. */
	abstract createPreferenceLevel(
		venue: VenueID,
		label: string
	): Promise<Result<PreferenceLevelRow>>;
	abstract editPreferenceLevelLabel(id: PreferenceLevelID, label: string): Promise<Result>;
	/** Swap the ranks of the level and its neighbor in the given direction. */
	abstract reorderPreferenceLevel(
		level: PreferenceLevelRow,
		levels: PreferenceLevelRow[],
		direction: -1 | 1
	): Promise<Result>;
	abstract deletePreferenceLevel(id: PreferenceLevelID): Promise<Result>;
	/** Create a new decline reason for a venue, appended after the highest current rank. */
	// What a venue that reviews papers here asks its authors (#59).
	abstract createSubmissionQuestion(
		venue: VenueID,
		kind: SubmissionQuestionKind,
		prompt: string,
		options: string[]
	): Promise<Result<SubmissionQuestionRow>>;
	abstract editSubmissionQuestion(
		id: SubmissionQuestionID,
		change: Partial<Pick<SubmissionQuestionRow, 'prompt' | 'options' | 'required' | 'audience'>>
	): Promise<Result>;
	/** Move a question one place earlier (-1) or later (1) among its venue's. */
	abstract reorderSubmissionQuestion(
		question: SubmissionQuestionRow,
		questions: SubmissionQuestionRow[],
		direction: -1 | 1
	): Promise<Result>;
	abstract deleteSubmissionQuestion(id: SubmissionQuestionID): Promise<Result>;
	// What it asks its reviewers, with a form for each role (#296).
	/** Add questions to the end of a role's form, all or none of them. */
	abstract createReviewQuestions(
		role: Pick<RoleRow, 'id' | 'venueid'>,
		questions: NewReviewQuestion[]
	): Promise<Result>;
	abstract editReviewQuestion(
		id: ReviewQuestionID,
		change: Partial<Omit<ReviewQuestionRow, 'id' | 'venueid' | 'roleid' | 'kind' | 'created_at'>>
	): Promise<Result>;
	/** Move a question one place earlier (-1) or later (1) in its form. */
	abstract reorderReviewQuestion(
		question: ReviewQuestionRow,
		form: ReviewQuestionRow[],
		direction: -1 | 1
	): Promise<Result>;
	abstract deleteReviewQuestion(id: ReviewQuestionID): Promise<Result>;
	// What its editors check before anyone reviews a paper (#295).
	/** Word one of the venue's emails, for every one sent from now on. */
	abstract saveVenueEmailTemplate(
		venue: VenueID,
		template: VenueEmailType,
		wording: Wording
	): Promise<Result>;
	/** Go back to our wording. */
	abstract resetVenueEmailTemplate(venue: VenueID, template: VenueEmailType): Promise<Result>;
	abstract createCheckItem(venue: VenueID, item: string): Promise<Result<CheckItemRow>>;
	abstract editCheckItem(id: CheckItemID, item: string): Promise<Result>;
	/** Move an item one place earlier (-1) or later (1) among its venue's. */
	abstract reorderCheckItem(
		item: CheckItemRow,
		items: CheckItemRow[],
		direction: -1 | 1
	): Promise<Result>;
	abstract deleteCheckItem(id: CheckItemID): Promise<Result>;
	// What its editors can decide about a paper (#298).
	/** Add a decision after the others. */
	abstract createVenueDecision(
		venue: VenueID,
		decision: {
			name: string;
			outcome: Exclude<DecisionOutcome, 'desk_reject'>;
			revision_type: SubmissionTypeID | null;
		}
	): Promise<Result>;
	abstract editVenueDecision(
		id: VenueDecisionID,
		change: Partial<Pick<VenueDecisionRow, 'name' | 'letter' | 'revision_type' | 'due_days'>>
	): Promise<Result>;
	/** Move a decision one place earlier (-1) or later (1) among the venue's. */
	abstract reorderVenueDecision(
		decision: VenueDecisionRow,
		decisions: VenueDecisionRow[],
		direction: -1 | 1
	): Promise<Result>;
	abstract deleteVenueDecision(id: VenueDecisionID): Promise<Result>;

	// The files a venue that reviews papers here takes from its authors (#59).
	/** Add a kind of file, after the venue's others. Optional and for editors until changed. */
	abstract createFileKind(
		venue: VenueID,
		name: string,
		formats: FileFormat[]
	): Promise<Result<FileKindRow>>;
	abstract editFileKind(id: FileKindID, change: FileKindChange): Promise<Result>;
	/** Move a kind one place earlier (-1) or later (1) among its venue's. */
	abstract reorderFileKind(
		kind: FileKindRow,
		kinds: FileKindRow[],
		direction: -1 | 1
	): Promise<Result>;
	/** Stop asking for a kind. Drafts lose their file of it; submitted papers keep theirs. */
	abstract deleteFileKind(id: FileKindID): Promise<Result>;

	// Papers being written up for a venue that reviews here. Only ever the caller's own.
	/** Start a draft, returning its id. */
	abstract createSubmissionDraft(venue: VenueID): Promise<Result<SubmissionDraftID>>;
	/** Replace a draft's contents, given the revision they were edited from. `stale` when
	 * another save has happened since, in which case nothing was written. */
	abstract saveSubmissionDraft(
		id: SubmissionDraftID,
		revision: number,
		fields: DraftFields
	): Promise<Result<Pick<SubmissionDraftRow, 'revision' | 'updated_at'> | 'stale'>>;
	abstract deleteSubmissionDraft(id: SubmissionDraftID): Promise<Result>;
	/** Put a file in a draft, in place of any it has of that kind. An `alternative` is an accessible
	 * version of the kind's PDF, beside it. `onProgress` hears how much has
	 * been sent, from 0 to 1. */
	abstract uploadDraftFile(
		draft: SubmissionDraftID,
		kind: FileKindID,
		alternative: boolean,
		file: File,
		onProgress: (sent: number) => void
	): Promise<Result>;
	abstract acknowledgeReport(id: SubmissionFileID, read: boolean): Promise<Result>;
	abstract removeDraftFile(id: SubmissionFileID): Promise<Result>;
	/** Add a version of one of a submitted paper's files, as one of its authors. */
	abstract uploadPaperFile(
		submission: SubmissionID,
		kind: FileKindID,
		alternative: boolean,
		file: File,
		onProgress: (sent: number) => void
	): Promise<Result>;
	/** Let a paper's authors send one new file after a reviewer was assigned, or stop letting them. */
	abstract allowNewFiles(
		submission: SubmissionID,
		allow: boolean,
		messages?: EmailMessages
	): Promise<Result>;
	/** Ask for a version of one of a paper's PDFs that the viewer can read. Nobody learns who asked. */
	abstract requestAccessibleVersion(submission: SubmissionID, kind: FileKindID): Promise<Result>;
	/** Close a paper's open request without one, as its editor. */
	abstract closeAccessibilityRequest(submission: SubmissionID): Promise<Result>;
	/** Who opened a paper's files, latest first, found by its manuscript ID. For stewards. */
	abstract getFileDownloads(venue: VenueID, manuscript: string): Promise<Result<FileDownload[]>>;
	/** An address that downloads a file, for a minute. Asking for one is logged as a download. */
	abstract getFileAddress(id: SubmissionFileID): Promise<Result<string>>;
	/** Submit a draft as it was last saved, which `revision` and `fields` describe: charge its
	 * authors, number it and assign its editor. Deletes the draft and returns the submission. */
	abstract submitDraft(
		id: SubmissionDraftID,
		revision: number,
		fields: DraftFields,
		venue: VenueID,
		submitter: ScholarID
	): Promise<Result<SubmissionID>>;

	abstract createDeclineReason(venue: VenueID, text: string): Promise<Result<DeclineReasonRow>>;
	abstract editDeclineReasonText(id: DeclineReasonID, text: string): Promise<Result>;
	/** Swap the ranks of the reason and its neighbor in the given direction. */
	abstract reorderDeclineReason(
		reason: DeclineReasonRow,
		reasons: DeclineReasonRow[],
		direction: -1 | 1
	): Promise<Result>;
	abstract deleteDeclineReason(id: DeclineReasonID): Promise<Result>;
	/** Invite each of these scholars to the role, as one batch: a volunteer record in the
	 * `invited` state, and a message telling them so.
	 *
	 * Scholars, not addresses. The form that calls this resolves what was typed into
	 * particular people before anything is staged, and the invitation sends to the people
	 * who were chosen rather than re-resolving text that may since have come to mean
	 * somebody else. */
	abstract inviteToRole(
		inviter: ScholarID,
		role: RoleRow,
		venue: VenueRow,
		scholars: ScholarID[],
		messages?: EmailMessages
	): Promise<Result<string[]>>;

	/** Add each of these scholars to the role directly, already accepted, for whoever staffs
	 * the role (see canStaffRole), having confirmed they agreed to it. No invitation is sent; the database tells each of
	 * them they were added (RoleEnrolled). Scholars, not addresses, as for inviteToRole. */
	abstract addToRole(
		role: RoleRow,
		scholars: ScholarID[],
		messages?: EmailMessages
	): Promise<Result<string[]>>;

	/** Answer an invitation. Accepting is joining, so it carries the same two answers. */
	abstract acceptRoleInvite(
		scholar: ScholarID,
		id: VolunteerID,
		response: Response,
		answers?: RoleAnswers
	): Promise<Result>;

	abstract editCurrencyMinters(id: CurrencyID, minters: string[]): Promise<Result>;
	abstract addCurrencyMinter(
		id: CurrencyID,
		minters: string[],
		emailOrORCID: string
	): Promise<Result>;

	abstract mintTokens(
		creator: ScholarID,
		id: CurrencyID,
		amount: number,
		to: VenueID,
		purpose: string
	): Promise<Result<TokenID[]>>;

	/** Move N tokens from source to destination, returning a transaction ID. */
	abstract transferTokens(
		scholar: ScholarID,
		currency: CurrencyID,
		from: VenueID,
		fromKind: 'venueid' | 'scholarid' | 'emailorcid',
		to: string,
		toKind: 'venueid' | 'scholarid' | 'emailorcid',
		amount: number,
		purpose: string,
		/* If there's an existing proposed transaction, the ID for it. Otherwise, a transaction is created. */
		transaction: TransactionID | undefined
	): Promise<Result<{ transaction: TransactionID; tokens: TokenID[] }>>;

	/** Insert a new transaction in the database */
	abstract createTransaction(
		creator: ScholarID,
		fromScholar: ScholarID | null,
		fromVenue: VenueID | null,
		toScholar: ScholarID | null,
		toVenue: VenueID | null,
		tokens: TokenID[],
		currency: CurrencyID,
		purpose: string,
		status: TransactionStatus
	): Promise<Result<string>>;

	/**
	 * Given a transaction ID that is pending, transfers tokens based on the transaction.
	 * */
	abstract approveTransaction(
		creator: ScholarID,
		id: TransactionID,
		messages?: EmailMessages
	): Promise<Result<undefined>>;

	/** Mark the transaction declined. The original `purpose` is preserved;
	 * `decliner` records the scholar who declined and `decline_reason`
	 * captures their explanation. If `decliner` differs from the transaction's
	 * `creator`, emails the creator with the reason and decliner identity. */
	abstract declineTransaction(
		decliner: ScholarID,
		id: TransactionID,
		reason: string,
		messages?: EmailMessages
	): Promise<Result>;

	/** Update an assignment for a submission */
	abstract approveAssignment(
		assignment: AssignmentRow,
		approved: boolean,
		role: RoleRow,
		approver: ScholarID,
		/** Emails to send in other words, this once */
		messages?: EmailMessages
	): Promise<Result>;

	/** Decline a pending offer, with the explanation the volunteer is owed. Declining is optional --
	 * an approver may leave an offer unanswered -- but a decline is never silent: the reason is
	 * required, stored on the offer, and emailed to the volunteer along with who declined. The
	 * reason is one of the venue's decline reasons or the approver's own words. */
	abstract declineOffer(
		assignment: AssignmentRow,
		reason: DeclineReasonRow | string,
		role: RoleRow,
		decliner: ScholarID,
		/** Emails to send in other words, this once */
		messages?: EmailMessages
	): Promise<Result>;

	/** Create a new assignment record. `preferenceid` is meaningful only on offers
	 * and only when the venue has defined preference levels. */
	/** Create an assignment. When `approved` is true and `approver` is someone other than the
	 * assignee, the assignee is emailed the same notice approveAssignment sends — being seated
	 * here and being approved there are the same news, and only one of them used to say so. */
	/** Offer to review a submission in a role, saying what one can evaluate in it. The only
	 * way a volunteer makes an offer; it notifies whoever may answer it. */
	abstract placeOffer(
		submission: SubmissionID,
		role: RoleID,
		expertise: string,
		preference: PreferenceLevelID | null
	): Promise<Result>;

	/** What each volunteer said they could evaluate when offering, by assignment id. Only the
	 * volunteer's own and those the caller may approve are readable. */
	abstract getOfferExpertise(
		assignments: AssignmentID[]
	): Promise<ReadResult<Map<AssignmentID, string> | null>>;

	/** Seat a scholar in a role on a submission. Offers are placed only through placeOffer. */
	abstract createAssignment(
		submission: SubmissionID,
		scholar: ScholarID,
		role: RoleID,
		approved?: boolean,
		preferenceid?: PreferenceLevelID | null,
		approver?: ScholarID | null,
		/** Emails to send in other words, this once */
		messages?: EmailMessages
	): Promise<Result>;

	/** Update the volunteer's preference level on an existing offer assignment. */
	abstract updateAssignmentPreference(
		id: AssignmentID,
		preferenceid: PreferenceLevelID | null
	): Promise<Result>;

	/** Request compensation for work on a manuscript, found by the venue's own manuscript
	 * ID. With no assignment to stamp, this files a claim -- an unapproved assignment any
	 * approver may approve and pay, or decline -- so work on a submission nobody on the
	 * platform could seat the scholar on can still be paid. */
	abstract requestCompensation(
		scholar: ScholarID,
		venue: VenueID,
		manuscript: string,
		role: RoleID,
		note: string
	): Promise<Result>;

	/** Create a new assignment record */
	abstract completeAssignment(
		id: AssignmentID,
		completer: ScholarID,
		messages?: EmailMessages
	): Promise<Result>;

	/** On a done submission, record that a scholar did work in a role and pay them for it, in
	 * one step. For work that was missed when the submission was closed. */
	abstract payMissedWork(
		submission: SubmissionID,
		role: RoleID,
		scholar: ScholarID,
		/** Emails to send in other words, this once */
		messages?: EmailMessages
	): Promise<Result>;

	abstract deleteAssignment(assignment: AssignmentID): Promise<Result>;

	/** Queue a template email to the given scholars. Recipients are resolved server-side
	 * from these ids; scholars with no verified contact email are skipped (#27). There is
	 * deliberately no way to email an arbitrary address, and no way to supply a body —
	 * both would make the branded pipeline an open relay. */
	abstract emailScholars(
		scholars: ScholarID[],
		event: EmailType,
		args: string[],
		/** The venue the message is about, if any: its replies go to that venue's admins. */
		venue?: VenueID | null
	): Promise<Result>;

	/** Write a short personal note to the volunteers of one role that takes offers, asking them to
	 * come and volunteer.
	 *
	 * The note is the only prose a caller ever supplies to the mail pipeline, and it arrives
	 * as one bounded template ARGUMENT rather than a body: `queue_call_for_volunteers` owns the
	 * subject, the attribution, the "why you got this" line and the link, and the registry
	 * escapes the note and defangs any URL scheme in it at send time.
	 *
	 * Unlike `emailScholars`, this authorizes against the venue — the caller must be one of
	 * its admins or hold its priority-0 role — because a caller who supplies prose cannot be
	 * given `queue_email`'s benefit of the doubt. Recipients are resolved server-side and
	 * never named by the caller. */
	abstract callForVolunteers(role: RoleID, note: string, messages?: EmailMessages): Promise<Result>;

	/** What the call-for-volunteers form needs before anything is sent: how many people would
	 * actually receive it, and when the venue last asked. Both need privileges the client
	 * lacks — the count depends on verified-address and opt-out state, and the mail log is
	 * readable by venue admins alone. */
	abstract getCallForVolunteersStatus(role: RoleID): Promise<Result<CallForVolunteersStatus>>;

	/** Add a conflict */
	abstract declareConflict(
		scholar: ScholarID,
		submission: SubmissionID,
		reason: string
	): Promise<Result>;

	// --- Read methods for page load functions (#137) ---
	// Load functions read through these so the raw query builder never escapes
	// the data layer. Each resolves with `data` (null on error or missing single
	// rows); failures are logged by the implementation rather than surfaced.

	/** Paginated transactions a scholar is the source or destination of. */
	abstract getScholarTransactions(
		scholar: ScholarID,
		page?: number
	): Promise<PostgrestResponse<TransactionListRow>>;
	/** Paginated transactions a venue is the source or destination of. */
	abstract getVenueTransactions(
		venue: VenueID,
		page?: number
	): Promise<PostgrestResponse<TransactionListRow>>;
	/** Paginated transactions in a currency. */
	abstract getCurrencyTransactions(
		currency: CurrencyID,
		page?: number
	): Promise<PostgrestResponse<TransactionListRow>>;
	/** One row of those lists, by id, in the same shape they return.
	 *
	 * The lists sort proposed transactions to the front, so approving or declining
	 * one moves it — out of the loaded pages entirely, on a table with history. The
	 * transaction view refetches the row it just acted on through this and keeps it
	 * where it was, so the reader sees what their decision did. */
	abstract getTransaction(
		id: TransactionID
	): Promise<PostgrestSingleResponse<TransactionListRow | null>>;

	abstract getScholarRow(id: ScholarID): Promise<ReadResult<ScholarRow | null>>;
	/** Create the signed-in scholar's row if it is somehow missing, and report what
	 * happened. A scholar row is created once, by a trigger, when the account is
	 * created; if that does not happen the account is unusable and cannot recover on
	 * its own, because signing in again does not re-create the auth user. Called from
	 * the root layout when there is a session but no scholar. */
	abstract ensureScholar(): Promise<Result<EnsureScholarOutcome>>;
	abstract getScholarsByIDs(ids: ScholarID[]): Promise<ReadResult<ScholarRow[] | null>>;
	abstract getScholarNames(
		ids: ScholarID[]
	): Promise<ReadResult<Pick<ScholarRow, 'id' | 'name'>[] | null>>;
	/** Verified contact addresses, null where a scholar has none. For approvers who must
	 * reach an accepted volunteer outside RR, e.g. to invite them in a venue's own system. */
	abstract getScholarEmails(
		ids: ScholarID[]
	): Promise<ReadResult<Pick<ScholarRow, 'id' | 'email'>[] | null>>;
	abstract getStewards(): Promise<ReadResult<Pick<ScholarRow, 'id' | 'name'>[] | null>>;

	/** The mirrored slice of a scholar's public ORCID record, or null when RR has not read
	 * it. Only the profile page asks for the whole row; the list surfaces embed the few
	 * columns they show and leave the two jsonb payloads behind. */
	abstract getORCIDProfile(id: ScholarID): Promise<ReadResult<PublicORCIDProfile | null>>;
	/** Names plus the handful of mirrored ORCID columns a list shows, in one round trip.
	 * Deliberately omits `works` and `links`: those are the two jsonb payloads, and leaving
	 * them out is what holds a list's added weight to a few hundred bytes a row. */
	abstract getScholarCards(ids: ScholarID[]): Promise<ReadResult<ScholarCard[] | null>>;
	/** Ask the database to refresh these scholars' mirrors if they are stale.
	 *
	 * Deliberately returns nothing and is never awaited: the page renders whatever the
	 * cache holds right now, possibly nothing, and this lands for the next reader. It is
	 * also deliberately not wrapped in handle() — ORCID being unreachable is not news a
	 * reader can act on, and a notification about it would be noise on every page. */
	abstract requestORCIDRefresh(ids: ScholarID[]): void;
	/** Refresh the ORCID mirrors that are stalest, and answer how many were claimed.
	 *
	 * Steward-only, and the database enforces it. Bounded per call by ORCID's rate limits
	 * rather than by anything here, so it is meant to be run repeatedly: each run takes the
	 * oldest slice, and a run that claims nothing means everything is current. */
	abstract backfillORCIDProfiles(limit?: number): Promise<Result<number>>;
	/** How the ORCID mirror is doing, for a steward deciding whether it needs attention.
	 * Steward-only, enforced in the database. */
	abstract getORCIDMirrorHealth(): Promise<Result<ORCIDMirrorHealth>>;

	abstract getVenue(id: VenueID): Promise<ReadResult<VenueRow | null>>;
	/** Resolve a venue from a URL path segment, which is its web address once it has one
	 * and its id until then. Both forms keep working, so mail already sent still lands. */
	abstract getVenueByPath(path: string): Promise<ReadResult<VenueRow | null>>;
	/** Whether no venue holds this web address yet. Advisory only — two venues can pass
	 * this check at the same moment, and the unique index is what settles it. */
	abstract isVenueAddressAvailable(slug: string): Promise<ReadResult<boolean>>;
	abstract getVenues(): Promise<ReadResult<VenueRow[] | null>>;
	abstract getVenuesByIDs(ids: VenueID[]): Promise<ReadResult<VenueRow[] | null>>;
	abstract getCurrencyVenues(currency: CurrencyID): Promise<ReadResult<VenueRow[] | null>>;
	/** The venues that take any of these currencies: where a scholar holding them could
	 * give them. */
	abstract getVenuesByCurrencies(currencies: CurrencyID[]): Promise<ReadResult<VenueRow[] | null>>;
	abstract getScholarAdminVenues(
		scholar: ScholarID
	): Promise<ReadResult<Pick<VenueRow, 'id' | 'title' | 'slug'>[] | null>>;

	abstract getCurrency(id: CurrencyID): Promise<ReadResult<CurrencyRow | null>>;
	abstract getCurrencies(): Promise<ReadResult<CurrencyRow[] | null>>;
	abstract getCurrenciesByIDs(ids: CurrencyID[]): Promise<ReadResult<CurrencyRow[] | null>>;
	abstract getScholarMintingCurrencies(
		scholar: ScholarID
	): Promise<ReadResult<CurrencyRow[] | null>>;

	abstract getVenueRoles(venue: VenueID): Promise<ReadResult<RoleRow[] | null>>;
	/** The roles the SIGNED-IN scholar approves on. Answers for auth.uid(), and is kept
	 * separate from getScholarTasks on purpose: the two used to share one array, so
	 * narrowing the task list deleted the approver's rows. */
	abstract getScholarApproverRoles(): Promise<ReadResult<{ role: RoleID }[] | null>>;

	// Balances are count(*) over `tokens`, one row per token, so these are all
	// counts rather than reads. Fetching the rows and taking `.length` in the
	// browser — which is what these used to do — is wrong rather than merely slow:
	// PostgREST caps a response at `max_rows` and truncation is not an error, so
	// every such balance silently stopped at 1000.
	/** Whether the scholar still has work under way at the venue: an approved, uncompleted
	 * assignment on a submission still under review, or authorship of one. These are the
	 * people an inactive venue still lets in, so a closed venue's work can finish (#42).
	 * `scholar` must be the signed-in scholar: authorship is read through my_submissions,
	 * which answers for them alone (#254). */
	abstract isVenueParticipant(
		venue: VenueID,
		scholar: ScholarID
	): Promise<ReadResult<boolean | null>>;
	/** How many tokens of the given currency the venue's reserve holds. */
	abstract getVenueTokenCount(
		venue: VenueID,
		currency: CurrencyID
	): Promise<ReadResult<number | null>>;
	/** A currency's total supply, and how many scholars and venues hold any of it. */
	abstract getCurrencyHolderCounts(
		currency: CurrencyID
	): Promise<ReadResult<CurrencyHolderCounts | null>>;
	/** A currency's supply, circulation and spread across active scholars (currency_health.sql). */
	abstract getCurrencyHealth(currency: CurrencyID): Promise<ReadResult<CurrencyHealth | null>>;
	/** A currency's approved movements per month, oldest first. */
	abstract getCurrencyFlows(
		currency: CurrencyID,
		months?: number
	): Promise<ReadResult<CurrencyFlow[] | null>>;
	/** What each paying venue on a currency holds against what it owes. */
	abstract getCurrencyReserves(currency: CurrencyID): Promise<ReadResult<CurrencyReserve[] | null>>;
	/** Active scholars by whether they earn by reviewing what they spend on submitting. Null
	 * data with no error means the community is below the privacy floor. */
	abstract getCurrencyReciprocity(currency: CurrencyID): Promise<ReadResult<Reciprocity | null>>;
	/** The scholars holding the most of a currency. Minters only; the RPC refuses anyone else. */
	abstract getCurrencyLargestHolders(
		currency: CurrencyID
	): Promise<ReadResult<LargestHolder[] | null>>;
	/** A minter asks one holder to give tokens back (#70), with an optional note. `name` labels
	 * the confirmation banner. */
	abstract requestTokenReturn(
		currency: CurrencyID,
		scholar: ScholarID,
		name: string,
		note: string
	): Promise<Result>;
	/** Every exchange rate and merger a currency is part of, on either side, newest first:
	 * open proposals, active rates and their history. */
	abstract getCurrencyExchanges(currency: CurrencyID): Promise<ReadResult<ExchangeRow[] | null>>;
	/** Every active exchange rate on the platform. */
	abstract getActiveExchanges(): Promise<ReadResult<ExchangeRow[] | null>>;
	/** The open proposals waiting on a minter of any of these currencies. */
	abstract getOpenExchanges(currencies: CurrencyID[]): Promise<ReadResult<ExchangeRow[] | null>>;
	/** Tokens converted through each of a currency's exchanges in the last 90 days, counted in
	 * the currency converted from, keyed by exchange id. Signed-in scholars only. */
	abstract getExchangeVolumes(currency: CurrencyID): Promise<ReadResult<Record<string, number>>>;
	/** A minter proposes that `amountFrom` tokens of one currency buy `amountTo` of another.
	 * Resolves with whether it took effect at once, which it does when the proposer is the
	 * only minter of both. */
	abstract proposeExchange(
		from: CurrencyID,
		to: CurrencyID,
		amountFrom: number,
		amountTo: number,
		note: string
	): Promise<Result<{ id: ExchangeID; active: boolean }>>;
	/** A minter proposes that one currency be merged into another, every `amountFrom` of its
	 * tokens replaced by `amountTo` of the other's. Resolves with whether the merger began at
	 * once, which it does when the proposer is the only minter of both. */
	abstract proposeMerger(
		from: CurrencyID,
		to: CurrencyID,
		amountFrom: number,
		amountTo: number,
		note: string
	): Promise<Result<{ id: ExchangeID; active: boolean }>>;
	/** What a merger on these terms would change. For minters of either currency. */
	abstract getMergerPreview(
		from: CurrencyID,
		to: CurrencyID,
		amountFrom: number,
		amountTo: number
	): Promise<ReadResult<MergerPreview | null>>;
	/** A minter approves a proposal. Resolves with whether that put it into effect; `merger`
	 * only chooses the words that say so. */
	abstract approveExchange(exchange: ExchangeID, merger?: boolean): Promise<Result<boolean>>;
	/** A minter declines a proposal, saying why. */
	abstract declineExchange(exchange: ExchangeID, reason: string): Promise<Result>;
	/** The proposer withdraws a proposal. */
	abstract withdrawExchange(exchange: ExchangeID): Promise<Result>;
	/** One minter of either currency ends an active rate at once. */
	abstract endExchange(exchange: ExchangeID, reason: string): Promise<Result>;
	/** The signed-in scholar converts `bundles` bundles of their own tokens at an active rate. */
	abstract convertTokens(
		exchange: ExchangeID,
		bundles: number
	): Promise<Result<{ given: number; received: number }>>;
	/** How many tokens the scholar holds, keyed by currency id. */
	abstract getScholarBalances(scholar: ScholarID): Promise<ReadResult<Record<string, number>>>;
	/** The scholar's total token count across every currency, for the header balance. */
	abstract getScholarTokenCount(scholar: ScholarID): Promise<ReadResult<number>>;
	/** How many tokens of one currency each named scholar holds. Scholars holding
	 * none are absent rather than zero. */
	abstract getTokenBalances(
		currency: CurrencyID,
		scholarIDs: ScholarID[]
	): Promise<ReadResult<TokenBalance[] | null>>;

	abstract getVenueTransactionCount(venue: VenueID): Promise<ReadResult<number | null>>;
	abstract getScholarTransactionCount(scholar: ScholarID): Promise<ReadResult<number | null>>;
	abstract getTransactionsByIDs(ids: TransactionID[]): Promise<ReadResult<TransactionRow[] | null>>;
	/** The id and status of each charge on these submissions, for each one whose authors
	 * the viewer may see. The status is what says whether a charge was paid: a co-author's
	 * stays `proposed` until they approve it. An RPC rather than a transactions read,
	 * because that policy hides a charge from an Associate Editor, who may still see the
	 * authors and should see whether they paid. */
	abstract getSubmissionCharges(
		submissions: SubmissionID[]
	): Promise<ReadResult<Pick<TransactionRow, 'id' | 'status'>[] | null>>;
	/** Whether a paper reviewed here is waiting for its authors to pay before review starts.
	 * False for anyone who may not know what they were charged. */
	abstract getAwaitingPayment(submission: SubmissionID): Promise<ReadResult<boolean>>;
	/** Everyone who wrote a paper reviewed here, in order, including those without accounts.
	 * Empty unless the viewer may see its authors. Addresses are only for its authors and
	 * editors. */
	abstract getSubmissionPeople(
		submission: SubmissionID
	): Promise<ReadResult<SubmissionPerson[] | null>>;
	/** Email someone without an account another link to join a paper. For its authors. */
	abstract inviteAuthor(person: SubmissionPersonID): Promise<Result>;
	/** What an invitation's link says. Changes nothing, and needs no account. */
	abstract getAuthorshipInvitation(token: string): Promise<ReadResult<AuthorshipInvitation | null>>;
	/** Link the viewer's account to the author a link was sent to. Returns the paper's path. */
	abstract acceptAuthorship(
		token: string
	): Promise<Result<{ state: AuthorshipState; path: string | null }>>;
	/** Say, without an account, that whoever a link was sent to didn't write the paper. */
	abstract declineAuthorship(token: string): Promise<Result<AuthorshipState>>;
	/** The same, for a viewer listed by their account. */
	abstract disclaimAuthorship(submission: SubmissionID): Promise<Result>;
	/** Where a paper's check stands, or null for anyone but its authors and editors. */
	abstract getPaperCheck(submission: SubmissionID): Promise<ReadResult<PaperCheck | null>>;
	/** The letters its editors sent its authors, latest first. */
	abstract getPaperLetters(submission: SubmissionID): Promise<ReadResult<PaperLetter[] | null>>;
	/** What the viewer can do about a decision on a paper, and what they have written. Null for anyone
	 * with no part in it. */
	abstract getMyDecision(submission: SubmissionID): Promise<ReadResult<WrittenDecision | null>>;
	/** Save what they have written, given the revision it was edited from, 0 for the first. `stale`
	 * when another save has happened since, in which case nothing was written. */
	abstract saveDecision(
		submission: SubmissionID,
		revision: number,
		text: DecisionText
	): Promise<Result<{ revision: number; updated_at: string } | 'stale'>>;
	/** Give the editors what the viewer wrote, as saved at this revision. */
	abstract recommendDecision(
		submission: SubmissionID,
		revision: number,
		messages?: EmailMessages
	): Promise<Result>;
	/** What was recommended, for whoever decides, and for each person their own. */
	abstract getRecommendations(
		submission: SubmissionID
	): Promise<ReadResult<Recommendation[] | null>>;
	/** What releasing a decision now would send. Null for anyone who can't. */
	abstract getDecisionPreview(
		submission: SubmissionID
	): Promise<ReadResult<DecisionPreview | null>>;
	/** Send the authors what the viewer wrote, with the reviews they previewed, then accept and pay
	 * for the work that is waiting. Given `closing`, the paper is closed out too, and it says what to
	 * do about everyone's work, as for `closeSubmission`. */
	abstract releaseDecision(
		submission: SubmissionID,
		revision: number,
		versions: string[],
		closing: { pay: AssignmentID[]; remove: AssignmentID[] } | null,
		messages?: EmailMessages
	): Promise<Result<ReleaseOutcome>>;
	/** Replace the decision the authors were last sent, which is `previous`, with what the viewer
	 * wrote. */
	abstract correctDecision(
		submission: SubmissionID,
		revision: number,
		previous: number,
		messages?: EmailMessages
	): Promise<Result>;
	/** What was decided about a paper, latest first, as much as the viewer may read. */
	abstract getPaperDecisions(submission: SubmissionID): Promise<ReadResult<PaperDecision[] | null>>;
	/** How the venue words its emails about this paper, and where replies go, for whoever edits it or
	 * assigns people to it. Each action below that emails someone takes the ones reworded for it. */
	abstract getPaperMail(submission: SubmissionID): Promise<ReadResult<PaperMail | null>>;
	/** The same for emails that aren't about one paper, for whoever runs the venue or staffs a role. */
	abstract getVenueMail(venue: VenueID): Promise<ReadResult<PaperMail | null>>;
	/** What closing or refunding these submissions would send: how many of each email, and the
	 * details of the first. The venue's admins and editors only. */
	abstract getBulkEmails(
		venue: VenueID,
		submissions: SubmissionID[],
		action: 'closePayEditors' | 'closePayNobody' | 'refund'
	): Promise<ReadResult<BulkEmail[] | null>>;
	/** Whether an email would reach anyone: `about` is the submission, or the thank-you note,
	 * transaction, role or venue it concerns. True when that can't be read. */
	abstract emailReaches(event: EmailType, about: string, scholars?: ScholarID[]): Promise<boolean>;
	/** Email whoever a venue charged that the charge awaits them. The venue's admins only. */
	abstract remindPayer(transaction: TransactionID, messages?: EmailMessages): Promise<Result>;
	/** Ask someone to take a role on a paper reviewed here, due on this date. */
	abstract inviteToReview(
		submission: SubmissionID,
		role: RoleID,
		scholar: ScholarID,
		due: string,
		messages?: EmailMessages
	): Promise<Result>;
	/** Invite someone without an account. If the address turns out to be an account's, it is invited. */
	abstract inviteByEmail(
		submission: SubmissionID,
		role: RoleID,
		name: string,
		email: string,
		due: string,
		messages?: EmailMessages
	): Promise<Result>;
	/** Email someone without an account another link. */
	abstract inviteAgain(invitation: ReviewInvitationID, messages?: EmailMessages): Promise<Result>;
	/** Change or turn off the reminder someone will get. A null message is the venue's usual one. */
	abstract setReminder(
		invitation: ReviewInvitationID,
		send: boolean,
		message: Wording | null
	): Promise<Result>;
	/** Who has been asked to review a paper and hasn't accepted. Empty for anyone who can't ask. */
	abstract getPaperInvitations(
		submission: SubmissionID
	): Promise<ReadResult<PaperInvitation[] | null>>;
	abstract cancelInvitation(
		invitation: ReviewInvitationID,
		messages?: EmailMessages
	): Promise<Result>;
	/** What an invitation says, or null when it isn't the viewer's. Changes nothing. */
	abstract getReviewInvitation(
		invitation: ReviewInvitationID
	): Promise<ReadResult<ReviewInvitation | null>>;
	/** What an emailed invitation's link says. Changes nothing, and needs no account. */
	abstract getEmailedInvitation(token: string): Promise<ReadResult<ReviewInvitation | null>>;
	/** Answer from an emailed link. Only accepting needs an account. Returns what it is now. */
	abstract answerEmailedInvitation(
		token: string,
		answer: 'accepted' | 'declined' | 'conflicted',
		note: string
	): Promise<Result<ReviewInvitation>>;
	/** The invitations waiting for the viewer's answer. */
	abstract getMyReviewInvitations(): Promise<ReadResult<PendingInvitation[] | null>>;
	/** Answer an invitation. Returns what it is now, which is unchanged if it was already closed. */
	abstract answerInvitation(
		invitation: ReviewInvitationID,
		answer: 'accepted' | 'declined' | 'conflicted',
		note: string
	): Promise<Result<ReviewInvitationStatus>>;
	/** Say that the viewer, whose offer to review was approved, has no conflict with the paper, which
	 * opens its files to them, or that they have one, which takes them off it. */
	abstract confirmAssignment(submission: SubmissionID, conflicted: boolean): Promise<Result>;
	/** Ask whoever assigned the viewer to a paper for a later due date. Asking again before they
	 * answer changes what is asked for. */
	abstract requestExtension(assignment: AssignmentID, due: string, reason: string): Promise<Result>;
	/** Change when someone's work on a paper is due, which also agrees to any request for more time. */
	abstract setDueDate(
		assignment: AssignmentID,
		due: string,
		messages?: EmailMessages
	): Promise<Result>;
	/** Leave the due date as it is. */
	abstract declineExtension(
		request: ExtensionRequest['id'],
		messages?: EmailMessages
	): Promise<Result>;
	/** Requests for more time on a paper: the viewer's own, or those they can answer. */
	abstract getPaperExtensions(
		submission: SubmissionID
	): Promise<ReadResult<ExtensionRequest[] | null>>;
	/** The reminders of everyone with a review of a paper to submit. Empty for anyone who can't change
	 * them. */
	abstract getReviewReminders(
		submission: SubmissionID
	): Promise<ReadResult<ReviewReminder[] | null>>;
	/** Change or turn off a reminder about a review. A null message is the venue's usual one. */
	abstract setReviewReminder(
		assignment: AssignmentID,
		kind: ReviewReminderKind,
		send: boolean,
		message: Wording | null
	): Promise<Result>;
	/** The conversations about a paper that the viewer is in. */
	abstract getConversations(
		submission: SubmissionID
	): Promise<ReadResult<PaperConversation[] | null>>;
	/** What was said in a conversation, oldest first. Empty for one the viewer isn't in. */
	abstract getMessages(conversation: string): Promise<ReadResult<PaperMessage[] | null>>;
	abstract postMessage(conversation: string, body: string): Promise<Result<string>>;
	/** Only the viewer's own, for 15 minutes. */
	abstract editMessage(id: string, body: string): Promise<Result>;
	abstract withdrawMessage(id: string): Promise<Result>;
	/** Hide what a reviewer wrote from the other reviewers, or show it again. For editors. */
	abstract hideMessage(id: string, hide: boolean): Promise<Result>;
	/** Reviews changed since a paper's discussion opened, that the viewer may read. */
	abstract getReviewRevisions(conversation: string): Promise<ReadResult<ReviewRevision[] | null>>;
	/** What a paper's discussion is waiting for. Null once it's open, and for anyone but its editors. */
	abstract getDiscussionState(
		submission: SubmissionID
	): Promise<ReadResult<DiscussionState | null>>;
	abstract openDiscussion(submission: SubmissionID): Promise<Result>;
	/** Remember that the viewer has read a conversation up to a message. */
	abstract markRead(message: string): Promise<Result>;
	/** Start the viewer's review for an assignment, or find the one they have. Returns its id. */
	abstract startReview(assignment: AssignmentID): Promise<Result<string>>;
	/** Save what the viewer has written, given the revision it was edited from. `stale` when another
	 * save has happened since, in which case nothing was written. */
	abstract saveReview(
		id: string,
		revision: number,
		answers: Record<string, string>
	): Promise<Result<Pick<MyReview, 'revision' | 'updated_at'> | 'stale'>>;
	/** Submit the viewer's review as saved at this revision, or revise it. Returns its version. */
	abstract submitReview(id: string, revision: number): Promise<Result<number>>;
	/** The viewer's own reviews of a paper, including what they haven't submitted. */
	abstract getMyReviews(submission: SubmissionID): Promise<ReadResult<MyReview[] | null>>;
	/** The submitted reviews of a paper that the viewer may read. */
	abstract getPaperReviews(submission: SubmissionID): Promise<ReadResult<SubmittedReview[] | null>>;
	/** Accept a review as last read, which pays its writer unless they already were. */
	abstract acceptReview(id: string, version: number, messages?: EmailMessages): Promise<Result>;
	/** Ask for a review to be improved, with what to improve, in Markdown, and when it's due. */
	abstract returnReview(
		id: string,
		version: number,
		message: string,
		due: string,
		messages?: EmailMessages
	): Promise<Result>;
	/** Keep a review from the paper's authors, with a reason in Markdown. `pay` is null when there is
	 * nothing to decide, because its writer was already paid or the venue pays nobody. */
	abstract withholdReview(
		id: string,
		version: number,
		reason: string,
		pay: boolean | null,
		messages?: EmailMessages
	): Promise<Result>;
	/** Every version of a review, the latest first, for whoever answers it. */
	abstract getReviewHistory(id: string): Promise<ReadResult<ReviewVersion[] | null>>;
	/** What papers reviewed here need from the viewer: at this venue, or, given null, on every paper
	 * they hold a seat on that would be a task for them. */
	abstract getPapersNeedingAttention(
		venue: VenueID | null
	): Promise<ReadResult<AttentionRow[] | null>>;
	/** Take someone off a paper reviewed here. */
	abstract removeFromPaper(assignment: AssignmentID, messages?: EmailMessages): Promise<Result>;
	/** Assign someone who offered to review a paper reviewed here, or had been declined. */
	abstract acceptOffer(assignment: AssignmentID, messages?: EmailMessages): Promise<Result>;
	abstract tickCheckItem(
		submission: SubmissionID,
		item: CheckItemID,
		ticked: boolean
	): Promise<Result>;
	/** Let people be asked to review a paper. */
	abstract passCheck(submission: SubmissionID): Promise<Result>;
	/** Send a paper back to its authors to correct, with a letter in Markdown. */
	abstract returnSubmission(
		submission: SubmissionID,
		letter: string,
		messages?: EmailMessages
	): Promise<Result>;
	/** What rejecting a paper would return and pay. Empty for anyone who can't reject it. */
	abstract getRejectionShares(
		submission: SubmissionID
	): Promise<ReadResult<RejectionShare[] | null>>;
	/** Reject a paper nobody has been assigned to review, with a letter in Markdown, settling its
	 * authors' payments and its editor's pay. It can't be undone. */
	abstract rejectSubmission(
		submission: SubmissionID,
		letter: string,
		refund: DeskRejectRefund,
		messages?: EmailMessages
	): Promise<Result<RejectionOutcome>>;
	/** Save an author's changes to a returned paper, and return the next revision. */
	abstract saveCorrections(
		submission: SubmissionID,
		revision: number,
		corrections: Corrections
	): Promise<Result<number>>;
	/** Give a corrected paper back to its editor. */
	abstract sendBack(submission: SubmissionID, revision: number): Promise<Result>;
	/** The changes proposed to a paper's authors, latest first. Empty for anyone but its authors
	 * and the people editing it. */
	abstract getAuthorChanges(submission: SubmissionID): Promise<ReadResult<AuthorChange[] | null>>;
	/** Ask a paper's editor to change who wrote it. For its authors, one request at a time. */
	abstract proposeAuthorChange(
		submission: SubmissionID,
		people: ListedAuthor[],
		reason: string
	): Promise<Result>;
	/** Take back an open request. For any of the paper's authors. */
	abstract cancelAuthorChange(change: AuthorChangeID): Promise<Result>;
	/** Approve or decline a request. For the paper's editors. */
	abstract decideAuthorChange(
		change: AuthorChangeID,
		approve: boolean,
		response: string,
		messages?: EmailMessages
	): Promise<Result>;
	/** Remove someone who says they didn't write a paper, or keep them listed. For its editors. */
	abstract settleDisowned(
		person: SubmissionPersonID,
		remove: boolean,
		messages?: EmailMessages
	): Promise<Result>;
	/** Take a paper out of review. For any of its authors, and it can't be undone. */
	abstract withdrawSubmission(submission: SubmissionID): Promise<Result<WithdrawnTokens>>;
	/** The authors' answers to the venue's questions, those the viewer may read. */
	abstract getSubmissionAnswers(
		submission: SubmissionID
	): Promise<ReadResult<SubmissionAnswerRow[] | null>>;
	abstract getPendingTransactionsByCurrencies(
		currencyIDs: CurrencyID[]
	): Promise<ReadResult<TransactionRow[] | null>>;
	abstract getOutgoingPendingTransactions(
		scholar: ScholarID
	): Promise<ReadResult<TransactionRow[] | null>>;
	abstract getTransactionVenues(
		transactions: Pick<TransactionRow, 'from_venue' | 'to_venue'>[]
	): Promise<ReadResult<VenueRow[] | null>>;
	abstract getTransactionCurrencies(
		transactions: Pick<TransactionRow, 'currency'>[]
	): Promise<ReadResult<CurrencyRow[] | null>>;

	/** The venue's submissions in one state, done or still being reviewed, or in both
	 * when `status` is null. The submissions list shows one state at a time, so the
	 * active list a volunteer reads does not grow with the venue's history; only a search
	 * reads both, since a search for a manuscript should not depend on knowing whether
	 * it is finished. */
	abstract getVenueSubmissions(
		venue: VenueID,
		status: SubmissionStatus | null
	): Promise<ReadResult<SubmissionRow[] | null>>;
	/** The signed-in scholar's own submissions. There is no form of this for anyone else:
	 * who wrote a submission is private to the people anonymous review allows (#254). */
	abstract getMySubmissions(): Promise<ReadResult<SubmissionRow[] | null>>;
	abstract getSubmission(id: SubmissionID): Promise<ReadResult<SubmissionRow | null>>;

	/** An author sends a single thank-you note to the reviewers of one of their
	 * (done) submissions. The note is held for venue vetting unless the venue has
	 * vetting off, in which case it is delivered immediately. Returns the
	 * resulting status so the UI can message "pending review" vs "sent".
	 * Delivery to reviewers happens server-side to preserve their anonymity. */
	abstract proposeThanks(
		submission: SubmissionID,
		message: string
	): Promise<Result<{ status: ThanksStatus }>>;
	/** A venue admin / editor approves a proposed thank-you note, delivering it. */
	abstract approveThanks(id: ThanksID, messages?: EmailMessages): Promise<Result<undefined>>;
	/** A venue admin / editor declines a proposed thank-you note, with a reason. */
	abstract declineThanks(
		id: ThanksID,
		reason: string,
		messages?: EmailMessages
	): Promise<Result<undefined>>;
	/** Thank-you notes for a submission, filtered by RLS to what the viewer may
	 * see (their own as author; all as a vetter; approved ones as a recipient). */
	abstract getSubmissionThanks(
		submission: SubmissionID
	): Promise<ReadResult<VisibleThanks[] | null>>;
	abstract getPreviousSubmissionByID(id: SubmissionID): Promise<ReadResult<SubmissionRow[] | null>>;
	abstract getPreviousSubmissionByExternalID(
		venue: VenueID,
		externalID: string
	): Promise<ReadResult<SubmissionRow[] | null>>;
	/** The signed-in scholar's own submissions at the venue (#254). */
	abstract getMyPriorSubmissions(
		venue: VenueID
	): Promise<
		ReadResult<Pick<SubmissionRow, 'id' | 'externalid' | 'title' | 'submission_type'>[] | null>
	>;
	abstract getVenueSubmissionIdentities(
		venue: VenueID
	): Promise<ReadResult<Pick<SubmissionRow, 'id' | 'externalid' | 'title'>[] | null>>;
	/** The submissions at the venue with any of these manuscript IDs, with their charges'
	 * statuses and charged authors. Complete or an error, never a partial answer. Only a
	 * venue admin can read every charge (transactions RLS); anyone else sees only the
	 * ones they were party to, and the rest come back missing. */
	abstract getSubmissionPayments(
		venue: VenueID,
		externalIDs: string[]
	): Promise<ReadResult<SubmissionPayments | null>>;
	/** How many of the venue's active submissions this scholar would find in the
	 * submissions list's default mode: RLS-visible and still being reviewed, minus the
	 * ones they have a conflict on, which the list itself hides. */
	abstract getVenueSubmissionCount(
		venue: VenueID,
		conflicted?: SubmissionID[]
	): Promise<ReadResult<number | null>>;

	abstract getVenueSubmissionTypes(venue: VenueID): Promise<ReadResult<SubmissionType[] | null>>;
	abstract getCompensationByTypes(
		typeIDs: SubmissionTypeID[]
	): Promise<ReadResult<CompensationRow[] | null>>;
	abstract getVenuePreferenceLevels(
		venue: VenueID
	): Promise<ReadResult<PreferenceLevelRow[] | null>>;
	abstract getVenueFileKinds(venue: VenueID): Promise<ReadResult<FileKindRow[] | null>>;
	/** What a venue's editors check in each paper. Empty for anyone but its editors and admins. */
	/** The wordings this venue changed from ours. Only its admins are given any. */
	abstract getVenueEmailTemplates(
		venue: VenueID
	): Promise<ReadResult<VenueEmailTemplateRow[] | null>>;
	abstract getVenueCheckItems(venue: VenueID): Promise<ReadResult<CheckItemRow[] | null>>;
	/** Everything it can decide about a paper, rejecting without review included, last. */
	abstract getVenueDecisions(venue: VenueID): Promise<ReadResult<VenueDecisionRow[] | null>>;
	/** The questions in every role's form, in order. */
	abstract getVenueReviewQuestions(venue: VenueID): Promise<ReadResult<ReviewQuestionRow[] | null>>;
	abstract getVenueSubmissionQuestions(
		venue: VenueID
	): Promise<ReadResult<SubmissionQuestionRow[] | null>>;
	/** The caller's drafts, at one venue or everywhere, last edited first. */
	abstract getMySubmissionDrafts(venue?: VenueID): Promise<ReadResult<DraftSummary[] | null>>;
	/** One of the caller's drafts, or null if it is gone or somebody else's. */
	abstract getSubmissionDraft(
		id: SubmissionDraftID
	): Promise<ReadResult<SubmissionDraftRow | null>>;
	/** The files in one of the caller's drafts. */
	abstract getDraftFiles(draft: SubmissionDraftID): Promise<ReadResult<DraftFile[] | null>>;
	/** The versions of a submitted paper's files that the caller may open, latest first. */
	abstract getPaperFiles(submission: SubmissionID): Promise<ReadResult<PaperFile[] | null>>;
	/** Whether its authors can add files. Null for anyone but them and its editors. */
	abstract getPaperFilesStatus(
		submission: SubmissionID
	): Promise<ReadResult<PaperFilesStatus | null>>;
	/** The latest request for an accessible version of one of a paper's PDFs, for those it concerns. */
	abstract getAccessibilityRequest(
		submission: SubmissionID
	): Promise<ReadResult<AccessibilityRequest | null>>;
	abstract getVenueDeclineReasons(venue: VenueID): Promise<ReadResult<DeclineReasonRow[] | null>>;

	abstract getVenueVolunteers(venue: VenueID): Promise<ReadResult<VenueVolunteer[] | null>>;
	/** How many volunteers each of a venue's roles has, regardless of how many of them
	 * the viewer may see. A count rather than the rows themselves, because the volunteers
	 * SELECT policy withholds rows the interface still has to count — the role card
	 * badge, the venue's dashboard tile, the roster page's headings — and a count taken
	 * from the filtered rows would mean something different to every reader. */
	abstract getVenueVolunteerCounts(
		venue: VenueID
	): Promise<ReadResult<{ role: RoleID; volunteer_count: number }[] | null>>;
	abstract getVenueSettingsVolunteers(
		venue: VenueID
	): Promise<ReadResult<VenueSettingsVolunteer[] | null>>;
	abstract getVenueCommitments(venue: VenueID): Promise<ReadResult<VenueCommitment[] | null>>;
	/** The venue's accepted, active volunteers in a top-priority role: who could be seated as a
	 * submission's editor. Visible to anyone, as the venue's editors are. */
	abstract getVenueEditors(venue: VenueID): Promise<ReadResult<VenueEditor[] | null>>;
	abstract getScholarVolunteering(
		scholar: ScholarID
	): Promise<ReadResult<ScholarVolunteering[] | null>>;
	abstract getVolunteersByRoles(roleIDs: RoleID[]): Promise<ReadResult<VolunteerRow[] | null>>;
	abstract getScholarActiveVolunteering(
		scholar: ScholarID,
		roleIDs: RoleID[]
	): Promise<ReadResult<VolunteerRow[] | null>>;
	/** A scholar's ACCEPTED volunteer records among the given roles, regardless of
	 * whether they are currently active. Distinct from getScholarActiveVolunteering
	 * on purpose: the submissions SELECT policy's volunteer branch tests `accepted`
	 * only, so a check that mirrors that policy must not also require `active`. */
	abstract getScholarAcceptedVolunteering(
		scholar: ScholarID,
		roleIDs: RoleID[]
	): Promise<ReadResult<VolunteerRow[] | null>>;

	abstract getVenueAssignments(venue: VenueID): Promise<ReadResult<AssignmentRow[] | null>>;
	/** The signed-in scholar's own offer limit for a role. */
	abstract getOfferBudget(role: RoleID): Promise<ReadResult<OfferBudget | null>>;
	/** Which of a venue's submissions already have someone in its editor role. A boolean
	 * per submission rather than the assignment rows themselves, because the venue's
	 * editors can see its submissions but not its assignments. */
	abstract getVenueSubmissionEditors(
		venue: VenueID
	): Promise<ReadResult<{ submission: SubmissionID; has_editor: boolean }[] | null>>;
	abstract getSubmissionAssignments(
		submission: SubmissionID
	): Promise<ReadResult<AssignmentRow[] | null>>;
	/** The roles of a scholar's own active (approved, uncompleted) assignments at a venue,
	 * one row per assignment, so a volunteer can see the count editors see. RLS always
	 * admits a scholar's own rows, so this needs no RPC. */
	abstract getScholarActiveAssignmentRoles(
		scholar: ScholarID,
		venue: VenueID
	): Promise<ReadResult<Pick<AssignmentRow, 'role'>[] | null>>;
	/** The active assignment counts of the given scholars, for the venue's admins and
	 * approvers choosing whom to assign. See AssignmentLoad and src/lib/data/load.ts. */
	abstract getAssignmentLoads(
		venue: VenueID,
		scholars: ScholarID[]
	): Promise<ReadResult<AssignmentLoad[] | null>>;
	/** How many assignments the given scholars have completed at the venue, for the
	 * venue's admins and approvers ranking its volunteers. See CompletedCount. */
	abstract getCompletedCounts(
		venue: VenueID,
		scholars: ScholarID[]
	): Promise<ReadResult<CompletedCount[] | null>>;
	/** The ORCID journal titles of every volunteer the viewer may see at the venue, one
	 * entry per scholar. Kept off the roster query, since only those who rank it need it. */
	abstract getVenueVolunteerJournals(
		venue: VenueID
	): Promise<ReadResult<VolunteerJournals[] | null>>;
	/** The work actually waiting on the SIGNED-IN scholar, for their profile's Tasks
	 * table. Answers for auth.uid() rather than a given scholar; an editor's standing
	 * seat on a submission counts only when the submission is waiting on the editor. */
	abstract getScholarTasks(): Promise<ReadResult<ScholarTask[] | null>>;
	abstract getAssignmentsForApproval(
		roleIDs: RoleID[]
	): Promise<ReadResult<AssignmentForApproval[] | null>>;
	abstract getAssignmentsAwaitingCompensation(
		roleIDs: RoleID[]
	): Promise<ReadResult<AssignmentAwaitingCompensation[] | null>>;

	/** Assignments an import could not match to a scholar, at a venue or on one of its
	 * submissions. RLS limits them to the ones the viewer could approve. */
	abstract getUnmatchedAssignments(
		venue: VenueID,
		submission?: SubmissionID
	): Promise<ReadResult<UnmatchedAssignmentRow[] | null>>;
	/** How many of those the viewer could match, for the notice on the submissions page. */
	abstract countUnmatchedAssignments(venue: VenueID): Promise<ReadResult<number>>;
	/** Assign a scholar on every unmatched assignment held under this name and role at the
	 * venue that the caller could approve, and tell them. */
	abstract matchAssignments(
		venue: VenueID,
		name: string,
		role: RoleID,
		scholar: ScholarID,
		/** Whoever is assigning, named in the notice as the person to ask. */
		assigner: ScholarID | null,
		messages?: EmailMessages
	): Promise<Result<MatchAssignmentsResult>>;
	/** Scholars whose name has the same words as an imported name, for whoever staffs the
	 * role (see canStaffRole) choosing whom to add to it and match. Empty for anyone else. */
	abstract getUnmatchedNameScholars(
		venue: VenueID,
		name: string,
		role: RoleID
	): Promise<ReadResult<UnmatchedNameScholar[]>>;
	/** For whoever staffs the role, having confirmed the scholar agreed to it: seat them in it
	 * (accepting any unanswered invitation) and match them as matchAssignments does, in one
	 * transaction. Refused for someone who declined the role. */
	abstract addToRoleAndMatch(
		venue: VenueID,
		name: string,
		role: RoleID,
		scholar: ScholarID,
		/** Whoever is assigning, named in the notice as the person to ask. */
		assigner: ScholarID | null,
		messages?: EmailMessages
	): Promise<Result<MatchAssignmentsResult>>;
	/** Seat people in one role on submissions the venue already has, from a list of
	 * manuscript IDs and who. With `dryRun` nothing is written and the verdicts are the
	 * preview; otherwise every line not ready is skipped, and each scholar seated is told
	 * once how many submissions they now hold. Admins and priority-0 editors only. */
	abstract assignFromList(
		venue: VenueID,
		role: RoleID,
		rows: ListAssignment[],
		dryRun: boolean,
		/** Whoever is assigning, named in the notice as the person to ask. */
		assigner: ScholarID | null,
		messages?: EmailMessages
	): Promise<Result<AssignFromListResult>>;
	/** Drop an unmatched assignment nobody will claim. */
	abstract dismissUnmatchedAssignment(id: UnmatchedAssignmentID): Promise<Result>;

	abstract getScholarConflicts(scholar: ScholarID): Promise<ReadResult<ConflictRow[] | null>>;
	/** Every conflict any of these scholars has declared. */
	abstract getConflictsOf(scholars: ScholarID[]): Promise<ReadResult<ConflictRow[] | null>>;

	abstract getProposal(id: ProposalID): Promise<ReadResult<ProposalRow | null>>;
	abstract getUnassignedProposals(): Promise<ReadResult<ProposalRow[] | null>>;
	abstract getProposalSupporters(
		proposal: ProposalID
	): Promise<ReadResult<ProposalSupporter[] | null>>;
}
