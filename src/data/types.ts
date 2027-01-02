import type { Database } from './database';

type Tables = Database['public']['Tables'];
export type ScholarRow = Tables['scholars']['Row'];
export type ScholarID = ScholarRow['id'];
/** The mirrored slice of a scholar's public ORCID record. See supabase/schemas/orcid_profiles.sql. */
export type ORCIDProfileRow = Tables['orcid_profiles']['Row'];
/** What a client can actually read of one.
 *
 * `fetch_detail` holds our own diagnostics -- HTTP statuses, parse errors, whether an API
 * token was refused -- and is not granted to anon or authenticated, so no browser query can
 * return it. The type says so, rather than letting application code reference a column that
 * would come back undefined at best and refuse the whole query at worst. */
export type PublicORCIDProfile = Omit<ORCIDProfileRow, 'fetch_detail'>;
export type ProposalRow = Tables['proposals']['Row'];
export type ProposalID = ProposalRow['id'];
export type SupporterRow = Tables['supporters']['Row'];
export type SupporterID = SupporterRow['id'];
export type CurrencyRow = Tables['currencies']['Row'];
export type CurrencyID = CurrencyRow['id'];
/** An exchange rate between two currencies, or a merger of one into the other, from
 * proposal to its end (supabase/schemas/exchanges.sql). */
export type ExchangeRow = Tables['exchanges']['Row'];
export type ExchangeID = ExchangeRow['id'];
export type ExchangeStatus = Database['public']['Enums']['exchange_status'];
/** An open exchange proposal waiting on a minter, with the names its task row shows and
 * the currency, one they mint, whose exchange page decides it. */
export type ExchangeTask = {
	exchange: ExchangeRow;
	fromName: string;
	toName: string;
	currency: CurrencyID;
};
export type VenueRow = Tables['venues']['Row'];
export type VenueID = VenueRow['id'];
export type RoleRow = Tables['roles']['Row'];
export type RoleID = RoleRow['id'];
/** Who may see a role's volunteers when the viewer neither holds the record nor
 * staffs the role. Inert for invite-only and priority-0 roles. */
export type VolunteerVisibility = Database['public']['Enums']['volunteer_visibility'];
export type VolunteerRow = Tables['volunteers']['Row'];
export type VolunteerID = VolunteerRow['id'];
export type Response = Database['public']['Enums']['invited'];
export type TransactionRow = Tables['transactions']['Row'];
export type TransactionID = TransactionRow['id'];
export type TokenID = Tables['tokens']['Row']['id'];
export type TokenRow = Tables['tokens']['Row'];
export type TransactionStatus = Database['public']['Enums']['transaction_status'];
/** Without what no client may read: `submitter` names an author, and `new_files_allowed` says that
 * someone is reviewing the paper. */
export type SubmissionRow = Omit<Tables['submissions']['Row'], 'submitter' | 'new_files_allowed'>;
export type SubmissionID = SubmissionRow['id'];
export type SubmissionStatus = Database['public']['Enums']['submission_status'];
export type AssignmentRow = Tables['assignments']['Row'];
export type AssignmentID = AssignmentRow['id'];
export type SubmissionType = Tables['submission_types']['Row'];
export type SubmissionTypeID = SubmissionType['id'];
export type CompensationRow = Tables['compensation']['Row'];
export type UnmatchedAssignmentRow = Tables['unmatched_assignments']['Row'];
export type UnmatchedAssignmentID = UnmatchedAssignmentRow['id'];
export type PreferenceLevelRow = Tables['preference_levels']['Row'];
export type PreferenceLevelID = PreferenceLevelRow['id'];
export type DeclineReasonRow = Tables['decline_reasons']['Row'];
export type DeclineReasonID = DeclineReasonRow['id'];
export type SubmissionQuestionRow = Tables['submission_questions']['Row'];
export type SubmissionQuestionID = SubmissionQuestionRow['id'];
/** Something a venue asks the reviewers in one of its roles. */
export type ReviewQuestionRow = Tables['review_questions']['Row'];
export type ReviewQuestionID = ReviewQuestionRow['id'];
export type ReviewQuestionKind = Database['public']['Enums']['review_question_kind'];
export type ReviewAudience = Database['public']['Enums']['review_audience'];
/** Something a venue's editors check in a paper before anyone reviews it. */
export type VenueEmailTemplateRow = Tables['venue_email_templates']['Row'];
export type CheckItemRow = Tables['venue_check_items']['Row'];
export type CheckItemID = CheckItemRow['id'];
/** Where a paper's check stands. Everything but the revision is null for its authors. */
export type PaperCheck = {
	/** What its authors' next save is made from */
	revision: number;
	ticked: CheckItemID[] | null;
	checked_at: string | null;
	checker: ScholarID | null;
};
/** A letter from a paper's editors to its authors, who aren't told which editor wrote it. */
export type PaperLetter = Omit<
	Database['public']['Functions']['paper_letters']['Returns'][number],
	'writer' | 'name'
> & {
	writer: ScholarID | null;
	/** What the venue calls the decision, unless it wasn't one or came before venues named them */
	name: string | null;
};
export type ReviewInvitationStatus = Database['public']['Enums']['review_invitation_status'];
/** Someone asked to review a paper, as whoever assigns that role sees it. */
type PaperInvitationRow = Database['public']['Functions']['paper_invitations']['Returns'][number];
/** To an account, or to a name and address, one of `scholar` and `email` being null. One accepted
 * from an emailed link has a `scholar` and the `name` it was sent to. */
export type PaperInvitation = Omit<
	PaperInvitationRow,
	'scholar' | 'email' | 'reminded_at' | 'delivery' | 'remind_at'
