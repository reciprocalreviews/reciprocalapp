import {
	parseDecisionPreview,
	parsePaperDecision,
	type DecisionPreview,
	type DecisionText,
	type PaperDecision,
	type Recommendation,
	type ReleaseOutcome,
	type WrittenDecision
} from './paperDecisions.js';
import {
	parseMyReview,
	parseReviewVersion,
	parseSubmittedReview,
	type MyReview,
	type ReviewVersion,
	type SubmittedReview
} from './review.js';
import type { NewReviewQuestion } from './reviewForm.js';
import { choices } from './venueDecisions.js';
import { parseListed, type Corrections, type DraftFields } from './submissionDraft.js';
import {
	isCurrencyHealth,
	isLargestHolder,
	isReciprocity,
	type CurrencyFlow,
	type CurrencyHealth,
	type CurrencyReserve,
	type LargestHolder,
	type Reciprocity
} from './currencyHealth';
import { parseMergerPreview, type MergerPreview } from './exchange';
import { workJournals } from './trackRecord';
import { NULL_TRANSACTION } from './submissionPayment';
import type { Database } from '#data/database.js';
import { dedupeAddresses } from './addresses';
import { allRows } from './allRows';
import { eqFilter, inFilter } from './postgrestFilter';
import {
	FunctionsHttpError,
	type AuthError,
	type PostgrestError,
	type QueryData,
	type SupabaseClient
} from '@supabase/supabase-js';
import { fileAddress, sendFile } from './fileTransfer';
import type {
	AssignmentID,
	AssignmentRow,
	CompensationRow,
	ConflictRow,
	CurrencyID,
	CurrencyRow,
	ExchangeID,
	ExchangeRow,
	PreferenceLevelID,
	PreferenceLevelRow,
	DeclineReasonID,
	SubmissionDraftID,
	SubmissionFileID,
	SubmissionAnswerRow,
	SubmissionDraftRow,
	FileFormat,
	DraftFile,
	FileDownload,
	PaperFile,
	PaperFilesStatus,
	DeskRejectRefund,
	ReviewerLabelSet,
	AttentionRow,
	ExtensionRequest,
	PaperInvitation,
	PendingInvitation,
	DiscussionOpening,
	DiscussionState,
	PaperConversation,
	PaperMessage,
	ReviewRevision,
	ReviewReminder,
	ReviewReminderKind,
	ReviewInvitationID,
	ReviewInvitationStatus,
	PDFReportSetting,
	FileKindID,
	FileKindRow,
	CheckItemID,
	CheckItemRow,
	VenueEmailTemplateRow,
	PaperCheck,
	PaperLetter,
	ReviewQuestionID,
	ReviewQuestionRow,
	DecisionOutcome,
	DecisionPart,
	DecisionSharing,
	VenueDecisionID,
	VenueDecisionRow,
	SubmissionQuestionID,
	SubmissionQuestionKind,
	SubmissionQuestionRow,
	DeclineReasonRow,
	ProposalID,
	ProposalRow,
	Response,
	RoleID,
	RoleRow,
	ScholarID,
	ScholarRow,
	PublicORCIDProfile,
	SubmissionID,
	SubmissionRow,
	SubmissionStatus,
	SubmissionType,
	SubmissionTypeID,
	SupporterID,
	TokenID,
	TransactionID,
	TransactionRow,
	TransactionStatus,
	UnmatchedAssignmentID,
	UnmatchedAssignmentRow,
	VenueID,
	VenueRow,
	VolunteerID,
	VolunteerVisibility,
	VolunteerRow,
	ThanksID,
	VisibleThanks,
	NotificationSettingRow,
	ThanksStatus,
	AccessibilityRequest
} from '../../data/types';
import {
	renderEmail,
	submissionLabel,
	type EmailType,
	type OptionalEmailType,
	type VenueEmailType,
	type Wording,
	isVenueEmail
} from '../../email/templates';
import { messageFor, only, type EmailMessages, type PaperMail } from './paperMail.js';
import type Locale from '../locales/Locale';
import CRUD, {
	type BulkEmail,
	type BulkImportResult,
	type FileKindChange,
	type AssignmentLoad,
	type CompletedCount,
	type VolunteerJournals,
	type OfferBudget,
	type RoleAnswers,
	type CallForVolunteersStatus,
	type Charge,
	type EnsureScholarOutcome,
	type ImportedSubmission,
	type MarkSubmissionDoneOutcome,
	type RejectionOutcome,
	type RejectionShare,
	type ReviewInvitation,
	type MatchAssignmentsResult,
	type AssignFromListResult,
	type BulkSubmissionRow,
	type SubmissionPersonID,
	type AuthorChange,
	type AuthorChangeID,
	type ListedAuthor,
	type WithdrawnTokens,
	type AuthorshipInvitation,
	type AuthorshipState,
	type SubmissionPerson,
	type CloseSubmissionsOutcome,
	type ListAssignment,
	type SubmissionPayments,
	type UnmatchedNameScholar,
	type Notification,
	type PendingEmailVerification,
	type ReadResult,
	type Result,
	type ORCIDMirrorHealth,
	type ScholarCard,
	type SubmissionBlocker
} from './CRUD';
import Scholar from './Scholar.svelte';
import { isUUID } from '../validation';
import { parseAssignFromListResult } from './assignmentList';
import { parseBulkRows } from './bulkSubmissions';
import { venuePath } from './venuePath';

// A constant page size for paginated queries.
export const PAGE_SIZE = 10;

/** Shape of the JSONB returned by the complete_assignment Postgres RPC.
 * The two branches correspond to the two outcomes of an attempt to pay a
 * completed assignment: either the venue had enough tokens and they moved
 * to the scholar, or it didn't and a proposed mint transaction was queued
 * for a minter to approve. */
type CompleteAssignmentResult =
	| {
			status: 'transferred';
			transaction_id: TransactionID;
			amount: number;
			role_name: string;
			venue_id: VenueID;
			scholar_id: ScholarID;
			submission_id: SubmissionID;
	  }
	| {
			status: 'insufficient';
			shortfall: number;
			amount: number;
			mint_transaction_id: TransactionID;
			venue_id: VenueID;
			venue_title: string;
			currency_id: CurrencyID;
			scholar_id: ScholarID;
			submission_id: SubmissionID;
			role_name: string;
	  };

/** Runtime narrowing of the Json that Supabase returns from the
 * complete_assignment RPC. Uses TypeScript's `in` narrowing so no
 * `as` cast is needed. */
export function isCompleteAssignmentResult(value: unknown): value is CompleteAssignmentResult {
	if (typeof value !== 'object' || value === null || !('status' in value)) return false;
	return value.status === 'transferred' || value.status === 'insufficient';
}

/** Someone an email was queued to, as the functions that queue one return them. */
type Recipient = { name: string | null; email: string };

function isRecipient(value: unknown): value is Recipient {
	return (
		typeof value === 'object' &&
		value !== null &&
		'email' in value &&
		typeof value.email === 'string' &&
		(!('name' in value) || value.name === null || typeof value.name === 'string')
	);
}

/** Shape of the JSONB returned by the mark_submission_done Postgres RPC. */
type MarkSubmissionDonePayout = {
	transaction_id: TransactionID;
	scholar_id: ScholarID;
	role_name: string;
	amount: number;
};

type MarkSubmissionDoneResult =
	| {
			status: 'completed';
			submission_id: SubmissionID;
			venue_id: VenueID;
			currency_id: CurrencyID;
			total_amount: number;
			payouts: MarkSubmissionDonePayout[];
			/** Only from close_submission: the seats it removed as not done. */
			removed?: { scholar_id: ScholarID; role_name: string; emailed?: Recipient[] }[];
	  }
	| {
			status: 'blocked';
			blockers: SubmissionBlocker[];
	  }
	| {
			status: 'insufficient';
			shortfall: number;
			total_amount: number;
			mint_transaction_id: TransactionID;
			venue_id: VenueID;
			venue_title: string;
			currency_id: CurrencyID;
			submission_id: SubmissionID;
	  };

export function isMarkSubmissionDoneResult(value: unknown): value is MarkSubmissionDoneResult {
	if (typeof value !== 'object' || value === null || !('status' in value)) return false;
	return (
		value.status === 'completed' || value.status === 'blocked' || value.status === 'insufficient'
	);
}

/** What release_decision did about payments: what close_submission returns if it closed the paper,
 * and otherwise who it paid, in the same shape. */
type ReleasePayment =
	| Exclude<MarkSubmissionDoneResult, { status: 'blocked' }>
	| { status: 'paid'; venue_id: VenueID; payouts: MarkSubmissionDonePayout[] };

function isReleasePayment(value: unknown): value is ReleasePayment {
	if (typeof value !== 'object' || value === null || !('status' in value)) return false;
	if (value.status === 'insufficient') return 'shortfall' in value && 'total_amount' in value;
	return (
		(value.status === 'paid' || value.status === 'completed') &&
		'payouts' in value &&
		Array.isArray(value.payouts)
	);
}

/** Shape of the JSONB returned by the close_submissions Postgres RPC. Each closed row also
 * carries who was paid and who was removed, for the notices. */
type CloseSubmissionsResult =
	| {
			status: 'completed';
			rows: (BulkSubmissionRow & {
				payouts?: MarkSubmissionDonePayout[];
				removed?: { scholar_id: ScholarID; role_name: string }[];
				/** Each email this sent, and who got it */
				emailed?: { event: string; args: string[]; recipients: Recipient[] }[];
			})[];
	  }
	| {
			status: 'insufficient';
			shortfall: number;
			total_amount: number;
			venue_title: string;
			currency_id: CurrencyID;
	  };

export function isCloseSubmissionsResult(value: unknown): value is CloseSubmissionsResult {
	if (typeof value !== 'object' || value === null || !('status' in value)) return false;
	if (value.status === 'completed') return 'rows' in value && Array.isArray(value.rows);
	return (
		value.status === 'insufficient' &&
		'shortfall' in value &&
		typeof value.shortfall === 'number' &&
		'total_amount' in value &&
		typeof value.total_amount === 'number'
	);
}

/** Read a string field from a jsonb object returned by an RPC, or null if
 * absent or the wrong type. The atomic-CRUD RPCs return jsonb_build_object
 * payloads (see migration 20260608000000_atomic_crud.sql). */
export function stringField(value: unknown, key: string): string | null {
	if (typeof value !== 'object' || value === null || !(key in value)) return null;
	const field = (value as Record<string, unknown>)[key];
	return typeof field === 'string' ? field : null;
}

/** What an answer about an invitation says of its link. One we don't know is one we can't use. */
function authorshipState(value: unknown): AuthorshipState {
	const state = stringField(value, 'state');
	switch (state) {
		case 'open':
		case 'linked':
		case 'declined':
		case 'expired':
		case 'already':
			return state;
		default:
			return 'invalid';
	}
}

function isInvitationStatus(value: unknown): value is ReviewInvitationStatus {
	return ['invited', 'accepted', 'declined', 'conflicted', 'cancelled'].some((v) => v === value);
}

/** What public.review_invitation or emailed_invitation returned, or null when it isn't the caller's. */
function readInvitation(value: unknown): ReviewInvitation | null {
	const state = stringField(value, 'state');
	if (!isInvitationStatus(state) && state !== 'invalid' && state !== 'already') return null;
	const text = (key: string) => stringField(value, key) ?? '';
	const authors =
		typeof value === 'object' && value !== null && 'authors' in value ? value.authors : null;
	const venue = stringField(value, 'venue_path');
	const submission = stringField(value, 'submission');
	return {
		state,
		path: venue && submission ? `/venue/${venue}/submission/${submission}` : null,
		name: stringField(value, 'name'),
		title: text('title'),
		abstract: text('abstract'),
		expertise: stringField(value, 'expertise'),
		venue: text('venue'),
		policies: text('policies'),
		role: text('role'),
		role_description: text('role_description'),
		reply_by: text('reply_by'),
		due_at: text('due_at'),
		pay: numberField(value, 'pay'),
		shares_pay:
			typeof value === 'object' &&
			value !== null &&
			'shares_pay' in value &&
			value.shares_pay === true,
		authors: Array.isArray(authors) ? authors.filter((name) => typeof name === 'string') : null
	};
}

/** Read a number field from a jsonb object returned by an RPC, or null if
 * absent or the wrong type. */
export function numberField(value: unknown, key: string): number | null {
	if (typeof value !== 'object' || value === null || !(key in value)) return null;
	const field = (value as Record<string, unknown>)[key];
	return typeof field === 'number' ? field : null;
}

/** Read a boolean field from a jsonb object returned by an RPC, or null if
 * absent or the wrong type. */
export function booleanField(value: unknown, key: string): boolean | null {
	if (typeof value !== 'object' || value === null || !(key in value)) return null;
	const field = (value as Record<string, unknown>)[key];
	return typeof field === 'boolean' ? field : null;
}

/** Read a string[] field from a jsonb object returned by an RPC, or null if
 * absent or not an array of strings. */
export function stringArrayField(value: unknown, key: string): string[] | null {
	if (typeof value !== 'object' || value === null || !(key in value)) return null;
	const field = (value as Record<string, unknown>)[key];
	if (!Array.isArray(field) || field.some((v) => typeof v !== 'string')) return null;
	return field as string[];
}

/** Map an atomic-CRUD RPC's custom SQLSTATE (the `RRxxx` codes set via
 * `raise ... using errcode` in migration 20260608000000_atomic_crud.sql) to a
 * specific localized error key, falling back to a generic one. This keeps the
 * user-facing headline specific and localized for the user-actionable failures
 * (insufficient tokens, self-dealing, already approved, already volunteered)
 * instead of collapsing every failure to one generic message per RPC. */
export function rpcErrorKey(
	error: PostgrestError | null,
	fallback: keyof Locale['error'],
	map: Record<string, keyof Locale['error']>
): keyof Locale['error'] {
	const code = error?.code;
	return (code !== undefined && map[code]) || fallback;
}

/** Why the `files` edge function, or the database function it asked, refused. */
const FILE_ERRORS: Record<string, keyof Locale['error']> = {
	RR049: 'SubmissionDraftGone',
	RR060: 'FileNotTaken',
	RR061: 'TooManyUploads',
	RR062: 'FileGone',
	RR063: 'FilesLocked',
	RR064: 'TooManyVersions',
	RR068: 'PaperNotUnderReview',
	RR069: 'AlreadyRequested',
	mismatch: 'FileMismatch'
};

/** Why a change to a paper's authors was refused. */
const AUTHOR_CHANGE_ERRORS: Record<string, keyof Locale['error']> = {
	RR008: 'SubmissionDuplicateAuthor',
	RR051: 'SubmissionIncomplete',
	RR057: 'AuthorCharged',
	RR058: 'AuthorChangeSettled',
	RR059: 'AuthorChangeOpen'
};

/** Why checking a paper, returning it or correcting it was refused. */
const PAPER_CHECK_ERRORS: Record<string, keyof Locale['error']> = {
	RR050: 'CorrectionsChanged',
	RR051: 'SubmissionIncomplete',
	RR070: 'PaperMovedOn',
	RR071: 'PaperHasReviewers',
	RR073: 'EditorPayUnset'
};

const INVITATION_ERRORS: Record<string, keyof Locale['error']> = {
	RR070: 'PaperMovedOn',
	RR076: 'InviteeExcluded',
	RR077: 'InviteeAlready',
	RR078: 'DueDateInvalid',
	RR079: 'InvitationAnswered',
	RR054: 'InviteAuthorTooSoon',
	RR080: 'CannotEmailLinks',
	RR081: 'InviteeIncomplete',
	RR082: 'TooManyInvitees',
	RR084: 'ReminderGone',
	RR085: 'DueDateNotLater'
};

const MESSAGE_ERRORS: Record<string, keyof Locale['error']> = {
	RR096: 'ConversationGone',
	RR097: 'ConversationClosed',
	RR098: 'MessageFixed',
	RR099: 'DiscussionNotReady'
};

const REVIEW_ERRORS: Record<string, keyof Locale['error']> = {
	RR050: 'ReviewChanged',
	RR088: 'ReviewClosed',
	RR089: 'ReviewNoForm',
	RR090: 'ReviewGone',
	RR091: 'ReviewIncomplete',
	RR070: 'PaperMovedOn',
	RR078: 'DueDateInvalid',
	RR093: 'ReviewAnswered'
};

const DECISION_ERRORS: Record<string, keyof Locale['error']> = {
	RR050: 'DecisionChanged',
	RR070: 'PaperMovedOn',
	RR100: 'DecisionNotOffered',
	RR101: 'DecisionNeedsLetter',
	RR102: 'DecisionReviewsReturned',
	RR103: 'DecisionReviewsChanged',
	RR106: 'DecisionSuperseded',
	RR107: 'CorrectionNeedsReason'
};

/** Codes that mean one thing wherever they are raised, because each is a rule about a
 * venue's state enforced by a trigger rather than by any one RPC. Mapped once, in
 * `SupabaseCRUD.error`, so every write that can hit the rule reports it, including writes
 * added later. */
const RULE_ERRORS: Record<string, keyof Locale['error']> = {
	/** An email someone changed before sending it is empty or too long. */
	RR083: 'MessageInvalid',
	/** An inactive venue takes no new work (#42). */
	RR028: 'VenueInactive',
	/** A venue that hosts reviewing takes no papers recorded from another system (#59). */
	RR046: 'VenueHostsReviews',
	/** A paper reviewed here waits until its authors have paid, unless the venue says not to. */
	RR052: 'AwaitingPayment',
	/** Its manuscript ID and authors are fixed when it is submitted. */
	RR053: 'HostedSubmissionFixed',
	/** An editor hasn't checked it yet, or has returned it. */
	RR072: 'PaperNotChecked',
	/** Its authors withdrew it, so nobody new is assigned and it isn't opened to volunteers. */
	RR056: 'SubmissionWithdrawn',
	/** An editor rejected it, likewise. */
	RR074: 'SubmissionRejected',
	/** Its authors were sent a decision, likewise. */
	RR104: 'SubmissionDecided',
	/** One reviewed here isn't closed until its authors hear what was decided. */
	RR105: 'DecisionFirst',
	/** Reviewers of a paper reviewed here are invited, not assigned. */
	RR075: 'ReviewersAreInvited',
	/** Someone who submitted a review isn't paid, removed or closed over until it is answered. */
	RR094: 'ReviewAwaitsAnswer',
	/** Nor is someone paid for a review they never submitted. */
	RR095: 'ReviewNotSubmitted',
	/** A venue needs a web address before it can be activated. */
	RR016: 'VenueNeedsWebAddress',
	/** A single mint is at most 20 tokens (MintMaximum). */
	RR029: 'MintTooLarge',
	/** A venue's default editor must hold its top-priority role. */
	RR030: 'DefaultEditorNotEditor',
	/** Joining a role or offering to review needs an answer about one's expertise. */
	RR031: 'ExpertiseRequired',
	/** Once a submission is done, only its seated editor may change it. */
	RR032: 'SubmissionLocked',
	/** Nothing mints or moves in a currency that was merged into another (#35). */
	RR034: 'CurrencyMerged',
	/** Nor while one is being merged, which lasts minutes. */
	RR035: 'CurrencyMerging',
	/** Tokens are minted only into a venue that uses their currency. */
	RR036: 'MintVenueOtherCurrency',
	/** A venue's currency changes only by merger. */
	RR037: 'VenueCurrencyFixed'
};

/** Like rpcErrorKey, but builds the whole failure. When the code maps to a localized
 * message, that message is the whole story, so the raw database error is left off the
 * banner rather than repeated beneath it in monospace; an unmapped failure keeps it,
 * since then the details are all anyone has to go on. */
export function rpcError(
	crud: { error: SupabaseCRUD['error'] },
	error: PostgrestError,
	fallback: keyof Locale['error'],
	map: Record<string, keyof Locale['error']>
) {
	const key = rpcErrorKey(error, fallback, map);
	return key === fallback ? crud.error(key, error) : crud.error(key);
}

// --- Typed query factories for embedded/joined reads ---
// Reads with embedded resources (PostgREST `select('*, related(...)')`) or
// column aggregates produce row shapes that aren't a plain generated Row type.
// Each factory below captures the exact query so its inferred element type can
// be exported and reused both here and by the abstract CRUD interface, keeping
// the read path fully typed without hand-maintaining the composite shapes.

function venueVolunteersQuery(client: SupabaseClient<Database>, venue: VenueID) {
	return client.from('volunteers').select('*, roles!inner(venueid)').eq('roles.venueid', venue);
}
export type VenueVolunteer = QueryData<ReturnType<typeof venueVolunteersQuery>>[number];

// `roles!inner`, not `roles`: PostgREST does not filter PARENT rows on an embedded
// resource's filter unless the embed is an inner join, so the `.eq` below did nothing
// and this selected every volunteer row on the platform, capped at `max_rows`. The
// settings page then filtered client-side, which looked right until a venue's roster
// ran past the cap. venueVolunteersQuery above always had this right.
function venueSettingsVolunteersQuery(client: SupabaseClient<Database>, venue: VenueID) {
	return client.from('volunteers').select('*, roles!inner(venueid)').eq('roles.venueid', venue);
}
export type VenueSettingsVolunteer = QueryData<
	ReturnType<typeof venueSettingsVolunteersQuery>
>[number];

function venueCommitmentsQuery(client: SupabaseClient<Database>, venue: VenueID) {
	return (
		client
			.from('volunteers')
			// The mirrored ORCID columns travel as a nested embed through the scholars join,
			// so the roster stays one round trip. Only the keywords and what ScholarPreview
			// shows (affiliation, works count): the two jsonb payloads are deliberately left
			// behind on every list query.
			.select(
				'*, scholars (name, email, orcid, orcid_profiles(keywords, employment_role, employment_organization, work_count, work_first_year, work_last_year)), roles!inner(name, venueid)'
			)
			.eq('roles.venueid', venue)
	);
}
export type VenueCommitment = QueryData<ReturnType<typeof venueCommitmentsQuery>>[number];

function venueEditorsQuery(client: SupabaseClient<Database>, venue: VenueID) {
	return client
		.from('volunteers')
		.select('scholarid, roleid, scholars (name), roles!inner(venueid, priority)')
		.eq('roles.venueid', venue)
		.eq('roles.priority', 0)
		.eq('active', true)
		.eq('accepted', 'accepted');
}
export type VenueEditor = { id: ScholarID; role: RoleID; name: string | null };

function scholarVolunteeringQuery(client: SupabaseClient<Database>, scholar: ScholarID) {
	return client
		.from('volunteers')
		.select('*, roles(name, venueid, approver)')
		.eq('scholarid', scholar)
		.or('active.eq.true,accepted.eq.invited');
}
export type ScholarVolunteering = QueryData<ReturnType<typeof scholarVolunteeringQuery>>[number];

function proposalSupportersQuery(client: SupabaseClient<Database>, proposal: ProposalID) {
	return client
		.from('supporters')
		.select('id, scholarid(id, name, email), message, created_at')
		.eq('proposalid', proposal);
}
export type ProposalSupporter = QueryData<ReturnType<typeof proposalSupportersQuery>>[number];

/** Every column of a submission a client may select. `authors`, `payments` and
 * `transactions` are not among them: who wrote a submission is what anonymous review
 * hides, and the database refuses those columns to clients (#254). `withAuthors` fills
 * them in for whoever public.can_see_submission_authors admits. Selecting `*` is refused
 * outright, since it names them. */
const SUBMISSION_COLUMNS =
	'id, venue, externalid, previousid, previous, submission_type, title, expertise, status, completed_at, offers_closed, imported, note, created_at, hosted, stage, abstract';

function submissionDraftsQuery(client: SupabaseClient<Database>) {
	return client
		.from('submission_drafts')
		.select('id, venue, title, updated_at, venues(id, title, slug)')
		.order('updated_at', { ascending: false });
}
/** A draft as a list shows it: which paper, where, and when it was last touched. */
export type DraftSummary = QueryData<ReturnType<typeof submissionDraftsQuery>>[number];

function assignmentsForApprovalQuery(client: SupabaseClient<Database>, roleIDs: RoleID[]) {
	return (
		client
			.from('assignments')
			.select(`*, scholars!assignments_scholar_fkey(*), submissions(${SUBMISSION_COLUMNS})`)
			.in('role', roleIDs)
			.eq('approved', false)
			// A declined offer has been answered, so it is not waiting on the approver.
			.is('declined_at', null)
	);
}
export type AssignmentForApproval = QueryData<
	ReturnType<typeof assignmentsForApprovalQuery>
>[number];

/** Assignments on the given roles whose scholar has requested compensation but
 * hasn't been paid — the approver's "work awaiting your approval" task list. Includes
 * claims (requests with no approved assignment behind them), which an approver
 * approves and pays in one step, and leaves out anything already declined. */
function assignmentsAwaitingCompensationQuery(client: SupabaseClient<Database>, roleIDs: RoleID[]) {
	return client
		.from('assignments')
		.select(`*, scholars!assignments_scholar_fkey(*), submissions(${SUBMISSION_COLUMNS})`)
		.in('role', roleIDs)
		.eq('completed', false)
		.is('declined_at', null)
		.not('compensation_requested_at', 'is', null);
}
export type AssignmentAwaitingCompensation = QueryData<
	ReturnType<typeof assignmentsAwaitingCompensationQuery>
>[number];

/** How many tokens of one currency each named scholar holds. Scholars holding
 * none are absent rather than zero; callers default.
 *
 * An RPC rather than a PostgREST aggregate over `tokens`: the scholar list is a
 * venue's whole volunteer roster, and as an `in.(...)` query string five thousand
 * UUIDs is a ~185KB URL and a 414 before Postgres ever sees it. As an argument it
 * travels in the POST body. The grouped result was also subject to `max_rows`,
 * so past a thousand distinct holders the balances were silently truncated. */
/** Every `transactions` column except `tokens`, which is one UUID per token
 * moved. The lists render only its length, and `amount` is that length as a
 * generated column — so selecting `*` meant detoasting and shipping tens of
 * thousands of UUIDs per page to draw a number the row already carries. */
/** `exchanges(kind)` says whether a row with no payer or no payee is a conversion or a
 * merger, which read differently. Null for every ordinary transaction. */
const TRANSACTION_LIST_COLUMNS =
	'id, created_at, creator, from_scholar, from_venue, to_scholar, to_venue, currency, purpose, status, decliner, decline_reason, seq, amount, exchange, exchanges(kind)';

/** The three paginated transaction lists, which differ only in their filter.
 *
 * `withCount` is true only for the first page. The total is displayed and drives
 * the "load more" stop condition, so it has to be exact — but it was being asked
 * for on EVERY page, and an exact count re-runs the whole filtered scan through
 * the transactions SELECT policy, whose venue and minter branches are correlated
 * subqueries evaluated per row. Every "load more" was therefore paying for the
 * page twice: once for ten rows, once to recount every row the scholar can see. */
function transactionListQuery(client: SupabaseClient<Database>, withCount: boolean) {
	return client
		.from('transactions')
		.select(TRANSACTION_LIST_COLUMNS, withCount ? { count: 'exact' } : undefined);
}
export type TransactionListRow = QueryData<ReturnType<typeof transactionListQuery>>[number];

export type TokenBalance = Database['public']['Functions']['scholar_balances']['Returns'][number];

/** One row of the Tasks table on a scholar's profile: an assignment of the signed-in
 * scholar's that is actually waiting on them. `state` is 'assigned' for ordinary work,
 * or 'unstaffed' / 'ready' for an editor's seat. See public.scholar_tasks for the rule
 * and why an editor's seat is not, by itself, a task. */
export type ScholarTask = Database['public']['Functions']['scholar_tasks']['Returns'][number];

/** Total supply of a currency and how many scholars and venues hold any of it.
 * `currency_holder_counts` returns Json, so the shape is named here. */
export type CurrencyHolderCounts = {
	supply: number;
	scholars: number;
	venues: number;
};

/** Candidate co-authors matched by name. The columns are listed explicitly
 * because the scholars SELECT policy is public — a wildcard here would hand
 * out contact emails to anyone who can type into the author field. */
function scholarsByNameQuery(client: SupabaseClient<Database>, pattern: string) {
	return (
		client
			.from('scholars')
			.select('id, name, orcid')
			.ilike('name', pattern)
			.not('name', 'is', null)
			.not('orcid', 'is', null)
			// Ordered, because `limit` makes the order decide WHICH matches are offered,
			// not just their sequence. Without it the three shown are whichever three
			// Postgres happens to reach first in heap order — which shifts every time any
			// scholar's row is updated, so searching the same name twice can offer
			// different people.
			.order('name')
			.limit(3)
	);
}
export type ScholarMatch = QueryData<ReturnType<typeof scholarsByNameQuery>>[number];

/** Scholars named by an exact email address or ORCID iD. The columns are listed
 * explicitly for the same reason scholarsByNameQuery lists them: the scholars SELECT
 * policy is public, so a wildcard hands out every column of any row a caller can name.
 *
 * `email` is among them because it is how a matched row is attributed back to the entry
 * that was typed — and every address here was supplied by the caller, so echoing one
 * back discloses nothing they did not already have. That is findUnknownAddresses's
 * reasoning too. A row matched by its ORCID iD does carry its address into the response;
 * the column is dropped before the method returns. */
function scholarsByAddressQuery(client: SupabaseClient<Database>, filter: string) {
	return client.from('scholars').select('id, name, orcid, email').or(filter);
}
type ScholarAddressRow = QueryData<ReturnType<typeof scholarsByAddressQuery>>[number];

/** A scholar an invite entry named. No `email`: the caller typed the addresses, and a
 * preview only needs a name to show and an id to invite. */
export type ScholarInvitee = Omit<ScholarAddressRow, 'email'>;

/** A seeded scholar offered on the local-only sign-in list. */
export type DevScholar = Pick<ScholarRow, 'id' | 'name' | 'email' | 'steward'>;

export default class SupabaseCRUD extends CRUD {
	/** Reference to the database connection. */
	readonly client: SupabaseClient<Database>;

	/** A set of reactive scholar record states, indexed by ID */
	private readonly scholars: Map<ScholarID, Scholar> = new Map();
	/** Scholar reads still waiting on the server, so concurrent lookups share one. */
	private readonly scholarLookups: Map<ScholarID, Promise<Scholar | null>> = new Map();

	/** The locale for error messages */
	private readonly locale: Locale;