> & {
	scholar: ScholarID | null;
	/** Empty when an account was invited */
	name: string;
	email: string | null;
	reminded_at: string | null;
	/** When a reminder goes, or would if it weren't off. Null once there is none left to send. */
	remind_at: string | null;
	/** Whether the latest email to the address arrived */
	delivery: string | null;
};
export type ReviewInvitationID = PaperInvitation['id'];

/** Someone's latest request for more time on a paper, unless it was agreed to */
export type ExtensionRequest =
	Database['public']['Functions']['paper_extensions']['Returns'][number];
type ReviewReminderRow = Database['public']['Functions']['paper_reminders']['Returns'][number];
/** A reminder to someone with a review to submit, before it is due or once it is late */
export type ReviewReminder = Omit<ReviewReminderRow, 'remind_at' | 'sent_at'> & {
	/** Null once it was sent, or it is too late to be */
	remind_at: string | null;
	sent_at: string | null;
};
export type ReviewReminderKind = ReviewReminder['kind'];
type ConversationRow = Database['public']['Functions']['my_conversations']['Returns'][number];
/** A conversation about a paper that the viewer is in */
export type PaperConversation = Omit<
	ConversationRow,
	'reviewer' | 'role_name' | 'label_set' | 'label_item' | 'latest'
> & {
	/** Whom a private one is with. Null in any other, and once their account is erased */
	reviewer: string | null;
	role_name: string | null;
	label_set: ReviewerLabelSet | null;
	label_item: number | null;
	latest: string | null;
};
type MessageRow = Database['public']['Functions']['conversation_messages']['Returns'][number];
export type PaperMessage = Omit<
	MessageRow,
	'writer' | 'role_name' | 'label_set' | 'label_item' | 'edited_at'
> & {
	/** Null when the viewer isn't told, or their account is erased */
	writer: string | null;
	/** Null for a venue's admin */
	role_name: string | null;
	label_set: ReviewerLabelSet | null;
	label_item: number | null;
	edited_at: string | null;
};
type RevisionRow = Database['public']['Functions']['conversation_revisions']['Returns'][number];
/** A review changed since its paper's discussion opened */
export type ReviewRevision = Omit<RevisionRow, 'writer' | 'label_set' | 'label_item'> & {
	/** Null when the viewer isn't told, or their account is erased */
	writer: string | null;
	label_set: ReviewerLabelSet | null;
	label_item: number | null;
};
/** Something a paper reviewed here is waiting on. `role` is null for what isn't about a role. */
export type AttentionRow = Omit<
	Database['public']['Functions']['papers_needing_attention']['Returns'][number],
	'role' | 'role_name'
> & { role: string | null; role_name: string | null };
/** An invitation waiting for the viewer's answer. */
export type PendingInvitation =
	Database['public']['Functions']['my_review_invitations']['Returns'][number];
export type FileKindRow = Tables['venue_file_kinds']['Row'];
export type FileKindID = FileKindRow['id'];
/** A file in one of the caller's drafts. */
export type DraftFile = Database['public']['Functions']['draft_files']['Returns'][number];
export type SubmissionFileID = DraftFile['id'];
/** A version of one of a submitted paper's files. */
export type PaperFile = Database['public']['Functions']['paper_files']['Returns'][number];
export type PaperFilesStatus = Database['public']['Enums']['paper_files_status'];
/** The latest request for an accessible version of one of a paper's PDFs. Never who asked. */
export type AccessibilityRequest =
	Database['public']['Functions']['accessibility_request']['Returns'][number];
/** One time somebody opened a file. */
export type FileDownload = Database['public']['Functions']['file_download_log']['Returns'][number];
/** What a venue makes of the reports on authors' PDFs. */
/** What the authors of a paper rejected without review get back. */
export type DeskRejectRefund = Database['public']['Enums']['desk_reject_refund'];
export type ReviewerLabelSet = Database['public']['Enums']['reviewer_label_set'];
/** When a venue's reviewers can talk to each other about a paper */
/** What a venue can decide about a paper reviewed here. */
export type VenueDecisionRow = Tables['venue_decisions']['Row'];
export type VenueDecisionID = VenueDecisionRow['id'];
export type DecisionOutcome = Database['public']['Enums']['decision_outcome'];
export type DecisionPart = Database['public']['Enums']['decision_part'];
export type DecisionSharing = Database['public']['Enums']['decision_sharing'];
export type DiscussionOpening = Database['public']['Enums']['discussion_opening'];
/** What a paper's discussion is waiting for */
export type DiscussionState = Database['public']['Enums']['discussion_readiness'];
export type PDFReportSetting = Database['public']['Enums']['pdf_report_setting'];
export type FileFormat = Database['public']['Enums']['file_format'];
export type SubmissionQuestionKind = Database['public']['Enums']['submission_question_kind'];
export type SubmissionDraftRow = Tables['submission_drafts']['Row'];
export type SubmissionDraftID = SubmissionDraftRow['id'];
export type SubmissionAnswerRow = Tables['submission_answers']['Row'];
export type ConflictRow = Tables['conflicts']['Row'];
export type ThanksRow = Tables['thanks']['Row'];
/** A thank-you note as a client reads it. Its author is withheld (#254): the author of a
 * note is the author of the submission, and its recipients may be anonymous reviewers.
 * `mine` says whether the signed-in scholar wrote it, which is all the page needs. */
export type VisibleThanks = Omit<ThanksRow, 'author'> & { mine: boolean };
export type ThanksID = ThanksRow['id'];
export type ThanksStatus = Database['public']['Enums']['thanks_status'];
export type NotificationSettingRow = Tables['notification_settings']['Row'];