	constructor(client: SupabaseClient, locale: Locale) {
		super();
		this.client = client;
		this.locale = locale;
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Internals — shared error/read/write helpers
	// ─────────────────────────────────────────────────────────────────────────

	/** A helper function for creating a result with an error ID. A failure carrying one of
	 * the `RULE_ERRORS` codes is reported as that rule instead, whatever the call site
	 * expected, and without the raw error beneath it, as `rpcError` does for a mapped code. */
	error(id: keyof Locale['error'], error?: AuthError | PostgrestError | null, details?: string) {
		const rule = error && 'code' in error && error.code ? RULE_ERRORS[error.code] : undefined;
		if (rule !== undefined) {
			console.error(this.locale.error[rule], error);
			return { error: { message: this.locale.error[rule], details: undefined } };
		}
		const message = this.locale.error[id] + (details ? `: ${details}` : '');
		console.error(message, error);
		return { error: { message, details: error ?? undefined } };
	}

	/** A helper function for returning data or an error, depending on what was returned. */
	errorOrEmpty(id: keyof Locale['error'], error: PostgrestError | null) {
		return error ? this.error(id, error) : {};
	}

	// These three all return the failure alongside the data rather than only logging
	// it. A caller that doesn't care can keep destructuring `data` exactly as before,
	// but one that does can now tell a MISSING row from a FAILED read — which
	// `.maybeSingle()` distinguishes (null data with a null error means the row isn't
	// there) and this layer used to throw away. The scholar route depends on it to
	// answer a 404 instead of rendering "unable to load" for every case alike.

	/** Run a multi-row read, log on failure, and resolve with the rows (null on
	 * error), preserving the query's inferred element type. Used by the page-load
	 * read methods (#137). */
	private async rows<Row>(
		id: keyof Locale['error'],
		query: PromiseLike<{ data: Row[] | null; error: PostgrestError | null }>
	): Promise<ReadResult<Row[] | null>> {
		const { data, error } = await query;
		return { data, ...(error ? this.error(id, error) : {}) };
	}

	/** Run a list read in pages past PostgREST's `max_rows` (1000, see
	 * supabase/config.toml), which otherwise silently truncates the result. `page`
	 * must apply a total ORDER BY before its range, because paging without one has
	 * no defined boundary and can both repeat and skip rows. A failed page returns
	 * the error rather than the rows gathered so far: a partial list is the bug this
	 * exists to prevent. */
	private async allRows<Row>(
		id: keyof Locale['error'],
		page: (
			from: number,
			to: number
		) => PromiseLike<{ data: Row[] | null; error: PostgrestError | null }>
	): Promise<ReadResult<Row[] | null>> {
		const { data, error } = await allRows(page);
		return error ? { data: null, ...this.error(id, error) } : { data };
	}

	/** Run an `.in()` read over many values a chunk at a time, gathering the rows.
	 *
	 * `.in()` puts every value in the request URL, so a list pasted from a reviewing
	 * system -- hundreds of manuscript IDs, or the thousands of transaction ids behind
	 * them -- can outgrow what the gateway accepts. A chunk this size also stays well
	 * under PostgREST's `max_rows`, as long as each value matches a handful of rows. A
	 * failed chunk returns the error rather than the rows gathered so far. */
	private async inChunks<Value, Row>(
		id: keyof Locale['error'],
		values: Value[],
		read: (chunk: Value[]) => PromiseLike<{ data: Row[] | null; error: PostgrestError | null }>
	): Promise<ReadResult<Row[] | null>> {
		const size = 100;
		const all: Row[] = [];
		for (let from = 0; from < values.length; from += size) {
			const { data, error } = await read(values.slice(from, from + size));
			if (error) return { data: null, ...this.error(id, error) };
			all.push(...(data ?? []));
		}
		return { data: all };
	}

	/** Fill in each submission's `authors`, `payments` and `transactions` where the viewer
	 * may see them, and leave them empty where they may not. Clients cannot select those
	 * columns (#254); public.submission_authors answers for exactly the people the
	 * submission page shows the authors to, and returns nothing for anyone else. Empty is
	 * therefore "hidden from you", which callers already treat as "not an author". */
	private async withAuthors<Row extends { id: SubmissionID }>(
		rows: Row[]
	): Promise<
		ReadResult<(Row & Pick<SubmissionRow, 'authors' | 'payments' | 'transactions'>)[] | null>
	> {
		// Chunks of max_rows (supabase/config.toml), not inChunks' hundred: an RPC's array
		// travels in a POST body, so only the response cap limits it, and a venue's whole list
		// passes through here. In parallel, since the chunks are independent.
		const size = 1000;
		const chunks: SubmissionID[][] = [];
		for (let from = 0; from < rows.length; from += size)
			chunks.push(rows.slice(from, from + size).map((r) => r.id));
		const results = await Promise.all(
			chunks.map((chunk) => this.client.rpc('submission_authors', { _submissions: chunk }))
		);
		const failed = results.find((r) => r.error);
		if (failed?.error) return { data: null, ...this.error('LoadSubmission', failed.error) };
		const visible = results.flatMap((r) => r.data ?? []);
		const byID = new Map(visible.map((v) => [v.id, v]));
		return {
			data: rows.map((row) => {
				const v = byID.get(row.id);
				return {
					...row,
					authors: v?.authors ?? [],
					payments: v?.payments ?? [],
					transactions: v?.transactions ?? []
				};
			})
		};
	}

	/** Run a single-row read (`.maybeSingle()`), log on failure, and resolve with
	 * the row or null. */
	private async row<Row>(
		id: keyof Locale['error'],
		query: PromiseLike<{ data: Row | null; error: PostgrestError | null }>
	): Promise<ReadResult<Row | null>> {
		const { data, error } = await query;
		return { data: data ?? null, ...(error ? this.error(id, error) : {}) };
	}

	/** Run a count query (`{ count: 'exact' }` with `.limit(0)`), log on failure, and
	 * resolve with the count or null.
	 *
	 * Never `head: true`. PostgREST can drop a kept-alive connection after answering a
	 * HEAD, so the gateway's next request on it fails. The gateway repeats a GET but not
	 * a POST, so an unrelated `rpc` read came back 502 and its page said it could not load. */
	private async count(
		id: keyof Locale['error'],
		query: PromiseLike<{ count: number | null; error: PostgrestError | null }>
	): Promise<ReadResult<number | null>> {
		const { count, error } = await query;
		return { data: count, ...(error ? this.error(id, error) : {}) };
	}

	// Per-table single-row column updaters keyed by `id`. These collapse the many
	// trivial `update({...}).eq('id', id)` + errorOrEmpty writes into one place.
	// (A single generic updater can't be written because Supabase's typed client
	// rejects a `.from(table)` call with a non-literal table name.)

	private async updateVenue(
		id: VenueID,
		patch: Database['public']['Tables']['venues']['Update'],
		errorKey: keyof Locale['error']
	): Promise<Result> {
		const { error } = await this.client.from('venues').update(patch).eq('id', id);
		return this.errorOrEmpty(errorKey, error);
	}

	private async updateRole(
		id: RoleID,
		patch: Database['public']['Tables']['roles']['Update'],
		errorKey: keyof Locale['error']
	): Promise<Result> {
		const { error } = await this.client.from('roles').update(patch).eq('id', id);
		return this.errorOrEmpty(errorKey, error);
	}

	private async updateProposal(
		id: ProposalID,
		patch: Database['public']['Tables']['proposals']['Update'],
		errorKey: keyof Locale['error']
	): Promise<Result> {
		const { error } = await this.client.from('proposals').update(patch).eq('id', id);
		return this.errorOrEmpty(errorKey, error);
	}

	private async updateCurrency(
		id: CurrencyID,
		patch: Database['public']['Tables']['currencies']['Update'],
		errorKey: keyof Locale['error']
	): Promise<Result> {
		const { error } = await this.client.from('currencies').update(patch).eq('id', id);
		return this.errorOrEmpty(errorKey, error);
	}

	private async updateVolunteer(
		id: VolunteerID,
		patch: Database['public']['Tables']['volunteers']['Update'],
		errorKey: keyof Locale['error']
	): Promise<Result> {
		const { error } = await this.client.from('volunteers').update(patch).eq('id', id);
		return this.errorOrEmpty(errorKey, error);
	}

	private async updateSubmission(
		id: SubmissionID,
		patch: Database['public']['Tables']['submissions']['Update'],
		errorKey: keyof Locale['error']
	): Promise<Result> {
		const { error } = await this.client.from('submissions').update(patch).eq('id', id);
		return this.errorOrEmpty(errorKey, error);
	}

	private async updatePreferenceLevel(
		id: PreferenceLevelID,
		patch: Database['public']['Tables']['preference_levels']['Update'],
		errorKey: keyof Locale['error']
	): Promise<Result> {
		const { error } = await this.client.from('preference_levels').update(patch).eq('id', id);
		return this.errorOrEmpty(errorKey, error);
	}

	/** Resolve a from/to entity reference to an id, looking up scholars by
	 * email/ORCID when needed. Used by transferTokens. */
	async resolveEntityID(
		kind: 'venueid' | 'scholarid' | 'emailorcid',
		id: VenueID | ScholarID | string
	): Promise<VenueID | ScholarID | null> {
		if (kind === 'venueid' || kind === 'scholarid') return id;
		const { data: scholar } = await this.findScholar(id);
		if (scholar === undefined) return null;
		return scholar;
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Scholars
	// ─────────────────────────────────────────────────────────────────────────

	/** Register a reactive scholar state. */
	registerScholar(row: ScholarRow) {
		let scholar = this.scholars.get(row.id);
		if (scholar === undefined) {
			scholar = new Scholar(row);
			this.scholars.set(row.id, scholar);
		}
		return scholar;
	}

	async getScholarsForDevSignIn(): Promise<ReadResult<DevScholar[] | null>> {
		// Backs the local-only sign-in list on /login, so testing a flow as a
		// particular seeded scholar doesn't mean opening seed.sql to look up an
		// address. Reads nothing the scholars policy doesn't already make public,
		// and the page only renders the list against a local Supabase — but the
		// name says what it is for, so it isn't reached for casually.
		return this.rows(
			'LoadScholar',
			this.client.from('scholars').select('id, name, email, steward').order('name')
		);
	}

	async findScholarsByName(query: string): Promise<ReadResult<ScholarMatch[]>> {
		// Name search for the new-submission form, where an author may know a
		// co-author's name but not their ORCID. Scholars with no name are skipped
		// — that covers erased accounts, whose name is nulled — and so are those
		// with no ORCID, since an ORCID is what the form needs back. The wildcards
		// in the caller's text are escaped so a stray % doesn't match everyone.
		const escaped = query.trim().replaceAll('%', '\\%').replaceAll('_', '\\_');
		if (escaped.length === 0) return { data: [] };
		const { data, error } = await scholarsByNameQuery(this.client, `%${escaped}%`);
		if (error) {
			console.error(error);
			return { data: [], error: { message: this.locale.error.ScholarNotFound, details: error } };
		}
		return { data: data ?? [] };
	}

	async findScholar(emailOrORCID: string): Promise<Result<string>> {
		const { data: scholar, error } = await this.client
			.from('scholars')
			.select('id')
			.or(`${eqFilter('orcid', emailOrORCID)},${eqFilter('email', emailOrORCID)}`)
			.single();

		return error || scholar === null ? this.error('ScholarNotFound', error) : { data: scholar.id };
	}

	async findUnknownAddresses(addresses: string[]): Promise<ReadResult<string[]>> {
		// One query rather than one per address, and deliberately matched on `email` only.
		// `approve_venue_proposal` resolves proposal addresses against `scholars.email`, which
		// is written solely by the verification flow — so someone can hold an account and
		// still not be found here, having never verified this address. Matching on anything
		// wider (ORCID, say) would report addresses as known that approval would then reject.
		if (addresses.length === 0) return { data: [] };
		const { data, error } = await this.client
			.from('scholars')
			.select('email')
			.in('email', addresses);
		if (error) {
			console.error(error);
			return { data: [], error: { message: this.locale.error.ScholarNotFound, details: error } };
		}
		const known = new Set((data ?? []).map((scholar) => scholar.email));
		return { data: addresses.filter((address) => !known.has(address)) };
	}

	async findScholarsByAddresses(
		emailsOrORCIDs: string[]
	): Promise<ReadResult<Map<string, ScholarInvitee>>> {
		const addresses = dedupeAddresses(emailsOrORCIDs);
		// An empty `in.()` is a syntax error rather than an empty result, so the empty
		// list is answered here rather than asked about.
		if (addresses.length === 0) return { data: new Map() };

		// One filter across two columns, because one round trip beats two — which means
		// composing `or()` as a string, which means quoting every value by hand.
		const filter = `${inFilter('email', addresses)},${inFilter('orcid', addresses)}`;
		const { data, error } = await scholarsByAddressQuery(this.client, filter);
		if (error) {
			console.error(error);
			return {
				data: new Map(),
				error: { message: this.locale.error.ScholarNotFound, details: error }
			};
		}

		// Keyed by what the caller typed, not by what the row holds: the caller asked
		// about entries and has to match answers back to them. The `includes` guards are
		// what drop the incidental address of a row that matched only on its ORCID iD.
		const found = new Map<string, ScholarInvitee>();
		for (const { email, ...scholar } of data ?? []) {
			if (email !== null && addresses.includes(email)) found.set(email, scholar);
			if (scholar.orcid !== null && addresses.includes(scholar.orcid))
				found.set(scholar.orcid, scholar);
		}
		return { data: found };
	}

	async getScholar(scholarID: ScholarID): Promise<Scholar | null> {
		const scholar = this.scholars.get(scholarID);
		if (scholar) return scholar;

		// One request per scholar however many links ask at once. A list renders a link per
		// author and assignee, and before the first answer came back each of them sent its
		// own request, which on a slow connection queued the next page's reads behind them.
		const inFlight = this.scholarLookups.get(scholarID);
		if (inFlight) return inFlight;

		const lookup = (async () => {
			const { data, error } = await this.client
				.from('scholars')
				.select()
				.eq('id', scholarID)
				.single();
			this.scholarLookups.delete(scholarID);
			return error ? null : this.registerScholar(data);
		})();
		this.scholarLookups.set(scholarID, lookup);
		return lookup;
	}

	async convertORCIDsToScholars(
		orcids: string[]
	): Promise<Result<{ orcid: string | null; id: string }[]>> {
		// First, find the scholars with the specified ORCIDs.
		const { data: scholars, error: scholarError } = await this.client
			.from('scholars')
			.select('orcid, id')
			.in('orcid', orcids);
		if (scholarError || scholars === null || scholars.length !== orcids.length) {
			return this.error(
				'ScholarNotFound',
				scholarError ?? undefined,

				orcids.filter((o) => !scholars?.some((s) => s.orcid === o)).join(', ')
			);
		}
		return { data: scholars };
	}

	async updateScholarName(id: ScholarID, name: string): Promise<Result> {
		const { error } = await this.client.from('scholars').update({ name }).eq('id', id);
		if (error) return this.error('UpdateScholarName', error);
		else {
			const state = this.scholars.get(id);
			if (state) state.setName(name);
			return {};
		}
	}

	async updateScholarAvailability(id: ScholarID, available: boolean): Promise<Result> {
		const { error } = await this.client.from('scholars').update({ available }).eq('id', id);
		if (error) return this.error('UpdateScholarAvailability', error);
		else {
			const state = this.scholars.get(id);
			if (state) state.setAvailable(available);
			return {};
		}
	}

	/** Which optional notices this scholar has silenced. The RLS policy admits only the
	 * scholar's own rows, so this comes back empty for anyone else's profile — which is
	 * fine, because the controls are only rendered for the scholar themselves. */
	async getNotificationSettings(
		scholar: ScholarID
	): Promise<ReadResult<NotificationSettingRow[] | null>> {
		return this.rows(
			'LoadNotificationSettings',
			this.client.from('notification_settings').select().eq('scholar', scholar)
		);
	}

	/** Turn one optional notice on or off.
	 *
	 * An upsert rather than an insert-or-delete: a row saying `true` is equivalent to no
	 * row at all, so writing the preference either way is one round trip and the client
	 * never has to decide whether "back to the default" means deleting. The composite
	 * primary key is what makes the conflict target unambiguous. */
	async updateNotificationSetting(
		scholar: ScholarID,
		event: OptionalEmailType,
		enabled: boolean
	): Promise<Result> {
		const { error } = await this.client
			.from('notification_settings')
			.upsert({ scholar, event, enabled }, { onConflict: 'scholar,event' });
		if (error) return this.error('UpdateNotificationSetting', error);
		return {};
	}

	async updateScholarExpertise(
		id: ScholarID,
		field: 'topics' | 'methods',
		text: string
	): Promise<Result> {
		const value = text.trim();
		const { error } = await this.client
			.from('scholars')
			.update({
				...(field === 'topics' ? { topics: value } : { methods: value }),
				status_time: new Date().toISOString()
			})
			.eq('id', id);
		if (error) return this.error('UpdateScholarExpertise', error);
		const state = this.scholars.get(id);
		if (state) state.setExpertise(field, value);
		return {};
	}

	async updateScholarStatus(id: ScholarID, status: string): Promise<Result> {
		const { error } = await this.client
			.from('scholars')
			.update({ status, status_time: new Date().toISOString() })
			.eq('id', id);
		if (error) return this.error('UpdateScholarStatus', error);
		else {
			const state = this.scholars.get(id);
			if (state) state.setStatus(status);
			return {};
		}
	}

	/** Begin (or resend, or change to) contact-email verification for the current
	 * scholar (#27). We never write scholars.email directly — that column holds only a
	 * verified address, and the column privilege to write it was revoked besides.
	 *
	 * Everything happens inside the RPC: it records the pending candidate and a token
	 * hash, builds the link from the server's own configured origin, and queues the
	 * branded email. Nothing comes back. That is deliberate — an earlier version returned
	 * the raw token to this client, which let anyone read it out of the network tab and
	 * verify an address they did not control. For the same reason the caller supplies
	 * neither the message body nor the origin. */
	async requestEmailVerification(email: string): Promise<Result> {
		const { error } = await this.client.rpc('request_email_verification', { _email: email });
		if (error) return this.error('UpdateScholarEmail', error);
		return {};
	}

	/** What this scholar is waiting to verify, if anything (#27).
	 *
	 * There is no way to read this from the table: email_verifications has RLS enabled
	 * with no policies, so the RPC is the only door. It answers for auth.uid() and takes
	 * no argument, so there is no other scholar's row that could be asked for, and it
	 * returns neither the token hash nor the id of the email that carried the link. */
	async getPendingEmailVerification(): Promise<ReadResult<PendingEmailVerification | null>> {
		const { data, error } = await this.client.rpc('pending_email_verification');
		if (error) {
			// A caller with no session never reaches the function's own auth check: EXECUTE is
			// revoked from anon, so Postgres refuses first with 42501. That is not a fault to
			// report — it is a session that expired between the layout load and this read, and
			// the layout guard is already redirecting to login. Reporting it would put "unable
			// to check…" in the log on every routine sign-out.
			if (error.code === '42501') return { data: null };
			return { data: null, ...this.error('LoadPendingEmailVerification', error) };
		}
		return { data: data as PendingEmailVerification };
	}

	async getScholarRow(id: ScholarID): Promise<ReadResult<ScholarRow | null>> {
		return this.row(
			'LoadScholar',
			this.client.from('scholars').select().eq('id', id).maybeSingle()
		);
	}

	async ensureScholar(): Promise<Result<EnsureScholarOutcome>> {
		const { data, error } = await this.client.rpc('ensure_scholar');
		if (error) return this.error('EnsureScholar', error);
		return { data: data as EnsureScholarOutcome };
	}

	async getScholarsByIDs(ids: ScholarID[]): Promise<ReadResult<ScholarRow[] | null>> {
		return this.rows('LoadScholar', this.client.from('scholars').select().in('id', ids));
	}

	async getScholarNames(
		ids: ScholarID[]
	): Promise<ReadResult<Pick<ScholarRow, 'id' | 'name'>[] | null>> {
		return this.rows('LoadScholar', this.client.from('scholars').select('id, name').in('id', ids));
	}

	async getScholarEmails(
		ids: ScholarID[]
	): Promise<ReadResult<Pick<ScholarRow, 'id' | 'email'>[] | null>> {
		return this.rows('LoadScholar', this.client.from('scholars').select('id, email').in('id', ids));
	}

	async getStewards(): Promise<ReadResult<Pick<ScholarRow, 'id' | 'name'>[] | null>> {
		// Ordered, because this list is public (/about) and heap order is not stable:
		// Postgres moves a row's physical position on every UPDATE, so an unordered
		// list reshuffles whenever any steward edits their name or status.
		return this.rows(
			'LoadScholar',
			this.client.from('scholars').select('id, name').eq('steward', true).order('name')
		);
	}

	/** The columns a client may read. Named rather than a wildcard, and that is now load
	 * bearing rather than only good manners: `fetch_detail` is deliberately not granted to
	 * anon or authenticated, so a `select()` asking for every column is refused outright. */
	private static readonly ORCID_PROFILE_COLUMNS =
		'scholar, orcid, employment_role, employment_department, employment_organization, ' +
		'education_role, education_organization, education_year, keywords, works, work_count, ' +
		'work_first_year, work_last_year, links, fetched_at, works_fetched_at, ' +
		'fetch_attempted_at, fetch_status, fetch_failures, fetch_rate_limited_at';

	async getORCIDProfile(id: ScholarID): Promise<ReadResult<PublicORCIDProfile | null>> {
		return this.row(
			'LoadScholar',
			this.client
				.from('orcid_profiles')
				.select(SupabaseCRUD.ORCID_PROFILE_COLUMNS)
				.eq('scholar', id)
				.maybeSingle()
		);
	}

	async getScholarCards(ids: ScholarID[]): Promise<ReadResult<ScholarCard[] | null>> {
		// A one-to-one embed, which PostgREST derives from the foreign key. A scholar with
		// no mirror row comes back with orcid_profiles: null rather than being dropped, so
		// widening this query cannot make a row disappear from a list.
		return this.rows(
			'LoadScholar',
			this.client
				.from('scholars')
				.select(
					'id, name, orcid, orcid_profiles(employment_role, employment_organization, keywords, work_count, work_first_year, work_last_year, fetched_at)'
				)
				.in('id', ids)
		);
	}

	requestORCIDRefresh(ids: ScholarID[]): void {
		if (ids.length === 0) return;
		// Floating on purpose. Nothing on the page waits for this, nothing branches on
		// whether it worked, and a rejected promise here must not reach the feedback bus:
		// the refresh is for the NEXT reader, and this one has already been served.
		// Wrapped in Promise.resolve because a PostgrestBuilder is a PromiseLike: it has
		// .then but no .catch, so an unhandled rejection would escape.
		void Promise.resolve(
			this.client.rpc('request_orcid_refresh', { _scholars: [...new Set(ids)] })
		).catch(() => undefined);
	}

	async backfillORCIDProfiles(limit: number = 100): Promise<Result<number>> {
		const { data, error } = await this.client.rpc('backfill_orcid_profiles', { _limit: limit });
		if (error) return this.error('BackfillORCIDProfiles', error);
		return { data: data ?? 0 };
	}

	async getORCIDMirrorHealth(): Promise<Result<ORCIDMirrorHealth>> {
		const { data, error } = await this.client.rpc('orcid_mirror_health');
		if (error) return this.error('LoadORCIDMirrorHealth', error);
		return { data: data as unknown as ORCIDMirrorHealth };
	}

	async getScholarAdminVenues(
		scholar: ScholarID
	): Promise<ReadResult<Pick<VenueRow, 'id' | 'title' | 'slug'>[] | null>> {
		return this.rows(
			'LoadVenue',
			this.client.from('venues').select('id, title, slug').contains('admins', [scholar])
		);
	}

	async getScholarMintingCurrencies(scholar: ScholarID): Promise<ReadResult<CurrencyRow[] | null>> {
		return this.rows(
			'LoadCurrency',
			this.client.from('currencies').select('*').contains('minters', [scholar])
		);
	}

	async getScholarVolunteering(
		scholar: ScholarID
	): Promise<ReadResult<ScholarVolunteering[] | null>> {
		return this.rows('LoadVolunteer', scholarVolunteeringQuery(this.client, scholar));
	}

	async getScholarActiveVolunteering(
		scholar: ScholarID,
		roleIDs: RoleID[]
	): Promise<ReadResult<VolunteerRow[] | null>> {
		return this.rows(
			'LoadVolunteer',
			this.client
				.from('volunteers')
				.select('*')
				.eq('scholarid', scholar)
				.eq('active', true)
				.eq('accepted', 'accepted')
				.in('roleid', roleIDs)
		);
	}

	async getScholarAcceptedVolunteering(
		scholar: ScholarID,
		roleIDs: RoleID[]
	): Promise<ReadResult<VolunteerRow[] | null>> {
		return this.rows(
			'LoadVolunteer',
			this.client
				.from('volunteers')
				.select('*')
				.eq('scholarid', scholar)
				.eq('accepted', 'accepted')
				.in('roleid', roleIDs)
		);
	}

	async getMySubmissions(): Promise<ReadResult<SubmissionRow[] | null>> {
		return this.rows(
			'LoadSubmission',
			// Only ever your own (#254): my_submissions answers for auth.uid(), and the
			// profile asks only when you are looking at yourself.
			this.client.rpc('my_submissions').order('created_at', { ascending: false })
		);
	}

	/** Answers for auth.uid() rather than a given scholar: the Tasks table is drawn only
	 * on your own profile, and the rule needs to aggregate over assignments the caller
	 * may not select. See public.scholar_tasks. */
	async getScholarTasks(): Promise<ReadResult<ScholarTask[] | null>> {
		return this.rows('LoadAssignment', this.client.rpc('scholar_tasks'));
	}

	/** How many tokens the scholar holds, per currency. The scholar page used to
	 * fetch one ROW PER TOKEN and re-filter that array once per currency; PostgREST
	 * caps a response at `max_rows`, so both the total and every per-currency figure
	 * silently stopped at 1000. This groups in the database instead. */
	async getScholarBalances(scholar: ScholarID): Promise<ReadResult<Record<string, number>>> {
		const { data, error } = await this.client
			.from('tokens')
			.select('currency, id.count()')
			.eq('scholar', scholar);
		if (error) {
			this.error('LoadToken', error);
			return { data: {} };
		}
		return {
			data: Object.fromEntries(data.map((row) => [row.currency, row.count]))
		};
	}

	async getScholarTokenCount(scholar: ScholarID): Promise<ReadResult<number>> {
		// A count rather than the rows: this runs in the root layout load, so on
		// every navigation, and a scholar can hold hundreds of individual token
		// rows. As an aggregate in the BODY rather than `head: true` with the count
		// in a header, because SvelteKit inlines a server-side response for
		// hydration to reuse only when there is a body to inline — a HEAD was one of
		// the reads the browser had to repeat before any button worked (see
		// hydrationFetch.ts).
		const { data, error } = await this.client
			.from('tokens')
			.select('id.count()')
			.eq('scholar', scholar);
		if (error) {
			console.error(error);
			return { data: 0, error: { message: this.locale.error.LoadToken, details: error } };
		}
		return { data: data[0]?.count ?? 0 };
	}

	async getScholarConflicts(scholar: ScholarID): Promise<ReadResult<ConflictRow[] | null>> {
		return this.rows(
			'LoadConflict',
			this.client.from('conflicts').select('*').eq('scholarid', scholar)
		);
	}

	async getConflictsOf(scholars: ScholarID[]): Promise<ReadResult<ConflictRow[] | null>> {
		if (scholars.length === 0) return { data: [] };
		return this.rows(
			'LoadConflict',
			this.client.from('conflicts').select('*').in('scholarid', scholars)
		);
	}

	async getMyPriorSubmissions(
		venue: VenueID
	): Promise<
		ReadResult<Pick<SubmissionRow, 'id' | 'externalid' | 'title' | 'submission_type'>[] | null>
	> {
		return this.rows(
			'LoadSubmission',
			this.client
				.rpc('my_submissions')
				// `venue` is selected because it is filtered on: PostgREST refuses a filter on
				// a function's column that the select leaves out ("column does not exist").
				.select('id, venue, externalid, title, submission_type')
				.eq('venue', venue)
		);
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Venues
	// ─────────────────────────────────────────────────────────────────────────

	async editVenueDescription(id: VenueID, description: string) {
		return this.updateVenue(id, { description }, 'EditVenueDescription');
	}

	async editVenueExpertisePrompt(id: VenueID, which: 'role' | 'offer', prompt: string | null) {
		const text = prompt === null || prompt.trim() === '' ? null : prompt.trim();
		return this.updateVenue(
			id,
			which === 'role' ? { role_expertise_prompt: text } : { offer_expertise_prompt: text },
			'EditVenueExpertisePrompt'
		);
	}

	async editVenueAdmins(id: VenueID, admins: string[], messages: EmailMessages = {}) {
		// The database makes the change and tells whoever it adds or removes, together: someone
		// who removes themselves could no longer send the email afterward.
		const { error } = await this.client.rpc('set_venue_admins', {
			_venue: id,
			_admins: admins,
			_messages: messages
		});
		return this.errorOrEmpty('EditVenueAdmins', error);
	}

	async addVenueAdmin(
		id: VenueID,
		emailOrORCID: string,
		messages: EmailMessages = {}
	): Promise<Result> {
		const { data: venue, error: venueError } = await this.client
			.from('venues')
			.select()
			.eq('id', id)
			.single();

		if (venue === null) return this.error('EditVenueAddEditorVenueNotFound', venueError);

		const { data: scholarID, error: scholarError } = await this.findScholar(emailOrORCID);
		if (scholarID === undefined) return this.error('ScholarNotFound', scholarError?.details);

		if (venue.admins.includes(scholarID))
			return { error: { message: this.locale.error.EditVenueAddEditorAlreadyEditor } };

		return this.editVenueAdmins(id, [...venue.admins, scholarID], messages);
	}

	async editVenueTitle(id: VenueID, title: string) {
		return this.updateVenue(id, { title }, 'EditVenueTitle');
	}

	async editVenueShortTitle(id: VenueID, short_title: string) {
		return this.updateVenue(id, { short_title }, 'EditVenueShortTitle');
	}

	async editVenueURL(id: VenueID, url: string) {
		return this.updateVenue(id, { url }, 'EditVenueURL');
	}

	async editVenueReviewSystemURL(id: VenueID, url: string | null) {
		return this.updateVenue(id, { review_system_url: url }, 'EditVenueReviewSystemURL');
	}

	async editVenueReplyEmails(id: VenueID, emails: string[]) {
		return this.updateVenue(id, { reply_emails: emails }, 'EditVenueReplyEmails');
	}

	async editVenueDefaultEditor(id: VenueID, scholar: ScholarID | null) {
		return this.updateVenue(id, { default_editor: scholar }, 'EditVenueDefaultEditor');
	}

	async editVenueRelevantVenues(id: VenueID, venues: string[]) {
		return this.updateVenue(id, { relevant_venues: venues }, 'EditVenueRelevantVenues');
	}

	/**
	 * Set or change the venue's web address.
	 *
	 * The unique index, not the availability check the field runs while someone types, is
	 * what decides who gets a contested address: two venues can both be told an address is
	 * free in the same second, and only one write can win. So the collision is read off the
	 * error rather than prevented, and the loser is told the address was taken rather than
	 * shown a generic failure. `23514` is the format constraint, which the field's own
	 * validation should have caught — it means something reached here unvalidated.
	 */
	async editVenueSlug(id: VenueID, slug: string, messages: EmailMessages = {}) {
		const { data: before } = await this.client
			.from('venues')
			.select('id, title, slug')
			.eq('id', id)
			.single();

		const next = slug.trim().toLowerCase();
		const { error } = await this.client.from('venues').update({ slug: next }).eq('id', id);
		if (error)
			return this.errorOrEmpty(
				rpcErrorKey(error, 'EditVenueSlug', {
					'23505': 'VenueAddressTaken',
					'23514': 'VenueAddressInvalid'
				}),
				error
			);

		// Consequential, and the sharpest of these: the whole payment model depends on links
		// pasted into a reviewing platform's email templates, and every one of them stops
		// resolving the moment this changes. The people who pasted them are exactly the
		// venue's editors and admins.
		if (before !== null && venuePath(before) !== next)
			return this.told(
				await this.emailVenueEditors(
					id,
					'VenueAddressChanged',
					() => [before.title, next, venuePath(before)],
					null,
					messages
				)
			);

		return {};
	}

	async editVenueInactive(id: VenueID, inactive: string | null, messages: EmailMessages = {}) {
		const { data: before } = await this.client
			.from('venues')
			.select('inactive')
			.eq('id', id)
			.single();
		const result = await this.updateVenue(id, { inactive }, 'EditVenueInactive');
		if (result.error) return result;

		// Only on an actual change of state, not on every edit of the message shown while
		// inactive. VenueApproved fires when a steward approves a proposal, which DESIGN.md is
		// explicit is NOT the moment a venue launches — this is that moment.
		const wasInactive = (before?.inactive ?? null) !== null;
		if (wasInactive !== (inactive !== null))
			return this.told(
				await this.emailVenueEditors(
					id,
					inactive !== null ? 'VenueDeactivated' : 'VenueReactivated',
					(path, title) => [title, path, inactive ?? ''],
					null,
					messages
				)
			);

		return result;
	}

	async editVenueAnonymousAssignments(id: VenueID, anonymous_assignments: boolean) {
		return this.updateVenue(id, { anonymous_assignments }, 'EditVenueAnonymousAssignments');
	}

	async editVenueVetThanks(id: VenueID, vet_thanks: boolean) {
		return this.updateVenue(id, { vet_thanks }, 'EditVenueVetThanks');
	}

	async editVenueWelcomeAmount(id: VenueID, amount: number) {
		return this.updateVenue(id, { welcome_amount: amount }, 'EditVenueWelcomeAmount');
	}

	async editVenuePaymentFree(id: VenueID, paymentFree: boolean) {
		return this.updateVenue(id, { payment_free: paymentFree }, 'EditVenuePaymentFree');
	}

	async setVenueHostingEnabled(id: VenueID, enabled: boolean): Promise<Result> {
		const { error } = await this.client.rpc('set_venue_hosting_enabled', {
			_venue: id,
			_enabled: enabled
		});
		return error
			? this.error(rpcErrorKey(error, 'EditVenueHosting', { RR010: 'HostingNotSteward' }), error)
			: {};
	}

	async setVenueHostsReviews(id: VenueID, hosts: boolean): Promise<Result> {
		const { error } = await this.client.rpc('set_venue_hosts_reviews', {
			_venue: id,
			_hosts: hosts
		});
		return error
			? this.error(
					rpcErrorKey(error, 'EditVenueHosting', {
						RR043: 'HostingNotEnabled',
						RR044: 'HostingNeedsPattern',
						RR045: 'HostingNeedsCover'
					}),
					error
				)
			: {};
	}

	async getVenueCover(id: VenueID): Promise<ReadResult<Pick<ScholarRow, 'id' | 'name'>[] | null>> {
		const { data, error } = await this.client.rpc('venue_cover', { _venue: id });
		if (error) return { data: null, ...this.error('LoadScholar', error) };
		return this.getScholarNames(data.map(({ scholar }) => scholar));
	}

	async editVenueManuscriptIDPattern(id: VenueID, pattern: string | null) {
		return this.updateVenue(id, { manuscript_id_pattern: pattern }, 'EditVenueManuscriptIDPattern');
	}

	async editVenueDeskRejectRefund(id: VenueID, refund: DeskRejectRefund) {
		return this.updateVenue(id, { desk_reject_refund: refund }, 'EditVenueHosting');
	}

	async editVenueReviewerLabelSet(id: VenueID, set: ReviewerLabelSet) {
		return this.updateVenue(id, { reviewer_label_set: set }, 'EditVenueHosting');
	}

	async editVenueReviewersNamed(id: VenueID, named: boolean) {
		return this.updateVenue(id, { reviewers_named: named }, 'EditVenueHosting');
	}

	async editVenueReviewsSeparate(id: VenueID, separate: boolean) {
		return this.updateVenue(id, { reviews_separate: separate }, 'EditVenueHosting');
	}

	async editVenueDiscussionOpens(id: VenueID, opens: DiscussionOpening) {
		return this.updateVenue(id, { discussion_opens: opens }, 'EditVenueHosting');
	}

	async editVenueDiscussAfterDecision(id: VenueID, on: boolean) {
		return this.updateVenue(id, { discuss_after_decision: on }, 'EditVenueDecision');
	}

	async editVenueReviewersSee(id: VenueID, sharing: DecisionSharing) {
		return this.updateVenue(id, { reviewers_see: sharing }, 'EditVenueDecision');
	}

	async editVenueReplyDays(id: VenueID, days: number) {
		return this.updateVenue(id, { reply_days: days }, 'EditVenueHosting');
	}

	async editVenueReviewingPolicies(id: VenueID, policies: string) {
		return this.updateVenue(id, { reviewing_policies: policies }, 'EditVenueHosting');
	}

	async editVenuePDFReports(id: VenueID, reports: PDFReportSetting) {
		return this.updateVenue(id, { pdf_reports: reports }, 'EditVenueHosting');
	}

	async editVenueReviewWaitsForPayment(id: VenueID, waits: boolean) {
		return this.updateVenue(id, { review_waits_for_payment: waits }, 'EditVenueHosting');
	}

	async editVenueTransactionReminderFrequency(id: VenueID, days: number) {
		return this.updateVenue(
			id,
			{ transaction_reminder_frequency_days: days },
			'EditVenueTransactionReminderFrequency'
		);
	}

	async getVenue(id: VenueID): Promise<ReadResult<VenueRow | null>> {
		return this.row('LoadVenue', this.client.from('venues').select().eq('id', id).maybeSingle());
	}

	/**
	 * Resolve a venue from a URL path segment.
	 *
	 * The segment is the venue's web address once it has chosen one, and its id until then.
	 * Which column to query is decided by looking at the segment rather than by trying one
	 * and falling back to the other: `venues_slug_check` forbids an address shaped like a
	 * UUID precisely so this stays a decision and not a guess, and a UUID compared against a
	 * text column (or the reverse) is a wasted round trip at best.
	 */
	async getVenueByPath(path: string): Promise<ReadResult<VenueRow | null>> {
		const segment = path.trim();
		return this.row(
			'LoadVenue',
			isUUID(segment)
				? this.client.from('venues').select().eq('id', segment).maybeSingle()
				: this.client.from('venues').select().eq('slug', segment.toLowerCase()).maybeSingle()
		);
	}

	/** Whether no venue holds this web address yet. Advisory: see `editVenueSlug`. */
	async isVenueAddressAvailable(slug: string): Promise<ReadResult<boolean>> {
		const { data, error } = await this.client
			.from('venues')
			.select('id')
			.eq('slug', slug.trim().toLowerCase())
			.maybeSingle();
		if (error) return { data: false, error: this.error('LoadVenue', error).error };
		return { data: data === null, error: undefined };
	}

	async getVenues(): Promise<ReadResult<VenueRow[] | null>> {
		return this.rows('LoadVenue', this.client.from('venues').select('*'));
	}

	async getVenuesByIDs(ids: VenueID[]): Promise<ReadResult<VenueRow[] | null>> {
		return this.rows('LoadVenue', this.client.from('venues').select().in('id', ids));
	}

	async getVenueRoles(venue: VenueID): Promise<ReadResult<RoleRow[] | null>> {
		return this.rows('LoadRole', this.client.from('roles').select('*').eq('venueid', venue));
	}

	/** How many tokens of the given currency the venue's reserve holds. A count
	 * rather than the rows: the dashboard and the gift form only ever wanted the
	 * number, and a reserve large enough to serve a community is far past the
	 * `max_rows` cap that silently truncated the array they used to count. */
	async isVenueParticipant(
		venue: VenueID,
		scholar: ScholarID
	): Promise<ReadResult<boolean | null>> {
		// Two counts rather than rows: only whether there is any matters. `submissions!inner`
		// so the status filter limits the assignments, not just the embedded submission.
		const [assigned, authored] = await Promise.all([
			this.count(
				'LoadAssignment',
				this.client
					.from('assignments')
					.select('id, submissions!inner(status)', { count: 'exact' })
					.eq('venue', venue)
					.eq('scholar', scholar)
					.eq('approved', true)
					.eq('completed', false)
					.eq('submissions.status', 'reviewing')
					.limit(0)
			),
			this.count(
				'LoadSubmission',
				this.client
					.rpc('my_submissions', {}, { count: 'exact', get: true })
					.eq('venue', venue)
					.eq('status', 'reviewing')
					.limit(0)
			)
		]);
		if (assigned.error) return { data: null, error: assigned.error };
		if (authored.error) return { data: null, error: authored.error };
		return { data: (assigned.data ?? 0) + (authored.data ?? 0) > 0 };
	}

	async getVenueTokenCount(
		venue: VenueID,
		currency: CurrencyID
	): Promise<ReadResult<number | null>> {
		return this.count(
			'LoadToken',
			this.client
				.from('tokens')
				.select('id', { count: 'exact' })
				.eq('venue', venue)
				.eq('currency', currency)
				.limit(0)
		);
	}

	async getVenueSubmissions(
		venue: VenueID,
		status: SubmissionStatus | null
	): Promise<ReadResult<SubmissionRow[] | null>> {
		// Paged: a venue's done submissions only accumulate, and an unpaged read
		// would silently stop at max_rows.
		const rows = await this.allRows('LoadSubmission', (from, to) => {
			const query = this.client.from('submissions').select(SUBMISSION_COLUMNS).eq('venue', venue);
			return (status === null ? query : query.eq('status', status)).order('id').range(from, to);
		});
		return rows.data === null ? { data: null, error: rows.error } : this.withAuthors(rows.data);
	}

	/** Enough of every submission in the venue to recognize one by its manuscript
	 * ID, paged past PostgREST's `max_rows`.
	 *
	 * The bulk importer flags a row whose manuscript ID is already here, so this
	 * list being complete is the whole point of it: a single unpaged select is
	 * capped at `max_rows` (1000, see supabase/config.toml), which silently
	 * returned an arbitrary thousand and let the importer pass duplicates against
	 * everything past them. The unique index on (venue, externalid) still refused
	 * those, but only after the editor had finished mapping columns and matching
	 * names -- and a venue big enough to hit the cap is exactly the one this
	 * feature exists for.
	 *
	 * The id and title travel with each external ID so a skipped row can name and
	 * link the manuscript it collided with. An ID alone said a row was already here
	 * without saying which paper that was, which is the one thing an editor needs
	 * to tell a re-exported queue apart from two different papers sharing an ID.
	 *
	 * Ordered, because `.range()` paging without an ORDER BY has no defined page
	 * boundary and can both repeat and skip rows. A failed page returns the error
	 * rather than the rows gathered so far: a partial list here is the bug. */
	async getVenueSubmissionIdentities(
		venue: VenueID
	): Promise<ReadResult<Pick<SubmissionRow, 'id' | 'externalid' | 'title'>[] | null>> {
		const size = 1000;
		const all: Pick<SubmissionRow, 'id' | 'externalid' | 'title'>[] = [];
		for (let from = 0; ; from += size) {
			const { data, error } = await this.client
				.from('submissions')
				.select('id, externalid, title')
				.eq('venue', venue)
				.order('externalid')
				.range(from, from + size - 1);
			if (error) return { data: null, ...this.error('LoadSubmission', error) };
			if (data === null) break;
			all.push(...data);
			// A short page is the last one. An exactly-full final page costs one
			// more round trip that comes back empty, which is the price of not
			// guessing.
			if (data.length < size) break;
		}
		return { data: all };
	}

	async getSubmissionPayments(
		venue: VenueID,
		externalIDs: string[]
	): Promise<ReadResult<SubmissionPayments | null>> {
		// Each manuscript ID is unique within a venue (submissions_venue_externalid_unique),
		// so a chunk of IDs matches at most that many rows.
		const found = await this.inChunks('LoadSubmission', externalIDs, (chunk) =>
			this.client
				.from('submissions')
				.select('id, venue, externalid, title, imported')
				.eq('venue', venue)
				.in('externalid', chunk)
		);
		if (found.data === null) return { data: null, error: found.error };
		// The authors and their charges, for the admins and editors this page is for (#254).
		const submissions = await this.withAuthors(found.data);
		if (submissions.data === null) return { data: null, error: submissions.error };

		const chargeIDs = [
			...new Set(
				submissions.data.flatMap((s) => s.transactions).filter((t) => t !== NULL_TRANSACTION)
			)
		];
		const transactions = await this.inChunks('LoadTransaction', chargeIDs, (chunk) =>
			this.client.from('transactions').select('id, status').in('id', chunk)
		);
		if (transactions.data === null) return { data: null, error: transactions.error };

		// Only the authors who were charged: a non-paying co-author is nobody to write to.
		const charged = [
			...new Set(
				submissions.data.flatMap((s) =>
					s.authors.filter((_, index) => s.transactions[index] !== NULL_TRANSACTION)
				)
			)
		];
		const authors = await this.inChunks('LoadScholar', charged, (chunk) =>
			this.client.from('scholars').select('id, name, email').in('id', chunk)
		);
		if (authors.data === null) return { data: null, error: authors.error };

		return {
			data: {
				submissions: submissions.data,
				transactions: transactions.data,
				authors: authors.data
			}
		};
	}

	/** The number of the venue's submissions the current scholar would actually find
	 * in the submissions list. RLS decides what is visible, but the list drops two
	 * further categories on the client (sortSubmissions.ts), so a raw count promised
	 * rows that were never rendered. Both exclusions are applied here rather than
	 * counting rows and subtracting: the point of a head count is not to fetch them.
	 *
	 * The list's other filters — the search box and the needs-editor checkbox — are
	 * deliberately NOT applied. Those are interactive state, not facts about what
	 * this scholar may see. */
	async getVenueSubmissionCount(
		venue: VenueID,
		conflicted: SubmissionID[] = []
	): Promise<ReadResult<number | null>> {
		// Only active submissions: the tile links to the list's default mode.
		let query = this.client
			.from('submissions')
			.select('id', { count: 'exact' })
			.eq('venue', venue)
			.eq('status', 'reviewing');

		// Submissions this scholar has declared a conflict on are hidden from the list.
		if (conflicted.length > 0) query = query.not('id', 'in', `(${conflicted.join(',')})`);

		return this.count('LoadSubmission', query.limit(0));
	}

	async getVenueSubmissionTypes(venue: VenueID): Promise<ReadResult<SubmissionType[] | null>> {
		return this.rows(
			'LoadSubmissionType',
			this.client.from('submission_types').select('*').eq('venue', venue)
		);
	}

	async getVenueVolunteers(venue: VenueID): Promise<ReadResult<VenueVolunteer[] | null>> {
		return this.allRows('LoadVolunteer', (from, to) =>
			venueVolunteersQuery(this.client, venue).order('id').range(from, to)
		);
	}

	async getVenueSettingsVolunteers(
		venue: VenueID
	): Promise<ReadResult<VenueSettingsVolunteer[] | null>> {
		return this.allRows('LoadVolunteer', (from, to) =>
			venueSettingsVolunteersQuery(this.client, venue).order('id').range(from, to)
		);
	}

	async getVenueCommitments(venue: VenueID): Promise<ReadResult<VenueCommitment[] | null>> {
		// Paged: a large venue's roster runs past `max_rows`, and a truncated one
		// silently drops volunteers from the roster, from name matching in the bulk
		// importer, and from the unmatched assignments picker.
		return this.allRows('LoadVolunteer', (from, to) =>
			venueCommitmentsQuery(this.client, venue).order('id').range(from, to)
		);
	}

	async getVenueEditors(venue: VenueID): Promise<ReadResult<VenueEditor[] | null>> {
		const { data, error } = await venueEditorsQuery(this.client, venue);
		if (error) return { data: null, ...this.error('LoadVolunteer', error) };
		// One entry per person: someone in two top-priority roles is one editor.
		const editors = new Map<ScholarID, VenueEditor>();
		for (const row of data)
			if (!editors.has(row.scholarid))
				editors.set(row.scholarid, {
					id: row.scholarid,
					role: row.roleid,
					name: row.scholars?.name ?? null
				});
		return { data: [...editors.values()] };
	}

	async getVenueVolunteerCounts(
		venue: VenueID
	): Promise<ReadResult<{ role: RoleID; volunteer_count: number }[] | null>> {
		return this.rows('LoadVolunteer', this.client.rpc('venue_volunteer_counts', { _venue: venue }));
	}

	async getVenueAssignments(venue: VenueID): Promise<ReadResult<AssignmentRow[] | null>> {
		// Paged: a venue's assignments accumulate with every submission, and an unpaged
		// read silently stopped at max_rows, leaving reviewers off the submissions list.
		return this.allRows('LoadAssignment', (from, to) =>
			this.client.from('assignments').select('*').eq('venue', venue).order('id').range(from, to)
		);
	}

	async getOfferBudget(role: RoleID): Promise<ReadResult<OfferBudget | null>> {
		const { data, error } = await this.client.rpc('my_offer_budget', { _role: role });
		return { data: data?.[0] ?? null, ...(error ? this.error('LoadOfferBudget', error) : {}) };
	}

	async getVenueSubmissionEditors(
		venue: VenueID
	): Promise<ReadResult<{ submission: SubmissionID; has_editor: boolean }[] | null>> {
		// Paged: one row per submission, done ones included, and a submission missing from
		// the answer reads as one with no editor.
		return this.allRows('LoadAssignment', (from, to) =>
			this.client
				.rpc('venue_submission_editors', { _venue: venue })
				.order('submission')
				.range(from, to)
		);
	}

	async getScholarActiveAssignmentRoles(
		scholar: ScholarID,
		venue: VenueID
	): Promise<ReadResult<Pick<AssignmentRow, 'role'>[] | null>> {
		return this.rows(
			'LoadAssignment',
			this.client
				.from('assignments')
				.select('role')
				.eq('scholar', scholar)
				.eq('venue', venue)
				.eq('approved', true)
				.eq('completed', false)
		);
	}

	async getAssignmentLoads(
		venue: VenueID,
		scholars: ScholarID[]
	): Promise<ReadResult<AssignmentLoad[] | null>> {
		if (scholars.length === 0) return { data: [] };
		// Paged: a roster's worth of scholars can run past PostgREST's max_rows.
		return this.allRows('LoadAssignment', (from, to) =>
			this.client.rpc('assignment_loads', { _venue: venue, _scholars: scholars }).range(from, to)
		);
	}

	async getCompletedCounts(
		venue: VenueID,
		scholars: ScholarID[]
	): Promise<ReadResult<CompletedCount[] | null>> {
		if (scholars.length === 0) return { data: [] };
		// Paged, as getAssignmentLoads is.
		return this.allRows('LoadAssignment', (from, to) =>
			this.client.rpc('completed_counts', { _venue: venue, _scholars: scholars }).range(from, to)
		);
	}

	async getVenueVolunteerJournals(venue: VenueID): Promise<ReadResult<VolunteerJournals[] | null>> {
		// Through volunteers, as the roster is, so RLS limits it to the same people the
		// viewer may see on the roster. Paged for the same reason.
		const { data, error } = await this.allRows('LoadVolunteer', (from, to) =>
			this.client
				.from('volunteers')
				.select('scholarid, scholars(orcid_profiles(work_journals)), roles!inner(venueid)')
				.eq('roles.venueid', venue)
				.order('id')
				.range(from, to)
		);
		if (data === null) return { data: null, error };
		// A scholar volunteering in two roles appears twice; one entry each.
		const byScholar = new Map<ScholarID, VolunteerJournals>();
		for (const row of data)
			if (!byScholar.has(row.scholarid))
				byScholar.set(row.scholarid, {
					scholar: row.scholarid,
					journals: workJournals(row.scholars?.orcid_profiles?.work_journals)
				});
		return { data: [...byScholar.values()] };
	}

	async getVenueFileKinds(venue: VenueID): Promise<ReadResult<FileKindRow[] | null>> {
		return this.rows(
			'LoadFileKind',
			this.client
				.from('venue_file_kinds')
				.select('*')
				.eq('venueid', venue)
				.eq('retired', false)
				.order('rank')
		);
	}

	async getDraftFiles(draft: SubmissionDraftID): Promise<ReadResult<DraftFile[] | null>> {
		return this.rows('LoadDraftFiles', this.client.rpc('draft_files', { _draft: draft }));
	}

	async getPaperFiles(submission: SubmissionID): Promise<ReadResult<PaperFile[] | null>> {
		return this.rows('LoadPaperFiles', this.client.rpc('paper_files', { _submission: submission }));
	}

	async getPaperFilesStatus(
		submission: SubmissionID
	): Promise<ReadResult<PaperFilesStatus | null>> {
		return this.row('LoadPaperFiles', this.client.rpc('files_status', { _submission: submission }));
	}

	async getAccessibilityRequest(
		submission: SubmissionID
	): Promise<ReadResult<AccessibilityRequest | null>> {
		return this.row(
			'LoadPaperFiles',
			this.client.rpc('accessibility_request', { _submission: submission }).maybeSingle()
		);
	}

	async getVenueEmailTemplates(
		venue: VenueID
	): Promise<ReadResult<VenueEmailTemplateRow[] | null>> {
		return this.rows(
			'LoadEmailTemplates',
			this.client.from('venue_email_templates').select('*').eq('venueid', venue)
		);
	}

	async getVenueCheckItems(venue: VenueID): Promise<ReadResult<CheckItemRow[] | null>> {
		return this.rows(
			'LoadCheckItems',
			this.client.from('venue_check_items').select('*').eq('venueid', venue).order('rank')
		);
	}

	async getVenueDecisions(venue: VenueID): Promise<ReadResult<VenueDecisionRow[] | null>> {
		return this.rows(
			'LoadVenueDecision',
			this.client
				.from('venue_decisions')
				.select('*')
				.eq('venueid', venue)
				.order('rank', { nullsFirst: false })
		);
	}

	async getVenueReviewQuestions(venue: VenueID): Promise<ReadResult<ReviewQuestionRow[] | null>> {
		return this.rows(
			'LoadReviewQuestion',
			this.client.from('review_questions').select('*').eq('venueid', venue).order('rank')
		);
	}

	async getVenueSubmissionQuestions(
		venue: VenueID
	): Promise<ReadResult<SubmissionQuestionRow[] | null>> {
		return this.rows(
			'LoadSubmissionQuestion',
			this.client.from('submission_questions').select('*').eq('venueid', venue).order('rank')
		);
	}

	async getMySubmissionDrafts(venue?: VenueID): Promise<ReadResult<DraftSummary[] | null>> {
		// The policy admits only the caller's own.
		const query = submissionDraftsQuery(this.client);
		return this.rows('LoadSubmissionDraft', venue === undefined ? query : query.eq('venue', venue));
	}

	async getSubmissionDraft(id: SubmissionDraftID): Promise<ReadResult<SubmissionDraftRow | null>> {
		const { data, error } = await this.client
			.from('submission_drafts')
			.select('*')
			.eq('id', id)
			.maybeSingle();
		if (error) return { data: null, ...this.error('LoadSubmissionDraft', error) };
		return { data };
	}

	async getVenueDeclineReasons(venue: VenueID): Promise<ReadResult<DeclineReasonRow[] | null>> {
		return this.rows(
			'LoadDeclineReason',
			this.client
				.from('decline_reasons')
				.select('*')
				.eq('venueid', venue)
				.order('rank', { ascending: true })
		);
	}

	async getVenuePreferenceLevels(venue: VenueID): Promise<ReadResult<PreferenceLevelRow[] | null>> {
		return this.rows(
			'LoadPreferenceLevel',
			this.client
				.from('preference_levels')
				.select('*')
				.eq('venueid', venue)
				.order('rank', { ascending: true })
		);
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Proposals & supporters
	// ─────────────────────────────────────────────────────────────────────────

	async exportScholarData(scholar: ScholarID): Promise<Result<unknown>> {
		const { data, error } = await this.client.rpc('export_scholar_data', { _scholar: scholar });
		if (error)
			return this.error(
				rpcErrorKey(error, 'ExportScholarData', { RR006: 'NotYourAccount' }),
				error
			);
		return { data, error: undefined };
	}

	async eraseScholar(scholar: ScholarID): Promise<Result> {
		// Irreversible by design: the point is that the data is gone. The caller is
		// responsible for confirming intent and for signing the scholar out
		// afterwards — their session outlives the identity behind it.
		const { error } = await this.client.rpc('erase_scholar', { _scholar: scholar });
		if (error)
			return this.error(rpcErrorKey(error, 'EraseScholar', { RR006: 'NotYourAccount' }), error);
		return { error: undefined, data: undefined };
	}

	async setSteward(scholar: ScholarID, steward: boolean): Promise<Result<boolean>> {
		const { data, error } = await this.client.rpc('set_steward', {
			_scholar: scholar,
			_steward: steward
		});
		if (error)
			return this.error(
				rpcErrorKey(error, steward ? 'PromoteSteward' : 'DemoteSteward', {
					RR010: 'NotSteward',
					RR011: 'ScholarNotFound',
					RR012: 'LastSteward',
					RR013: 'CannotDemoteSelf'
				}),
				error
			);
		// `changed` distinguishes "we promoted them" from "they already were one",
		// which the RPC reports rather than raising.
		const changed = booleanField(data, 'changed') ?? false;

		// Consequential, and only on an actual change: stewardship is authority over the
		// platform rather than over one venue, and both acquiring and losing it used to happen
		// in silence.
		if (changed)
			await this.emailScholars([scholar], steward ? 'StewardAppointed' : 'StewardRemoved', []);

		return { data: changed, error: undefined };
	}

	async addSteward(emailOrORCID: string): Promise<Result<ScholarID>> {
		const { data: id, error: findError } = await this.findScholar(emailOrORCID);
		if (id === undefined) return this.error('ScholarNotFound', findError?.details);

		// No client-side "are they already a steward?" test: addCurrencyMinter can
		// afford one because its caller already holds the array, but here the answer
		// comes back from the RPC, which is free of the check-then-write race.
		const { data: changed, error } = await this.setSteward(id, true);
		if (error) return { error };
		if (changed !== true) return this.error('AlreadySteward');
		return { data: id, error: undefined };
	}

	async proposeVenue(
		scholarid: ScholarID,
		title: string,
		url: string,
		editors: string[],
		currency: CurrencyID | null,
		minters: string[],
		census: number,
		message: string,
		paymentFree: boolean = false
	): Promise<Result<string>> {
		// Make a proposal
		// De-duplicated here rather than trusted from the form, because every writer of these
		// arrays owes the same guarantee: ProposalCreatedEditors sends one message per listed
		// address, so a doubled editor is invited twice.
		const { data, error: insertError } = await this.client
			.from('proposals')
			.insert({
				title,
				url,
				editors: dedupeAddresses(editors),
				census,
				currency,
				minters: dedupeAddresses(minters),
				payment_free: paymentFree
			})
			.select()
			.single();

		if (insertError || data === null) return this.error('CreateProposal', insertError);

		const proposalid = data.id;

		const { error } = await this.addVenueProposalSupporter(scholarid, proposalid, message);

		if (error) return { error };

		const notified: Notification[] = [];

		// Notify the stewards as a group, not individually. The shared inbox gives them one
		// thread they can assign and resolve between themselves; a per-steward fan-out gave
		// each of them a private copy and no way to see who had picked the proposal up.
		const stewardResult = await this.queueStewardEmail('ProposalCreatedStewards', [
			title,
			proposalid
		]);
		if (stewardResult.notified) notified.push(...stewardResult.notified);

		// Notify the proposal's editors. They are plain addresses rather than scholars, so
		// the RPC reads them back off the proposal row we just wrote instead of accepting
		// them here.
		const editorResult = await this.queueEmail('ProposalCreatedEditors', [title, proposalid], {
			proposal: proposalid
		});
		if (editorResult.notified) notified.push(...editorResult.notified);

		return { data: proposalid, notified };
	}

	async editVenueProposalTitle(venue: ProposalID, title: string): Promise<Result> {
		return this.updateProposal(venue, { title }, 'EditProposalTitle');
	}

	async editVenueProposalCensus(venue: ProposalID, census: number): Promise<Result> {
		return this.updateProposal(venue, { census }, 'EditProposalCensus');
	}

	async editVenueProposalEditors(venue: ProposalID, editors: string[]): Promise<Result> {
		return this.updateProposal(venue, { editors: dedupeAddresses(editors) }, 'EditProposalEditors');
	}

	async editVenueProposalMinters(venue: ProposalID, minters: string[]): Promise<Result> {
		return this.updateProposal(venue, { minters: dedupeAddresses(minters) }, 'EditProposalMinters');
	}

	async editVenueProposalURL(venue: ProposalID, url: string): Promise<Result> {
		return this.updateProposal(venue, { url }, 'EditProposalURL');
	}

	async deleteVenueProposal(proposal: ProposalID): Promise<Result> {
		// The database chooses the recipients and reads the title from the proposal, and the
		// body is rendered at send time, so nothing here decides what the email says.
		// Declining and deleting happen in one transaction — see the note on the RPC.
		const { error } = await this.client.rpc('decline_venue_proposal', { _proposal_id: proposal });
		if (error) return this.error('DeleteProposal');
		else return {};
	}

	async approveVenueProposal(proposal: ProposalID): Promise<Result<string>> {
		// Provisioning the venue — its currency (if none was proposed), the venue
		// itself, the editor role, the editor volunteers, the default submission
		// type, and the default compensation — plus linking the proposal to the
		// new venue, all happen atomically inside the approve_venue_proposal RPC.
		// A partial failure can no longer orphan any of those records. The
		// notification emails are dispatched here from the ids the RPC returns.
		const { data, error } = await this.client.rpc('approve_venue_proposal', {
			_proposal_id: proposal
		});
		// RR014 is the one refusal a steward can act on: none of the proposed editors have
		// accounts, so there is nobody to administer the venue. Everything else is genuinely
		// "couldn't create the venue".
		if (error)
			return this.error(
				rpcErrorKey(error, 'ApproveProposalNoVenue', { RR014: 'ApproveProposalNoScholars' }),
				error
			);

		const venueID = stringField(data, 'venue_id');
		const editorIDs = stringArrayField(data, 'editor_ids');
		const supporterIDs = stringArrayField(data, 'supporter_ids');
		const title = stringField(data, 'title');
		if (venueID === null || editorIDs === null || supporterIDs === null || title === null)
			return this.error('ApproveProposalNoVenue');

		const scholarsToEmail = [...editorIDs, ...supporterIDs];
		const emailResult = await this.emailScholars(scholarsToEmail, 'VenueApproved', [
			title,
			await this.venuePathOf(venueID)
		]);

		return { data: venueID, notified: emailResult.notified };
	}

	async addVenueProposalSupporter(
		scholarid: ScholarID,
		proposalid: ProposalID,
		message: string
	): Promise<Result> {
		// Make the first supporter
		const { error } = await this.client
			.from('supporters')
			.insert({ proposalid, scholarid, message });

		if (error) return this.error('CreateSupporter', error);

		// Tell the proposal's listed editors. Stewards weigh community support when deciding,
		// and the people the proposal was made on behalf of had no way to see it accumulating
		// short of reloading the page. Goes through queue_email's `_proposal` branch because
		// those are addresses on the row rather than accounts.
		const [{ data: proposal }, { data: supporter }] = await Promise.all([
			this.client.from('proposals').select('title').eq('id', proposalid).single(),
			this.client.from('scholars').select('name').eq('id', scholarid).single()
		]);
		await this.queueEmail(
			'ProposalSupported',
			[proposal?.title ?? '', supporter?.name ?? 'A scholar', proposalid],
			{ proposal: proposalid }
		);

		return {};
	}

	async editVenueProposalSupport(support: SupporterID, message: string): Promise<Result> {
		const { error } = await this.client.from('supporters').update({ message }).eq('id', support);
		return this.errorOrEmpty('EditSupport', error);
	}

	async deleteVenueProposalSupport(support: SupporterID): Promise<Result> {
		const { error } = await this.client.from('supporters').delete().eq('id', support);
		if (error) return this.error('RemoveSupport', error);
		else return {};
	}

	async getProposal(id: ProposalID): Promise<ReadResult<ProposalRow | null>> {
		return this.row(
			'LoadProposal',
			this.client.from('proposals').select().eq('id', id).maybeSingle()
		);
	}

	async getUnassignedProposals(): Promise<ReadResult<ProposalRow[] | null>> {
		return this.rows('LoadProposal', this.client.from('proposals').select().is('venue', null));
	}

	async getProposalSupporters(
		proposal: ProposalID
	): Promise<ReadResult<ProposalSupporter[] | null>> {
		return this.rows('LoadProposal', proposalSupportersQuery(this.client, proposal));
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Currencies & tokens
	// ─────────────────────────────────────────────────────────────────────────

	async updateCurrencyName(id: CurrencyID, name: string): Promise<Result> {
		return this.updateCurrency(id, { name }, 'UpdateCurrencyName');
	}

	async updateCurrencyDescription(id: CurrencyID, description: string) {
		return this.updateCurrency(id, { description }, 'UpdateCurrencyDescription');
	}

	async updateCurrencyTargets(id: CurrencyID, min: number, max: number) {
		return this.updateCurrency(id, { target_min: min, target_max: max }, 'UpdateCurrencyTargets');
	}

	async editCurrencyMinters(id: CurrencyID, minters: string[]): Promise<Result> {
		// Read the list being replaced so the difference can be told to the people it is about.
		// Both the add and the remove path come through here — addCurrencyMinter delegates to
		// it — so diffing here covers both rather than notifying in one and not the other.
		const { data: before } = await this.client
			.from('currencies')
			.select('name, minters')
			.eq('id', id)
			.single();

		const result = await this.updateCurrency(id, { minters }, 'EditCurrencyMinters');
		if (result.error) return result;

		// Holding a currency's minting authority, or losing it, is a privilege change and is
		// consequential: it decides who can approve new tokens into existence. Neither end of
		// it used to write to anybody.
		const was = new Set(before?.minters ?? []);
		const now = new Set(minters);
		const added = [...now].filter((scholar) => !was.has(scholar));
		const removed = [...was].filter((scholar) => !now.has(scholar));
		if (added.length > 0) await this.emailScholars(added, 'MinterAdded', [before?.name ?? '', id]);
		if (removed.length > 0)
			await this.emailScholars(removed, 'MinterRemoved', [before?.name ?? '']);

		return result;
	}

	async addCurrencyMinter(
		id: CurrencyID,
		minters: string[],
		emailOrORCID: string
	): Promise<Result> {
		const { data: scholarID, error: scholarError } = await this.findScholar(emailOrORCID);
		if (scholarID === undefined) return this.error('ScholarNotFound', scholarError?.details);

		if (minters.includes(scholarID)) return this.error('AlreadyMinter');

		return this.editCurrencyMinters(id, Array.from(new Set([...minters, scholarID])));
	}

	async mintTokens(
		creator: ScholarID,
		currencyID: CurrencyID,
		amount: number,
		to: VenueID,
		/** Why are these tokens being minted? */
		purpose: string
	): Promise<Result<TokenID[]>> {
		// Minting the tokens into the venue reserve and recording the approved
		// mint transaction happen atomically inside the mint_tokens RPC.
		const { data, error } = await this.client.rpc('mint_tokens', {
			_currency: currencyID,
			_amount: amount,
			_to_venue: to,
			_purpose: purpose
		});
		if (error) return this.error('MintTokens', error);

		const tokenIDs = stringArrayField(data, 'token_ids');
		if (tokenIDs === null) return this.error('MintTokens');

		// Tell the venue's admins and the currency's other minters. Minting changes the supply
		// that every holder's balance is denominated in, and only the shortfall path
		// (VenueOutOfTokens) ever announced itself — so a deliberate mint was invisible to
		// everyone except whoever performed it.
		//
		// Default OFF for this preference: at an active venue it is frequent, and an admin who
		// never asked to watch the money supply should not be opted into watching it.
		const [currencyRow, venueRow] = await Promise.all([
			this.client.from('currencies').select('name, minters').eq('id', currencyID).single(),
			this.client.from('venues').select('id, title, slug, admins').eq('id', to).single()
		]);
		const audience = new Set<ScholarID>([
			...(venueRow.data?.admins ?? []),
			...(currencyRow.data?.minters ?? [])
		]);
		audience.delete(creator);
		if (audience.size > 0 && venueRow.data !== null)
			await this.emailScholars(
				[...audience],
				'TokensMinted',
				[
					amount.toString(),
					currencyRow.data?.name ?? '',
					venueRow.data.title,
					venuePath(venueRow.data)
				],
				to
			);

		return { data: tokenIDs };
	}

	async getCurrency(id: CurrencyID): Promise<ReadResult<CurrencyRow | null>> {
		return this.row(
			'LoadCurrency',
			this.client.from('currencies').select().eq('id', id).maybeSingle()
		);
	}

	async getCurrencies(): Promise<ReadResult<CurrencyRow[] | null>> {
		return this.rows('LoadCurrency', this.client.from('currencies').select('*'));
	}

	async getCurrenciesByIDs(ids: CurrencyID[]): Promise<ReadResult<CurrencyRow[] | null>> {
		return this.rows('LoadCurrency', this.client.from('currencies').select('*').in('id', ids));
	}

	async getCurrencyVenues(currency: CurrencyID): Promise<ReadResult<VenueRow[] | null>> {
		return this.rows('LoadVenue', this.client.from('venues').select().eq('currency', currency));
	}

	async getVenuesByCurrencies(currencies: CurrencyID[]): Promise<ReadResult<VenueRow[] | null>> {
		if (currencies.length === 0) return { data: [] };
		return this.rows(
			'LoadVenue',
			this.client.from('venues').select().in('currency', currencies).order('title')
		);
	}

	/** Total supply of a currency, and how many scholars and venues hold any of
	 * it. The currency page used to download every token row in the currency and
	 * compute all three in the browser with `.length` and two `Set`s — so past a
	 * thousand tokens it reported 1000, and holder counts drawn from an arbitrary
	 * sample of them. Three SQL aggregates in one round trip. */
	async getCurrencyHolderCounts(
		currency: CurrencyID
	): Promise<ReadResult<CurrencyHolderCounts | null>> {
		const { data, error } = await this.client.rpc('currency_holder_counts', {
			_currency: currency
		});
		if (error) {
			this.error('LoadToken', error);
			return { data: null };
		}
		return { data: data as unknown as CurrencyHolderCounts };
	}

	async getCurrencyHealth(currency: CurrencyID): Promise<ReadResult<CurrencyHealth | null>> {
		const { data, error } = await this.client.rpc('currency_health', { _currency: currency });
		if (error || !isCurrencyHealth(data)) {
			this.error('LoadCurrencyHealth', error);
			return { data: null };
		}
		return { data };
	}

	async getCurrencyFlows(
		currency: CurrencyID,
		months = 12
	): Promise<ReadResult<CurrencyFlow[] | null>> {
		const { data, error } = await this.client.rpc('currency_flows', {
			_currency: currency,
			_months: months
		});
		if (error || data === null) {
			this.error('LoadCurrencyHealth', error);
			return { data: null };
		}
		return { data };
	}

	async getCurrencyReserves(currency: CurrencyID): Promise<ReadResult<CurrencyReserve[] | null>> {
		const { data, error } = await this.client.rpc('currency_reserves', { _currency: currency });
		if (error || data === null) {
			this.error('LoadCurrencyHealth', error);
			return { data: null };
		}
		return { data };
	}

	async getCurrencyReciprocity(currency: CurrencyID): Promise<ReadResult<Reciprocity | null>> {
		const { data, error } = await this.client.rpc('currency_reciprocity', { _currency: currency });
		if (error) {
			this.error('LoadCurrencyHealth', error);
			return { data: null };
		}
		return { data: isReciprocity(data) ? data : null };
	}

	async getCurrencyLargestHolders(
		currency: CurrencyID
	): Promise<ReadResult<LargestHolder[] | null>> {
		const { data, error } = await this.client.rpc('currency_largest_holders', {
			_currency: currency
		});
		if (error || data === null) {
			this.error('LoadLargestHolders', error);
			return { data: null };
		}
		return { data: data.filter(isLargestHolder) };
	}

	async requestTokenReturn(
		currency: CurrencyID,
		scholar: ScholarID,
		name: string,
		note: string
	): Promise<Result> {
		const { data, error } = await this.client.rpc('request_token_return', {
			_currency: currency,
			_scholar: scholar,
			_note: note
		});
		if (error)
			return this.error(
				error.hint === 'unverified' ? 'RequestTokenReturnUnverified' : 'RequestTokenReturn',
				error
			);
		// Zero is not a failure: they were asked within 90 days, or have no verified address.
		const holders = this.locale.page.currency.holders;
		return {
			data: undefined,
			notified: [{ message: (data === 1 ? holders.sent : holders.notSent).replace('{name}', name) }]
		};
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Exchange rates (#34)
	// ─────────────────────────────────────────────────────────────────────────

	async getCurrencyExchanges(currency: CurrencyID): Promise<ReadResult<ExchangeRow[] | null>> {
		return this.rows(
			'LoadExchange',
			this.client
				.from('exchanges')
				.select()
				.or(`currency_from.eq.${currency},currency_to.eq.${currency}`)
				.order('proposed', { ascending: false })
		);
	}

	async getActiveExchanges(): Promise<ReadResult<ExchangeRow[] | null>> {
		return this.rows(
			'LoadExchange',
			this.client
				.from('exchanges')
				.select()
				.eq('kind', 'rate')
				.eq('status', 'active')
				.order('decided_at', { ascending: false })
		);
	}

	async getOpenExchanges(currencies: CurrencyID[]): Promise<ReadResult<ExchangeRow[] | null>> {
		if (currencies.length === 0) return { data: [] };
		const ids = currencies.join(',');
		return this.rows(
			'LoadExchange',
			this.client
				.from('exchanges')
				.select()
				.eq('status', 'proposed')
				.or(`currency_from.in.(${ids}),currency_to.in.(${ids})`)
				.order('proposed')
		);
	}

	async getExchangeVolumes(currency: CurrencyID): Promise<ReadResult<Record<string, number>>> {
		const { data, error } = await this.client.rpc('exchange_volumes', { _currency: currency });
		if (error) return { data: {}, ...this.error('LoadExchange', error) };
		return { data: Object.fromEntries(data.map((row) => [row.exchange, row.converted_90d])) };
	}

	async proposeExchange(
		from: CurrencyID,
		to: CurrencyID,
		amountFrom: number,
		amountTo: number,
		note: string
	): Promise<Result<{ id: ExchangeID; active: boolean }>> {
		const { data, error } = await this.client.rpc('propose_exchange', {
			_from: from,
			_to: to,
			_amount_from: amountFrom,
			_amount_to: amountTo,
			_note: note
		});
		if (error) return rpcError(this, error, 'ProposeExchange', { RR038: 'ExchangeProposalExists' });
		if (
			typeof data !== 'object' ||
			data === null ||
			Array.isArray(data) ||
			typeof data.id !== 'string' ||
			typeof data.active !== 'boolean'
		)
			return this.error('ProposeExchange');
		const feedback = this.locale.page.currencyExchange.feedback;
		return {
			data: { id: data.id, active: data.active },
			notified: [{ message: data.active ? feedback.proposedActive : feedback.proposed }]
		};
	}

	async proposeMerger(
		from: CurrencyID,
		to: CurrencyID,
		amountFrom: number,
		amountTo: number,
		note: string
	): Promise<Result<{ id: ExchangeID; active: boolean }>> {
		const { data, error } = await this.client.rpc('propose_merger', {
			_from: from,
			_to: to,
			_amount_from: amountFrom,
			_amount_to: amountTo,
			_note: note
		});
		if (error)
			return rpcError(this, error, 'ProposeMerger', {
				RR038: 'ExchangeProposalExists',
				RR042: 'MergerUnderWay'
			});
		if (
			typeof data !== 'object' ||
			data === null ||
			Array.isArray(data) ||
			typeof data.id !== 'string' ||
			typeof data.active !== 'boolean'
		)
			return this.error('ProposeMerger');
		const feedback = this.locale.page.currencyExchange.feedback;
		return {
			data: { id: data.id, active: data.active },
			notified: [{ message: data.active ? feedback.mergerStarted : feedback.mergerProposed }]
		};
	}

	async getMergerPreview(
		from: CurrencyID,
		to: CurrencyID,
		amountFrom: number,
		amountTo: number
	): Promise<ReadResult<MergerPreview | null>> {
		const { data, error } = await this.client.rpc('merger_preview', {
			_from: from,
			_to: to,
			_amount_from: amountFrom,
			_amount_to: amountTo
		});
		if (error) return { data: null, ...this.error('MergerPreview', error) };
		const preview = parseMergerPreview(data);
		return preview === null ? { data: null, ...this.error('MergerPreview') } : { data: preview };
	}

	async approveExchange(exchange: ExchangeID, merger = false): Promise<Result<boolean>> {
		const { data, error } = await this.client.rpc('approve_exchange', { _exchange: exchange });
		if (error)
			return rpcError(this, error, 'ApproveExchange', {
				RR039: 'ExchangeNotOpen',
				RR042: 'MergerUnderWay'
			});
		const feedback = this.locale.page.currencyExchange.feedback;
		const message = merger
			? data
				? feedback.mergerStarted
				: feedback.mergerApproved
			: data
				? feedback.approvedActive
				: feedback.approved;
		return { data, notified: [{ message }] };
	}

	async declineExchange(exchange: ExchangeID, reason: string): Promise<Result> {
		const { error } = await this.client.rpc('decline_exchange', {
			_exchange: exchange,
			_reason: reason
		});
		if (error) return rpcError(this, error, 'DeclineExchange', { RR039: 'ExchangeNotOpen' });
		return { notified: [{ message: this.locale.page.currencyExchange.feedback.declined }] };
	}

	async withdrawExchange(exchange: ExchangeID): Promise<Result> {
		const { error } = await this.client.rpc('withdraw_exchange', { _exchange: exchange });
		if (error) return rpcError(this, error, 'WithdrawExchange', { RR039: 'ExchangeNotOpen' });
		return { notified: [{ message: this.locale.page.currencyExchange.feedback.withdrawn }] };
	}

	async endExchange(exchange: ExchangeID, reason: string): Promise<Result> {
		const { error } = await this.client.rpc('end_exchange', {
			_exchange: exchange,
			_reason: reason
		});
		if (error) return rpcError(this, error, 'EndExchange', { RR041: 'ExchangeNotActive' });
		return { notified: [{ message: this.locale.page.currencyExchange.feedback.ended }] };
	}

	async convertTokens(
		exchange: ExchangeID,
		bundles: number
	): Promise<Result<{ given: number; received: number }>> {
		const { data, error } = await this.client.rpc('convert_tokens', {
			_exchange: exchange,
			_bundles: bundles
		});
		if (error)
			return rpcError(this, error, 'ConvertTokens', {
				RR003: 'TransferTokensInsufficient',
				RR040: 'ConversionTooLarge',
				RR041: 'ExchangeNotActive'
			});
		if (
			typeof data !== 'object' ||
			data === null ||
			Array.isArray(data) ||
			typeof data.given !== 'number' ||
			typeof data.received !== 'number'
		)
			return this.error('ConvertTokens');
		return {
			data: { given: data.given, received: data.received },
			notified: [
				{
					message: this.locale.page.currencyExchange.feedback.converted
						.replace('{given}', data.given.toLocaleString())
						.replace('{received}', data.received.toLocaleString())
				}
			]
		};
	}

	async getTokenBalances(
		currency: CurrencyID,
		scholarIDs: ScholarID[]
	): Promise<ReadResult<TokenBalance[] | null>> {
		// Short-circuit rather than sending an empty array: there is nothing to
		// group, and every caller treats a missing scholar as a zero balance.
		if (scholarIDs.length === 0) return { data: [] };
		return this.rows(
			'LoadToken',
			this.client.rpc('scholar_balances', { _currency: currency, _scholars: scholarIDs })
		);
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Roles
	// ─────────────────────────────────────────────────────────────────────────

	/** Goes through the RPC rather than a plain insert so the new role gets a priority of
	 * its own. `roles.priority` defaults to 0, and priority 0 is what the database checks
	 * when deciding who acts as an editor, so inserting directly made every new role an
	 * editor role. The RPC runs as the caller, so the venue-admin insert policy still
	 * applies. */
	async createRole(id: VenueID, name: string, description: string = ''): Promise<Result<RoleRow>> {
		const { data, error } = await this.client.rpc('create_role', {
			_venue: id,
			_name: name,
			_description: description
		});
		if (error) return this.error('CreateRole', error);
		else return { data };
	}

	async editRoleName(id: RoleID, name: string) {
		return this.updateRole(id, { name }, 'UpdateRoleName');
	}

	async editRoleDescription(id: RoleID, description: string) {
		return this.updateRole(id, { description }, 'UpdateRoleDescription');
	}

	async editRoleInvited(id: RoleID, on: boolean) {
		return this.updateRole(id, { invited: on }, 'UpdateRoleInvited');
	}

	async editRoleTakesOffers(id: RoleID, takes_offers: boolean) {
		return this.updateRole(id, { takes_offers }, 'EditRoleTakesOffers');
	}

	async editRoleAnonymousAuthors(id: RoleID, anonymous: boolean): Promise<Result> {
		return this.updateRole(id, { anonymous_authors: anonymous }, 'EditRoleAnonymousAuthors');
	}

	async editRoleSharesCompensation(id: RoleID, shares: boolean): Promise<Result> {
		return this.updateRole(id, { shares_compensation: shares }, 'EditRoleSharesCompensation');
	}

	async editRoleDesiredAssignments(id: RoleID, desiredAssignments: number) {
		return this.updateRole(
			id,
			{ desired_assignments: desiredAssignments },
			'EditRoleDesiredAssignments'
		);
	}

	async editRoleMaxOffers(id: RoleID, max: number | null): Promise<Result> {
		return this.updateRole(id, { max_offers: max }, 'EditRoleOfferLimit');
	}

	async editRoleDueDays(id: RoleID, days: number): Promise<Result> {
		return this.updateRole(id, { due_days: days }, 'EditRoleDueDays');
	}

	async editRolePeopleNeeded(id: RoleID, people: number): Promise<Result> {
		return this.updateRole(id, { people_needed: people }, 'EditRolePeopleNeeded');
	}

	async editRoleDecisionPart(id: RoleID, part: DecisionPart): Promise<Result> {
		return this.updateRole(id, { decision_part: part }, 'EditVenueDecision');
	}

	async editRoleVolunteerVisibility(id: RoleID, visibility: VolunteerVisibility): Promise<Result> {
		return this.updateRole(id, { volunteer_visibility: visibility }, 'EditRoleVolunteerVisibility');
	}

	async editRoleApprover(id: RoleID, approver: RoleID | null) {
		return this.updateRole(id, { approver }, 'EditRoleApprover');
	}

	async reorderRole(
		role: RoleRow,
		roles: RoleRow[],
		direction: -1 | 1,
		messages: EmailMessages = {}
	): Promise<Result> {
		const sorted = roles.toSorted((a, b) => a.priority - b.priority);
		const index = sorted.findIndex((r) => r.id === role.id);

		if (index === -1) return this.error('ReorderRole');

		const target = index + direction;
		if (target < 0 || target >= sorted.length) return {};

		[sorted[index], sorted[target]] = [sorted[target], sorted[index]];

		for (const [i, r] of sorted.entries()) {
			const { error } = await this.client.from('roles').update({ priority: i }).eq('id', r.id);
			if (error) return this.error('ReorderRole', error);
		}

		// Only when the TOP role changes hands. Priority 0 is not a label: its holders are the
		// venue's editors, so moving a role into it transfers editorial authority — new
		// submissions are assigned to them, they approve assignments, and they mark submissions
		// done. That happened with no notice to anyone, including the people who acquired it.
		const wasTop = roles.toSorted((a, b) => a.priority - b.priority)[0];
		const isTop = sorted[0];
		if (isTop !== undefined && wasTop?.id !== isTop.id) {
			const { data: venue } = await this.client
				.from('venues')
				.select('id, title, slug')
				.eq('id', isTop.venueid)
				.single();
			if (venue !== null)
				return this.told(
					await this.emailVolunteersOf(
						isTop.venueid,
						isTop.id,
						'RolePriorityChanged',
						[isTop.name, venue.title, venuePath(venue)],
						null,
						messages
					)
				);
		}

		return {};
	}

	async deleteRole(id: RoleID, messages: EmailMessages = {}) {
		// The database deletes it and tells whoever held it, together: their volunteer records
		// go with the role, so afterward nothing says who they were.
		const { error } = await this.client.rpc('delete_role', { _role: id, _messages: messages });
		return this.errorOrEmpty('DeleteRole', error);
	}

	/** The roles auth.uid() approves on. Deliberately NOT derived from getScholarTasks:
	 * the profile load used to map the rendered task array to role ids, so narrowing what
	 * the table displays deleted the approver's rows. See public.scholar_approver_roles. */
	async getScholarApproverRoles(): Promise<ReadResult<{ role: RoleID }[] | null>> {
		return this.rows('LoadRole', this.client.rpc('scholar_approver_roles'));
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Submissions & submission types
	// ─────────────────────────────────────────────────────────────────────────

	async verifyCharges(
		charges: Charge[],
		currency: CurrencyID,
		submitter: ScholarID
	): Promise<Result<boolean>> {
		const { data: scholars, error: scholarsError } = await this.convertORCIDsToScholars(
			charges.map((charge) => charge.scholar)
		);
		if (scholarsError) return { error: scholarsError };

		// Only the submitter's own share is checked. It is the only one create_submission
		// moves, and theirs is the only balance they may read.
		const orcid = scholars?.find((scholar) => scholar.id === submitter)?.orcid;
		const payment = charges.find((charge) => charge.scholar === orcid)?.payment ?? 0;
		if (payment === 0) return { data: true };

		// In THIS VENUE'S currency, as create_submission will count it.
		const { data: balances, error } = await this.client.rpc('scholar_balances', {
			_currency: currency,
			_scholars: [submitter]
		});
		if (error) return this.error('LoadToken', error);
		return { data: (balances.find((row) => row.scholar === submitter)?.count ?? 0) >= payment };
	}

	async createSubmission(
		creator: ScholarID,
		title: string,
		expertise: string,
		venue: VenueID,
		enteredExternalID: string,
		previousID: string | null,
		previous: SubmissionID | null,
		submission_type: SubmissionTypeID,
		charges: Charge[],
		note: string | null
	): Promise<Result<SubmissionID>> {
		// Manuscript IDs are matched exactly (Check payments, compensation requests,
		// predecessor links), so a space pasted along with one made the submission
		// unfindable. submissions_externalid_trimmed refuses it at the database; trim
		// here so the purpose and emails carry the same ID the row does.
		const externalID = enteredExternalID.trim();

		// Verify charges (reads) and resolve author ORCIDs to scholar ids before
		// the atomic write. The create_submission RPC then records every proposed
		// payment, immediately approves the submitter's own charge (moving their
		// tokens to the venue), and inserts the submission in a single
		// transaction — so a connectivity loss can't orphan proposed
		// transactions or violate the submission's array-cardinality constraints.
		// Charges are denominated in the venue's currency, so read it from the venue
		// rather than accepting it as an argument — that way the currency the
		// balances are checked against cannot drift from the venue being submitted
		// to, which is the same currency create_submission will use.
		const { data: venueRow, error: venueError } = await this.client
			.from('venues')
			.select('id, currency, title, admins, slug')
			.eq('id', venue)
			.single();
		if (venueError) return this.error('LoadVenue', venueError);

		const chargeError = await this.verifyCharges(charges, venueRow.currency, creator);
		if (chargeError.error) return { error: chargeError.error };
		if (chargeError.data !== true) return { error: { message: this.locale.error.InvalidCharges } };

		const { data: scholars, error: scholarsError } = await this.convertORCIDsToScholars(
			charges.map((charge) => charge.scholar)
		);
		if (scholarsError || scholars === undefined)
			return {
				error: { message: this.locale.error.ScholarNotFound, details: scholarsError?.details }
			};

		// Resolve the author id for each charge, preserving order.
		const authors = charges
			.map((charge) => scholars.find((s) => s.orcid === charge.scholar)?.id)
			.filter((a): a is ScholarID => a !== undefined);
		if (authors.length < charges.length)
			return { error: { message: this.locale.error.MissingSubmissionCharge } };

		// Supabase's type generator types every function argument as non-null,
		// but these columns are genuinely nullable (no predecessor, no note) and
		// Postgres accepts NULL at runtime — so cast the nullable args through.
		const { data, error } = await this.client.rpc('create_submission', {
			_venue: venue,
			_external_id: externalID,
			_previous_id: previousID as string,
			_previous: previous as string,
			_submission_type: submission_type,
			_authors: authors,
			_payments: charges.map((charge) => charge.payment ?? 0),
			_title: title,
			_expertise: expertise,
			_note: note as string,
			_purpose: `Payment for submission ${externalID}`
		});
		if (error)
			return this.error(
				rpcErrorKey(error, 'NewSubmission', {
					RR003: 'TransferTokensInsufficient',
					RR009: 'SubmissionNotAuthor'
				}),
				error
			);

		const submissionID = stringField(data, 'submission_id');
		if (submissionID === null) return { error: { message: this.locale.error.NewSubmission } };

		const notified = await this.notifyOfSubmission(
			creator,
			submissionID,
			title.trim() ? title : externalID,
			venueRow,
			authors.map((scholar, index) => ({ scholar, payment: charges[index]?.payment ?? 0 })),
			stringField(data, 'editor')
		);

		return { data: submissionID, notified };
	}

	/** Tell the people a new submission waits on: each co-author with a charge to approve, and its
	 * editor, or everyone who could be. `listedBy` names whoever submitted a paper reviewed here,
	 * whose co-authors are told they were listed even when they pay nothing. */
	private async notifyOfSubmission(
		creator: ScholarID,
		submissionID: SubmissionID,
		submissionTitle: string,
		venue: Pick<VenueRow, 'id' | 'title' | 'admins' | 'slug'>,
		authors: { scholar: ScholarID; payment: number }[],
		editor: ScholarID | null,
		listedBy: string | null = null
	): Promise<Notification[]> {
		// Tell each charged co-author that a proposed charge awaits their
		// approval — the submitter's own charge already settled in the RPC, and
		// without this email a co-author would only discover the charge by
		// visiting their dashboard. Per-recipient, since each charge differs.
		const notifications: Notification[] = [];
		for (const { scholar: author, payment } of authors) {
			if (author === creator || (payment === 0 && listedBy === null)) continue;
			const emailResult =
				listedBy === null
					? await this.emailScholars(
							[author],
							'SubmissionCharged',
							[submissionTitle, venue.title, payment.toString(), author],
							venue.id
						)
					: await this.emailScholars(
							[author],
							'AuthorListed',
							[
								submissionTitle,
								venue.title,
								venuePath(venue),
								submissionID,
								listedBy,
								payment === 0 ? '' : payment.toString(),
								payment === 0 ? '' : author
							],
							venue.id
						);
			if (emailResult.notified) notifications.push(...emailResult.notified);
		}

		// Tell the venue's editors that a submission arrived. The RPC seats the venue's
		// sole editor when there is exactly one and reports who; otherwise nobody is
		// editing it yet and somebody has to pick it up — the step that previously had no
		// prompt at all, which is how a submission could sit unnoticed indefinitely.
		const editorResult =
			editor !== null
				? await this.emailScholars(
						[editor],
						'SubmissionAssignedEditor',
						[submissionTitle, venue.title, venuePath(venue), submissionID],
						venue.id
					)
				: await this.emailEditorsOf(
						venue.id,
						venue.admins,
						'SubmissionNeedsEditor',
						[submissionTitle, venue.title, venuePath(venue), submissionID],
						null,
						submissionID
					);
		if (editorResult.notified) notifications.push(...editorResult.notified);

		return notifications;
	}

	/**
	 * Email the people who can act on a submission that has no editor: the venue's
	 * editors, and its admins.
	 *
	 * Both, because after `can_claim_editor_role` either can do something about it — an
	 * editor by claiming it, an admin by assigning someone to the role. Before that
	 * policy existed only admins could, which is why notifying the editors would have
	 * been mail nobody could act on.
	 */
	/** Email a venue's priority-0 volunteers and its admins.
	 *
	 * `except` drops the person whose action prompted the message: most of these notices exist
	 * so that everyone ELSE finds out, and mailing someone about their own click is noise. */
	/** A submission's title, for a notice that names it. Empty rather than throwing: the title
	 * is prose in a message, and failing to read it must not fail the write it describes. */
	private async submissionTitle(submission: SubmissionID): Promise<string> {
		const { data } = await this.client
			.from('submissions')
			.select('title')
			.eq('id', submission)
			.single();
		return data?.title ?? '';
	}

	/** A submission's manuscript ID and title, for someone who must find it in the venue's own
	 * reviewing system. Empty when it can't be read, and the notice leaves it out. */
	private async submissionLabelOf(submission: SubmissionID): Promise<string> {
		const { data } = await this.client
			.from('submissions')
			.select('externalid, title')
			.eq('id', submission)
			.single();
		return data === null ? '' : submissionLabel(data.externalid, data.title);
	}

	/** Email a venue's editors and admins, resolving the venue itself. */
	private async emailVenueEditors(
		venue: VenueID,
		template: EmailType,
		args: (path: string, title: string) => string[],
		except: ScholarID | null = null,
		messages: EmailMessages = {}
	): Promise<Result> {
		const { data } = await this.client
			.from('venues')
			.select('id, title, slug, admins')
			.eq('id', venue)
			.single();
		if (data === null) return {};
		return this.emailEditorsOf(
			venue,
			data.admins ?? [],
			template,
			args(venuePath(data), data.title),
			except,
			null,
			messages
		);
	}

	/** Email everyone volunteering for a role. Used where the news is about the role itself —
	 * its compensation, its priority, its deletion — rather than about one person in it. */
	private async emailVolunteersOf(
		venue: VenueID,
		role: RoleID,
		template: EmailType,
		args: string[],
		except: ScholarID | null = null,
		messages: EmailMessages = {}
	): Promise<Result> {
		const { data: volunteers } = await this.client
			.from('volunteers')
			.select('scholarid')
			.eq('roleid', role)
			.eq('active', true)
			.eq('accepted', 'accepted');
		const recipients = [...new Set((volunteers ?? []).map((v) => v.scholarid))].filter(
			(scholar) => scholar !== except
		);
		if (recipients.length === 0) return {};
		return this.emailAs('notice', role, recipients, template, args, venue, messages);
	}

	private async emailEditorsOf(
		venue: VenueID,
		admins: ScholarID[],
		template: EmailType,
		args: string[],
		except: ScholarID | null = null,
		/** The submission the notice is about, when it is about one. Anyone recused on it --
		 * an author, or someone with a declared conflict -- is then left out by the database,
		 * so an editor is never told about the handling of their own submission. */
		about: SubmissionID | null = null,
		/** For a notice about the venue rather than a submission */
		messages: EmailMessages = {}
	): Promise<Result> {
		const { data: roles } = await this.client
			.from('roles')
			.select('id')
			.eq('venueid', venue)
			.eq('priority', 0);
		const roleIDs = (roles ?? []).map((role) => role.id);
		const { data: volunteers } =
			roleIDs.length === 0
				? { data: [] }
				: await this.client
						.from('volunteers')
						.select('scholarid')
						.in('roleid', roleIDs)
						.eq('active', true)
						.eq('accepted', 'accepted');
		const recipients = [
			...new Set([...(volunteers ?? []).map((v) => v.scholarid), ...admins])
		].filter((scholar) => scholar !== except);
		if (recipients.length === 0) return {};
		if (messageFor(messages, template) !== undefined)
			return this.emailAs('notice', venue, recipients, template, args, venue, messages);
		return this.queueEmail(template, args, { scholars: recipients, venue, submission: about });
	}

	async bulkImportSubmissions(
		venue: VenueID,
		submissions: ImportedSubmission[],
		importNote: string | null,
		assigner: ScholarID | null,
		messages: EmailMessages = {}
	): Promise<Result<BulkImportResult>> {
		const payload = submissions.map((s) => ({
			title: s.title,
			externalid: s.externalID,
			previousid: s.previousID,
			expertise: s.expertise,
			submission_type: s.submission_type,
			note: s.note,
			// Entry keys are the RPC's own, so this passes through as it is.
			people: s.people
		}));

		const { data, error } = await this.client.rpc('bulk_import_submissions', {
			_venueid: venue,
			_submissions: payload,
			_import_note: importNote ?? ''
		});

		// No 23505 case: the function skips a manuscript already in this venue rather
		// than refusing the batch, so a stale list of existing IDs -- the page left open
		// while somebody else imported -- costs those rows and nothing else.
		if (error) return this.error('BulkImportSubmissions', error);

		const result = data as {
			submission_ids: SubmissionID[];
			transaction_id: TransactionID | null;
			mint_amount: number;
			editor: ScholarID | null;
			seated: number;
			seated_by: Record<ScholarID, number> | null;
			waiting: number;
			unmatched: number;
			skipped: number;
		};

		const imported = result.submission_ids?.length ?? 0;
		const seatedBy = result.seated_by ?? {};

		// One digest per person rather than one message per row: an import of two hundred
		// manuscripts is one piece of news, not two hundred. Each scholar the import seated
		// is told how many submissions they now hold -- which may be one editor seated on
		// every row, or a dozen associate editors each holding a few -- and the venue's
		// editors and admins are told about whatever was left for somebody to claim.
		const notifications: Notification[] = [];
		if (imported > 0) {
			const { data: venueRow } = await this.client
				.from('venues')
				.select('id, title, admins, slug')
				.eq('id', venue)
				.single();
			if (venueRow !== null) {
				const who = await this.assignerArgs(assigner);
				for (const [scholar, count] of Object.entries(seatedBy)) {
					const seatedResult = await this.emailAs(
						'notice',
						venue,
						[scholar],
						'SubmissionsAssignedEditor',
						[count.toString(), venueRow.title, venuePath(venueRow), ...who],
						venue,
						messages
					);
					if (seatedResult.notified) notifications.push(...seatedResult.notified);
				}

				// Only when something is actually waiting. Telling a venue that zero
				// submissions need an editor is noise.
				const unseated = result.waiting ?? 0;
				if (unseated > 0) {
					const waitingResult = await this.emailEditorsOf(
						venue,
						venueRow.admins,
						'SubmissionsNeedEditors',
						[unseated.toString(), venueRow.title, venuePath(venueRow)],
						null,
						null,
						messages
					);
					if (waitingResult.notified) notifications.push(...waitingResult.notified);
				}
			}
		}

		return {
			data: {
				submissionIDs: result.submission_ids ?? [],
				transactionID: result.transaction_id,
				mintAmount: result.mint_amount,
				seatedBy,
				skipped: result.skipped ?? 0,
				unmatched: result.unmatched ?? 0
			},
			notified: notifications
		};
	}

	async updateSubmissionType(
		submissionID: SubmissionID,
		submissionTypeID: SubmissionTypeID
	): Promise<Result> {
		return this.updateSubmission(
			submissionID,
			{ submission_type: submissionTypeID },
			'UpdateSubmissionType'
		);
	}

	async updateSubmissionExpertise(
		submissionID: SubmissionID,
		expertise: string | null
	): Promise<Result> {
		return this.updateSubmission(submissionID, { expertise }, 'UpdateSubmissionExpertise');
	}

	async updateSubmissionTitle(submissionID: SubmissionID, title: string): Promise<Result> {
		return this.updateSubmission(submissionID, { title }, 'UpdateSubmissionTitle');
	}

	async updateSubmissionNote(submissionID: SubmissionID, note: string | null): Promise<Result> {
		return this.updateSubmission(submissionID, { note }, 'UpdateSubmissionNote');
	}

	async updateSubmissionExternalID(
		submissionID: SubmissionID,
		externalID: string
	): Promise<Result> {
		const { error } = await this.client
			.from('submissions')
			.update({ externalid: externalID.trim() })
			.eq('id', submissionID);
		// 23505: the venue's one-row-per-manuscript index.
		return error
			? rpcError(this, error, 'UpdateSubmissionExternalID', { '23505': 'DuplicateExternalID' })
			: {};
	}

	async updateSubmissionPrevious(
		submissionID: SubmissionID,
		venue: VenueID,
		previousID: string
	): Promise<Result> {
		const text = previousID.trim();
		let previous: SubmissionID | null = null;
		if (text !== '') {
			const { data, error } = await this.getPreviousSubmissionByExternalID(venue, text);
			if (error) return { error };
			previous = data?.find((s) => s.id !== submissionID)?.id ?? null;
		}
		return this.updateSubmission(
			submissionID,
			{ previousid: text === '' ? null : text, previous },
			'UpdateSubmissionPrevious'
		);
	}

	async updateSubmissionOffersClosed(submissionID: SubmissionID, closed: boolean): Promise<Result> {
		const { error } = await this.client.rpc('set_submission_open_to_volunteers', {
			_submission: submissionID,
			_open: !closed
		});
		return this.errorOrEmpty('UpdateSubmissionOffersClosed', error);
	}

	markSubmissionDone(
		submissionID: SubmissionID,
		messages: EmailMessages = {}
	): Promise<Result<MarkSubmissionDoneOutcome>> {
		return this.finishSubmission(submissionID, messages);
	}

	closeSubmission(
		submissionID: SubmissionID,
		pay: AssignmentID[],
		remove: AssignmentID[],
		messages: EmailMessages = {}
	): Promise<Result<MarkSubmissionDoneOutcome>> {
		return this.finishSubmission(submissionID, messages, { pay, remove });
	}

	/** Mark a submission done, first settling its outstanding assignments when `settle` says
	 * how. Both RPCs return the same outcome, and a close pays reviewers as well as editors,
	 * so the notices that follow are the same either way. */
	private async finishSubmission(
		submissionID: SubmissionID,
		messages: EmailMessages,
		settle?: { pay: AssignmentID[]; remove: AssignmentID[] }
	): Promise<Result<MarkSubmissionDoneOutcome>> {
		// Read the authors and title before the RPC, so the notice below can name the paper.
		// The authors come through withAuthors (#254): whoever may close a submission is
		// someone public.can_see_submission_authors admits.
		const { data: read } = await this.client
			.from('submissions')
			.select('id, title, venues!venue(title)')
			.eq('id', submissionID)
			.single();
		const submission = read === null ? null : ((await this.withAuthors([read])).data?.[0] ?? null);

		// Authorization, blocker validation, atomic compensation of every
		// uncompleted priority-0 editor assignment, and the status flip all
		// happen inside the mark_submission_done RPC (close_submission pays or
		// removes the blockers first, in the same transaction). The application
		// layer surfaces the structured outcome and dispatches notifications.
		const templates = {
			_payment_purpose_template: this.locale.view.transactions.purposeTemplate.compensation,
			_mint_purpose_template: this.locale.view.transactions.purposeTemplate.mint
		};
		const { data, error } =
			settle === undefined
				? await this.client.rpc('mark_submission_done', {
						_submission_id: submissionID,
						...templates
					})
				: await this.client.rpc('close_submission', {
						_submission_id: submissionID,
						_pay: settle.pay,
						_remove: settle.remove,
						// Never left out, which would mean telling those removed from here.
						_messages: only(messages, 'AssignmentClosedUnpaid'),
						...templates
					});
		if (error) return this.error('MarkSubmissionDoneRPC', error);
		if (!isMarkSubmissionDoneResult(data)) return this.error('MarkSubmissionDoneRPC');

		if (data.status === 'blocked') {
			return { data: { status: 'blocked', blockers: data.blockers } };
		}

		if (data.status === 'insufficient') {
			// The RPC recorded a single proposed mint covering the total
			// shortfall across all editor payouts. Email the venue's
			// minter(s) so they can approve it; the editor must then retry.
			await this.notifyMintNeeded(
				data.currency_id,
				data.venue_id,
				data.venue_title,
				data.total_amount,
				data.shortfall
			);
			return {
				data: {
					status: 'insufficient',
					shortfall: data.shortfall,
					total_amount: data.total_amount
				}
			};
		}

		// Tokens have moved and the submission is done.
		const notifications = await this.notifyFinished(
			data.venue_id,
			data.submission_id,
			submission === null
				? null
				: {
						title: submission.title,
						authors: submission.authors,
						venueTitle: submission.venues?.title ?? ''
					},
			data.payouts,
			messages
		);

		// The database tells those removed as it removes them, and says whom it reached.
		for (const { emailed, role_name } of data.removed ?? [])
			notifications.push(
				...(await this.emailed(
					'AssignmentClosedUnpaid',
					['', '', role_name, submission?.title ?? '', submission?.venues?.title ?? '', ''],
					emailed,
					messageFor(messages, 'AssignmentClosedUnpaid')
				))
			);

		return {
			data: {
				status: 'completed',
				total_amount: data.total_amount,
				recipients: data.payouts.map((p) => p.scholar_id)
			},
			notified: notifications
		};
	}

	/** Email a venue's minters that a payout is waiting on a proposed mint. */
	private async notifyMintNeeded(
		currency: CurrencyID,
		venue: VenueID,
		venueTitle: string,
		total: number,
		shortfall: number
	): Promise<void> {
		const { data } = await this.client
			.from('currencies')
			.select('minters')
			.eq('id', currency)
			.single();
		if (data === null || data.minters.length === 0) return;
		await this.emailScholars(
			data.minters,
			'VenueOutOfTokens',
			[total.toString(), 'editor', shortfall.toString(), await this.venuePathOf(venue), venueTitle],
			venue
		);
	}

	/** Tell everyone a finished submission concerns: each payee their payout, each scholar
	 * removed as not done that they were (naming `closer`, so they can answer it), and the
	 * authors that reviewing is over. Best effort, after the fact: the submission is done
	 * and the tokens have moved. */
	private async notifyFinished(
		venue: VenueID,
		submissionID: SubmissionID,
		submission: { title: string; authors: ScholarID[]; venueTitle: string } | null,
		payouts: { scholar_id: ScholarID; role_name: string; amount: number }[],
		messages: EmailMessages = {}
	): Promise<Notification[]> {
		const notifications: Notification[] = [];
		// Resolved once rather than per payout: every message here is about the same venue.
		const donePath = await this.venuePathOf(venue);

		// Each payee individually, with their actual payout amount and role, so each gets a
		// per-recipient banner via handle().
		for (const payout of payouts) {
			const result = await this.emailAbout(
				submissionID,
				[payout.scholar_id],
				'WorkCompensated',
				[payout.role_name, payout.amount.toString(), donePath, submissionID],
				venue,
				messages
			);
			if (result.notified) notifications.push(...result.notified);
		}

		// And the authors, the one party never otherwise told: each reviewer heard as their
		// own work was completed, and the editors are paid in the same call. DESIGN.md makes a
		// done submission the precondition for thanking its reviewers, so without this the
		// thank-you feature had no trigger at all.
		if (submission !== null && submission.authors.length > 0)
			await this.emailAbout(
				submissionID,
				submission.authors,
				'SubmissionDone',
				[submission.title, submission.venueTitle, donePath, submissionID],
				venue,
				messages
			);

		return notifications;
	}

	async closeSubmissions(
		venue: VenueID,
		submissions: SubmissionID[],
		payEditors: boolean,
		messages: EmailMessages = {}
	): Promise<Result<CloseSubmissionsOutcome>> {
		const { data, error } = await this.client.rpc('close_submissions', {
			_venue: venue,
			_submissions: submissions,
			_pay_editors: payEditors,
			_payment_purpose_template: this.locale.view.transactions.purposeTemplate.compensation,
			_mint_purpose_template: this.locale.view.transactions.purposeTemplate.mintBatch,
			// Given even when empty: the database then emails everyone concerned itself.
			_messages: messages
		});
		if (error) return this.error('CloseSubmissions', error);
		const rows = parseBulkRows(data);
		if (rows === null || !isCloseSubmissionsResult(data)) return this.error('CloseSubmissions');

		if (data.status === 'insufficient') {
			await this.notifyMintNeeded(
				data.currency_id,
				venue,
				data.venue_title,
				data.total_amount,
				data.shortfall
			);
			return {
				data: {
					status: 'insufficient',
					shortfall: data.shortfall,
					total_amount: data.total_amount,
					rows
				}
			};
		}

		const payouts = data.rows.flatMap((row) => row.payouts ?? []);
		const removed = data.rows.reduce((sum, row) => sum + (row.removed ?? []).length, 0);
		const notifications: Notification[] = [];
		for (const { event, args, recipients } of data.rows.flatMap((row) => row.emailed ?? []))
			if (isVenueEmail(event))
				notifications.push(
					...(await this.emailed(event, args, recipients, messageFor(messages, event)))
				);
		return {
			data: {
				status: 'completed',
				rows,
				paid: {
					people: payouts.length,
					tokens: payouts.reduce((sum, payout) => sum + payout.amount, 0)
				},
				removed
			},
			notified: notifications
		};
	}

	async setSubmissionsOpenToVolunteers(
		venue: VenueID,
		submissions: SubmissionID[],
		open: boolean
	): Promise<Result<BulkSubmissionRow[]>> {
		const { data, error } = await this.client.rpc('set_submissions_open_to_volunteers', {
			_venue: venue,
			_submissions: submissions,
			_open: open
		});
		if (error) return this.error('SetSubmissionsOpenToVolunteers', error);
		const rows = parseBulkRows(data);
		return rows === null ? this.error('SetSubmissionsOpenToVolunteers') : { data: rows };
	}

	async refundSubmissions(
		venue: VenueID,
		submissions: SubmissionID[],
		messages: EmailMessages = {}
	): Promise<Result<BulkSubmissionRow[]>> {
		// The RPC returns each payment as its own transaction, declines charges still awaiting
		// approval, emails every author charged, and deletes the submission, all at once.
		const { data, error } = await this.client.rpc('refund_submissions', {
			_venue: venue,
			_submissions: submissions,
			_purpose_template: this.locale.view.transactions.purposeTemplate.refund,
			_messages: messages
		});
		if (error) return this.error('RefundSubmissions', error);
		const rows = parseBulkRows(data);
		return rows === null ? this.error('RefundSubmissions') : { data: rows };
	}

	async deleteSubmissions(
		venue: VenueID,
		submissions: SubmissionID[]
	): Promise<Result<BulkSubmissionRow[]>> {
		const { data, error } = await this.client.rpc('delete_submissions', {
			_venue: venue,
			_submissions: submissions
		});
		if (error) return this.error('DeleteSubmissions', error);
		const rows = parseBulkRows(data);
		return rows === null ? this.error('DeleteSubmissions') : { data: rows };
	}

	async createSubmissionType(
		venue: VenueID,
		name: string,
		description: string,
		revision_of: SubmissionTypeID | null,
		cost: number = 0
	): Promise<Result<SubmissionType>> {
		const { data, error } = await this.client
			.from('submission_types')
			.insert({ venue, name, description, revision_of, submission_cost: cost })
			.select()
			.single();

		if (error) return this.error('CreateSubmissionType', error);
		return { data };
	}

	async editSubmissionType(
		id: SubmissionTypeID,
		name: string,
		description: string,
		revision_of: SubmissionTypeID | null
	): Promise<Result> {
		const { error } = await this.client
			.from('submission_types')
			.update({ name, description, revision_of })
			.eq('id', id);

		if (error) return this.error('EditSubmissionType', error);
		return { data: undefined };
	}

	async editSubmissionTypeCost(id: SubmissionTypeID, cost: number): Promise<Result> {
		const { error } = await this.client
			.from('submission_types')
			.update({ submission_cost: cost })
			.eq('id', id);

		if (error) return this.error('EditSubmissionTypeCost', error);
		return { data: undefined };
	}

	async deleteSubmissionType(id: SubmissionTypeID): Promise<Result> {
		const { error } = await this.client.from('submission_types').delete().eq('id', id);
		return this.errorOrEmpty('DeleteSubmissionType', error);
	}

	async getSubmission(id: SubmissionID): Promise<ReadResult<SubmissionRow | null>> {
		return this.row(
			'LoadSubmission',
			this.client.from('submissions').select(SUBMISSION_COLUMNS).eq('id', id).maybeSingle()
		).then(async (result) => {
			if (!result.data) return result as ReadResult<SubmissionRow | null>;
			const full = await this.withAuthors([result.data]);
			return full.data === null ? { data: null, error: full.error } : { data: full.data[0] };
		});
	}

	async getPreviousSubmissionByID(id: SubmissionID): Promise<ReadResult<SubmissionRow[] | null>> {
		const rows = await this.rows(
			'LoadSubmission',
			this.client.from('submissions').select(SUBMISSION_COLUMNS).eq('id', id)
		);
		return rows.data === null ? { data: null, error: rows.error } : this.withAuthors(rows.data);
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Thanks (#22): author thank-you notes to reviewers
	// ─────────────────────────────────────────────────────────────────────────

	/** Queue a note's emails to an audience the caller may not be able to see
	 * (queue_thanks_emails resolves recipients server-side to keep reviewers anonymous, and
	 * reads every value the email shows from the note itself, so the caller supplies no
	 * content). Best-effort: a failure here doesn't undo the note's state change, matching
	 * the rest of the email pipeline. */
	private async queueThanksEmails(
		thanksID: ThanksID,
		audience: 'recipients' | 'vetters' | 'author' | 'author_shared',
		/** The email, if it was changed */
		messages?: EmailMessages
	) {
		await this.client.rpc('queue_thanks_emails', {
			_thanks_id: thanksID,
			_audience: audience,
			_messages: messages
		});
	}

	async proposeThanks(
		submission: SubmissionID,
		message: string
	): Promise<Result<{ status: ThanksStatus }>> {
		// The RPC validates (author + done submission) and records the note,
		// returning the resolved status (proposed, or approved when the venue has
		// vetting off). Notification copy is rendered here from the shared
		// template registry, then fanned out server-side to preserve anonymity.
		const { data, error } = await this.client.rpc('propose_thanks', {
			_submission: submission,
			_message: message
		});
		if (error) return this.error('ProposeThanks', error);
		const status = (stringField(data, 'status') as ThanksStatus | null) ?? 'proposed';
		const thanksID = stringField(data, 'thanks_id');
		if (thanksID)
			await this.queueThanksEmails(thanksID, status === 'approved' ? 'recipients' : 'vetters');
		return { error: undefined, data: { status } };
	}

	async approveThanks(id: ThanksID, messages: EmailMessages = {}): Promise<Result<undefined>> {
		// The RPC authorizes (venue admin / editor) and flips the note to approved,
		// returning the venue, submission, and note text so we can render and
		// deliver the note to its (server-resolved) reviewers.
		const { error } = await this.client.rpc('approve_thanks', { _id: id });
		if (error) return this.error('ApproveThanks', error);
		await this.queueThanksEmails(id, 'recipients', only(messages, 'ThanksReceived'));
		// And tell the author it was shared. declineThanks has always written back to them;
		// the approve path did not, so the one outcome an author was never told about was
		// the one they were hoping for.
		await this.queueThanksEmails(id, 'author_shared', only(messages, 'ThanksShared'));
		return { error: undefined, data: undefined };
	}

	async declineThanks(
		id: ThanksID,
		reason: string,
		messages: EmailMessages = {}
	): Promise<Result<undefined>> {
		const { error } = await this.client.rpc('decline_thanks', { _id: id, _reason: reason });
		if (error) return this.error('DeclineThanks', error);
		await this.queueThanksEmails(id, 'author', only(messages, 'ThanksDeclined'));
		return { error: undefined, data: undefined };
	}

	async getSubmissionThanks(submission: SubmissionID): Promise<ReadResult<VisibleThanks[] | null>> {
		// RLS returns only what the viewer may see: the author's own notes, all
		// notes for a vetter, and approved notes for a recipient reviewer. Without the
		// author column (#254); my_thanks says which, if any, the viewer wrote.
		const [notes, mine] = await Promise.all([
			this.rows(
				'LoadThanks',
				this.client
					.from('thanks')
					.select('id, submission, venue, message, status, approver, decline_reason, created_at')
					.eq('submission', submission)
					.order('created_at', { ascending: true })
			),
			this.rows('LoadThanks', this.client.rpc('my_thanks', { _submission: submission }))
		]);
		if (notes.data === null) return { data: null, error: notes.error };
		if (mine.data === null) return { data: null, error: mine.error };
		const own = new Set(mine.data.map((m) => m.id));
		return { data: notes.data.map((note) => ({ ...note, mine: own.has(note.id) })) };
	}

	async getPreviousSubmissionByExternalID(
		venue: VenueID,
		externalID: string
	): Promise<ReadResult<SubmissionRow[] | null>> {
		const rows = await this.rows(
			'LoadSubmission',
			this.client
				.from('submissions')
				.select(SUBMISSION_COLUMNS)
				.eq('venue', venue)
				.eq('externalid', externalID)
		);
		return rows.data === null ? { data: null, error: rows.error } : this.withAuthors(rows.data);
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Compensation
	// ─────────────────────────────────────────────────────────────────────────

	async createCompensation(
		submission_type: SubmissionTypeID,
		role: RoleID,
		amount: number,
		rationale: string
	): Promise<Result<CompensationRow>> {
		const { data, error } = await this.client
			.from('compensation')
			.insert({ submission_type, role, amount, rationale })
			.select()
			.single();

		if (error) return this.error('CreateCompensation', error);
		return { data };
	}

	async editCompensation(
		submission_type: SubmissionTypeID,
		role: RoleID,
		amount: number | null,
		rationale: string
	): Promise<Result> {
		const { error } = await this.client
			.from('compensation')
			.upsert({ submission_type, role, amount, rationale })
			.select()
			.single();

		if (error) return this.error('EditCompensation', error);

		// Tell the people whose pay it is. A venue changing what a role earns used to be
		// invisible to everyone holding that role until they were next compensated.
		const { data: roleRow } = await this.client
			.from('roles')
			.select('name, venueid, venues!venueid(id, title, slug)')
			.eq('id', role)
			.single();
		if (roleRow?.venues)
			await this.emailVolunteersOf(roleRow.venueid, role, 'CompensationChanged', [
				roleRow.name,
				(amount ?? 0).toString(),
				roleRow.venues.title,
				venuePath(roleRow.venues)
			]);

		return { data: undefined };
	}

	async requestCompensation(
		_scholar: ScholarID,
		venueID: VenueID,
		externalManuscriptID: string,
		roleID: RoleID,
		note: string
	): Promise<Result> {
		// The RPC finds the submission within this venue, stamps the scholar's assignment
		// or files a claim when they have none, and says who may act on it. It has to be
		// the database's job: the scholar often cannot see the submission -- nobody could
		// have seated them on a backlog paper whose editor has not joined -- and never
		// sees the other assignments that decide who approves it.
		const { data, error } = await this.client.rpc('request_compensation', {
			_venue: venueID,
			_externalid: externalManuscriptID,
			_role: roleID
		});
		if (error)
			return rpcError(this, error, 'CompensationAssignmentCheck', {
				RR020: 'CompensationSubmissionNotFound',
				RR021: 'CompensationAlreadyPaid',
				RR022: 'CompensationDeclined',
				RR023: 'CompensationEditorRole',
				RR024: 'CompensationNotEligible',
				RR092: 'CompensationReviewFirst'
			});

		const submission = stringField(data, 'submission');
		const recipients = stringArrayField(data, 'recipients');
		const title = stringField(data, 'title');
		const role = stringField(data, 'role');
		// Which tier of recipients the RPC chose, so the email can say whether the request is
		// theirs to handle or only fell to them because no one closer to it was seated.
		const tier = stringField(data, 'tier');
		const template =
			tier === 'approver'
				? 'CompensationRequested'
				: tier === 'editors'
					? 'CompensationRequestedToEditors'
					: tier === 'admins'
						? 'CompensationRequestedToAdmins'
						: null;
		if (
			submission === null ||
			recipients === null ||
			title === null ||
			role === null ||
			template === null
		)
			return this.error('CompensationAssignmentCheck');

		// No one to notify is possible when the requester is the venue's only admin.
		// The request still stands.
		if (recipients.length === 0) return { data: undefined };

		return this.emailScholars(
			recipients,
			template,
			[
				await this.venuePathOf(venueID),
				submission,
				note.trim(),
				// Null for a scholar who has not given a name yet.
				stringField(data, 'requester')?.trim() || 'A scholar',
				role,
				// The RPC matched this manuscript ID exactly, once trimmed. It shares the title's
				// argument so that mail from a tab opened before a deploy still fits the template.
				submissionLabel(externalManuscriptID, title),
				// Null when the role has no approving role, which only the fallback tiers see,
				// and their templates do not mention it.
				stringField(data, 'approver_role') ?? ''
			],
			venueID
		);
	}

	async getCompensationByTypes(
		typeIDs: SubmissionTypeID[]
	): Promise<ReadResult<CompensationRow[] | null>> {
		return this.rows(
			'LoadCompensation',
			this.client.from('compensation').select('*').in('submission_type', typeIDs)
		);
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Volunteers & invitations
	// ─────────────────────────────────────────────────────────────────────────

	async createVolunteer(
		inviter: ScholarID,
		scholarid: ScholarID,
		roleid: RoleID,
		accepted: boolean,
		compensate: boolean,
		papers: number | null,
		expertise: string | null = null
	): Promise<Result<string>> {
		// Creating the volunteer record and, when this is the scholar's first
		// role at the role's venue and compensation is requested, settling the
		// welcome grant both happen atomically inside the create_volunteer RPC,
		// so the volunteer can never exist without its welcome grant (or vice
		// versa).
		const { data, error } = await this.client.rpc('create_volunteer', {
			_scholarid: scholarid,
			_roleid: roleid,
			_accepted: accepted,
			_compensate: compensate,
			// Nullable in Postgres ("unspecified"), but typed non-null by the generator.
			_papers: papers as number,
			...(expertise === null ? {} : { _expertise: expertise })
		});
		if (error)
			return this.error(
				rpcErrorKey(error, 'CreateVolunteer', { RR004: 'AlreadyVolunteered' }),
				error
			);

		const volunteerID = stringField(data, 'volunteer_id');
		if (volunteerID === null) return this.error('CreateVolunteer');

		// Report the welcome grant the RPC actually made. Whether one happened
		// depends on whether this is the scholar's first role at this venue, the
		// venue's payment_free flag, and its welcome_amount — so the amount comes
		// back from the database rather than being guessed here.
		const granted = numberField(data, 'welcome_granted') ?? 0;
		return {
			data: volunteerID,
			notified: [
				{
					message:
						granted > 0
							? this.locale.notification.volunteeredWithTokens.replace(
									'{amount}',
									granted.toString()
								)
							: this.locale.notification.volunteered
				}
			]
		};
	}

	async updateVolunteerActive(id: VolunteerID, active: boolean): Promise<Result> {
		const result = await this.updateVolunteer(id, { active }, 'UpdateVolunteerActive');
		if (result.error) return result;
		await this.emailVolunteerAvailability(id, active);
		return result;
	}

	async removeVolunteer(id: VolunteerID, messages: EmailMessages = {}): Promise<Result> {
		// Authorization, the deactivation and the volunteer's own notice all happen in the
		// remove_volunteer RPC; the UPDATE policy admits only the volunteer themselves.
		const { error } = await this.client.rpc('remove_volunteer', {
			_volunteer_id: id,
			_messages: messages
		});
		if (error) return this.error('RemoveVolunteer', error);
		// The same capacity news as a pause, whoever made it happen.
		await this.emailVolunteerAvailability(id, false);
		return {};
	}

	/** Someone becoming unavailable, or available again, is capacity news for whoever is
	 * trying to find reviewers this week — and it used to reach them only if they happened
	 * to reload the volunteers list. Default off: at a venue with many volunteers this is
	 * frequent, so it waits to be asked for. */
	private async emailVolunteerAvailability(id: VolunteerID, active: boolean) {
		const { data: volunteer } = await this.client
			.from('volunteers')
			.select('scholarid, roles!roleid(name, venueid)')
			.eq('id', id)
			.single();
		const role = volunteer?.roles;
		if (!role) return;
		const { data: who } = await this.client
			.from('scholars')
			.select('name')
			.eq('id', volunteer.scholarid)
			.single();
		await this.emailVenueEditors(
			role.venueid,
			active ? 'VolunteerResumed' : 'VolunteerPaused',
			(path, title) => [who?.name ?? 'A volunteer', role.name, title, path],
			volunteer.scholarid
		);
	}

	async updateVolunteerExpertise(id: VolunteerID, expertise: string): Promise<Result> {
		return this.updateVolunteer(id, { expertise }, 'UpdateVolunteerExpertise');
	}

	async updateVolunteerPapers(id: VolunteerID, papers: number | null): Promise<Result> {
		return this.updateVolunteer(id, { papers }, 'UpdateVolunteerPapers');
	}

	async inviteToRole(
		inviter: ScholarID,
		role: RoleRow,
		venue: VenueRow,
		scholars: ScholarID[],
		messages: EmailMessages = {}
	): Promise<Result<string[]>> {
		// One invitation per scholar. The form stages each person once, so this guards the
		// interface rather than the UI — but create_volunteer refuses a second row for a
		// (scholar, role) pair, so a list naming somebody twice would fail the batch
		// halfway through, with the first half already sent.
		const invitees = [...new Set(scholars)];

		// Inviting nobody is not an invitation. The button that calls this is already held
		// on an empty list, so this too guards the interface: an empty batch succeeds
		// trivially, and reporting invitations sent for a batch of nobody would be a false
		// report.
		if (invitees.length === 0) return this.error('InviteToRole');

		const ids: string[] = [];
		const notified: Notification[] = [];
		for (const invitee of invitees) {
			const { data, error } = await this.createVolunteer(
				inviter,
				invitee,
				role.id,
				false,
				false,
				null
			);
			if (error) return { error };
			if (data) {
				ids.push(data);
				const inviteResult = await this.emailAs(
					'notice',
					role.id,
					[invitee],
					'RoleInvite',
					[role.name, venuePath(venue), venue.title, invitee],
					venue.id,
					messages
				);
				if (inviteResult.notified) notified.push(...inviteResult.notified);
			}
		}
		return { data: ids, notified };
	}

	async addToRole(
		role: RoleRow,
		scholars: ScholarID[],
		messages: EmailMessages = {}
	): Promise<Result<string[]>> {
		// The same guards as inviteToRole: a name twice would fail the batch halfway, and an
		// empty batch would report people added when nobody was.
		const members = [...new Set(scholars)];
		if (members.length === 0) return this.error('AddToRole');

		// One RPC for the list, so a refusal partway through seats nobody. Anyone with an
		// unanswered invitation is accepted on their behalf rather than refused, since the
		// caller has confirmed they agreed; each person seated is emailed RoleEnrolled and
		// gets any first-role welcome grant in the database, so nothing is sent from here.
		const { data, error } = await this.client.rpc('add_to_role', {
			_role: role.id,
			_scholars: members,
			_messages: messages
		});
		if (error)
			return rpcError(this, error, 'AddToRole', {
				RR004: 'AlreadyVolunteered',
				RR027: 'AddToRoleDeclined'
			});
		return { data };
	}

	async acceptRoleInvite(
		scholar: ScholarID,
		id: VolunteerID,
		response: Response,
		answers?: RoleAnswers
	) {
		// Updating the volunteer response and, when accepting a first role at
		// the role's venue, settling the welcome grant happen atomically inside
		// the accept_role_invite RPC.
		const { data, error } = await this.client.rpc('accept_role_invite', {
			_volunteer_id: id,
			_response: response,
			...(answers === undefined ? {} : { _expertise: answers.expertise, _papers: answers.papers })
		});
		if (error) return this.error('AcceptRoleInvite', error);

		// Accepting used to be silent, which left a scholar who had just earned
		// welcome tokens with no indication anything had happened.
		const granted = numberField(data, 'welcome_granted') ?? 0;
		const message =
			response !== 'accepted'
				? this.locale.notification.inviteDeclined
				: granted > 0
					? this.locale.notification.inviteAcceptedWithTokens.replace(
							'{amount}',
							granted.toString()
						)
					: this.locale.notification.inviteAccepted;
		// Tell the venue the answer. This was deliberately silent, on the reasoning that the
		// people who would be told are the ones who sent the invitation — but sending one and
		// learning whether it was taken up are days apart, and DESIGN.md's user stories name
		// wanting to know "who agrees" as exactly what an editor is doing here.
		const { data: volunteer } = await this.client
			.from('volunteers')
			.select('scholarid, roles!roleid(name, venueid)')
			.eq('id', id)
			.single();
		const role = volunteer?.roles;
		if (role) {
			const { data: who } = await this.client
				.from('scholars')
				.select('name')
				.eq('id', scholar)
				.single();
			await this.emailVenueEditors(
				role.venueid,
				response === 'accepted' ? 'InviteAccepted' : 'InviteDeclined',
				(path, title) => [who?.name ?? 'A scholar', role.name, title, path],
				scholar
			);
		}

		return { data: undefined, notified: [{ message }] };
	}

	async getVolunteersByRoles(roleIDs: RoleID[]): Promise<ReadResult<VolunteerRow[] | null>> {
		return this.rows(
			'LoadVolunteer',
			this.client.from('volunteers').select('*').in('roleid', roleIDs)
		);
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Preference levels
	// ─────────────────────────────────────────────────────────────────────────

	async createPreferenceLevel(venue: VenueID, label: string): Promise<Result<PreferenceLevelRow>> {
		// New levels go at the end of the current rank order.
		const { data: existing, error: existingError } = await this.client
			.from('preference_levels')
			.select('rank')
			.eq('venueid', venue)
			.order('rank', { ascending: false })
			.limit(1);
		if (existingError) return this.error('CreatePreferenceLevel', existingError);
		const rank = existing.length === 0 ? 0 : existing[0].rank + 1;

		const { data, error } = await this.client
			.from('preference_levels')
			.insert({ venueid: venue, label, rank })
			.select()
			.single();
		if (error) return this.error('CreatePreferenceLevel', error);
		return { data };
	}

	async editPreferenceLevelLabel(id: PreferenceLevelID, label: string): Promise<Result> {
		return this.updatePreferenceLevel(id, { label }, 'EditPreferenceLevel');
	}

	async reorderPreferenceLevel(
		level: PreferenceLevelRow,
		levels: PreferenceLevelRow[],
		direction: -1 | 1
	): Promise<Result> {
		// Find the neighbor we're swapping with by sorted-rank position.
		const sorted = [...levels].sort((a, b) => a.rank - b.rank);
		const index = sorted.findIndex((l) => l.id === level.id);
		const neighborIndex = index + direction;
		if (index < 0 || neighborIndex < 0 || neighborIndex >= sorted.length) return {};
		const neighbor = sorted[neighborIndex];

		// Two-step swap through a sentinel rank to avoid violating the
		// (venueid, rank) unique constraint mid-update.
		const sentinel = Math.max(...sorted.map((l) => l.rank)) + 1;
		const { error: e1 } = await this.client
			.from('preference_levels')
			.update({ rank: sentinel })
			.eq('id', level.id);
		if (e1) return this.error('ReorderPreferenceLevel', e1);
		const { error: e2 } = await this.client
			.from('preference_levels')
			.update({ rank: level.rank })
			.eq('id', neighbor.id);
		if (e2) return this.error('ReorderPreferenceLevel', e2);
		const { error: e3 } = await this.client
			.from('preference_levels')
			.update({ rank: neighbor.rank })
			.eq('id', level.id);
		if (e3) return this.error('ReorderPreferenceLevel', e3);
		return {};
	}

	async deletePreferenceLevel(id: PreferenceLevelID): Promise<Result> {
		const { error } = await this.client.from('preference_levels').delete().eq('id', id);
		return this.errorOrEmpty('DeletePreferenceLevel', error);
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Submission questions and drafts, for venues that review papers here (#59)
	// ─────────────────────────────────────────────────────────────────────────

	async createSubmissionQuestion(
		venue: VenueID,
		kind: SubmissionQuestionKind,
		prompt: string,
		options: string[]
	): Promise<Result<SubmissionQuestionRow>> {
		const { data: existing, error: existingError } = await this.client
			.from('submission_questions')
			.select('rank')
			.eq('venueid', venue)
			.order('rank', { ascending: false })
			.limit(1);
		if (existingError) return this.error('CreateSubmissionQuestion', existingError);
		const rank = existing.length === 0 ? 0 : existing[0].rank + 1;

		const { data, error } = await this.client
			.from('submission_questions')
			.insert({ venueid: venue, kind, prompt, options, rank })
			.select()
			.single();
		if (error) return this.error('CreateSubmissionQuestion', error);
		return { data };
	}

	async editSubmissionQuestion(
		id: SubmissionQuestionID,
		change: Partial<Pick<SubmissionQuestionRow, 'prompt' | 'options' | 'required' | 'audience'>>
	): Promise<Result> {
		const { error } = await this.client.from('submission_questions').update(change).eq('id', id);
		return this.errorOrEmpty('EditSubmissionQuestion', error);
	}

	async reorderSubmissionQuestion(
		question: SubmissionQuestionRow,
		questions: SubmissionQuestionRow[],
		direction: -1 | 1
	): Promise<Result> {
		const sorted = [...questions].sort((a, b) => a.rank - b.rank);
		const index = sorted.findIndex((q) => q.id === question.id);
		const neighbor = sorted[index + direction];
		if (index < 0 || neighbor === undefined) return {};

		// The same sentinel swap as reorderPreferenceLevel, for the same unique constraint.
		const sentinel = Math.max(...sorted.map((q) => q.rank)) + 1;
		for (const [id, rank] of [
			[question.id, sentinel],
			[neighbor.id, question.rank],
			[question.id, neighbor.rank]
		] satisfies [string, number][]) {
			const { error } = await this.client
				.from('submission_questions')
				.update({ rank })
				.eq('id', id);
			if (error) return this.error('EditSubmissionQuestion', error);
		}
		return {};
	}

	async deleteSubmissionQuestion(id: SubmissionQuestionID): Promise<Result> {
		const { error } = await this.client.from('submission_questions').delete().eq('id', id);
		return this.errorOrEmpty('DeleteSubmissionQuestion', error);
	}

	async createReviewQuestions(
		role: Pick<RoleRow, 'id' | 'venueid'>,
		questions: NewReviewQuestion[]
	): Promise<Result> {
		const { data: existing, error: existingError } = await this.client
			.from('review_questions')
			.select('rank')
			.eq('roleid', role.id)
			.order('rank', { ascending: false })
			.limit(1);
		if (existingError) return this.error('CreateReviewQuestion', existingError);
		const first = existing.length === 0 ? 0 : existing[0].rank + 1;

		const { error } = await this.client.from('review_questions').insert(
			questions.map((question, index) => ({
				...question,
				venueid: role.venueid,
				roleid: role.id,
				rank: first + index
			}))
		);
		return this.errorOrEmpty('CreateReviewQuestion', error);
	}

	async editReviewQuestion(
		id: ReviewQuestionID,
		change: Partial<Omit<ReviewQuestionRow, 'id' | 'venueid' | 'roleid' | 'kind' | 'created_at'>>
	): Promise<Result> {
		const { error } = await this.client.from('review_questions').update(change).eq('id', id);
		return this.errorOrEmpty('EditReviewQuestion', error);
	}

	async reorderReviewQuestion(
		question: ReviewQuestionRow,
		form: ReviewQuestionRow[],
		direction: -1 | 1
	): Promise<Result> {
		const sorted = [...form].sort((a, b) => a.rank - b.rank);
		const neighbor = sorted[sorted.findIndex(({ id }) => id === question.id) + direction];
		if (neighbor === undefined) return {};

		// The same sentinel swap as reorderPreferenceLevel, for the same unique constraint.
		const sentinel = Math.max(...sorted.map((q) => q.rank)) + 1;
		for (const [id, rank] of [
			[question.id, sentinel],
			[neighbor.id, question.rank],
			[question.id, neighbor.rank]
		] satisfies [string, number][]) {
			const { error } = await this.client.from('review_questions').update({ rank }).eq('id', id);
			if (error) return this.error('EditReviewQuestion', error);
		}
		return {};
	}

	async deleteReviewQuestion(id: ReviewQuestionID): Promise<Result> {
		const { error } = await this.client.from('review_questions').delete().eq('id', id);
		return this.errorOrEmpty('DeleteReviewQuestion', error);
	}

	async saveVenueEmailTemplate(
		venue: VenueID,
		template: VenueEmailType,
		wording: Wording
	): Promise<Result> {
		const { error } = await this.client.rpc('save_email_template', {
			_venue: venue,
			_template: template,
			_subject: wording.subject,
			_body: wording.body
		});
		return this.errorOrEmpty('EditEmailTemplate', error);
	}

	async resetVenueEmailTemplate(venue: VenueID, template: VenueEmailType): Promise<Result> {
		const { error } = await this.client.rpc('reset_email_template', {
			_venue: venue,
			_template: template
		});
		return this.errorOrEmpty('EditEmailTemplate', error);
	}

	async createCheckItem(venue: VenueID, item: string): Promise<Result<CheckItemRow>> {
		const { data: existing, error: existingError } = await this.client
			.from('venue_check_items')
			.select('rank')
			.eq('venueid', venue)
			.order('rank', { ascending: false })
			.limit(1);
		if (existingError) return this.error('EditCheckItem', existingError);
		const rank = existing.length === 0 ? 0 : existing[0].rank + 1;

		const { data, error } = await this.client
			.from('venue_check_items')
			.insert({ venueid: venue, item, rank })
			.select()
			.single();
		if (error) return this.error('EditCheckItem', error);
		return { data };
	}

	async editCheckItem(id: CheckItemID, item: string): Promise<Result> {
		const { error } = await this.client.from('venue_check_items').update({ item }).eq('id', id);
		return this.errorOrEmpty('EditCheckItem', error);
	}

	async reorderCheckItem(
		item: CheckItemRow,
		items: CheckItemRow[],
		direction: -1 | 1
	): Promise<Result> {
		const sorted = [...items].sort((a, b) => a.rank - b.rank);
		const index = sorted.findIndex((i) => i.id === item.id);
		const neighbor = sorted[index + direction];
		if (index < 0 || neighbor === undefined) return {};

		// The same sentinel swap as reorderPreferenceLevel, for the same unique constraint.
		const sentinel = Math.max(...sorted.map((i) => i.rank)) + 1;
		for (const [id, rank] of [
			[item.id, sentinel],
			[neighbor.id, item.rank],
			[item.id, neighbor.rank]
		] satisfies [string, number][]) {
			const { error } = await this.client.from('venue_check_items').update({ rank }).eq('id', id);
			if (error) return this.error('EditCheckItem', error);
		}
		return {};
	}

	async deleteCheckItem(id: CheckItemID): Promise<Result> {
		const { error } = await this.client.from('venue_check_items').delete().eq('id', id);
		return this.errorOrEmpty('EditCheckItem', error);
	}

	async createVenueDecision(
		venue: VenueID,
		decision: {
			name: string;
			outcome: Exclude<DecisionOutcome, 'desk_reject'>;
			revision_type: SubmissionTypeID | null;
		}
	): Promise<Result> {
		const { data: existing, error: existingError } = await this.client
			.from('venue_decisions')
			.select('rank')
			.eq('venueid', venue)
			.not('rank', 'is', null)
			.order('rank', { ascending: false })
			.limit(1);
		if (existingError) return this.error('EditVenueDecision', existingError);

		const { error } = await this.client
			.from('venue_decisions')
			.insert({ ...decision, venueid: venue, rank: (existing[0]?.rank ?? -1) + 1 });
		return this.errorOrEmpty('EditVenueDecision', error);
	}

	async editVenueDecision(
		id: VenueDecisionID,
		change: Partial<Pick<VenueDecisionRow, 'name' | 'letter' | 'revision_type' | 'due_days'>>
	): Promise<Result> {
		const { error } = await this.client.from('venue_decisions').update(change).eq('id', id);
		return this.errorOrEmpty('EditVenueDecision', error);
	}

	async reorderVenueDecision(
		decision: VenueDecisionRow,
		decisions: VenueDecisionRow[],
		direction: -1 | 1
	): Promise<Result> {
		const sorted = choices(decisions);
		const index = sorted.findIndex((d) => d.id === decision.id);
		const neighbor = sorted[index + direction];
		if (index < 0 || neighbor === undefined) return {};

		// The same sentinel swap as reorderPreferenceLevel, for the same unique constraint.
		const sentinel = Math.max(...sorted.map((d) => d.rank ?? 0)) + 1;
		for (const [id, rank] of [
			[decision.id, sentinel],
			[neighbor.id, decision.rank],
			[decision.id, neighbor.rank]
		] satisfies [string, number | null][]) {
			const { error } = await this.client.from('venue_decisions').update({ rank }).eq('id', id);
			if (error) return this.error('EditVenueDecision', error);
		}
		return {};
	}

	async deleteVenueDecision(id: VenueDecisionID): Promise<Result> {
		const { error } = await this.client.from('venue_decisions').delete().eq('id', id);
		return this.errorOrEmpty('EditVenueDecision', error);
	}

	async createFileKind(
		venue: VenueID,
		name: string,
		formats: FileFormat[]
	): Promise<Result<FileKindRow>> {
		const { data: existing, error: existingError } = await this.client
			.from('venue_file_kinds')
			.select('rank')
			.eq('venueid', venue)
			.order('rank', { ascending: false })
			.limit(1);
		if (existingError) return this.error('CreateFileKind', existingError);
		const rank = existing.length === 0 ? 0 : existing[0].rank + 1;

		const { data, error } = await this.client
			.from('venue_file_kinds')
			.insert({ venueid: venue, name, formats, rank })
			.select()
			.single();
		if (error) return this.error('CreateFileKind', error);
		return { data };
	}

	async editFileKind(id: FileKindID, change: FileKindChange): Promise<Result> {
		const { error } = await this.client.from('venue_file_kinds').update(change).eq('id', id);
		return this.errorOrEmpty('EditFileKind', error);
	}

	async reorderFileKind(
		kind: FileKindRow,
		kinds: FileKindRow[],
		direction: -1 | 1
	): Promise<Result> {
		const sorted = [...kinds].sort((a, b) => a.rank - b.rank);
		const neighbor = sorted[sorted.findIndex((k) => k.id === kind.id) + direction];
		if (neighbor === undefined) return {};

		// The same sentinel swap as reorderPreferenceLevel, for the same unique constraint.
		const sentinel = Math.max(...sorted.map((k) => k.rank)) + 1;
		for (const [id, rank] of [
			[kind.id, sentinel],
			[neighbor.id, kind.rank],
			[kind.id, neighbor.rank]
		] satisfies [string, number][]) {
			const { error } = await this.client.from('venue_file_kinds').update({ rank }).eq('id', id);
			if (error) return this.error('EditFileKind', error);
		}
		return {};
	}

	async deleteFileKind(id: FileKindID): Promise<Result> {
		const { error } = await this.client.rpc('remove_file_kind', { _kind: id });
		return this.errorOrEmpty('DeleteFileKind', error);
	}

	/** Ask the `files` edge function for something, returning its answer as JSON. */
	private async askFiles(
		body: Record<string, unknown>,
		fallback: keyof Locale['error']
	): Promise<Result<unknown>> {
		const { data, error } = await this.client.functions.invoke('files', { body });
		if (!error) return { data };
		const refusal: unknown =
			error instanceof FunctionsHttpError ? await error.context.json().catch(() => null) : null;
		console.error(error, refusal);
		const code = stringField(refusal, 'code');
		return this.error((code !== null && FILE_ERRORS[code]) || fallback);
	}

	uploadDraftFile(
		draft: SubmissionDraftID,
		kind: FileKindID,
		alternative: boolean,
		file: File,
		onProgress: (sent: number) => void
	): Promise<Result> {
		return this.uploadFile({ draft, kind, alternative }, file, onProgress);
	}

	uploadPaperFile(
		submission: SubmissionID,
		kind: FileKindID,
		alternative: boolean,
		file: File,
		onProgress: (sent: number) => void
	): Promise<Result> {
		return this.uploadFile({ submission, kind, alternative }, file, onProgress);
	}

	private async uploadFile(
		place: { kind: FileKindID; alternative: boolean } & (
			{ draft: SubmissionDraftID } | { submission: SubmissionID }
		),
		file: File,
		onProgress: (sent: number) => void
	): Promise<Result> {
		const { data, error } = await this.askFiles(
			{ action: 'start', ...place, name: file.name, size: file.size },
			'UploadFile'
		);
		if (error) return { error };
		const id = stringField(data, 'file');
		const link = stringField(data, 'link');
		const type = stringField(data, 'type');
		if (id === null || link === null || type === null) return this.error('UploadFile');
		if (!(await sendFile(link, type, file, onProgress))) return this.error('UploadFile');
		const { error: refused } = await this.askFiles({ action: 'finish', file: id }, 'UploadFile');
		return refused ? { error: refused } : {};
	}

	async removeDraftFile(id: SubmissionFileID): Promise<Result> {
		const { error } = await this.client.rpc('remove_draft_file', { _file: id });
		if (error) return rpcError(this, error, 'RemoveFile', FILE_ERRORS);
		return {};
	}

	async acknowledgeReport(id: SubmissionFileID, read: boolean): Promise<Result> {
		const { error } = await this.client.rpc('acknowledge_report', { _file: id, _read: read });
		if (error) return rpcError(this, error, 'AcknowledgeReport', FILE_ERRORS);
		return {};
	}

	async allowNewFiles(
		submission: SubmissionID,
		allow: boolean,
		messages?: EmailMessages
	): Promise<Result> {
		const { error } = await this.client.rpc('allow_new_files', {
			_submission: submission,
			_allow: allow,
			_messages: messages
		});
		return this.errorOrEmpty('AllowNewFiles', error);
	}

	async requestAccessibleVersion(submission: SubmissionID, kind: FileKindID): Promise<Result> {
		const { error } = await this.client.rpc('request_accessible_version', {
			_submission: submission,
			_kind: kind
		});
		if (error) return rpcError(this, error, 'RequestAccessibleVersion', FILE_ERRORS);
		return {};
	}

	async closeAccessibilityRequest(submission: SubmissionID): Promise<Result> {
		const { error } = await this.client.rpc('close_accessibility_request', {
			_submission: submission
		});
		return this.errorOrEmpty('CloseAccessibilityRequest', error);
	}

	async getFileDownloads(venue: VenueID, manuscript: string): Promise<Result<FileDownload[]>> {
		const { data, error } = await allRows((from, to) =>
			this.client
				.rpc('file_download_log', { _venue: venue, _manuscript: manuscript })
				.range(from, to)
		);
		if (error)
			return rpcError(this, error, 'LoadFileDownloads', {
				RR065: 'PaperNotFound',
				RR066: 'FileDownloadsRefused'
			});
		return { data: data ?? [] };
	}

	async getFileAddress(id: SubmissionFileID): Promise<Result<string>> {
		const { data, error } = await this.askFiles({ action: 'download', file: id }, 'OpenFile');
		if (error) return { error };
		const link = stringField(data, 'link');
		return link === null ? this.error('OpenFile') : { data: fileAddress(link) };
	}

	async createSubmissionDraft(venue: VenueID): Promise<Result<SubmissionDraftID>> {
		const { data, error } = await this.client.rpc('create_submission_draft', { _venue: venue });
		if (error)
			return this.error(
				rpcErrorKey(error, 'CreateSubmissionDraft', {
					RR047: 'VenueReviewsElsewhere',
					RR048: 'TooManySubmissionDrafts'
				}),
				error
			);
		return { data };
	}

	async saveSubmissionDraft(
		id: SubmissionDraftID,
		revision: number,
		fields: DraftFields
	): Promise<Result<Pick<SubmissionDraftRow, 'revision' | 'updated_at'> | 'stale'>> {
		const { data, error } = await this.client
			.rpc('save_submission_draft', {
				_draft: id,
				_revision: revision,
				_title: fields.title,
				_abstract: fields.abstract,
				_expertise: fields.expertise,
				_note: fields.note,
				_answers: fields.answers,
				_submission_type: fields.submissionType ?? undefined,
				_previous: fields.previous ?? undefined,
				_people: fields.people
			})
			.single();
		if (error?.code === 'RR050') return { data: 'stale' };
		if (error) return this.error('SaveSubmissionDraft', error);
		return { data };
	}

	async deleteSubmissionDraft(id: SubmissionDraftID): Promise<Result> {
		const { error } = await this.client.from('submission_drafts').delete().eq('id', id);
		return this.errorOrEmpty('DeleteSubmissionDraft', error);
	}

	async submitDraft(
		id: SubmissionDraftID,
		revision: number,
		fields: DraftFields,
		venue: VenueID,
		submitter: ScholarID
	): Promise<Result<SubmissionID>> {
		const { data: venueRow, error: venueError } = await this.client
			.from('venues')
			.select('id, title, admins, slug')
			.eq('id', venue)
			.single();
		if (venueError) return this.error('LoadVenue', venueError);

		const { data, error } = await this.client.rpc('submit_draft', {
			_draft: id,
			_revision: revision
		});
		if (error)
			return rpcError(this, error, 'SubmitDraft', {
				RR003: 'TransferTokensInsufficient',
				RR007: 'SubmissionPaymentsWrong',
				RR008: 'SubmissionDuplicateAuthor',
				RR009: 'SubmissionNotAuthor',
				RR047: 'VenueReviewsElsewhere',
				RR049: 'SubmissionDraftGone',
				RR050: 'SubmissionDraftChanged',
				RR051: 'SubmissionIncomplete',
				RR067: 'ReportsNotRead'
			});
		const submission = stringField(data, 'submission_id');
		if (submission === null) return { error: { message: this.locale.error.SubmitDraft } };

		const { data: submitterRow } = await this.client
			.from('scholars')
			.select('name')
			.eq('id', submitter)
			.maybeSingle();

		// It is submitted whatever becomes of these.
		const notified = await this.notifyOfSubmission(
			submitter,
			submission,
			fields.title,
			venueRow,
			fields.people.flatMap(({ scholar, payment }) =>
				scholar === null ? [] : [{ scholar, payment }]
			),
			stringField(data, 'editor'),
			submitterRow?.name?.trim() || this.locale.page.authorship.someone
		);
		return { data: submission, notified };
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Decline reasons
	// ─────────────────────────────────────────────────────────────────────────

	async createDeclineReason(venue: VenueID, text: string): Promise<Result<DeclineReasonRow>> {
		// New reasons go at the end of the current rank order.
		const { data: existing, error: existingError } = await this.client
			.from('decline_reasons')
			.select('rank')
			.eq('venueid', venue)
			.order('rank', { ascending: false })
			.limit(1);
		if (existingError) return this.error('CreateDeclineReason', existingError);
		const rank = existing.length === 0 ? 0 : existing[0].rank + 1;

		const { data, error } = await this.client
			.from('decline_reasons')
			.insert({ venueid: venue, text: text.trim(), rank })
			.select()
			.single();
		if (error) return this.error('CreateDeclineReason', error);
		return { data };
	}

	async editDeclineReasonText(id: DeclineReasonID, text: string): Promise<Result> {
		const { error } = await this.client
			.from('decline_reasons')
			.update({ text: text.trim() })
			.eq('id', id);
		return this.errorOrEmpty('EditDeclineReason', error);
	}

	async reorderDeclineReason(
		reason: DeclineReasonRow,
		reasons: DeclineReasonRow[],
		direction: -1 | 1
	): Promise<Result> {
		// The same sentinel swap as reorderPreferenceLevel, for the same (venueid, rank)
		// unique constraint.
		const sorted = [...reasons].sort((a, b) => a.rank - b.rank);
		const index = sorted.findIndex((r) => r.id === reason.id);
		const neighborIndex = index + direction;
		if (index < 0 || neighborIndex < 0 || neighborIndex >= sorted.length) return {};
		const neighbor = sorted[neighborIndex];

		const sentinel = Math.max(...sorted.map((r) => r.rank)) + 1;
		const { error: e1 } = await this.client
			.from('decline_reasons')
			.update({ rank: sentinel })
			.eq('id', reason.id);
		if (e1) return this.error('ReorderDeclineReason', e1);
		const { error: e2 } = await this.client
			.from('decline_reasons')
			.update({ rank: reason.rank })
			.eq('id', neighbor.id);
		if (e2) return this.error('ReorderDeclineReason', e2);
		const { error: e3 } = await this.client
			.from('decline_reasons')
			.update({ rank: neighbor.rank })
			.eq('id', reason.id);
		if (e3) return this.error('ReorderDeclineReason', e3);
		return {};
	}

	async deleteDeclineReason(id: DeclineReasonID): Promise<Result> {
		const { error } = await this.client.from('decline_reasons').delete().eq('id', id);
		return this.errorOrEmpty('DeleteDeclineReason', error);
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Assignments
	// ─────────────────────────────────────────────────────────────────────────

	async placeOffer(
		submission: SubmissionID,
		roleid: RoleID,
		expertise: string,
		preference: PreferenceLevelID | null
	): Promise<Result> {
		const { error } = await this.client.rpc('place_offer', {
			_submission: submission,
			_role: roleid,
			_expertise: expertise,
			...(preference === null ? {} : { _preference: preference })
		});
		if (error)
			return rpcError(this, error, 'CreateAssignment', {
				RR025: 'OfferLimitReached',
				RR026: 'OfferNotAllowed'
			});

		// An offer is a request rather than an assignment, so it notifies the people who can
		// answer it, quoting what the volunteer said they can evaluate. Who that is -- the holder
		// of the approving role on this submission, and no one if none is seated -- is resolved
		// server-side, since the volunteer cannot see the approvers' assignments.
		const { data: role } = await this.client
			.from('roles')
			.select('name, venueid')
			.eq('id', roleid)
			.single();
		if (role === null) return {};
		const [{ data: venue }, { data: recipients }] = await Promise.all([
			this.client.from('venues').select('id, slug').eq('id', role.venueid).single(),
			this.client.rpc('offer_notice_recipients', { _submission: submission, _role: roleid })
		]);
		if (venue !== null && recipients !== null && recipients.length > 0)
			await this.emailScholars(
				recipients,
				'NewOffer',
				[
					await this.submissionTitle(submission),
					role.name,
					venuePath(venue),
					submission,
					expertise.trim()
				],
				venue.id
			);
		return {};
	}

	async getOfferExpertise(
		assignments: AssignmentID[]
	): Promise<ReadResult<Map<AssignmentID, string> | null>> {
		if (assignments.length === 0) return { data: new Map() };
		const { data, error } = await this.client
			.from('offer_expertise')
			.select('assignment, expertise')
			.in('assignment', assignments);
		if (error) return { data: null, error: this.error('GetOfferExpertise', error).error };
		return { data: new Map(data.map((row) => [row.assignment, row.expertise])) };
	}

	async createAssignment(
		submission: SubmissionID,
		scholar: ScholarID,
		roleid: RoleID,
		approved: boolean = false,
		preferenceid: PreferenceLevelID | null = null,
		approver: ScholarID | null = null,
		messages: EmailMessages = {}
	): Promise<Result> {
		const { data: role, error: roleError } = await this.client
			.from('roles')
			.select()
			.eq('id', roleid)
			.single();
		if (role === null) {
			console.error(roleError);
			return this.error('CreateAssignment', roleError);
		}

		const { error } = await this.client.from('assignments').insert({
			submission,
			scholar,
			role: roleid,
			offer: false,
			venue: role.venueid,
			approved,
			preferenceid
		});
		if (error)
			return rpcError(this, error, 'CreateAssignment', {
				RR025: 'OfferLimitReached',
				RR026: 'OfferNotAllowed'
			});

		// Seating an editor answers the SubmissionNeedsEditor notice the venue's other editors
		// received, so they are told it is answered. Two editors could otherwise both set out
		// to claim the same paper, each with no way of seeing the other had.
		if (approved && role.priority === 0) {
			const [venueRow, claimer] = await Promise.all([
				this.client
					.from('venues')
					.select('id, title, slug, admins')
					.eq('id', role.venueid)
					.single(),
				this.client.from('scholars').select('name').eq('id', scholar).single()
			]);
			if (venueRow.data !== null)
				await this.emailEditorsOf(
					role.venueid,
					venueRow.data.admins ?? [],
					'SubmissionClaimed',
					[
						await this.submissionTitle(submission),
						claimer.data?.name ?? 'Another editor',
						venuePath(venueRow.data),
						submission
					],
					scholar,
					submission
				);
		}

		// And tell the person seated. Being assigned here is the same news as being assigned
		// through approveAssignment, so it sends the same notice — it did not, which meant the
		// multi-assign flow and the submission page's assignee control seated people silently
		// while the approve path mailed them, the same act notifying or not depending on which
		// button was pressed.
		//
		// Skipped when the assignee is the one doing the assigning, since claiming a submission
		// as its editor comes through here and mailing someone about their own click is noise,
		// and when no approver is known, since the notice names who did it.
		if (!approved || approver === null || approver === scholar) return { data: undefined };

		const assigner = await this.getScholar(approver);
		if (assigner === null) return { data: undefined };

		const { notified } = await this.emailAbout(
			submission,
			[scholar],
			'AssignmentApproved',
			[
				assigner.getName() ?? '',
				assigner.getEmail() ?? '',
				role.name,
				await this.venuePathOf(role.venueid),
				submission,
				await this.submissionLabelOf(submission)
			],
			role.venueid,
			messages
		);
		return { data: undefined, notified };
	}

	async approveAssignment(
		assignment: AssignmentRow,
		approved: boolean,
		role: RoleRow,
		approver: ScholarID,
		messages: EmailMessages = {}
	): Promise<Result> {
		const { error: assignmentError } = await this.client
			.from('assignments')
			.update({ approved })
			.eq('id', assignment.id);

		if (assignmentError) return this.error('ApproveAssignment', assignmentError);

		// Notify the assigned
		let notified: Notification[] | undefined;
		const scholar = await this.getScholar(approver);
		if (scholar) {
			const emailResult = await this.emailAbout(
				assignment.submission,
				[assignment.scholar],
				approved ? 'AssignmentApproved' : 'AssignmentRemoved',
				[
					scholar.getName() ?? '',
					scholar.getEmail() ?? '',
					role.name,
					await this.venuePathOf(assignment.venue),
					assignment.submission,
					// Only the assignment names it: they need the ID to find the manuscript.
					...(approved ? [await this.submissionLabelOf(assignment.submission)] : [])
				],
				assignment.venue,
				messages
			);
			notified = emailResult.notified;
		}

		return { data: undefined, notified };
	}

	async declineOffer(
		assignment: AssignmentRow,
		reason: DeclineReasonRow | string,
		role: RoleRow,
		decliner: ScholarID,
		messages: EmailMessages = {}
	): Promise<Result> {
		// The RPC authorizes (the same rule as approving), checks the offer is still pending,
		// and records who declined and why. The email is sent here, as approveAssignment's is,
		// from the reason the RPC stored rather than what was sent, so the volunteer reads
		// exactly what the approvers see.
		const { data: declined, error } = await this.client.rpc(
			'decline_offer',
			typeof reason === 'string'
				? { _assignment: assignment.id, _reason: reason }
				: { _assignment: assignment.id, _reason: '', _reason_id: reason.id }
		);
		if (error) return rpcError(this, error, 'DeclineOffer', { RR017: 'OfferNotPending' });
		const storedReason = stringField(declined, 'reason') ?? '';

		const scholar = await this.getScholar(decliner);
		if (scholar === null) return { data: undefined };
		// A claim (a compensation request with no offer behind it) is declined the same way,
		// but the news is about a request for payment, not an offer.
		const template = assignment.offer ? 'OfferDeclined' : 'ClaimDeclined';
		const { notified } = await this.emailAbout(
			assignment.submission,
			[assignment.scholar],
			template,
			[
				scholar.getName() ?? '',
				scholar.getEmail() ?? '',
				role.name,
				await this.submissionTitle(assignment.submission),
				storedReason,
				await this.venuePathOf(assignment.venue),
				assignment.submission
			],
			assignment.venue,
			messages
		);
		return { data: undefined, notified };
	}

	async updateAssignmentPreference(
		id: AssignmentID,
		preferenceid: PreferenceLevelID | null
	): Promise<Result> {
		const { error } = await this.client.from('assignments').update({ preferenceid }).eq('id', id);
		return this.errorOrEmpty('UpdateAssignmentPreference', error);
	}

	async completeAssignment(
		assignment: AssignmentID,
		_completer: ScholarID,
		messages: EmailMessages = {}
	): Promise<Result> {
		// Authorization, fund-check, token transfer, transaction insert, and
		// assignment update are all atomic inside the complete_assignment RPC.
		// The application layer only dispatches notifications based on the
		// outcome.
		const { data, error } = await this.client.rpc('complete_assignment', {
			_assignment_id: assignment,
			_payment_purpose_template: this.locale.view.transactions.purposeTemplate.compensation,
			_mint_purpose_template: this.locale.view.transactions.purposeTemplate.mint
		});
		if (error) return this.error('CompleteAssignmentRPC', error);
		return this.afterCompensation(data, messages);
	}

	async payMissedWork(
		submission: SubmissionID,
		role: RoleID,
		scholar: ScholarID,
		messages: EmailMessages = {}
	): Promise<Result> {
		// Recording the work and paying for it are one RPC, which ends in complete_assignment,
		// so it answers in the same shape. No assignment email: the work is already done.
		const { data, error } = await this.client.rpc('pay_missed_work', {
			_submission: submission,
			_role: role,
			_scholar: scholar,
			_payment_purpose_template: this.locale.view.transactions.purposeTemplate.compensation,
			_mint_purpose_template: this.locale.view.transactions.purposeTemplate.mint
		});
		if (error)
			return rpcError(this, error, 'PayMissedWork', {
				RR021: 'CompensationAlreadyPaid',
				RR023: 'CompensationEditorRole',
				RR033: 'PayMissedWorkNotAllowed'
			});
		return this.afterCompensation(data, messages);
	}

	/** What follows a compensation attempt: on a shortfall, tell the minters about the mint
	 * the RPC proposed; on payment, tell the scholar. */
	private async afterCompensation(data: unknown, messages: EmailMessages): Promise<Result> {
		// Supabase types JSONB-returning RPCs as `Json`, so we narrow at the
		// boundary with runtime-checked type predicates. That gives us a
		// typed `data` without a TypeScript cast (no `as` keyword), and it
		// would actually catch an RPC contract drift at runtime — unlike
		// `as`, which trusts the call blindly.
		if (!isCompleteAssignmentResult(data)) return this.error('CompleteAssignmentRPC');

		if (data.status === 'insufficient') return this.outOfTokens(data);

		// Tokens have moved. Tell the scholar.
		return this.emailAbout(
			data.submission_id,
			[data.scholar_id],
			'WorkCompensated',
			[
				data.role_name,
				data.amount.toString(),
				await this.venuePathOf(data.venue_id),
				data.submission_id
			],
			data.venue_id,
			messages
		);
	}

	/** Nobody was paid, because the venue is short of tokens. */
	private async outOfTokens(data: unknown): Promise<Result> {
		if (!isCompleteAssignmentResult(data) || data.status !== 'insufficient')
			return this.error('CompleteAssignmentRPC');
		// The RPC already recorded a proposed mint transaction sized at
		// the shortfall. Email the venue's minter(s) so they know to
		// approve it.
		const { data: currency } = await this.client
			.from('currencies')
			.select('minters')
			.eq('id', data.currency_id)
			.single();
		if (currency !== null && currency.minters.length > 0) {
			await this.emailScholars(
				currency.minters,
				'VenueOutOfTokens',
				[
					data.amount.toString(),
					data.role_name,
					data.shortfall.toString(),
					await this.venuePathOf(data.venue_id),
					data.venue_title
				],
				data.venue_id
			);
		}
		return this.error('CompleteAssignmentInsufficientTokens');
	}

	async deleteAssignment(assignment: AssignmentID): Promise<Result> {
		const { error } = await this.client.from('assignments').delete().eq('id', assignment);
		return this.errorOrEmpty('DeleteAssignment', error);
	}

	async getSubmissionAssignments(
		submission: SubmissionID
	): Promise<ReadResult<AssignmentRow[] | null>> {
		return this.rows(
			'LoadAssignment',
			this.client.from('assignments').select('*').eq('submission', submission)
		);
	}

	async getAssignmentsForApproval(
		roleIDs: RoleID[]
	): Promise<ReadResult<AssignmentForApproval[] | null>> {
		return this.rows('LoadAssignment', assignmentsForApprovalQuery(this.client, roleIDs));
	}

	async getAssignmentsAwaitingCompensation(
		roleIDs: RoleID[]
	): Promise<ReadResult<AssignmentAwaitingCompensation[] | null>> {
		return this.rows('LoadAssignment', assignmentsAwaitingCompensationQuery(this.client, roleIDs));
	}

	async getUnmatchedAssignments(
		venue: VenueID,
		submission?: SubmissionID
	): Promise<ReadResult<UnmatchedAssignmentRow[] | null>> {
		const query = this.client.from('unmatched_assignments').select().eq('venue', venue);
		return this.rows(
			'LoadUnmatchedAssignments',
			(submission === undefined ? query : query.eq('submission', submission))
				.order('name')
				.order('created_at')
		);
	}

	async countUnmatchedAssignments(venue: VenueID): Promise<ReadResult<number>> {
		const { count, error } = await this.client
			.from('unmatched_assignments')
			.select('id', { count: 'exact' })
			.eq('venue', venue)
			.limit(0);
		if (error) return { data: 0, error: this.error('LoadUnmatchedAssignments', error).error };
		return { data: count ?? 0 };
	}

	async matchAssignments(
		venue: VenueID,
		name: string,
		role: RoleID,
		scholar: ScholarID,
		assigner: ScholarID | null,
		messages: EmailMessages = {}
	): Promise<Result<MatchAssignmentsResult>> {
		const { data, error } = await this.client.rpc('match_assignments', {
			_venue: venue,
			_name: name,
			_role: role,
			_scholar: scholar
		});
		if (error)
			return rpcError(this, error, 'MatchAssignments', {
				RR019: 'MatchAssignmentsNotVolunteer'
			});
		return this.reportMatched(venue, scholar, data, assigner, messages);
	}

	async assignFromList(
		venue: VenueID,
		role: RoleID,
		rows: ListAssignment[],
		dryRun: boolean,
		assigner: ScholarID | null,
		messages: EmailMessages = {}
	): Promise<Result<AssignFromListResult>> {
		const { data, error } = await this.client.rpc('assign_submissions', {
			_venue: venue,
			_role: role,
			_rows: rows,
			_dry_run: dryRun
		});
		if (error) return this.error('AssignFromList', error);
		const result = parseAssignFromListResult(data);
		if (result === null) return this.error('AssignFromList');
		if (dryRun || Object.keys(result.seatedBy).length === 0) return { data: result };

		// One message per person, however many submissions the list gave them, as an
		// import sends: a round of twenty-five assignments is one piece of news to each
		// editor, not twenty-five.
		const { data: venueRow } = await this.client
			.from('venues')
			.select('id, title, slug')
			.eq('id', venue)
			.single();
		if (venueRow === null) return { data: result };
		const notifications: Notification[] = [];
		const who = await this.assignerArgs(assigner);
		for (const [scholar, count] of Object.entries(result.seatedBy)) {
			const { notified } = await this.emailAs(
				'notice',
				venue,
				[scholar],
				'SubmissionsAssigned',
				[count.toString(), venueRow.title, venuePath(venueRow), ...who],
				venue,
				messages
			);
			if (notified) notifications.push(...notified);
		}
		// One banner however many people were emailed. A list routinely seats a dozen
		// editors, and a banner each is a dozen clicks to clear before the result is visible.
		if (notifications.length <= 1) return { data: result, notified: notifications };
		const { subject } = renderEmail('SubmissionsAssigned', ['', '', '']);
		return {
			data: result,
			notified: [
				{
					message: this.locale.notification.emailedCount
						.replace('{count}', notifications.length.toString())
						.replace('{subject}', subject)
				}
			]
		};
	}

	async getUnmatchedNameScholars(
		venue: VenueID,
		name: string,
		role: RoleID
	): Promise<ReadResult<UnmatchedNameScholar[]>> {
		const { data, error } = await this.client.rpc('unmatched_name_scholars', {
			_venue: venue,
			_name: name,
			_role: role
		});
		if (error) return { data: [], error: this.error('LoadUnmatchedAssignments', error).error };
		return { data: data ?? [] };
	}

	async addToRoleAndMatch(
		venue: VenueID,
		name: string,
		role: RoleID,
		scholar: ScholarID,
		assigner: ScholarID | null,
		messages: EmailMessages = {}
	): Promise<Result<MatchAssignmentsResult>> {
		const { data, error } = await this.client.rpc('add_to_role_and_match', {
			_venue: venue,
			_name: name,
			_role: role,
			_scholar: scholar,
			_messages: only(messages, 'RoleEnrolled')
		});
		if (error)
			return rpcError(this, error, 'MatchAssignments', {
				RR027: 'AddToRoleDeclined'
			});
		return this.reportMatched(venue, scholar, data, assigner, messages);
	}

	/** What match_assignments returned, and the digest to the scholar it assigned. */
	private async reportMatched(
		venue: VenueID,
		scholar: ScholarID,
		data: unknown,
		assigner: ScholarID | null,
		messages: EmailMessages
	): Promise<Result<MatchAssignmentsResult>> {
		const matched = stringArrayField(data, 'matched');
		const skipped = numberField(data, 'skipped');
		if (matched === null || skipped === null) return this.error('MatchAssignments');

		// The same digest an import sends to the people it assigned: this is the rest of
		// that import, arriving once the person could be found.
		if (matched.length === 0) return { data: { matched, skipped } };
		const who = await this.assignerArgs(assigner);
		const { data: venueRow } = await this.client
			.from('venues')
			.select('id, title, slug')
			.eq('id', venue)
			.single();
		if (venueRow === null) return { data: { matched, skipped } };
		const { notified } = await this.emailAs(
			'notice',
			venue,
			[scholar],
			'SubmissionsAssignedEditor',
			[matched.length.toString(), venueRow.title, venuePath(venueRow), ...who],
			venue,
			messages
		);
		return { data: { matched, skipped }, notified };
	}

	async dismissUnmatchedAssignment(id: UnmatchedAssignmentID): Promise<Result> {
		const { error } = await this.client.from('unmatched_assignments').delete().eq('id', id);
		return this.errorOrEmpty('DismissUnmatchedAssignment', error);
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Transactions
	// ─────────────────────────────────────────────────────────────────────────

	async createTransaction(
		creator: ScholarID,
		fromScholar: ScholarID | null,
		fromVenue: VenueID | null,
		toScholar: ScholarID | null,
		toVenue: VenueID | null,
		tokens: TokenID[],
		currency: CurrencyID,
		purpose: string,
		status: TransactionStatus
	): Promise<Result<TransactionID>> {
		if (toScholar === null && toVenue === null) return this.error('TransactionMissingTo');

		const { data, error } = await this.client
			.from('transactions')
			.insert({
				creator,
				from_scholar: fromScholar,
				from_venue: fromVenue,
				to_scholar: toScholar,
				to_venue: toVenue,
				tokens,
				currency,
				purpose,
				status
			})
			.select()
			.single();

		if (error) return this.error('CreateTransaction', error);

		// Tell the charged scholar, when the charge is against a person, is only proposed, and
		// was not proposed by them. SubmissionCharged covers the submission case, which is most
		// of them; anything else used to wait on a reminder family that a venue opts into and
		// can set to zero, so at a venue with reminders off it was announced to nobody.
		if (status === 'proposed' && fromScholar !== null && fromScholar !== creator) {
			const { data: currencyRow } = await this.client
				.from('currencies')
				.select('name')
				.eq('id', currency)
				.single();
			await this.emailScholars([fromScholar], 'TransactionProposed', [
				purpose,
				tokens.length.toString(),
				currencyRow?.name ?? '',
				fromScholar
			]);
		}

		return { data: data.id };
	}

	async transferTokens(
		creator: ScholarID,
		currency: CurrencyID,
		from: VenueID | ScholarID | string,
		fromKind: 'venueid' | 'scholarid' | 'emailorcid',
		to: VenueID | ScholarID,
		toKind: 'venueid' | 'scholarid' | 'emailorcid',
		amount: number,
		purpose: string,
		transaction: TransactionID | undefined
	): Promise<Result<{ transaction: TransactionID; tokens: TokenID[] }>> {
		// Resolve the from/to entity ids (reads). The atomic token movement and
		// the transaction create/finalize then happen in a single statement
		// inside the transfer_tokens RPC, so a connectivity loss can no longer
		// leave a partial transfer (some tokens moved, no transaction recorded).
		const fromEntity = await this.resolveEntityID(fromKind, from);
		const toEntity = await this.resolveEntityID(toKind, to);

		if (fromEntity === null) return this.error('ScholarNotFound');
		if (toEntity === null) return this.error('ScholarNotFound');

		const { data, error } = await this.client.rpc('transfer_tokens', {
			_currency: currency,
			_from: fromEntity,
			_from_kind: fromKind === 'venueid' ? 'venueid' : 'scholarid',
			_to: toEntity,
			_to_kind: toKind === 'venueid' ? 'venueid' : 'scholarid',
			_amount: amount,
			_purpose: purpose,
			// Null when recording a brand-new transfer; typed non-null by the generator.
			_transaction: (transaction ?? null) as string
		});
		if (error)
			return this.error(
				rpcErrorKey(error, 'TransferVenueTokens', { RR003: 'TransferTokensInsufficient' }),
				error
			);

		const transactionID = stringField(data, 'transaction_id');
		const tokenIDs = stringArrayField(data, 'token_ids');
		if (transactionID === null || tokenIDs === null) return this.error('TransferVenueTokens');

		// Tell the recipient, when the recipient is a person. Tokens arriving was the quietest
		// thing the platform did: the failures around a transfer all wrote to somebody, and the
		// transfer itself wrote to nobody, so a scholar learned they had been given tokens by
		// visiting their balance and noticing it had changed.
		//
		// Best effort and after the fact: the tokens have moved, so a mail failure must not
		// turn a completed transfer into a reported error. Nobody is told about moving tokens
		// to themselves.
		if (toKind !== 'venueid' && toEntity !== creator) {
			const [currencyRow, giver] = await Promise.all([
				this.client.from('currencies').select('name').eq('id', currency).single(),
				fromKind === 'venueid'
					? this.client.from('venues').select('title').eq('id', fromEntity).single()
					: this.client.from('scholars').select('name').eq('id', fromEntity).single()
			]);
			const giverName =
				(giver.data && 'title' in giver.data ? giver.data.title : giver.data?.name) ?? '';
			await this.emailScholars(
				[toEntity],
				'TokensReceived',
				[amount.toString(), currencyRow.data?.name ?? '', giverName, purpose, toEntity],
				fromKind === 'venueid' ? fromEntity : null
			);
		}

		return { data: { transaction: transactionID, tokens: tokenIDs } };
	}

	async approveTransaction(approver: ScholarID, id: TransactionID, messages: EmailMessages = {}) {
		// Read the transaction before approving, for the same reason declineTransaction does:
		// the notice names the purpose, amount and currency, and reading them first keeps the
		// email body describing the thing that was actually decided.
		const { data: transaction } = await this.client
			.from('transactions')
			.select('creator, purpose, currency, from_venue, to_venue, amount')
			.eq('id', id)
			.single();

		// Authorization (giver / minter, no self-enrichment), any required token
		// minting, the token movement, and the status flip all happen atomically
		// inside the approve_transaction RPC. Previously these were several
		// separate client writes that a connectivity loss could split, moving
		// tokens without finalizing the transaction (or vice versa).
		const { error } = await this.client.rpc('approve_transaction', { _transaction_id: id });
		if (error)
			return this.error(
				rpcErrorKey(error, 'ApproveTransaction', {
					RR001: 'AlreadyApproved',
					RR002: 'SelfDealingApproval',
					RR003: 'TransferTokensInsufficient'
				}),
				error
			);

		// Tell the proposer, as declineTransaction has always told them. Without this the two
		// halves of the same decision behaved differently: a decline explained itself and an
		// approval said nothing, so a co-author who paid a charge learned it had gone through
		// only by visiting their balance.
		//
		// Best effort, and deliberately after the RPC: the tokens have already moved and the
		// transaction is settled, so a mail failure must not turn a successful approval into a
		// reported error. Nobody is mailed about approving their own proposal.
		if (transaction && transaction.creator !== approver) {
			const venueID = transaction.from_venue ?? transaction.to_venue;
			const [approverRow, currencyRow, venueRow] = await Promise.all([
				this.client.from('scholars').select('name, email').eq('id', approver).single(),
				this.client.from('currencies').select('name').eq('id', transaction.currency).single(),
				venueID
					? this.client.from('venues').select('id, title, slug').eq('id', venueID).single()
					: Promise.resolve({ data: null, error: null })
			]);
			// This runs in the browser, so the page's own origin is the right answer and is
			// already to hand; the templates' other links resolve server-side from site_url.
			const origin =
				typeof window !== 'undefined' ? window.location.origin : 'https://reciprocal.reviews';
			const link =
				venueID && venueRow.data !== null
					? `${origin}/venue/${venuePath(venueRow.data)}/transactions`
					: `${origin}/scholar/${transaction.creator}/transactions`;
			await this.emailAs(
				'notice',
				id,
				[transaction.creator],
				'TransactionApproved',
				[
					transaction.purpose,
					transaction.amount.toString(),
					currencyRow.data?.name ?? '',
					approverRow.data?.name ?? '',
					approverRow.data?.email ?? '',
					link
				],
				venueID,
				messages
			);
		}

		return { error: undefined, data: undefined };
	}

	async declineTransaction(
		decliner: ScholarID,
		id: TransactionID,
		reason: string,
		messages: EmailMessages = {}
	): Promise<Result> {
		// Read the transaction first so we know the proposer, original purpose,
		// venue and currency before we update.
		const { data: transaction, error: readError } = await this.client
			.from('transactions')
			.select('creator, purpose, currency, from_venue, to_venue, amount')
			.eq('id', id)
			.single();
		if (readError || !transaction) return this.error('TransactionNotDeclined', readError);

		// Apply the decline — purpose stays untouched, audit columns capture
		// who declined and why.
		//
		// The `status` predicate is what makes this safe against a concurrent
		// approval. Without it the update matched on `id` alone, so an approval
		// landing between the read above and this write would be overwritten: the
		// tokens had already moved and been recorded in token_events, while the
		// transaction ended up saying `declined`. The database now refuses that
		// outright (RR005, see 20260808030000), and matching on status as well turns
		// what would be a raw error into a clean zero-row result we can report.
		const { data: declined, error: updateError } = await this.client
			.from('transactions')
			.update({ status: 'declined', decliner, decline_reason: reason })
			.eq('id', id)
			.eq('status', 'proposed')
			.select('id');
		if (updateError)
			return this.error(
				rpcErrorKey(updateError, 'TransactionNotDeclined', { RR005: 'AlreadyApproved' }),
				updateError
			);
		// Zero rows means someone decided it first — the realistic case being an
		// approval that won the race.
		if (!declined || declined.length === 0) return this.error('AlreadyApproved');

		// Don't email proposers who declined their own transaction.
		if (transaction.creator === decliner) return { error: undefined, data: undefined };

		// Resolve the decliner and currency names + optional venue title for the
		// email body. A transaction always has a from/to side; venue title is
		// only included if either side is a venue.
		const venueID = transaction.from_venue ?? transaction.to_venue;
		const [declinerRow, currencyRow, venueRow] = await Promise.all([
			this.client.from('scholars').select('name, email').eq('id', decliner).single(),
			this.client.from('currencies').select('name').eq('id', transaction.currency).single(),
			venueID
				? this.client.from('venues').select('id, title, slug').eq('id', venueID).single()
				: Promise.resolve({ data: null, error: null })
		]);

		const declinerName = declinerRow.data?.name ?? '';
		const declinerEmail = declinerRow.data?.email ?? '';
		const currencyName = currencyRow.data?.name ?? '';
		const venueTitle = venueRow.data?.title ?? '';
		const amount = transaction.amount.toString();
		// Point back at whichever environment the decline happened in. This runs
		// in the browser, so the page's own origin is the right answer and is
		// already to hand; the templates' other links are resolved server-side
		// from the site_url vault secret.
		const origin =
			typeof window !== 'undefined' ? window.location.origin : 'https://reciprocal.reviews';
		const link =
			venueID && venueRow.data !== null
				? `${origin}/venue/${venuePath(venueRow.data)}/transactions`
				: `${origin}/scholar/${transaction.creator}/transactions`;

		// Pick the template variant: with vs without a venue title slot.
		const args = venueID
			? [
					transaction.purpose,
					amount,
					currencyName,
					venueTitle,
					declinerName,
					declinerEmail,
					reason,
					link
				]
			: [transaction.purpose, amount, currencyName, declinerName, declinerEmail, reason, link];

		await this.emailAs(
			'notice',
			id,
			[transaction.creator],
			venueID ? 'TransactionDeclinedVenue' : 'TransactionDeclined',
			args,
			venueID,
			messages
		);

		return { error: undefined, data: undefined };
	}

	// The three paginated transaction lists all sort by status, then created_at,
	// then seq.
	//
	// STATUS FIRST is what keeps an approver's work reachable. Proposed rows are a
	// minority on a table that only ever grows, so ordering by date alone buried an
	// old unapproved transaction behind however many pages of settled history had
	// accumulated since it was proposed — and a reader has no way to know it is down
	// there. Sorting them to the front costs the date ordering nothing: within each
	// status the list is still newest first.
	//
	// Ascending means proposed → approved → declined because PostgreSQL orders an
	// enum by the position its labels were DECLARED in, not alphabetically, and
	// transaction_status was created as ('proposed', 'approved', 'canceled') with
	// the third later renamed to 'declined' — a rename keeps its position. Nothing
	// in this file can see that, so supabase/tests/invariants/transaction_status_order.sql
	// asserts it: adding a label with `alter type ... add value` appends it to the
	// END of the order regardless of where it reads in the type, and a label added
	// before 'proposed' would silently invert every transaction list on the platform.
	//
	// SEQ LAST is not optional: created_at defaults to now(), which is transaction
	// START time, so every row a single RPC writes carries an identical timestamp —
	// create_submission inserts one charge per author that way. Sorting on
	// created_at alone leaves those rows in an order the planner may choose
	// differently per query, and a LIMIT/OFFSET over an unstable sort can return one
	// row on two pages while skipping another entirely.
	//
	// Transactions.svelte re-sorts the pages it has merged and must mirror this
	// order exactly, or rows shuffle across the boundaries the server cut them on.
	async getScholarTransactions(scholar: ScholarID, page: number = 0) {
		return await transactionListQuery(this.client, page === 0)
			.or(`from_scholar.eq.${scholar},to_scholar.eq.${scholar}`)
			.order('status', { ascending: true })
			.order('created_at', { ascending: false })
			.order('seq', { ascending: false })
			.range(page * PAGE_SIZE, (page + 1) * PAGE_SIZE - 1);
	}

	async getVenueTransactions(venue: VenueID, page: number = 0) {
		return await transactionListQuery(this.client, page === 0)
			.or(`from_venue.eq.${venue},to_venue.eq.${venue}`)
			.order('status', { ascending: true })
			.order('created_at', { ascending: false })
			.order('seq', { ascending: false })
			.range(page * PAGE_SIZE, (page + 1) * PAGE_SIZE - 1);
	}

	async getCurrencyTransactions(currency: CurrencyID, page: number = 0) {
		return await transactionListQuery(this.client, page === 0)
			.eq('currency', currency)
			.order('status', { ascending: true })
			.order('created_at', { ascending: false })
			.order('seq', { ascending: false })
			.range(page * PAGE_SIZE, (page + 1) * PAGE_SIZE - 1);
	}

	/** One list row, refetched by id after the viewer approved or declined it —
	 * see getTransaction in CRUD for why the row cannot simply be looked up in the
	 * pages already loaded. `transactionListQuery` rather than a `select('*')`: the
	 * `tokens` array is one uuid per token moved, and a mint can carry thousands. */
	async getTransaction(id: TransactionID) {
		return await transactionListQuery(this.client, false).eq('id', id).maybeSingle();
	}

	async getScholarTransactionCount(scholar: ScholarID): Promise<ReadResult<number | null>> {
		// An aggregate rather than a HEAD count, for the same reason as
		// getScholarTokenCount: this is on the scholar page's hydration path.
		const { data, error } = await this.client
			.from('transactions')
			.select('id.count()')
			.or(`from_scholar.eq.${scholar},to_scholar.eq.${scholar}`);
		if (error) return { data: null, ...this.error('LoadTransaction', error) };
		return { data: data[0]?.count ?? 0 };
	}

	async getVenueTransactionCount(venue: VenueID): Promise<ReadResult<number | null>> {
		return this.count(
			'LoadTransaction',
			this.client
				.from('transactions')
				.select('id', { count: 'exact' })
				.or(`from_venue.eq.${venue},to_venue.eq.${venue}`)
				.limit(0)
		);
	}

	async getTransactionsByIDs(ids: TransactionID[]): Promise<ReadResult<TransactionRow[] | null>> {
		return this.rows('LoadTransaction', this.client.from('transactions').select('*').in('id', ids));
	}

	async getSubmissionCharges(
		submissions: SubmissionID[]
	): Promise<ReadResult<Pick<TransactionRow, 'id' | 'status'>[] | null>> {
		// In chunks: a submission has a handful of charges, so a hundred of them stay under
		// PostgREST's max_rows, which would otherwise silently cut off a large venue's list.
		return this.inChunks('LoadTransaction', submissions, (chunk) =>
			this.client.rpc('submission_charges', { _submissions: chunk })
		);
	}

	async getAwaitingPayment(submission: SubmissionID): Promise<ReadResult<boolean>> {
		const { data, error } = await this.client.rpc('awaits_payment', { _submission: submission });
		if (error) return { data: false, ...this.error('LoadTransaction', error) };
		return { data };
	}

	async getSubmissionPeople(
		submission: SubmissionID
	): Promise<ReadResult<SubmissionPerson[] | null>> {
		return this.rows(
			'LoadScholar',
			this.client.rpc('submission_people_for', { _submission: submission })
		);
	}

	async inviteAuthor(person: SubmissionPersonID): Promise<Result> {
		const { error } = await this.client.rpc('invite_author', { _person: person });
		return error
			? rpcError(this, error, 'InviteAuthor', {
					RR054: 'InviteAuthorTooSoon',
					RR055: 'InviteAuthorNobody'
				})
			: {};
	}

	async getAuthorshipInvitation(token: string): Promise<ReadResult<AuthorshipInvitation | null>> {
		const { data, error } = await this.client.rpc('authorship_invitation', { _token: token });
		if (error) return { data: null, ...this.error('LoadAuthorship', error) };
		return {
			data: {
				state: authorshipState(data),
				title: stringField(data, 'title'),
				venue: stringField(data, 'venue'),
				name: stringField(data, 'name'),
				submitter: stringField(data, 'submitter')
			}
		};
	}

	async acceptAuthorship(
		token: string
	): Promise<Result<{ state: AuthorshipState; path: string | null }>> {
		const { data, error } = await this.client.rpc('accept_authorship', { _token: token });
		if (error) return this.error('AnswerAuthorship', error);
		const venue = stringField(data, 'venue');
		const submission = stringField(data, 'submission');
		return {
			data: {
				state: authorshipState(data),
				path: venue && submission ? `/venue/${venue}/submission/${submission}` : null
			}
		};
	}

	async declineAuthorship(token: string): Promise<Result<AuthorshipState>> {
		const { data, error } = await this.client.rpc('decline_authorship', { _token: token });
		if (error) return this.error('AnswerAuthorship', error);
		return { data: authorshipState(data) };
	}

	async disclaimAuthorship(submission: SubmissionID): Promise<Result> {
		const { error } = await this.client.rpc('disclaim_authorship', { _submission: submission });
		return this.errorOrEmpty('AnswerAuthorship', error);
	}

	async getPaperCheck(submission: SubmissionID): Promise<ReadResult<PaperCheck | null>> {
		return this.row(
			'LoadPaperCheck',
			this.client.rpc('paper_check', { _submission: submission }).maybeSingle()
		);
	}

	async getPaperLetters(submission: SubmissionID): Promise<ReadResult<PaperLetter[] | null>> {
		return this.rows(
			'LoadPaperCheck',
			this.client.rpc('paper_letters', { _submission: submission })
		);
	}

	async getMyDecision(submission: SubmissionID): Promise<ReadResult<WrittenDecision | null>> {
		const { data, ...rest } = await this.rows(
			'LoadDecision',
			this.client.rpc('my_decision', { _submission: submission })
		);
		const mine = data?.[0];
		return {
			...rest,
			data: mine === undefined || mine.part === 'none' ? null : { ...mine, part: mine.part }
		};
	}

	async saveDecision(
		submission: SubmissionID,
		revision: number,
		{ decision, letter, note }: DecisionText
	): Promise<Result<{ revision: number; updated_at: string } | 'stale'>> {
		const { data, error } = await this.client
			.rpc('save_decision', {
				_submission: submission,
				_revision: revision,
				_decision: decision ?? undefined,
				_letter: letter,
				_note: note
			})
			.single();
		if (error?.code === 'RR050') return { data: 'stale' };
		return error ? rpcError(this, error, 'SaveDecision', DECISION_ERRORS) : { data };
	}

	async recommendDecision(
		submission: SubmissionID,
		revision: number,
		messages?: EmailMessages
	): Promise<Result> {
		const { error } = await this.client.rpc('recommend_decision', {
			_submission: submission,
			_revision: revision,
			_messages: messages
		});
		return error ? rpcError(this, error, 'RecommendDecision', DECISION_ERRORS) : {};
	}

	async getRecommendations(submission: SubmissionID): Promise<ReadResult<Recommendation[] | null>> {
		return this.rows(
			'LoadDecision',
			this.client.rpc('paper_recommendations', { _submission: submission })
		);
	}

	async getDecisionPreview(submission: SubmissionID): Promise<ReadResult<DecisionPreview | null>> {
		const { data, ...rest } = await this.rows(
			'LoadDecision',
			this.client.rpc('decision_preview', { _submission: submission })
		);
		const preview = data?.[0];
		return { ...rest, data: preview === undefined ? null : parseDecisionPreview(preview) };
	}

	async releaseDecision(
		submission: SubmissionID,
		revision: number,
		versions: string[],
		closing: { pay: AssignmentID[]; remove: AssignmentID[] } | null,
		messages: EmailMessages = {}
	): Promise<Result<ReleaseOutcome>> {
		// As finishSubmission reads it, to name the paper to whoever is told that it's done.
		const { data: read } = await this.client
			.from('submissions')
			.select('id, title, venues!venue(title)')
			.eq('id', submission)
			.single();
		const paper = read === null ? null : ((await this.withAuthors([read])).data?.[0] ?? null);

		const { data, error } = await this.client.rpc('release_decision', {
			_submission: submission,
			_revision: revision,
			_versions: versions,
			_payment_purpose_template: this.locale.view.transactions.purposeTemplate.compensation,
			_mint_purpose_template: this.locale.view.transactions.purposeTemplate.mint,
			_close: closing !== null,
			_pay: closing?.pay ?? [],
			_remove: closing?.remove ?? [],
			// The rest are sent from here, once the tokens have moved.
			_messages: {
				...only(messages, 'DecisionReleased'),
				...only(messages, 'DecisionToReviewer'),
				...only(messages, 'ReviewNotNeeded'),
				...only(messages, 'DecisionToClose'),
				...only(messages, 'AssignmentClosedUnpaid')
			}
		});
		if (error) return rpcError(this, error, 'ReleaseDecision', DECISION_ERRORS);

		const status = stringField(data, 'status');
		if (status === 'nothing') return { data: 'released' };
		if (status === 'unpriced') return { data: 'unpriced' };
		// The decision is out whatever comes back, so nothing from here on is a failure.
		if (!isReleasePayment(data)) return { data: 'released' };
		if (data.status === 'insufficient') {
			await this.notifyMintNeeded(
				data.currency_id,
				data.venue_id,
				data.venue_title,
				data.total_amount,
				data.shortfall
			);
			return { data: 'short' };
		}
		const closed = data.status === 'completed';
		const notified = await this.notifyFinished(
			data.venue_id,
			submission,
			closed && paper !== null
				? { title: paper.title, authors: paper.authors, venueTitle: paper.venues?.title ?? '' }
				: null,
			data.payouts,
			messages
		);
		for (const { emailed, role_name } of data.status === 'completed' ? (data.removed ?? []) : [])
			notified.push(
				...(await this.emailed(
					'AssignmentClosedUnpaid',
					['', '', role_name, paper?.title ?? '', paper?.venues?.title ?? '', ''],
					emailed,
					messageFor(messages, 'AssignmentClosedUnpaid')
				))
			);
		return { data: closed ? 'closed' : 'released', notified };
	}

	async correctDecision(
		submission: SubmissionID,
		revision: number,
		previous: number,
		messages?: EmailMessages
	): Promise<Result> {
		const { error } = await this.client.rpc('correct_decision', {
			_submission: submission,
			_revision: revision,
			_previous: previous,
			_messages: messages
		});
		return error ? rpcError(this, error, 'CorrectDecision', DECISION_ERRORS) : {};
	}

	async getPaperDecisions(submission: SubmissionID): Promise<ReadResult<PaperDecision[] | null>> {
		const { data, ...rest } = await this.rows(
			'LoadDecision',
			this.client.rpc('paper_decisions', { _submission: submission })
		);
		return { ...rest, data: data?.map(parsePaperDecision) ?? null };
	}

	async inviteToReview(
		submission: SubmissionID,
		role: RoleID,
		scholar: ScholarID,
		due: string,
		messages?: EmailMessages
	): Promise<Result> {
		const { error } = await this.client.rpc('invite_to_review', {
			_submission: submission,
			_role: role,
			_scholar: scholar,
			_due_at: due,
			_messages: messages
		});
		return error ? rpcError(this, error, 'InviteToReview', INVITATION_ERRORS) : {};
	}

	async inviteByEmail(
		submission: SubmissionID,
		role: RoleID,
		name: string,
		email: string,
		due: string,
		messages?: EmailMessages
	): Promise<Result> {
		const { error } = await this.client.rpc('invite_by_email', {
			_submission: submission,
			_role: role,
			_name: name,
			_email: email,
			_due_at: due,
			_messages: messages
		});
		return error ? rpcError(this, error, 'InviteToReview', INVITATION_ERRORS) : {};
	}

	async inviteAgain(invitation: ReviewInvitationID, messages?: EmailMessages): Promise<Result> {
		const { error } = await this.client.rpc('invite_again', {
			_invitation: invitation,
			_messages: messages
		});
		return error ? rpcError(this, error, 'InviteToReview', INVITATION_ERRORS) : {};
	}

	async getPaperInvitations(
		submission: SubmissionID
	): Promise<ReadResult<PaperInvitation[] | null>> {
		return this.rows(
			'LoadInvitations',
			this.client.rpc('paper_invitations', { _submission: submission })
		);
	}

	async cancelInvitation(
		invitation: ReviewInvitationID,
		messages?: EmailMessages
	): Promise<Result> {
		const { error } = await this.client.rpc('cancel_invitation', {
			_invitation: invitation,
			_messages: messages
		});
		return error ? rpcError(this, error, 'CancelInvitation', INVITATION_ERRORS) : {};
	}

	async getReviewInvitation(
		invitation: ReviewInvitationID
	): Promise<ReadResult<ReviewInvitation | null>> {
		const { data, error } = await this.client.rpc('review_invitation', { _invitation: invitation });
		if (error) return { data: null, ...this.error('LoadInvitations', error) };
		return { data: readInvitation(data) };
	}

	async getEmailedInvitation(token: string): Promise<ReadResult<ReviewInvitation | null>> {
		const { data, error } = await this.client.rpc('emailed_invitation', { _token: token });
		if (error) return { data: null, ...this.error('LoadInvitations', error) };
		return { data: readInvitation(data) };
	}

	async answerEmailedInvitation(
		token: string,
		answer: 'accepted' | 'declined' | 'conflicted',
		note: string
	): Promise<Result<ReviewInvitation>> {
		const { data, error } = await this.client.rpc('answer_emailed_invitation', {
			_token: token,
			_answer: answer,
			_note: note
		});
		if (error) return rpcError(this, error, 'AnswerInvitation', INVITATION_ERRORS);
		const invitation = readInvitation(data);
		return invitation === null ? this.error('AnswerInvitation') : { data: invitation };
	}

	async getMyReviewInvitations(): Promise<ReadResult<PendingInvitation[] | null>> {
		return this.rows('LoadInvitations', this.client.rpc('my_review_invitations'));
	}

	async answerInvitation(
		invitation: ReviewInvitationID,
		answer: 'accepted' | 'declined' | 'conflicted',
		note: string
	): Promise<Result<ReviewInvitationStatus>> {
		const { data, error } = await this.client.rpc('answer_invitation', {
			_invitation: invitation,
			_answer: answer,
			_note: note
		});
		return error ? rpcError(this, error, 'AnswerInvitation', INVITATION_ERRORS) : { data };
	}

	async confirmAssignment(submission: SubmissionID, conflicted: boolean): Promise<Result> {
		const { error } = await this.client.rpc('confirm_assignment', {
			_submission: submission,
			_conflicted: conflicted
		});
		return error ? rpcError(this, error, 'ConfirmAssignment', INVITATION_ERRORS) : {};
	}

	async acceptOffer(assignment: AssignmentID, messages?: EmailMessages): Promise<Result> {
		const { error } = await this.client.rpc('accept_offer', {
			_assignment: assignment,
			_messages: messages
		});
		return error ? rpcError(this, error, 'ApproveAssignment', INVITATION_ERRORS) : {};
	}

	async setReminder(
		invitation: ReviewInvitationID,
		send: boolean,
		message: Wording | null
	): Promise<Result> {
		const { error } = await this.client.rpc('set_reminder', {
			_invitation: invitation,
			_send: send,
			_message: message
		});
		return error ? rpcError(this, error, 'SetReminder', INVITATION_ERRORS) : {};
	}

	async getPaperMail(submission: SubmissionID): Promise<ReadResult<PaperMail | null>> {
		const [wordings, replyTo] = await Promise.all([
			this.client.rpc('paper_email_wording', { _submission: submission }),
			this.client.rpc('paper_reply_to', { _submission: submission })
		]);
		const error = wordings.error ?? replyTo.error;
		if (error) return { data: null, ...this.error('LoadEmailTemplates', error) };
		return {
			data: { wordings: wordings.data ?? [], replyTo: replyTo.data?.split(', ') ?? [] }
		};
	}

	async getVenueMail(venue: VenueID): Promise<ReadResult<PaperMail | null>> {
		const [wordings, replyTo] = await Promise.all([
			this.client.rpc('venue_email_wording', { _venue: venue }),
			this.client.rpc('venue_reply_to', { _venue: venue })
		]);
		if (wordings.error) return { data: null, ...this.error('LoadEmailTemplates', wordings.error) };
		return {
			data: { wordings: wordings.data, replyTo: replyTo.data?.split(', ') ?? [] }
		};
	}

	async getBulkEmails(
		venue: VenueID,
		submissions: SubmissionID[],
		action: 'closePayEditors' | 'closePayNobody' | 'refund'
	): Promise<ReadResult<BulkEmail[] | null>> {
		const { data, error } = await this.client.rpc('bulk_emails', {
			_venue: venue,
			_submissions: submissions,
			_action: action
		});
		if (error) return { data: null, ...this.error('LoadEmailTemplates', error) };
		return {
			data: data.flatMap(({ event, count, args }) =>
				isVenueEmail(event) && Array.isArray(args)
					? [{ event, count, args: args.map((arg) => String(arg ?? '')) }]
					: []
			)
		};
	}

	async emailReaches(event: EmailType, about: string, scholars?: ScholarID[]): Promise<boolean> {
		const { data, error } = await this.client.rpc('email_reaches', {
			_event: event,
			_about: about,
			_scholars: scholars
		});
		// Only a hint, so when it can't be read the email is shown as usual.
		return error !== null || data !== false;
	}

	async remindPayer(transaction: TransactionID, messages: EmailMessages = {}): Promise<Result> {
		const { data, error } = await this.client.rpc('remind_payer', {
			_transaction: transaction,
			_messages: messages
		});
		if (error) return this.error('EmailScholar', error);
		return {
			data: undefined,
			notified: await this.emailed(
				'SubmissionChargeNudge',
				['', '', '', ''],
				data,
				messageFor(messages, 'SubmissionChargeNudge')
			)
		};
	}

	async requestExtension(assignment: AssignmentID, due: string, reason: string): Promise<Result> {
		const { error } = await this.client.rpc('request_extension', {
			_assignment: assignment,
			_due_at: due,
			_reason: reason
		});
		return error ? rpcError(this, error, 'RequestExtension', INVITATION_ERRORS) : {};
	}

	async setDueDate(
		assignment: AssignmentID,
		due: string,
		messages?: EmailMessages
	): Promise<Result> {
		const { error } = await this.client.rpc('set_due_date', {
			_assignment: assignment,
			_due_at: due,
			_messages: messages
		});
		return error ? rpcError(this, error, 'SetDueDate', INVITATION_ERRORS) : {};
	}

	async declineExtension(
		request: ExtensionRequest['id'],
		messages?: EmailMessages
	): Promise<Result> {
		const { error } = await this.client.rpc('decline_extension', {
			_request: request,
			_messages: messages
		});
		return error ? rpcError(this, error, 'SetDueDate', INVITATION_ERRORS) : {};
	}

	async getPaperExtensions(
		submission: SubmissionID
	): Promise<ReadResult<ExtensionRequest[] | null>> {
		return this.rows(
			'LoadExtensions',
			this.client.rpc('paper_extensions', { _submission: submission })
		);
	}

	async getReviewReminders(submission: SubmissionID): Promise<ReadResult<ReviewReminder[] | null>> {
		return this.rows(
			'LoadReminders',
			this.client.rpc('paper_reminders', { _submission: submission })
		);
	}

	async setReviewReminder(
		assignment: AssignmentID,
		kind: ReviewReminderKind,
		send: boolean,
		message: Wording | null
	): Promise<Result> {
		const { error } = await this.client.rpc('set_review_reminder', {
			_assignment: assignment,
			_kind: kind,
			_send: send,
			_message: message
		});
		return error ? rpcError(this, error, 'SetReminder', INVITATION_ERRORS) : {};
	}

	async getConversations(
		submission: SubmissionID
	): Promise<ReadResult<PaperConversation[] | null>> {
		return this.rows(
			'LoadMessages',
			this.client.rpc('my_conversations', { _submission: submission })
		);
	}

	async getMessages(conversation: string): Promise<ReadResult<PaperMessage[] | null>> {
		return this.allRows('LoadMessages', (from, to) =>
			this.client.rpc('conversation_messages', { _conversation: conversation }).range(from, to)
		);
	}

	async postMessage(conversation: string, body: string): Promise<Result<string>> {
		const { data, error } = await this.client.rpc('post_message', {
			_conversation: conversation,
			_body: body
		});
		return error ? rpcError(this, error, 'PostMessage', MESSAGE_ERRORS) : { data };
	}

	async editMessage(id: string, body: string): Promise<Result> {
		const { error } = await this.client.rpc('edit_message', { _message: id, _body: body });
		return error ? rpcError(this, error, 'EditMessage', MESSAGE_ERRORS) : {};
	}

	async withdrawMessage(id: string): Promise<Result> {
		const { error } = await this.client.rpc('withdraw_message', { _message: id });
		return error ? rpcError(this, error, 'WithdrawMessage', MESSAGE_ERRORS) : {};
	}

	async hideMessage(id: string, hide: boolean): Promise<Result> {
		const { error } = await this.client.rpc('hide_message', { _message: id, _hide: hide });
		return error ? rpcError(this, error, 'HideMessage', MESSAGE_ERRORS) : {};
	}

	async getReviewRevisions(conversation: string): Promise<ReadResult<ReviewRevision[] | null>> {
		return this.rows(
			'LoadMessages',
			this.client.rpc('conversation_revisions', { _conversation: conversation })
		);
	}

	async getDiscussionState(submission: SubmissionID): Promise<ReadResult<DiscussionState | null>> {
		const { data, error } = await this.client.rpc('discussion_state', { _submission: submission });
		return error ? { ...rpcError(this, error, 'LoadMessages', {}), data: null } : { data };
	}

	async openDiscussion(submission: SubmissionID): Promise<Result> {
		const { error } = await this.client.rpc('open_discussion', { _submission: submission });
		return error ? rpcError(this, error, 'OpenDiscussion', MESSAGE_ERRORS) : {};
	}

	async markRead(message: string): Promise<Result> {
		const { error } = await this.client.rpc('mark_read', { _message: message });
		return error ? rpcError(this, error, 'LoadMessages', MESSAGE_ERRORS) : {};
	}

	async startReview(assignment: AssignmentID): Promise<Result<string>> {
		const { data, error } = await this.client.rpc('start_review', { _assignment: assignment });
		return error ? rpcError(this, error, 'StartReview', REVIEW_ERRORS) : { data };
	}

	async saveReview(
		id: string,
		revision: number,
		answers: Record<string, string>
	): Promise<Result<Pick<MyReview, 'revision' | 'updated_at'> | 'stale'>> {
		const { data, error } = await this.client
			.rpc('save_review', { _review: id, _revision: revision, _answers: answers })
			.single();
		if (error?.code === 'RR050') return { data: 'stale' };
		return error ? rpcError(this, error, 'SaveReview', REVIEW_ERRORS) : { data };
	}

	async submitReview(id: string, revision: number): Promise<Result<number>> {
		const { data, error } = await this.client.rpc('submit_review', {
			_review: id,
			_revision: revision
		});
		return error ? rpcError(this, error, 'SubmitReview', REVIEW_ERRORS) : { data };
	}

	async getMyReviews(submission: SubmissionID): Promise<ReadResult<MyReview[] | null>> {
		const { data, ...rest } = await this.rows(
			'LoadReviews',
			this.client.rpc('my_reviews', { _submission: submission })
		);
		return { ...rest, data: data?.map(parseMyReview) ?? null };
	}

	async getPaperReviews(submission: SubmissionID): Promise<ReadResult<SubmittedReview[] | null>> {
		const { data, ...rest } = await this.rows(
			'LoadReviews',
			this.client.rpc('paper_reviews', { _submission: submission })
		);
		return { ...rest, data: data?.map(parseSubmittedReview) ?? null };
	}

	async acceptReview(id: string, version: number, messages: EmailMessages = {}): Promise<Result> {
		const { data, error } = await this.client.rpc('accept_review', {
			_review: id,
			_version: version,
			_payment_purpose_template: this.locale.view.transactions.purposeTemplate.compensation,
			_mint_purpose_template: this.locale.view.transactions.purposeTemplate.mint
		});
		if (error) return rpcError(this, error, 'AnswerReview', REVIEW_ERRORS);
		return stringField(data, 'status') === 'recorded' ? {} : this.afterCompensation(data, messages);
	}

	async returnReview(
		id: string,
		version: number,
		message: string,
		due: string,
		messages?: EmailMessages
	): Promise<Result> {
		const { error } = await this.client.rpc('return_review', {
			_review: id,
			_version: version,
			_message: message,
			_due_at: due,
			_messages: messages
		});
		return error ? rpcError(this, error, 'AnswerReview', REVIEW_ERRORS) : {};
	}

	async withholdReview(
		id: string,
		version: number,
		reason: string,
		pay: boolean | null,
		messages?: EmailMessages
	): Promise<Result> {
		const { data, error } = await this.client.rpc('withhold_review', {
			_review: id,
			_version: version,
			_reason: reason,
			// The database refuses to guess: left out, it asks.
			_pay: pay ?? undefined,
			_payment_purpose_template: this.locale.view.transactions.purposeTemplate.compensation,
			_mint_purpose_template: this.locale.view.transactions.purposeTemplate.mint,
			_messages: messages
		});
		if (error) return rpcError(this, error, 'AnswerReview', REVIEW_ERRORS);
		// The database told them itself, in one email with whether they were paid.
		return stringField(data, 'status') === 'insufficient' ? this.outOfTokens(data) : {};
	}

	async getReviewHistory(id: string): Promise<ReadResult<ReviewVersion[] | null>> {
		const { data, ...rest } = await this.rows(
			'LoadReviews',
			this.client.rpc('review_history', { _review: id })
		);
		return { ...rest, data: data?.map(parseReviewVersion) ?? null };
	}

	async getPapersNeedingAttention(
		venue: VenueID | null
	): Promise<ReadResult<AttentionRow[] | null>> {
		return this.rows(
			'LoadAttention',
			this.client.rpc('papers_needing_attention', { _venue: venue ?? undefined })
		);
	}

	async removeFromPaper(assignment: AssignmentID, messages?: EmailMessages): Promise<Result> {
		const { error } = await this.client.rpc('remove_from_paper', {
			_assignment: assignment,
			_messages: messages
		});
		return error ? rpcError(this, error, 'RemoveFromPaper', INVITATION_ERRORS) : {};
	}

	async tickCheckItem(
		submission: SubmissionID,
		item: CheckItemID,
		ticked: boolean
	): Promise<Result> {
		const { error } = await this.client.rpc('tick_check_item', {
			_submission: submission,
			_item: item,
			_ticked: ticked
		});
		return error ? rpcError(this, error, 'CheckPaper', PAPER_CHECK_ERRORS) : {};
	}

	async passCheck(submission: SubmissionID): Promise<Result> {
		const { error } = await this.client.rpc('pass_check', { _submission: submission });
		return error ? rpcError(this, error, 'CheckPaper', PAPER_CHECK_ERRORS) : {};
	}

	async returnSubmission(
		submission: SubmissionID,
		letter: string,
		messages?: EmailMessages
	): Promise<Result> {
		const { error } = await this.client.rpc('return_submission', {
			_submission: submission,
			_letter: letter,
			_messages: messages
		});
		return error ? rpcError(this, error, 'ReturnPaper', PAPER_CHECK_ERRORS) : {};
	}

	async getRejectionShares(submission: SubmissionID): Promise<ReadResult<RejectionShare[] | null>> {
		return this.rows(
			'LoadPaperCheck',
			this.client.rpc('rejection_quote', { _submission: submission })
		);
	}

	async rejectSubmission(
		submission: SubmissionID,
		letter: string,
		refund: DeskRejectRefund,
		messages?: EmailMessages
	): Promise<Result<RejectionOutcome>> {
		const { data, error } = await this.client.rpc('reject_submission', {
			_submission: submission,
			_letter: letter,
			_refund: refund,
			_payment_purpose_template: this.locale.view.transactions.purposeTemplate.compensation,
			_mint_purpose_template: this.locale.view.transactions.purposeTemplate.mint,
			_messages: messages
		});
		if (error) return rpcError(this, error, 'RejectPaper', PAPER_CHECK_ERRORS);

		const said: unknown =
			typeof data === 'object' && data !== null && 'tokens' in data ? data.tokens : undefined;
		const tokens =
			said === 'returned' || said === 'waiting' || said === 'kept' ? said : ('none' as const);
		// Otherwise its editor's pay waits for the refunds, or there was nobody to pay.
		if (isMarkSubmissionDoneResult(data)) {
			if (data.status === 'insufficient') {
				await this.notifyMintNeeded(
					data.currency_id,
					data.venue_id,
					data.venue_title,
					data.total_amount,
					data.shortfall
				);
				return { data: { tokens, unpaid: true } };
			}
			// The database has already told the authors, so only its editor hears here.
			if (data.status === 'completed')
				return {
					data: { tokens, unpaid: false },
					notified: await this.notifyFinished(data.venue_id, data.submission_id, null, data.payouts)
				};
		}
		return { data: { tokens, unpaid: true } };
	}

	async saveCorrections(
		submission: SubmissionID,
		revision: number,
		corrections: Corrections
	): Promise<Result<number>> {
		const { data, error } = await this.client.rpc('save_corrections', {
			_submission: submission,
			_revision: revision,
			_title: corrections.title,
			_abstract: corrections.abstract,
			_expertise: corrections.expertise,
			_note: corrections.note,
			_answers: corrections.answers
		});
		return error ? rpcError(this, error, 'SaveCorrections', PAPER_CHECK_ERRORS) : { data };
	}

	async sendBack(submission: SubmissionID, revision: number): Promise<Result> {
		const { error } = await this.client.rpc('send_back', {
			_submission: submission,
			_revision: revision
		});
		return error ? rpcError(this, error, 'SendBack', PAPER_CHECK_ERRORS) : {};
	}

	async getAuthorChanges(submission: SubmissionID): Promise<ReadResult<AuthorChange[] | null>> {
		const { data, error } = await this.client.rpc('author_changes_for', {
			_submission: submission
		});
		if (error) return { data: null, ...this.error('LoadAuthorChanges', error) };
		return {
			data: data.map((row) => ({
				...row,
				previous: parseListed(row.previous),
				people: parseListed(row.people)
			}))
		};
	}

	async proposeAuthorChange(
		submission: SubmissionID,
		people: ListedAuthor[],
		reason: string
	): Promise<Result> {
		const { error } = await this.client.rpc('propose_author_change', {
			_submission: submission,
			_people: people.map((person) => ({ ...person })),
			_reason: reason
		});
		return error ? rpcError(this, error, 'ProposeAuthorChange', AUTHOR_CHANGE_ERRORS) : {};
	}

	async cancelAuthorChange(change: AuthorChangeID): Promise<Result> {
		const { error } = await this.client.rpc('cancel_author_change', { _request: change });
		return error ? rpcError(this, error, 'CancelAuthorChange', AUTHOR_CHANGE_ERRORS) : {};
	}

	async decideAuthorChange(
		change: AuthorChangeID,
		approve: boolean,
		response: string,
		messages?: EmailMessages
	): Promise<Result> {
		const { error } = await this.client.rpc('decide_author_change', {
			_request: change,
			_approve: approve,
			_response: response,
			_messages: messages
		});
		return error ? rpcError(this, error, 'DecideAuthorChange', AUTHOR_CHANGE_ERRORS) : {};
	}

	async settleDisowned(
		person: SubmissionPersonID,
		remove: boolean,
		messages?: EmailMessages
	): Promise<Result> {
		const { error } = await this.client.rpc('settle_disowned', {
			_person: person,
			_remove: remove,
			_messages: messages
		});
		return error ? rpcError(this, error, 'DecideAuthorChange', AUTHOR_CHANGE_ERRORS) : {};
	}

	async withdrawSubmission(submission: SubmissionID): Promise<Result<WithdrawnTokens>> {
		const { data, error } = await this.client.rpc('withdraw_submission', {
			_submission: submission
		});
		if (error)
			return rpcError(this, error, 'WithdrawSubmission', { RR058: 'WithdrawSubmissionLate' });
		return {
			data: data === 'returned' || data === 'waiting' || data === 'kept' ? data : 'none'
		};
	}

	async getSubmissionAnswers(
		submission: SubmissionID
	): Promise<ReadResult<SubmissionAnswerRow[] | null>> {
		return this.rows(
			'LoadSubmissionQuestion',
			this.client.from('submission_answers').select('*').eq('submission', submission).order('rank')
		);
	}

	async getPendingTransactionsByCurrencies(
		currencyIDs: CurrencyID[]
	): Promise<ReadResult<TransactionRow[] | null>> {
		return this.rows(
			'LoadTransaction',
			this.client
				.from('transactions')
				.select('*')
				.eq('status', 'proposed')
				.in('currency', currencyIDs)
		);
	}

	async getOutgoingPendingTransactions(
		scholar: ScholarID
	): Promise<ReadResult<TransactionRow[] | null>> {
		return this.rows(
			'LoadTransaction',
			this.client
				.from('transactions')
				.select('*')
				.eq('status', 'proposed')
				.eq('from_scholar', scholar)
		);
	}

	async getTransactionVenues(
		transactions: Pick<TransactionRow, 'from_venue' | 'to_venue'>[]
	): Promise<ReadResult<VenueRow[] | null>> {
		return this.rows(
			'LoadVenue',
			this.client
				.from('venues')
				.select('*')
				.in(
					'id',
					Array.from(
						new Set(
							transactions
								.map((tr) => [tr.from_venue, tr.to_venue])
								.flat()
								.filter((venueID) => venueID !== null)
						)
					)
				)
		);
	}

	async getTransactionCurrencies(
		transactions: Pick<TransactionRow, 'currency'>[]
	): Promise<ReadResult<CurrencyRow[] | null>> {
		return this.rows(
			'LoadCurrency',
			this.client
				.from('currencies')
				.select('*')
				.in('id', Array.from(new Set(transactions.map((t) => t.currency))))
		);
	}

	// ─────────────────────────────────────────────────────────────────────────
	// Emails & conflicts
	// ─────────────────────────────────────────────────────────────────────────

	/**
	 * The path segment a venue's mail should link to: its web address once it has one, its
	 * id until then.
	 *
	 * Resolved here, at queue time, rather than at send time like `{origin}` — the one
	 * exception to that rule. Venue mail is queued and sent by the `emails` table's AFTER
	 * INSERT trigger within seconds of each other, so a rename cannot realistically overtake
	 * a message in flight; and if one ever did, the link still resolves, because the venue
	 * layout accepts an id and the address it was renamed from is simply gone either way.
	 *
	 * A round trip per venue-linked email, which is why callers that already hold the venue
	 * row use `venuePath` directly instead.
	 */
	private async venuePathOf(id: VenueID): Promise<string> {
		const { data } = await this.client.from('venues').select('id, slug').eq('id', id).maybeSingle();
		return data === null ? id : venuePath(data);
	}

	/** Use the resend edge function to use the Resend API to send a message to the current user. */
	/** Email scholars by id. Recipient resolution — including skipping scholars with no
	 * verified contact email, which is what enforces "never notify an unverified
	 * address" (#27) — happens inside the RPC, not here. */
	/** The name and verified email of whoever is assigning, for the assignment notices that
	 * name them as the person to ask. Blank when unknown, and the notice then asks the venue. */
	private async assignerArgs(assigner: ScholarID | null): Promise<[string, string]> {
		const scholar = assigner === null ? null : await this.getScholar(assigner);
		return [scholar?.getName() ?? '', scholar?.getEmail() ?? ''];
	}

	async emailScholars(
		scholars: ScholarID[],
		template: EmailType,
		args: string[],
		/** The venue the message is about, if any. Its replies then go to that venue's admins
		 * rather than the stewards, and its footer names the venue (resolve_venue_reply_to). */
		venue: VenueID | null = null
	): Promise<Result> {
		return this.queueEmail(template, args, { scholars, venue });
	}

	/**
	 * Queue a steward notification to the shared steward inbox.
	 *
	 * Separate from `queueEmail` because the recipient is not a scholar: it is the
	 * stewards@ alias, which the RPC supplies itself. The RPC also whitelists the events it
	 * will accept, so this cannot become a general channel into the stewards' mailbox.
	 */
	private async queueStewardEmail(template: EmailType, args: string[]): Promise<Result> {
		const { error } = await this.client.rpc('queue_steward_email', {
			_event: template,
			_args: args
		});
		if (error) return this.error('EmailScholar', error);

		const { subject } = renderEmail(template, args);
		return {
			data: undefined,
			notified: [
				{
					// No `group`: the steward inbox is one address, so this always produces exactly
					// one notification and there is never a batch of them to collapse.
					message: this.locale.notification.emailedStewards.replace('{subject}', subject)
				}
			]
		};
	}

	/**
	 * Queue a template email through the `queue_email` RPC.
	 *
	 * Direct INSERT into `emails` is revoked: the table's AFTER INSERT trigger sends
	 * branded mail, so accepting a recipient and body from the client made the pipeline an
	 * open relay. The RPC resolves recipients server-side — scholars by id (skipping any
	 * without a verified contact email) or a proposal's editor addresses — and the body is
	 * rendered at send time from the template registry, so no prose crosses the API.
	 *
	 * We still render locally, but only to label the "emailed X about Y" notification; that
	 * copy is display-only and is never what gets delivered.
	 */
	private async queueEmail(
		template: EmailType,
		args: string[],
		target: {
			scholars?: ScholarID[];
			proposal?: ProposalID;
			venue?: VenueID | null;
			/** The submission a staff notice is about; recused recipients are dropped. */
			submission?: SubmissionID | null;
		}
	): Promise<Result> {
		const { data, error } = await this.client.rpc('queue_email', {
			_event: template,
			_args: args,
			_scholars: target.scholars ?? undefined,
			_proposal: target.proposal ?? undefined,
			_venue: target.venue ?? undefined,
			_submission: target.submission ?? undefined
		});
		if (error) return this.error('EmailScholar', error);
		return { data: undefined, notified: await this.emailed(template, args, data) };
	}

	/** Email people about their part in a submission: in the words written for this once, if
	 * there are any, and otherwise as the venue does. */
	private emailAbout(
		submission: SubmissionID,
		scholars: ScholarID[],
		template: EmailType,
		args: string[],
		venue: VenueID,
		messages: EmailMessages
	): Promise<Result> {
		return this.emailAs('paper', submission, scholars, template, args, venue, messages);
	}

	/** The same, about a submission or, as a `notice`, about a role, a transaction or the venue
	 * itself. The database checks a changed message against whichever it is. */
	private async emailAs(
		kind: 'paper' | 'notice',
		about: string,
		scholars: ScholarID[],
		template: EmailType,
		args: string[],
		venue: VenueID | null,
		messages: EmailMessages
	): Promise<Result> {
		const message = messageFor(messages, template);
		if (message === undefined) return this.emailScholars(scholars, template, args, venue);
		const email = {
			_event: template,
			_args: args,
			_scholars: scholars,
			_messages: only(messages, template)
		};
		const { data, error } =
			kind === 'paper'
				? await this.client.rpc('send_venue_email', { ...email, _submission: about })
				: await this.client.rpc('send_venue_notice', { ...email, _about: about });
		if (error) {
			// What the email is about already happened, so say that it wasn't sent rather than fail.
			const { error: problem } = this.error('EmailScholar', error);
			return { data: undefined, notified: [{ message: problem?.message ?? '' }] };
		}
		return { data: undefined, notified: await this.emailed(template, args, data, message) };
	}

	/** A change that was made, with who was told. That an email failed doesn't undo it. */
	private told({ notified }: Result): Result {
		return { data: undefined, notified };
	}

	/** What to say about each email just queued, from the recipients the database returns. */
	private async emailed(
		template: EmailType,
		args: string[],
		data: unknown,
		message?: Wording
	): Promise<Notification[]> {
		// Loaded only for a changed email, because it brings the Markdown parser with it.
		const { subject } =
			message === undefined
				? renderEmail(template, args)
				: (await import('../../email/wording')).renderWording(template, args, message);
		const recipients = Array.isArray(data) ? data.filter(isRecipient) : [];
		const notificationTemplate = this.locale.notification.emailed;
		// The plural, for when this batch collapses. `{count}` is deliberately left in it: how
		// many entries the group ends up with is not knowable here, because inviteToRole reaches
		// this method once per invitee and each call sees a single recipient.
		const manyTemplate = this.locale.notification.emailedMany;
		return recipients.map((recipient) => ({
			message: notificationTemplate
				.replace('{recipient}', recipient.name?.trim() ? recipient.name : recipient.email)
				.replace('{subject}', subject),
			// Everyone reached by one send is one piece of news, so the banners collapse once
			// there are more than a few. Keyed by TEMPLATE rather than by call, which is what
			// makes inviteToRole's loop of single-recipient sends collapse too: fifty pasted
			// invitees are fifty separate calls here, each returning one notification, and they
			// are recognizable as one batch only by sharing this key.
			group: template,
			collapsed: manyTemplate
				.replace('{recipient}', recipient.name?.trim() ? recipient.name : recipient.email)
				.replace('{subject}', subject)
		}));
	}

	/**
	 * Write a call for volunteers to the volunteers of one role that takes offers.
	 *
	 * The note never becomes a body. It is passed as one argument to `queue_call_for_volunteers`,
	 * which builds the rest of the template's arguments server-side and leaves subject and
	 * message null, so the registry renders the mail at send time exactly as it does for
	 * every other notice — escaping the note and defanging any URL scheme in it.
	 *
	 * The RPC authorizes against the venue rather than trusting the interface, and returns
	 * the recipients it actually wrote to, which is not the same as the role's volunteers:
	 * anyone unverified, silenced, paused, or the sender themselves is skipped. Reporting
	 * the role's count instead would have the banner claim more than was sent.
	 */
	async callForVolunteers(
		role: RoleID,
		note: string,
		messages: EmailMessages = {}
	): Promise<Result> {
		const { data, error } = await this.client.rpc('queue_call_for_volunteers', {
			_role: role,
			_note: note,
			_messages: messages
		});
		if (error)
			// The one failure a person can fix themselves, so it gets its own message rather
			// than the generic one. The hint is set by the RPC, the way
			// request_email_verification marks its cooldown.
			return this.error(
				error.hint === 'unverified' ? 'CallForVolunteersUnverified' : 'CallForVolunteers',
				error
			);

		// Only the subject is rendered here, to label the notifications. Its details come back from
		// the database for exactly this.
		const result = (data ?? {}) as { recipients?: unknown; venue?: string };
		return {
			data: undefined,
			notified: await this.emailed(
				'CallForVolunteers',
				[result.venue ?? '', '', '', '', '', ''],
				result.recipients,
				messageFor(messages, 'CallForVolunteers')
			)
		};
	}

	async getCallForVolunteersStatus(role: RoleID): Promise<Result<CallForVolunteersStatus>> {
		const { data, error } = await this.client.rpc('call_for_volunteers_status', { _role: role });
		if (error) return this.error('CallForVolunteersStatus', error);
		return { data: data as unknown as CallForVolunteersStatus };
	}

	async declareConflict(
		scholarid: ScholarID,
		submissionid: SubmissionID,
		reason: string
	): Promise<Result> {
		// Is there a submission that this scholar can view with this manuscript ID?
		const { error } = await this.client
			.from('conflicts')
			.insert({ scholarid, submissionid, reason });
		if (error) return this.error('DeclareConflict', error);

		// Tell the venue's editors: a declared conflict removes somebody from the pool for this
		// paper, and the person it matters to is whoever is trying to find reviewers for it.
		// Default off — conflicts are declared far more often than papers are claimed.
		const { data: submission } = await this.client
			.from('submissions')
			.select('title, venue, venues!venue(id, title, slug, admins)')
			.eq('id', submissionid)
			.single();
		const venue = submission?.venues;
		if (venue)
			await this.emailEditorsOf(
				submission.venue,
				venue.admins ?? [],
				'ConflictDeclared',
				[submission.title, venuePath(venue), submissionid],
				scholarid,
				submissionid
			);

		return { data: undefined };
	}
}
