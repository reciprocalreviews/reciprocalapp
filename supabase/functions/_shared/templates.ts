export type Email = {
	subject: string;
	/**
	 * A paragraph that begins `{fixed}` is one a venue can't reword or leave out (VenueEmails).
	 *
	 * Besides `$n` and `{origin}`, prose may say `{venue}`, the venue the message is about, and
	 * `{system}`, the address of its reviewing system. A paragraph using `{system}` is left out
	 * when the venue has given none. Both come from the venue's row at send time (EmailContext).
	 */
	paragraphs: string[];
	/** Used instead of `paragraphs` for a venue that pays nothing for reviewing. */
	unpaidParagraphs?: string[];
	/**
	 * 1-based positions of arguments that are trusted, server-generated URLs and may
	 * therefore render as clickable links. Every other argument has its URL scheme
	 * defanged at substitution time (see `escapeArg`).
	 *
	 * Nearly all templates own their URLs in the prose itself and interpolate only path
	 * segments (`{origin}/venue/$2`), so they need no entry here. The
	 * exception is a template whose whole link is an argument — and such an argument must
	 * be built by the database or the server, never accepted from a caller.
	 */
	urlArgs?: number[];
	/**
	 * The 1-based position of an argument holding a `VolunteerDigestPayload` as JSON, rendered
	 * as a grouped list by `formatVolunteerDigest` rather than substituted as text.
	 *
	 * A variable-length list cannot be one escaped argument (its links would be defanged) and
	 * cannot be pre-rendered by the producer (then the producer, not this registry, would own
	 * the markup and the escaping). So the list travels as data and is formatted here, at send
	 * time, where every scholar-supplied string is escaped and every link is built from the
	 * trusted origin.
	 */
	digestArg?: number;
	/**
	 * 1-based positions of arguments holding a `CompensationListPayload` as JSON, rendered by
	 * `formatCompensationList`. They travel as data for the same reasons as `digestArg`. A
	 * sender may leave one blank, so list the same positions in `omitWhenBlank`.
	 */
	compensationListArgs?: number[];
	/**
	 * 1-based positions of arguments a sender may leave blank. A paragraph mentioning one of
	 * them is left out when it is, so an optional field the sender skipped does not arrive
	 * as an empty quotation. Keep each such argument in a paragraph of its own.
	 */
	omitWhenBlank?: number[];
	/**
	 * A courtesy notice a scholar may silence from their profile settings.
	 *
	 * Absent means the email is consequential — a charge, a decline, a verification, an
	 * assignment, a payout — and is always delivered; someone who has been billed does not
	 * get to opt out of being told. So this registry, not a list somewhere else, is the
	 * single source of truth for what can be turned off, and marking a template `optional`
	 * is the whole of adding a new preference. The key is what
	 * `public.notification_settings.event` holds, and the producer of an optional email is
	 * responsible for checking that table before queuing it.
	 */
	optional?: true;
	/**
	 * Silenceable under ANOTHER template's key, rather than under its own.
	 *
	 * Routing the reminder cron through this registry created duplicate news: the notice that
	 * a submission needs an editor, its plural form, and the reminder that chases it are one
	 * thing a reader cares about, and three checkboxes for it would be worse than the single
	 * checkbox this whole change set out to fix. So a template may defer to the preference of
	 * the template that owns the news. The target must itself be `optional`; a unit test
	 * asserts it, because a chain of deferrals would have no key at the end of it.
	 *
	 * Typed `string` rather than `EmailType`: `EmailType` is `keyof typeof Emails`, and
	 * `Emails` is checked against this very type, so naming it here is a circular reference
	 * TypeScript rejects outright (TS2502/TS2456). `AssertSilencedBy` below restores the
	 * constraint once `EmailType` exists, so a typo is still a compile error rather than a
	 * template that silently cannot be silenced.
	 */
	silencedBy?: string;
	/**
	 * Whether this preference is on for a scholar who has expressed no opinion. Absent means
	 * true.
	 *
	 * Only meaningful on a template that owns its key (`optional`). It exists because
	 * "absence of a row is the default, and the default is on" stops being a kindness once
	 * there are two dozen notices: a scholar who never opens their profile would be opted in
	 * to every one of them at once. A notice that is genuinely useful but too frequent to
	 * impose -- an offer arriving, a volunteer pausing -- ships `false` and waits to be asked
	 * for. Declared here rather than backfilled as rows, so adding a preference is still
	 * nothing but a mark on a template.
	 */
	defaultOn?: false;
	/**
	 * Which group of controls this preference appears under on the scholar profile. Required
	 * on a template that owns its key; a unit test asserts it, since a control with no
	 * section would not be rendered at all.
	 */
	section?: NotificationSection;
};

/**
 * The groups the profile's notification controls are rendered in, in display order. Scholars
 * hold several unrelated relationships to the platform at once -- they are paid, they review,
 * they run venues -- and two dozen controls in one undifferentiated column would be
 * unscannable. The keys are locale paths, not prose.
 */
export const NotificationSectionKeys = ['tokens', 'reviewing', 'venues', 'community'] as const;

export type NotificationSection = (typeof NotificationSectionKeys)[number];

/**
 * The body of a compensation request, with a paragraph saying why it reached this recipient.
 * The three tiers request_compensation can choose share everything else, so it lives here
 * once rather than drifting across three templates.
 */
function compensationRequestParagraphs(why: string): string[] {
	return [
		'$4 requested compensation for their work as $5 on "$6".',
		'Their note: "$3"',
		"If this is a valid request, approve the assignment, evaluate their work, and if it meets your venue's standards, mark the work complete so they are compensated.",
		`{fixed}${why}`,
		// More than one person may have been sent this, and it may be read days later.
		'If someone else has already compensated them, the submission page will say so.',
		'<rr-button href="{origin}/venue/$1/submission/$2">Open the submission</rr-button>'
	];
}

/** For someone invited to review by address, who may never have heard of us. */
const ABOUT_US_AND_ANSWERING =
	"$2 reviews papers on Reciprocal Reviews, where scholars review for each other. You can decline without an account. To accept, you'll sign in with your ORCID iD.";

/** A button to the venue's own reviewing system, left out when it has given no address. */
const REVIEWING_SYSTEM_BUTTON =
	'<rr-button href="{system}">Go to {venue}\'s reviewing system</rr-button>';

/**
 * The body of every notice that someone was assigned. Assignees used to be sent to a
 * submission's page, find no manuscript on it, and not know where to look, so each of these
 * says that the manuscript and the work are in the venue's own reviewing system, links there
 * first, and calls our page what it is: the record the assignee is compensated from.
 */
function assignmentParagraphs({
	intro,
	link,
	many = false,
	editor = false,
	assigner,
	after
}: {
	/** What happened, given whether the venue pays for the work. */
	intro: (pays: boolean) => string[];
	/** The path of the page in RR that records it. */
	link: string;
	/** Whether this covers several submissions, linking to a list of them. */
	many?: boolean;
	/** Sent to the venue's editor, who is not told whom to ask. */
	editor?: boolean;
	/** The positions of the assigner's name and verified email. A reply reaches that address
	 * (public.queue_email), so the notice names them and links it; with no address, a reply
	 * reaches the venue, and the notice says so. */
	assigner?: [number, number];
	after?: string;
}): { paragraphs: string[]; unpaidParagraphs: string[] } {
	const build = (pays: boolean) => {
		const role = pays ? 'only handles compensation' : 'only keeps a record of who did the work';
		const record = pays ? 'compensation record' : 'record';
		const them = many ? 'them' : 'it';
		const ask =
			editor || assigner === undefined
				? []
				: [
						`{fixed}{present:${assigner[1]}}If you can't find ${them} there, reply to <a href="mailto:$${assigner[1]}">$${assigner[0]}</a>, who assigned you.`,
						`{fixed}{blank:${assigner[1]}}If you can't find ${them} there, reply to this email to ask the venue.`
					];
		return [
			...intro(pays),
			`{fixed}<strong>The ${many ? "manuscripts aren't" : "manuscript isn't"} in Reciprocal Reviews, which ${role}.</strong> ` +
				`${many ? "They're" : "It's"} in {venue}'s reviewing system, and that's where you do your work.`,
			...ask,
			REVIEWING_SYSTEM_BUTTON,
			...(pays ? ['{fixed}Once your work there is done, you can be compensated here.'] : []),
			`<rr-button href="{origin}${link}">See ${many ? `your ${record}s` : `the submission's ${record}`}</rr-button>`,
			...(after === undefined ? [] : [after])
		];
	};
	return { paragraphs: build(true), unpaidParagraphs: build(false) };
}

export const Emails = {
	VenueApproved: {
		subject: 'Your venue has been approved',
		paragraphs: [
			'The venue "$1" has been approved and is now live on Reciprocal Reviews!',
			'If you are an editor, you can configure it with your reviewing platform:',
			'<rr-button href="{origin}/venue/$2">Open the venue</rr-button>',
			"If you're a supporter, the editors will likely communicate the timeline for launch separately."
		],
		// News about a proposal you made or backed. An editor has work to do here, but a
		// supporter has none at all, and the two share a template, so the courtesy reading
		// governs. `ProposalDeclined` defers to this key: outcome is one subscription.
		optional: true,
		section: 'community'
	},
	ProposalCreatedStewards: {
		subject: 'New venue proposal',
		paragraphs: [
			'A proposal was created for "$1".',
			'Review it and discuss it with the other stewards:',
			'<rr-button href="{origin}/venues/proposal/$2">Review the proposal</rr-button>',
			'Consider reachnig out to the proposals to discuss the proposal further.'
		]
	},
	ReconciliationFailed: {
		subject: 'Token ledger reconciliation failed',
		paragraphs: [
			'The nightly integrity check on the token ledger found problems at $1.',
			'$2',
			'This means the record of how tokens moved no longer agrees with the tokens themselves, so balances may be wrong. The cause is almost certainly a bug or a direct change to the database rather than anything a scholar did — no scholar can move tokens except through a recorded transaction.',
			'The full result is stored in the reconciliations table; the most recent row names which checks failed. supabase/dr/ has the tools for investigating, including tokens_as_of() for comparing current balances against any past moment.'
		]
	},
	// $1 the date (UTC), $2 how many volunteers due a digest were not reached. To the steward
	// inbox, from public.report_volunteer_digest_backlog, run by cron after Monday's last digest run.
	VolunteerDigestBacklog: {
		subject: 'The volunteering digest did not reach everyone on $1',
		paragraphs: [
			'The Monday volunteering digest ran out of time before it reached $2 volunteer(s) who were due one. They will be first in line next Monday, so nobody misses it twice, but they heard nothing this week.',
			"The digest sends about six emails a second, to stay under Resend's rate limit, in runs every five minutes from 12:00 to 15:55 UTC. If this happens again, the number of volunteers has outgrown that window: widen the volunteer-digest-weekly schedule, or move the digest to Resend's batch endpoint. ARCHITECTURE.md, under Application emails, describes both."
		]
	},
	ProposalCreatedEditors: {
		subject: 'Proposal created for your academic venue',
		paragraphs: [
			'A proposal was created for your academic venue "$1" to help make its peer review more sustainable:',
			'<rr-button href="{origin}/venues/proposal/$2">See the proposal</rr-button>',
			"Learn more about Reciprocal Reviews to see if it's a good fit for your academic community.",
			'<rr-button href="{origin}">Learn about Reciprocal Reviews</rr-button>'
		]
	},
	// The counterpart VenueApproved never had. A proposal emails its listed editors and its
	// supporters when it is created, and emailed nobody when it ended: the people who were
	// told a venue was being proposed for their community were left to infer from silence
	// that it had not happened. Shares VenueApproved's preference -- outcome is one
	// subscription, and being told only the good half of it is not an opt-out worth offering.
	//
	// No reason is given because the interface has no field for one; the message invites a
	// reply instead, which reaches the stewards who made the decision.
	ProposalDeclined: {
		subject: 'A venue proposal was not taken forward',
		paragraphs: [
			'The proposal to bring "$1" onto Reciprocal Reviews was reviewed and has not been taken forward, and the proposal has been closed.',
			'If you think that was a mistake, or the venue is ready now, you can reply to this message to reach the stewards, or propose it again:',
			'<rr-button href="{origin}/venues/proposal">Propose a venue</rr-button>'
		],
		silencedBy: 'VenueApproved'
	},
	// $1 assigner name, $2 assigner email, $3 role, $4 venue path, $5 submission id, $6 the
	// submission's manuscript ID and title (see submissionLabel), which is what the assignee
	// looks for in the venue's reviewing system. Last and omittable because it was added later.
	AssignmentApproved: {
		subject: 'You are now assigned as $3 on a submission',
		...assignmentParagraphs({
			intro: (pays) => [
				pays
					? '<a href="mailto:$2">$1</a> assigned you as $3, allowing you to receive compensation for this submission:'
					: '<a href="mailto:$2">$1</a> assigned you as $3 for this submission:',
				'<strong>$6</strong>'
			],
			link: '/venue/$4/submission/$5',
			assigner: [1, 2]
		}),
		omitWhenBlank: [6]
	},
	AssignmentRemoved: {
		subject: 'You were removed from a submission',
		paragraphs: [
			'<a href="mailto:$2">$1</a> removed you as $3 for this submission:',
			'<rr-button href="{origin}/venue/$4/submission/$5">Open the submission</rr-button>',
			"{fixed}This changes only the record in Reciprocal Reviews. Check {venue}'s reviewing system to see whether you are still expected to do this work there.",
			REVIEWING_SYSTEM_BUTTON
		]
	},
	// $1 editor name, $2 editor email, $3 role, $4 submission title, $5 venue title, $6 venue
	// path.
	//
	// Closing a submission out lets its editor record that a seat's work was not done, which
	// removes it unpaid. Unlike AssignmentRemoved, this ends someone's chance of being paid for
	// the work, so it says so, and names the editor to write to if the record is wrong. It
	// links to the venue rather than the submission, which a removed reviewer may no longer
	// be able to open.
	AssignmentClosedUnpaid: {
		subject: 'Your $3 assignment was closed without payment',
		paragraphs: [
			'{fixed}<a href="mailto:$2">$1</a> closed out "$4" at $5 and recorded your $3 work on it as not done, so your assignment was removed without payment.',
			'If you did finish this work, reply to <a href="mailto:$2">$1</a> to sort it out.',
			'<rr-button href="{origin}/venue/$6">Open the venue</rr-button>'
		]
	},
	// $1 decliner name, $2 decliner email, $3 role, $4 submission title, $5 the reason they
	// gave, $6 venue path, $7 submission id.
	//
	// An offer sets no expectation of a reply, so leaving one unanswered is fine and sends
	// nothing. Declining one is different: it is an explicit answer to a person, so it never
	// goes out without the approver's reason, and it names the approver with a mailto, as
	// AssignmentApproved does, so the decision is accountable and the volunteer can ask about it.
	// Consequential rather than optional: it is the answer to something the volunteer asked for.
	//
	// $5 is the approver's own words or one of the venue's decline reasons. It is escaped and
	// defanged like every argument, and quoted so it reads as the approver's words rather
	// than the email's.
	OfferDeclined: {
		subject: 'Your offer to review "$4" was declined',
		paragraphs: [
			'<a href="mailto:$2">$1</a> declined your offer to serve as $3 on "$4", and explained:',
			'{fixed}"$5"',
			'<rr-button href="{origin}/venue/$6/submission/$7">Open the submission</rr-button>'
		]
	},
	// OfferDeclined's counterpart for a compensation claim: a request to be paid for work on
	// a submission nobody seated the scholar on. Same arguments, so declineOffer only picks
	// the template; the link is to the venue because a claimant may not be able to see
	// the submission at all.
	ClaimDeclined: {
		subject: 'Your compensation request for "$4" was declined',
		paragraphs: [
			'<a href="mailto:$2">$1</a> declined your request for compensation as $3 on "$4", and explained:',
			'{fixed}"$5"',
			'<rr-button href="{origin}/venue/$6">Open the venue</rr-button>'
		]
	},
	RoleInvite: {
		subject: 'You were invited to a reviewing role',
		paragraphs: [
			'You have been invited to the $1 role for <a href="{origin}/venue/$2">$3</a>. You can accept or decline on your profile:',
			'<rr-button href="{origin}/scholar/$4">Accept or decline</rr-button>'
		]
	},
	// A scholar volunteered for one of a venue's open roles. Sent to the holders of the
	// venue's priority-0 role as ONE message — the first in To, the rest in Cc — carrying
	// the volunteer's verified address as its Reply-To, so a holder can hit Reply and
	// welcome them while Reply All keeps the whole group on the thread. Queued by
	// public._notify_new_volunteer, which resolves the recipients and the reply address;
	// nothing here comes from the volunteer except their name.
	//
	// $6 is the priority-0 role's OWN name. A venue calls it "Editor", "Area Chair",
	// "Associate Editor", or something else entirely, so the word is read from the row
	// rather than written into the prose. Phrased to read the same whether one person holds
	// it or several.
	//
	// The body deliberately does not say "reply to welcome them": a volunteer with no
	// verified address leaves no Reply-To to promise, and the branded footer already varies
	// on exactly that condition (emailShell.ts), so it carries the sentence instead.
	NewVolunteer: {
		subject: 'A new volunteer at $3',
		paragraphs: [
			'$1 volunteered for the $2 role at $3.',
			'Their profile — reviewing status, availability, and what else they have taken on:',
			'<rr-button href="{origin}/scholar/$4">See their profile</rr-button>',
			'<rr-button href="{origin}/venue/$5/volunteers">See all volunteers</rr-button>',
			'{fixed}You and everyone else in the $6 role at $3 are copied on this message.'
		],
		optional: true,
		section: 'venues'
	},
	// $1 the scholar's name, $2 venue title, $3 venue path, $4 the scholar's id, $5 each
	// matching imported name with its role and submission count, joined by "; ".
	//
	// Sent by _notify_unmatched_name_joined to whoever could approve an unmatched assignment
	// when a scholar sets a name with the same words. It says only that the name matches:
	// matching stays a person's decision, because a name is not an identity.
	UnmatchedNameJoined: {
		subject: '$1 joined Reciprocal Reviews and may be someone imported at $2',
		paragraphs: [
			'$1 just set their name on Reciprocal Reviews, and it matches people an import at $2 named but could not find: $5.',
			'If they are the same person, match them. Anyone who approves that role can add them to it once they agree, and match them in the same step.',
			'<rr-button href="{origin}/scholar/$4">See their profile</rr-button>',
			'<rr-button href="{origin}/venue/$3/submissions/unmatched">Match unmatched names</rr-button>'
		],
		optional: true,
		section: 'venues'
	},
	// $1 is the venue's path, $2 the submission's id, $3 the requester's note (optional),
	// $4 the requester's name, $5 the role, $6 the submission's manuscript ID and title (see
	// submissionLabel), $7 the name of the role that approves it. The note comes third because it always has; the rest were added after
	// it. Sent to whoever is seated in that approving role on the submission, as a new offer is.
	// When nobody is, request_compensation falls back to the submission's editors and then
	// the venue's admins, and those tiers get the siblings below, which say so: an editor
	// should be able to tell a request that is theirs from one that only fell to them.
	CompensationRequested: {
		subject: '$4 requested compensation for "$6"',
		paragraphs: compensationRequestParagraphs(
			"You're receiving this as the submission's $7, the role that approves $5 work."
		),
		omitWhenBlank: [3],
		// Optional all the same: the weekly CompensationPending reminder and the fallback
		// tiers' templates defer to it.
		optional: true,
		section: 'venues'
	},
	// Same arguments as CompensationRequested.
	CompensationRequestedToEditors: {
		subject: '$4 requested compensation for "$6"',
		paragraphs: compensationRequestParagraphs(
			"You're receiving this as one of the submission's editors, because no one assigned to it holds the role that approves $5 work. To hand requests like this to someone else, assign them to that role on the submission."
		),
		omitWhenBlank: [3],
		silencedBy: 'CompensationRequested'
	},
	// Same arguments as CompensationRequested.
	CompensationRequestedToAdmins: {
		subject: '$4 requested compensation for "$6"',
		paragraphs: compensationRequestParagraphs(
			"You're receiving this as one of the venue's admins, because no one assigned to the submission holds the role that approves $5 work, and it has no editor."
		),
		omitWhenBlank: [3],
		silencedBy: 'CompensationRequested'
	},
	SubmissionCharged: {
		subject: 'A submission charge awaits your approval',
		paragraphs: [
			'You were listed as a paying author on the submission "$1" to $2, with a charge of $3 tokens.',
			'{fixed}The charge is only proposed — nothing moves until you approve it, and the editor may wait for every author to pay before proceeding with review. Review and approve it here:',
			'<rr-button href="{origin}/scholar/$4">Review the charge</rr-button>'
		]
	},
	// $1 title, $2 venue title, $3 venue path, $4 submission id, $5 who submitted it, $6 their share
	// in tokens and $7 their own id, both blank when they pay nothing. For a paper reviewed here:
	// the one notice a co-author with an account gets, whether or not they pay.
	AuthorListed: {
		subject: 'You were listed as an author of "$1"',
		paragraphs: [
			'$5 submitted "$1" to $2 and listed you as one of its authors.',
			'Your share of the cost is $6 tokens. Nothing moves until you approve it, and review may wait until every author has paid.',
			'<rr-button href="{origin}/scholar/$7">Review the charge</rr-button>',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>',
			"{fixed}If you didn't write this paper, you can say so on that page."
		],
		omitWhenBlank: [6, 7]
	},
	// $1 the whole link, $2 title, $3 venue title, $4 who submitted it.
	//
	// Goes to an address an author typed, so it names the paper and never its abstract. The 30
	// days are public.author_invitations.expires_at.
	AuthorInvited: {
		subject: 'You were listed as an author of "$2"',
		paragraphs: [
			'$4 submitted "$2" to $3 on Reciprocal Reviews, where scholars review for each other, and listed you as one of its authors.',
			"{fixed}Confirm it with your ORCID iD to follow the paper's progress. If you didn't write it, the same page lets you say so without an account.",
			'<rr-button href="$1">Respond</rr-button>',
			"{fixed}This link lasts 30 days. It is for you, so please don't forward it."
		],
		// Trusted because public._invite_author builds it, like VerifyEmail's; public.queue_email
		// refuses both.
		urlArgs: [1]
	},
	// $1 title, $2 venue path, $3 submission id, $4 the name on the account, $5 its ORCID iD.
	AuthorLinked: {
		subject: '$4 joined "$1"',
		paragraphs: [
			'A co-author you listed on "$1" linked their account: $4 (ORCID $5). They can now see the paper.',
			"If that isn't who you listed, tell the venue's editor.",
			'<rr-button href="{origin}/venue/$2/submission/$3">Open the submission</rr-button>'
		]
	},
	// To whoever handles the paper. $1 title, $2 venue title, $3 venue path, $4 submission id.
	// Consequential, like the next: each questions whether the paper can be reviewed as it is.
	AuthorDisowned: {
		subject: 'Someone listed on "$1" says they didn\'t write it',
		paragraphs: [
			'One of the people listed as an author of "$1" at $2 says they did not write it. The submission\'s page shows who.',
			"They stay on the author list for now. Ask the paper's other authors what happened before it goes further.",
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		]
	},
	AuthorIsAssigned: {
		subject: 'An author of "$1" is assigned to it',
		paragraphs: [
			'A co-author of "$1" at $2 has just linked their account, and that account is already assigned to the submission.',
			"They can no longer manage its reviewing, but their assignment is still there. The submission's page shows who it is, so you can remove them and find someone else.",
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		]
	},
	// Changes to a paper's authors after it was submitted. $1 title, $2 venue title, $3 venue path,
	// $4 submission id, and in AuthorChangeProposed $5 who proposed it. None carries the reason or
	// the editor's answer: an email can be forwarded, so it says that there is one and links to it.
	// The letter itself is never in the email, only that there is one.
	PaperReturned: {
		subject: '"$1" was returned for corrections',
		paragraphs: [
			'The editors of $2 returned "$1" to its authors. Their letter says what to correct.',
			"Any of its authors can make the corrections and send it back. It isn't charged again.",
			'<rr-button href="{origin}/venue/$3/submission/$4">Read the letter</rr-button>'
		]
	},
	// Asking someone to review a paper reviewed here. $1 title, $2 venue title, $3 role, $4 the
	// invitation's id, $5 when the review would be due and $6 when an answer is wanted by. The
	// abstract is only on the page, where only they can read it.
	ReviewInvited: {
		subject: 'Can you review "$1"?',
		paragraphs: [
			'$2 invites you to take part in the review of "$1" as $3.',
			"Your part would be due by $5. Please answer by $6, even if it's no, so the editors can ask someone else.",
			'<rr-button href="{origin}/invitation/$4">Read the abstract and answer</rr-button>',
			'{fixed}This invitation is confidential.'
		]
	},
	// The same to someone without an account, whose link is $4. They may never have heard of us.
	ReviewInvitedByEmail: {
		subject: 'Can you review "$1"?',
		paragraphs: [
			'$2 invites you to take part in the review of "$1" as $3.',
			"Your part would be due by $5. Please answer by $6, even if it's no, so the editors can ask someone else.",
			'<rr-button href="$4">Read the abstract and answer</rr-button>',
			ABOUT_US_AND_ANSWERING,
			"This invitation is confidential, and its link is for you, so please don't forward it."
		],
		// Trusted because public._write_to_invitee builds it, like AuthorInvited's; public.queue_email
		// refuses all of them.
		urlArgs: [4]
	},
	// Once, before an answer is wanted. The same arguments as the invitations.
	ReviewReminder: {
		subject: 'Reminder: can you review "$1"?',
		paragraphs: [
			'$2 invited you to take part in the review of "$1" as $3, and hasn\'t heard from you.',
			"Please answer by $6, even if it's no, so the editors can ask someone else.",
			'<rr-button href="{origin}/invitation/$4">Read the abstract and answer</rr-button>',
			'{fixed}This invitation is confidential.'
		]
	},
	ReviewReminderByEmail: {
		subject: 'Reminder: can you review "$1"?',
		paragraphs: [
			'$2 invited you to take part in the review of "$1" as $3, and hasn\'t heard from you.',
			"Please answer by $6, even if it's no, so the editors can ask someone else.",
			'<rr-button href="$4">Read the abstract and answer</rr-button>',
			ABOUT_US_AND_ANSWERING,
			"This invitation is confidential, and its link is for you, so please don't forward it."
		],
		urlArgs: [4]
	},
	// To whoever asked, or handles the paper. $1 title, $2 venue title, $3 venue path, $4
	// submission id. Neither says who: the page does, to those who may know.
	ReviewInvitationAccepted: {
		subject: 'Someone accepted your invitation to review "$1"',
		paragraphs: [
			'One of the people invited to review "$1" at $2 accepted.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		]
	},
	ReviewInvitationDeclined: {
		subject: 'Someone can\'t review "$1"',
		paragraphs: [
			'One of the people invited to review "$1" at $2 can\'t. The submission\'s page shows who, and why if they said.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Invite someone else</rr-button>'
		]
	},
	// Someone whose offer was approved then said they have a conflict. Same arguments.
	ReviewerConflicted: {
		subject: 'A reviewer of "$1" has a conflict',
		paragraphs: [
			'Someone who offered to review "$1" at $2, and was assigned to it, has a conflict with it. They are no longer assigned.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Invite someone else</rr-button>'
		]
	},
	// $1 title, $2 venue title, $3 role. No link in either: there is nothing left for them to open.
	ReviewInvitationCancelled: {
		subject: 'You no longer need to review "$1"',
		paragraphs: [
			'$2 cancelled its invitation to you to take part in the review of "$1" as $3. You don\'t need to do anything.'
		]
	},
	RemovedFromPaper: {
		subject: 'You were removed from "$1"',
		paragraphs: [
			'The editors of $2 removed you as $3 on "$1", so you can no longer open its files. You don\'t need to do any more work on it.',
			'If you think this is a mistake, reply to this email.'
		]
	},
	// $1 title, $2 venue title, $3 venue path, $4 submission id.
	ExtensionRequested: {
		subject: 'A reviewer of "$1" asked for more time',
		paragraphs: [
			'Someone reviewing "$1" at $2 asked for more time. The submission\'s page shows who, the date they asked for, and why if they said.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Answer the request</rr-button>'
		]
	},
	// To a reviewer, about the review they submitted. $1 title, $2 venue title, $3 venue path,
	// $4 submission id, $5 review id, $6 due date. What to improve is on the page, not here,
	// because it may quote the review.
	ReviewReturned: {
		subject: 'Please improve your review of "$1"',
		paragraphs: [
			'The editors of $2 read your review of "$1" and are asking you to improve it. Their message says how.',
			"It's now due by $6.",
			'<rr-button href="{origin}/venue/$3/submission/$4/review/$5">Read the message</rr-button>'
		]
	},
	// The same first five, with the review's id blank if they have a conflict and so can't open it.
	// Then one of: $6 the tokens they were paid for it, or the venue's title if it isn't paying ($7)
	// or had paid already ($8). None at a venue that pays nobody.
	ReviewWithheld: {
		subject: 'Your review of "$1" won\'t be shared with its authors',
		paragraphs: [
			'The editors of $2 decided to withhold your review of "$1", so its authors won\'t see it.',
			'You were paid $6 tokens for it.',
			"$7 isn't paying for it.",
			'You keep the tokens $8 already paid you for it.',
			'<rr-button href="{origin}/venue/$3/submission/$4/review/$5">Read their reason</rr-button>'
		],
		omitWhenBlank: [5, 6, 7, 8]
	},
	// Messages about a paper reviewed here (private.tell_conversations): once for a conversation, until
	// it has been read. None says who wrote, or what. $1 title, $2 venue title, $3 venue path,
	// $4 submission id, $5 the conversation's id.
	MessageToReviewer: {
		subject: 'The editors wrote to you about "$1"',
		paragraphs: [
			'The editors of $2 wrote to you about "$1". Other reviewers and the authors can\'t see it.',
			'<rr-button href="{origin}/venue/$3/submission/$4/messages/$5">Read and reply</rr-button>',
			"{fixed}Please reply there rather than to this email. We won't email you about this conversation again until you've read it."
		]
	},
	MessageFromReviewer: {
		subject: 'New message with a reviewer of "$1"',
		paragraphs: [
			'There\'s a new message between the editors of "$1" at $2 and someone reviewing it.',
			'<rr-button href="{origin}/venue/$3/submission/$4/messages/$5">Read and reply</rr-button>',
			"{fixed}Please reply there rather than to this email. We won't email you about this conversation again until you've read it."
		]
	},
	// To a paper's authors, when its editors or a co-author write to all of them. Args as above.
	MessageToAuthors: {
		subject: 'New message about "$1"',
		paragraphs: [
			'There\'s a new message between the authors of "$1" and the editors of $2. Its reviewers can\'t see it.',
			'<rr-button href="{origin}/venue/$3/submission/$4/messages/$5">Read and reply</rr-button>',
			"{fixed}Please reply there rather than to this email. We won't email you about this conversation again until you've read it."
		]
	},
	// To whoever answers them, or could while the paper has no editor.
	MessageFromAuthors: {
		subject: 'New message with the authors of "$1"',
		paragraphs: [
			'There\'s a new message between the authors of "$1" and its editors at $2. Its reviewers can\'t see it.',
			'<rr-button href="{origin}/venue/$3/submission/$4/messages/$5">Read and reply</rr-button>',
			"{fixed}Please reply there rather than to this email. We won't email you about this conversation again until you've read it."
		]
	},
	MessageAmongEditors: {
		subject: 'New message among the editors of "$1"',
		paragraphs: [
			'Another editor wrote about "$1" at $2. Only its editors can read it.',
			'<rr-button href="{origin}/venue/$3/submission/$4/messages/$5">Read and reply</rr-button>',
			"{fixed}Please reply there rather than to this email. We won't email you about this conversation again until you've read it."
		],
		optional: true,
		section: 'reviewing'
	},
	// To a paper's reviewers who have submitted, and its editors.
	MessageAmongReviewers: {
		subject: 'New message in the discussion of "$1"',
		paragraphs: [
			'Someone wrote in the discussion of "$1" at $2. Only its editors, and reviewers who have submitted a review, can read it.',
			'<rr-button href="{origin}/venue/$3/submission/$4/messages/$5">Read and reply</rr-button>',
			"{fixed}Please reply there rather than to this email. We won't email you about this conversation again until you've read it."
		],
		optional: true,
		section: 'reviewing'
	},
	// To the same reviewers, when they can first read it.
	DiscussionOpened: {
		subject: 'You can now discuss "$1" with its other reviewers',
		paragraphs: [
			'The discussion of "$1" at $2 is open. Only its editors, and reviewers who have submitted a review, can read it.',
			'<rr-button href="{origin}/venue/$3/submission/$4/messages/$5">Open the discussion</rr-button>',
			'{fixed}Please write there rather than replying to this email.'
		],
		silencedBy: 'MessageAmongReviewers'
	},
	// To whoever answers for the reviewer's role, once for all the reviews that became late together.
	// $1 title, $2 venue title, $3 venue path, $4 submission id. The page says who is late.
	ReviewOverdueToEditors: {
		subject: 'A review of "$1" is late',
		paragraphs: [
			'At least one review of "$1" at $2 is more than a day past its due date. The submission\'s page shows whose.',
			'You can keep waiting, change the due date, or invite someone else.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		]
	},
	// To whoever answers for the reviewer's role, with the same arguments. Neither says who wrote the
	// review, or anything it says.
	ReviewSubmitted: {
		subject: 'A review of "$1" was submitted',
		paragraphs: [
			'Someone finished reviewing "$1" at $2. You can read their review on the submission\'s page.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Read the review</rr-button>'
		]
	},
	ReviewRevised: {
		subject: 'A review of "$1" was revised',
		paragraphs: [
			'Someone changed the review of "$1" they submitted to $2. The submission\'s page shows the latest version.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Read the review</rr-button>'
		]
	},
	// $1 title, $2 venue title, $3 role, $4 due date, $5 venue path, $6 submission id.
	DueDateChanged: {
		subject: 'New due date for "$1"',
		paragraphs: [
			'Your work on "$1" at $2 as $3 is now due by $4.',
			"If that doesn't work for you, you can ask for another date on the submission's page.",
			'<rr-button href="{origin}/venue/$5/submission/$6">Open the submission</rr-button>'
		]
	},
	// Same arguments, with the due date that stays.
	ExtensionDeclined: {
		subject: 'The due date for "$1" stays the same',
		paragraphs: [
			'The editors of $2 can\'t give you more time for "$1". Your work on it as $3 is still due by $4.',
			"If you can't finish by then, reply to this email to let them know.",
			'<rr-button href="{origin}/venue/$5/submission/$6">Open the submission</rr-button>'
		]
	},
	// Same arguments, for someone who has yet to submit a review: once before it is due, and once after.
	ReviewDueSoon: {
		subject: 'Your review of "$1" is due soon',
		paragraphs: [
			'Your review of "$1" for $2 as $3 is due by $4.',
			"If you need more time, you can ask for another date on the submission's page.",
			'<rr-button href="{origin}/venue/$5/submission/$6">Open the submission</rr-button>'
		]
	},
	ReviewOverdue: {
		subject: 'Your review of "$1" is overdue',
		paragraphs: [
			'Your review of "$1" for $2 as $3 was due by $4.',
			"You can still submit it. If you need more time, you can ask for another date on the submission's page.",
			'<rr-button href="{origin}/venue/$5/submission/$6">Open the submission</rr-button>'
		]
	},
	// $1 title, $2 role, $3 venue path, $4 submission id.
	ReviewOfferAccepted: {
		subject: 'Your offer to review "$1" was accepted',
		paragraphs: [
			'You are now assigned to "$1" as $2.',
			'{fixed}Before you can open its files, confirm on its page that you have no conflict with it and will keep it confidential.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		]
	},
	// To each author of a paper rejected without review. $1 title, $2 venue title, $3 venue path,
	// $4 submission id, then what became of the reader's tokens: $5 returned, $6 to be returned and
	// $7 kept, each blank if none. The letter stays on the page, where only those who may read it can.
	PaperRejected: {
		subject: 'A decision on "$1"',
		paragraphs: [
			'The editors of $2 decided not to send "$1" for review. Their letter says why.',
			'We returned $5 of the tokens you paid for it.',
			'$6 of the tokens you paid for it will be returned once an admin of the venue approves the refund.',
			'The venue kept $7 of the tokens you paid for it.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Read the letter</rr-button>'
		],
		omitWhenBlank: [5, 6, 7]
	},
	// To a paper's editor, when another editor or an admin rejected it.
	PaperRejectedByOther: {
		subject: '"$1" was rejected without review',
		paragraphs: [
			'Another editor or admin of $2 rejected "$1", which you were editing, without review.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		]
	},
	// A decision about a paper reviewed here (#298), released by release_decision. To its authors: that
	// there is one, and not what it is, which a list of emails would show. $1 title, $2 venue title,
	// $3 venue path, $4 submission id.
	DecisionReleased: {
		subject: 'A decision on "$1"',
		paragraphs: [
			'The editors of $2 made a decision on "$1". Their letter explains it, and any reviews are with it.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Read the decision</rr-button>'
		]
	},
	// To everyone who submitted a review. $5 is what was decided.
	DecisionToReviewer: {
		subject: 'A decision was made on "$1"',
		paragraphs: [
			'The editors of $2 made a decision on "$1", which you reviewed.',
			'They decided: $5.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>',
			'{fixed}Please keep this confidential.'
		],
		optional: true,
		section: 'reviewing'
	},
	// To anyone assigned who hadn't submitted one. $3 is the venue's title, if it pays reviewers.
	ReviewNotNeeded: {
		subject: 'Your review of "$1" is no longer needed',
		paragraphs: [
			'The editors of $2 made a decision on "$1" before you submitted a review, so you\'re no longer assigned to it.',
			"$3 pays only for submitted reviews, so you won't be paid for this one."
		],
		omitWhenBlank: [3]
	},
	// To a paper's editors, when someone assigned to it recommends a decision.
	DecisionRecommended: {
		subject: 'A decision was recommended for "$1"',
		paragraphs: [
			'Someone assigned to "$1" at $2 recommended a decision. Its authors and reviewers can\'t see it.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Read it and decide</rr-button>'
		]
	},
	// To a paper's editors, when someone else released a decision.
	DecisionToClose: {
		subject: 'A decision on "$1" was released',
		paragraphs: [
			'Someone else released a decision on "$1" at $2, and its authors have been told.',
			"You can close it out when you're ready, which pays anyone who hasn't been paid.",
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		]
	},
	// To every author, when a decision is replaced by another.
	DecisionCorrected: {
		subject: 'A correction to the decision on "$1"',
		paragraphs: [
			'The editors of $2 corrected their decision on "$1". The new letter says why, and you can still read the first one.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Read the correction</rr-button>'
		]
	},
	// To everyone who submitted a review, when a correction changes what was decided, $5.
	DecisionChanged: {
		subject: 'The decision on "$1" changed',
		paragraphs: [
			'The editors of $2 corrected their decision on "$1", which you reviewed.',
			'It is now: $5.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>',
			'{fixed}Please keep this confidential.'
		],
		optional: true,
		section: 'reviewing',
		silencedBy: 'DecisionToReviewer'
	},
	// To a paper's editors, when someone else corrected a decision.
	DecisionCorrectedByOther: {
		subject: 'The decision on "$1" was corrected',
		paragraphs: [
			'Someone else corrected the decision on "$1" at $2, and its authors have been told.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Read the correction</rr-button>'
		]
	},
	PaperSentBack: {
		subject: '"$1" was corrected and needs checking',
		paragraphs: [
			'The authors of "$1" corrected it and sent it back to $2.',
			'Nobody can review it until you check it again.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Check it</rr-button>'
		]
	},
	AuthorChangeRequested: {
		subject: 'A request to change the authors of "$1"',
		paragraphs: [
			'An author of "$1" at $2 asked to change who is listed as having written it.',
			"The submission's page shows the change and the reason they gave. Nothing changes unless you approve it.",
			'<rr-button href="{origin}/venue/$3/submission/$4">Review the request</rr-button>'
		]
	},
	AuthorChangeProposed: {
		subject: '$5 asked to change the authors of "$1"',
		paragraphs: [
			'$5 asked the editors of $2 to change who is listed as having written "$1".',
			"If you disagree, you can cancel the request on the submission's page before an editor decides.",
			'<rr-button href="{origin}/venue/$3/submission/$4">See the change</rr-button>'
		]
	},
	AuthorChangeApproved: {
		subject: 'The authors of "$1" changed',
		paragraphs: [
			'An editor of $2 changed who is listed as having written "$1". What anyone paid for it stays as it was.',
			'<rr-button href="{origin}/venue/$3/submission/$4">See its authors</rr-button>'
		]
	},
	AuthorChangeDeclined: {
		subject: 'The authors of "$1" stay as they are',
		paragraphs: [
			'An editor of $2 declined the request to change who is listed as having written "$1".',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		]
	},
	// $1 title, $2 venue title. No link: they can no longer see the paper.
	AuthorRemoved: {
		subject: 'You are no longer listed as an author of "$1"',
		paragraphs: [
			'One of the authors of "$1" asked $2 to take you off its list of authors, and an editor agreed.',
			"If you think that is a mistake, contact the paper's authors or the venue's editors."
		]
	},
	// To a withdrawn paper's other authors. $1 title, $2 venue title, $3 who withdrew it, $4 venue
	// path, $5 submission id, blank for someone without an account, and what they paid, in whichever
	// of $6 (returned), $7 (to be returned) and $8 (kept) it is.
	SubmissionWithdrawn: {
		subject: '"$1" was withdrawn',
		paragraphs: [
			'$3 withdrew "$1" from $2. It will not be reviewed further.',
			'The $6 tokens you paid for it have been returned to you.',
			'The $7 tokens you paid for it will be returned once an admin of the venue approves the refund.',
			'The venue keeps the $8 tokens you paid for it, because someone had already been assigned to review it.',
			'<rr-button href="{origin}/venue/$4/submission/$5">Open the submission</rr-button>'
		],
		omitWhenBlank: [5, 6, 7, 8]
	},
	// To whoever was handling a withdrawn paper, then whoever was reviewing it. None says who
	// withdrew it, since its authors may be hidden from them. $1 title, $2 venue title, $3 venue
	// path, $4 submission id.
	WithdrawalClosed: {
		subject: '"$1" was withdrawn',
		paragraphs: [
			'The authors of "$1" withdrew it from $2 before anyone was assigned to review it.',
			'It is marked done, and there is nothing left for you to do.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		]
	},
	WithdrawalToClose: {
		subject: '"$1" was withdrawn and needs closing out',
		paragraphs: [
			'The authors of "$1" withdrew it from $2. Everyone assigned has been told to stop.',
			'The venue keeps what the authors paid. Say whose work was done, so that they are paid, and mark the submission done.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Close it out</rr-button>'
		]
	},
	// To everyone assigned who can open it. $1 title, $2 venue title, $3 venue path, $4 submission id.
	NewFileVersion: {
		subject: 'New file for "$1"',
		paragraphs: [
			'The authors of "$1" at $2 uploaded a new file.',
			"The submission's page marks what is new. The version you started with is still there.",
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		]
	},
	// To its authors, with the same arguments.
	NewFilesAllowed: {
		subject: 'You can upload a new file for "$1"',
		paragraphs: [
			'An editor of $2 has allowed one new file for "$1". Any of its authors can upload it.',
			'Once it arrives, the files lock again, and everyone assigned is told.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Upload a file</rr-button>'
		]
	},
	// To its authors and whoever edits it, with the same arguments. Nobody is told who asked.
	AccessibleVersionRequested: {
		subject: 'An accessible version of "$1" is needed',
		paragraphs: [
			'Someone assigned to "$1" at $2 can\'t read one of its PDFs, and has asked for an accessible version. We don\'t say who.',
			"Its authors can add one as a PDF, Word, OpenDocument or plain text file, even while the paper's other files are locked.",
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		]
	},
	// To everyone assigned who can open it, with the same arguments.
	AccessibleVersionAdded: {
		subject: 'An accessible version of "$1" was added',
		paragraphs: [
			'The authors of "$1" at $2 added an accessible version of one of its PDFs.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		]
	},
	WithdrawnAssignment: {
		subject: '"$1" was withdrawn',
		paragraphs: [
			'The authors of "$1" withdrew it from $2, so you can stop work on it.',
			'If you had already done some, tell its editor. They decide who is paid when they close it out.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		]
	},
	// To a venue's admins. $1 manuscript ID, $2 venue title, $3 venue path. No title: an admin may
	// have declared a conflict with the paper.
	RefundNeedsApproval: {
		subject: 'Refunds for $1 need your approval',
		paragraphs: [
			'$1 was withdrawn from $2, or rejected, before anyone reviewed it, so its authors are owed a refund. The venue does not have enough tokens for that now.',
			'Approve each refund once it does.',
			'<rr-button href="{origin}/venue/$3/transactions">Open the transactions</rr-button>'
		]
	},
	SubmissionAssignedEditor: {
		subject: 'You are editing a new submission',
		...assignmentParagraphs({
			intro: () => [
				'A new submission, "$1", arrived at $2, and you are the venue\'s editor for it.'
			],
			link: '/venue/$3/submission/$4',
			editor: true,
			after:
				"You were assigned automatically because you are the venue's default editor, or its only editor who could take it. If someone else should handle it, you can remove yourself and assign them from the submission page."
		})
	},
	SubmissionNeedsEditor: {
		subject: 'A submission is waiting for an editor',
		paragraphs: [
			'A new submission, "$1", arrived at $2 and has no editor yet. Nobody was assigned automatically, because the venue has no default editor who could take it, and more than one editor — or none.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>',
			"Whoever takes it on can claim it from that page, or from the venue's submissions list. Until someone does, nothing else in the review can proceed."
		],
		// One submission or two hundred, this is the same subscription to a reader.
		silencedBy: 'SubmissionsNeedEditors'
	},
	// One digest for everyone an import seated, whatever role the file named them in and
	// whichever of the two seating paths reached them -- so it can claim neither. It used
	// to call every recipient the venue's editor and explain that they were assigned
	// because they were its ONLY editor, which was false for anyone the file named by
	// name, and for anyone holding some other role (#181). The key is kept for the same
	// reason the prose changed: public.emails.event holds it on every row already sent,
	// and a queued row is rendered by this name at send time.
	// $1 count, $2 venue title, $3 venue path, $4 and $5 the name and verified email of whoever
	// assigned them, whom a reply reaches (public.queue_email). The last two are later and
	// omittable: a row queued without them asks the venue instead.
	SubmissionsAssignedEditor: {
		subject: 'You have new assignments on imported submissions',
		...assignmentParagraphs({
			intro: (pays) => [
				pays
					? '$1 submission(s) were imported into $2 and assigned to you, allowing you to receive compensation for them.'
					: '$1 submission(s) were imported into $2 and assigned to you.'
			],
			link: '/venue/$3/submissions',
			many: true,
			assigner: [4, 5],
			after:
				"You were seated either because the import file named you, or because you are the only person in one of the venue's roles, or the one it assigns by default. Remove yourself from anything someone else should handle."
		})
	},
	// Assign from a list: the same digest as an import's, for submissions that were already
	// at the venue. Says nothing about the role, for the reason the import's says nothing
	// about it (#181): the editor named the role, but this message does not need to.
	// $1 count, $2 venue title, $3 venue path, $4 and $5 the name and verified email of whoever
	// assigned them, whom a reply reaches (public.queue_email). The last two are later and
	// omittable: a row queued without them asks the venue instead.
	SubmissionsAssigned: {
		subject: 'You have new assignments',
		...assignmentParagraphs({
			intro: (pays) => [
				pays
					? 'You were assigned to $1 submission(s) at $2, allowing you to receive compensation for them.'
					: 'You were assigned to $1 submission(s) at $2.'
			],
			link: '/venue/$3/submissions',
			many: true,
			assigner: [4, 5],
			after:
				'If any of these should not be yours, reply to say so, or remove yourself from the submission.'
		})
	},
	// $1 title, $2 venue title, $3 venue path, $4 submission id. Queued by the database
	// (_hand_off_editor_on_conflict) when a submission's editor declares a conflict with it and
	// this scholar is the default editor, or the only other editor who could take it.
	// Consequential: it is an assignment. It names nobody, because the editor who stepped down
	// is not meant to learn who replaced them, and the row is unattributed for the same reason.
	SubmissionHandedOff: {
		subject: 'You are now editing "$1"',
		...assignmentParagraphs({
			intro: () => [
				'The editor of "$1" at $2 has a conflict of interest with it, so it was handed to you.'
			],
			link: '/venue/$3/submission/$4',
			editor: true,
			after:
				"You were assigned automatically because you are the venue's default editor, or its only other editor who could take it. If someone else should handle it, you can remove yourself and assign them from the submission page."
		})
	},
	// $1 title, $2 venue title, $3 venue path, $4 submission id. Queued by the database when a
	// submission's editor declares a conflict and nobody could be seated in their place, to
	// the venue's other editors and admins.
	SubmissionEditorConflicted: {
		subject: '"$1" needs a new editor',
		paragraphs: [
			'The editor of "$1" at $2 has a conflict of interest with it, so it has no editor now. Nobody was assigned automatically, because the venue has no default editor who could take it, and more than one editor — or none.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>',
			"Whoever takes it on can claim it from that page, or from the venue's submissions list."
		],
		// The same news as a new submission needing an editor, so the same control.
		silencedBy: 'SubmissionsNeedEditors'
	},
	SubmissionsNeedEditors: {
		subject: 'Submissions are waiting for an editor',
		paragraphs: [
			'$1 submission(s) at $2 have no editor yet.',
			'<rr-button href="{origin}/venue/$3/submissions">See the submissions</rr-button>',
			'You can claim them from that list, or assign someone else to the editor role on each.'
		],
		// Broadcast to every editor and admin of the venue, none of whom is being asked
		// personally. The highest-volume notice the platform sends, and the reminder that
		// chases it reuses this template rather than adding a second control.
		optional: true,
		section: 'venues'
	},
	WorkCompensated: {
		subject: 'You were paid for your $1 work',
		paragraphs: [
			'The approver of your $1 assignment marked your work complete and paid you $2 tokens for it. The tokens have been transferred to your account.',
			'<rr-button href="{origin}/venue/$3/submission/$4">View the submission</rr-button>'
		]
	},
	VenueOutOfTokens: {
		subject: '$5 needs more tokens to pay its reviewers',
		paragraphs: [
			'An approver at $5 tried to pay $1 tokens for $2 work on a submission, but the venue is short $3 tokens.',
			'A proposed mint transaction sized exactly to the shortfall has been recorded so if you decide to approve it, it is a one click approval. If you approve it, then approver can retry the payment:',
			'<rr-button href="{origin}/venue/$4/transactions">Review the mint</rr-button>'
		]
	},
	// The counterpart to the two declined templates below. Approving and declining a proposed
	// transaction are the same decision with opposite outcomes, and only one of them used to
	// say so: a proposer whose transaction was declined was told, and why, while a proposer
	// whose transaction was approved found out by going to look at their balance.
	//
	// One template rather than the declined pair's two. The venue title is context a decline
	// needs -- whose venue turned this down, and who to take it up with -- while an approval's
	// link already lands on the ledger that shows it.
	TransactionApproved: {
		subject: 'Your transaction was approved',
		paragraphs: [
			'Your proposed transaction for <strong>$2</strong> $3 tokens — "$1" — was approved by <a href="mailto:$5">$4</a>.',
			'{fixed}The tokens have moved.',
			'<rr-button href="$6">See the record</rr-button>'
		],
		// $6 is the whole link, built by the application from the page's own origin and the
		// transaction's ids -- see TransactionDeclinedVenue below.
		urlArgs: [6],
		optional: true,
		section: 'tokens'
	},
	TransactionDeclinedVenue: {
		subject: 'Your transaction was declined',
		paragraphs: [
			'Your proposed transaction for <strong>$2</strong> $3 tokens at <strong>$4</strong> — "$1" — was declined by <a href="mailto:$6">$5</a>.',
			'{fixed}Reason given: $7',
			'<rr-button href="$8">Review the transaction</rr-button>'
		],
		// $8 is the whole link, so it must stay clickable. Without this the
		// defanging meant for caller-supplied values mangled it to `https[:]//…`
		// and these emails shipped a dead link. Safe to trust: the application
		// builds it from the page's own origin and the transaction's ids — no
		// part of it is authored by whoever proposed the transaction.
		urlArgs: [8]
	},
	TransactionDeclined: {
		subject: 'Your transaction was declined',
		paragraphs: [
			'Your proposed transaction for <strong>$2</strong> $3 tokens — "$1" — was declined by <a href="mailto:$5">$4</a>.',
			'Reason given: $6',
			'<rr-button href="$7">Review the transaction</rr-button>'
		],
		// $7 is the whole link — see TransactionDeclinedVenue above.
		urlArgs: [7]
	},
	// Author thank-you notes to reviewers (#22). These are rendered in the app
	// layer like every other template, then fanned out to recipients by the
	// queue_thanks_emails RPC (which resolves recipients server-side to preserve
	// reviewer anonymity). $-args: see each method in SupabaseCRUD.
	ThanksPendingReview: {
		subject: 'A thank-you note awaits your review',
		paragraphs: [
			'An author submitted a thank-you note to share with the reviewers of a submission. Please review it before it is shared:',
			'<rr-button href="{origin}/venue/$1/submission/$2">Review the note</rr-button>'
		],
		// Goes to every admin and priority-0 editor of the venue; any one of them can vet it.
		optional: true,
		section: 'community'
	},
	ThanksReceived: {
		subject: 'You received thanks for your reviewing',
		paragraphs: [
			'{fixed}An author of a submission you reviewed sent their thanks:',
			'{fixed}"$1"',
			'Thank you for your reviewing work.',
			'<rr-button href="{origin}/venue/$2/submission/$3">View the submission</rr-button>'
		],
		// Gratitude, asking nothing. The clearest courtesy in the registry -- and the one a
		// reviewer who would rather not hear from authors most needs to be able to decline.
		optional: true,
		section: 'community'
	},
	// Sent to the AUTHOR when their note is approved. ThanksReceived above goes to the
	// reviewers, and ThanksDeclined below tells the author when the answer was no -- so before
	// this, the only outcome an author was never told about was the one they wanted.
	ThanksShared: {
		subject: 'Your thank-you note was shared',
		paragraphs: [
			'The thank-you note you wrote was reviewed and has been shared with the reviewers of your submission.',
			'<rr-button href="{origin}/venue/$1/submission/$2">See the note</rr-button>'
		],
		optional: true,
		section: 'community'
	},
	ThanksDeclined: {
		subject: 'Your thank-you note was not shared',
		paragraphs: [
			'The thank-you note you submitted for a submission was reviewed and not approved for sharing.',
			'{fixed}Reason given: $1',
			'<rr-button href="{origin}/venue/$2/submission/$3">Revise the note</rr-button>'
		]
	},
	// Sent to the address being REPLACED, at the moment a new one is verified. The address
	// that stops receiving a scholar's mail is the one with no other way of finding out, and
	// an account's contact address changing without its previous owner being told is the shape
	// of a takeover going unnoticed. Consequential, and deliberately so: there is no version
	// of "notify me when my account changes hands" worth offering as a checkbox.
	//
	// Queued by public.verify_email, which is the only place that knows the old address --
	// it has been overwritten by the time anything else could look. $1 is the new address,
	// shown so the reader can say what it was changed to when they report it.
	EmailChanged: {
		subject: 'Your Reciprocal Reviews contact email was changed',
		paragraphs: [
			'The contact address for your Reciprocal Reviews account was changed to $1. Notifications will go there from now on, and this address will stop receiving them.',
			'If you made this change, there is nothing to do. If you did not, reply to this message and the stewards will see it.'
		]
	},
	// ---- Submissions in motion -----------------------------------------------------------
	//
	// The platform announced a submission ARRIVING and a submission's work being PAID, and
	// nothing in between. Everything below is a thing that happens to a submission which the
	// people responsible for it could previously only discover by opening the page and
	// noticing it had changed.

	// $1 title, $2 venue title, $3 venue path, $4 submission id. Sent to the AUTHORS.
	//
	// The reviewers already heard: WorkCompensated reaches each of them as their own work is
	// completed. The authors heard nothing at all -- and DESIGN.md makes a done submission the
	// precondition for thanking its reviewers, so the thank-you feature had no trigger. An
	// author had to guess that reviewing had finished and go looking. That is what the second
	// paragraph is for.
	SubmissionDone: {
		subject: 'Reviewing is complete for "$1"',
		paragraphs: [
			'Reviewing is complete for your submission "$1" at $2.',
			'If you would like to, you can write a note of thanks to the people who reviewed it. They are anonymous to you, and the note reaches all of them.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		],
		optional: true,
		section: 'reviewing'
	},
	// $1 title, $2 who took it, $3 venue path, $4 submission id. Sent to the venue's OTHER
	// editors and admins -- the people SubmissionNeedsEditor went to. Without it the only way
	// to find out a submission had been picked up was to open it, so two editors could work
	// on claiming the same paper.
	SubmissionClaimed: {
		subject: 'A submission was taken on',
		paragraphs: [
			'$2 is now editing "$1", so it no longer needs an editor.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		],
		optional: true,
		section: 'venues'
	},
	// $1 title, $2 who changed it, $3 the old manuscript ID, $4 the new one, $5 venue path,
	// $6 submission id. Editors match submissions to their reviewing system by manuscript ID,
	// and authors may now correct one while it is under review, so a silent change would
	// leave Check payments and compensation requests looking for an ID that is gone.
	SubmissionIDChanged: {
		subject: 'A manuscript ID changed on "$1"',
		paragraphs: [
			'$2 changed the manuscript ID of "$1" from $3 to $4.',
			'If you match submissions by manuscript ID in your reviewing system, use the new one.',
			'<rr-button href="{origin}/venue/$5/submission/$6">Open the submission</rr-button>'
		],
		optional: true,
		section: 'venues'
	},
	// $1 title, $2 manuscript ID, $3 tokens returned (0 when nothing had been paid yet), $4
	// venue path. Sent by refund_submissions to every author charged for a submission the
	// venue took out of RR. Not optional: money moved, or a charge they were asked to
	// approve disappeared.
	SubmissionRefunded: {
		subject: 'Your payment for "$1" was returned',
		paragraphs: [
			'The editors removed "$1" ($2) from the venue on Reciprocal Reviews.',
			'{fixed}Whatever you paid for it has been returned to you: $3 tokens. Any charge on it still awaiting your approval was cancelled.',
			'<rr-button href="{origin}/venue/$4">Open the venue</rr-button>'
		]
	},
	// $1 title, $2 the role volunteer for, $3 venue path, $4 submission id, $5 what the
	// volunteer said they can evaluate on it, quoted so the approver can judge the offer
	// without opening the page.
	NewOffer: {
		subject: 'A new offer to review "$1"',
		paragraphs: [
			'{fixed}Someone offered to serve as $2 on "$1". Asked what they can evaluate on it, they wrote:',
			'{fixed}"$5"',
			'You can approve or decline the offer from the submission.',
			'<rr-button href="{origin}/venue/$3/submission/$4">Open the submission</rr-button>'
		],
		optional: true,
		section: 'venues'
	},
	// $1 venue title, $2 sender name, $3 the sender's own word for their job at the venue,
	// $4 the note they wrote, $5 the role the recipient volunteers for, $6 venue path.
	//
	// The one notice RR sends that a person composes rather than an event triggers. Volunteering
	// only works if volunteers come and volunteer, and every other template here fires on something
	// having ALREADY happened -- an offer arriving, a role changing, a payout. Nothing said "we
	// are short of offers this week and would like you to look", so a program chair's only
	// recourse was to export the volunteer list and mail it from outside RR, losing the
	// opt-out, the mail log, the delivery tracking and the data download in one step.
	//
	// $4 is the editor's own words, and it is an ARGUMENT rather than a body on purpose: the
	// subject, the attribution, the "why you got this" line and the link are all owned here
	// and rendered at send time, and escapeArg escapes it and defangs any URL scheme in it.
	// So a caller chooses what one paragraph says and nothing else -- not the subject, not the
	// recipients, not a link. That is a stricter contract than queue_thanks_emails, the only
	// other template a person writes into, which takes a fully pre-rendered subject and body.
	//
	// Reply-To is the sender's own verified address rather than stewards@, because this is a
	// person asking their community for help and a reply is the answer to it. That is the same
	// reasoning NewVolunteer uses, and the footer names whichever address a reply reaches.
	CallForVolunteers: {
		subject: 'Volunteers needed for $1',
		paragraphs: [
			'{fixed}$2, $3 of $1, writes:',
			'{fixed}$4',
			'You are receiving this because you volunteer as $5 for $1. You can volunteer for the submissions that match your expertise.',
			'<rr-button href="{origin}/venue/$6/submissions">Volunteer for submissions</rr-button>'
		],
		// A courtesy, and on by default: it is infrequent, it comes from a venue this scholar
		// chose to volunteer for, and it is about the very work they volunteered to do. The
		// notices that ship OFF are the ones too frequent to impose; a venue asking for offers a
		// few times a cycle is not one of them.
		optional: true,
		section: 'reviewing'
	},
	// $1 a VolunteerDigestPayload as JSON (see digestArg), $2 how many submissions it covers,
	// already worded ("1 submission", "12 submissions") by the producer.
	//
	// The weekly nudge that volunteering otherwise lacks. CallForVolunteers is an editor asking; this is
	// the platform noticing, once a week, that submissions in roles a scholar volunteers for
	// still need people, so a volunteer who forgot, or never knew something new arrived,
	// hears about it without anyone having to ask. Built by the `remind` cron from
	// public.volunteer_digest_candidates, and never sent twice with the same list.
	VolunteerDigest: {
		subject: '$2 looking for volunteers in roles you volunteer for',
		paragraphs: [
			'These submissions still need people in roles you volunteer for. The ones missing the most people come first, and among those, the closest to the expertise you gave when you volunteered.',
			'$1',
			'You are receiving this because you volunteer for these roles and your profile says you are available to review. It comes on Mondays, and only when the list has changed since the last one.'
		],
		digestArg: 1,
		// On by default: it is the thing a volunteer signed up for, arrives at most weekly, and
		// is the whole remedy for offers that never come because nobody looked.
		optional: true,
		section: 'reviewing'
	},
	// $1 title, $2 venue path, $3 submission id.
	ConflictDeclared: {
		subject: 'A conflict was declared on "$1"',
		paragraphs: [
			'A scholar declared a conflict of interest with "$1", so they will not be assignable to it.',
			'<rr-button href="{origin}/venue/$2/submission/$3">Open the submission</rr-button>'
		],
		// Default OFF. An editor assigning a paper wants this; every other editor and admin at
		// a busy venue does not, and conflicts are declared far more often than papers are
		// claimed.
		optional: true,
		defaultOn: false,
		section: 'venues'
	},
	// $1 role name, $2 venue title, $3 venue path, $4 the scholar's own id.
	//
	// Consequential. Whoever staffs a role (a venue admin, a holder of the venue's top role,
	// or a holder of the role's approving role) can seat somebody in it directly, after
	// confirming they agreed, without an invitation to accept -- and that path told them
	// nothing: NewVolunteer is suppressed for
	// it (it is the admin's own action, not news to the admins) and RoleInvite only fires when
	// there is an invitation. So a scholar acquired a venue commitment, possibly a welcome
	// grant with it, and the only way to notice was to read their own profile.
	RoleEnrolled: {
		subject: 'You were added to the $1 role at $2',
		paragraphs: [
			'Someone who runs the $1 role at $2 added you to it, confirming that you had agreed. There was no invitation to accept.',
			'{fixed}Your profile shows what you now hold, and you can stop volunteering for it at any time:',
			'<rr-button href="{origin}/scholar/$4">See your profile</rr-button>',
			'<rr-button href="{origin}/venue/$3">Open the venue</rr-button>'
		]
	},
	// $1 role name, $2 venue title, $3 venue path, $4 the scholar's own id.
	//
	// Consequential, the mirror of RoleEnrolled: a venue's admins or top role marked the
	// scholar inactive in a role, changing their commitment without their asking.
	RoleRemoved: {
		subject: 'You were removed from the $1 role at $2',
		paragraphs: [
			'A leader of $2 marked you inactive in its $1 role, so you will no longer be assigned new work in it. Assignments you already hold are unchanged.',
			'Your volunteering record is kept, and you can resume volunteering from the venue page if you and the venue agree you should:',
			'<rr-button href="{origin}/venue/$3">Open the venue</rr-button>',
			'<rr-button href="{origin}/scholar/$4">See your profile</rr-button>'
		]
	},

	// ---- Tokens ------------------------------------------------------------------------
	//
	// Money moving was the least-notified category in the platform: every FAILURE around it
	// wrote to somebody -- a declined transaction, a venue short of tokens -- while the
	// transfers themselves happened in silence. A scholar who was given tokens found out by
	// visiting their balance and noticing it had changed.

	// $1 amount, $2 currency name, $3 who gave them, $4 the stated purpose, $5 the recipient's
	// own id. $3 is a venue's title or a scholar's name, resolved by the caller, because a
	// gift can come from either.
	TokensReceived: {
		subject: 'You received $1 $2 tokens',
		paragraphs: [
			'$3 transferred $1 $2 tokens to you.',
			'{fixed}For: "$4"',
			'{fixed}They are in your account now.',
			'<rr-button href="{origin}/scholar/$5">See your balance</rr-button>'
		],
		optional: true,
		section: 'tokens'
	},
	// $1 amount, $2 currency name, $3 venue title, $4 venue path.
	TokensMinted: {
		subject: 'New $2 tokens were minted',
		paragraphs: [
			'$1 new $2 tokens were minted into the reserve of $3.',
			'Minting changes the supply every balance in the currency is denominated in, so the venue and currency records are the place to see what it was for:',
			'<rr-button href="{origin}/venue/$4/transactions">See the transactions</rr-button>'
		],
		// Default OFF. Useful to a minter watching supply, and too frequent at an active venue
		// to impose on every admin who never asked to watch it.
		optional: true,
		defaultOn: false,
		section: 'tokens'
	},
	// $1 currency name, $2 currency id, $3 the headline ("2.4 submissions per active scholar,
	// against a target of 1–3"), $4 where the tokens are ("1,240 held by scholars, 380 in venue
	// reserves"), $5 the last three months of flows, worded, $6 what needs attention, worded,
	// or blank when nothing does. All worded by the `remind` cron from
	// public.currency_digest_candidates with supabase/functions/_shared/currencyHealth.ts.
	//
	// The monthly summary a minter otherwise has to visit the currency page to see. Sent even
	// in a month with nothing to flag, because a quiet month is also worth knowing about.
	CurrencyDigest: {
		subject: 'How $1 is doing this month',
		paragraphs: [
			'Here is the monthly summary of $1, a currency you mint.',
			'<strong>$3</strong>. $4.',
			'$5',
			'<strong>Needs attention:</strong> $6',
			'<rr-button href="{origin}/currency/$2">See the currency</rr-button>',
			'You are receiving this because you are one of its minters. It comes on the first of each month.'
		],
		omitWhenBlank: [6],
		// On by default: it is the one regular look at the thing a minter is responsible for,
		// and it comes once a month.
		optional: true,
		section: 'tokens'
	},
	// $1 the minter's name, $2 currency name, $3 how many tokens the scholar holds, $4 the
	// scholar's own id, $5 the minter's note, or blank. Queued by public.request_token_return,
	// which sets Reply-To to the minter, so a reply reaches the person who asked (#70).
	//
	// Consequential rather than optional: a minter chose to write to this one person, at most
	// once every 90 days, and a request nobody could receive would leave them waiting on a
	// reply that cannot come.
	TokenReturnRequest: {
		subject: '$1 asks whether you would give back some $2 tokens',
		paragraphs: [
			'$1, a minter of $2, is asking whether you would give back some of the <strong>$3</strong> $2 tokens you hold.',
			'$5',
			'A currency only works while tokens keep moving: tokens nobody expects to spend leave others unable to submit. If you don’t expect to use all of yours, you could give some to a venue’s reserve, which pays reviewers with them, or to colleagues who need them.',
			'This is only a request. Your tokens are yours, and nothing moves unless you give them. Replying to this email reaches $1.',
			'<rr-button href="{origin}/scholar/$4#tokens">Give tokens</rr-button>'
		],
		omitWhenBlank: [5]
	},
	// $1 purpose, $2 amount, $3 currency name, $4 the charged scholar's own id.
	//
	// Consequential: it is a claim on your tokens. SubmissionCharged covers the submission
	// case, which is most of them; this is everything else, and before it those waited on a
	// reminder family that a venue has to opt into and can set to zero.
	TransactionProposed: {
		subject: 'A transaction awaits your approval',
		paragraphs: [
			'A transaction for <strong>$2</strong> $3 tokens — "$1" — has been proposed and is waiting for your approval.',
			'Nothing moves until you approve it.',
			'<rr-button href="{origin}/scholar/$4">Review the transaction</rr-button>'
		]
	},
	// $1 currency name, $2 currency id. Consequential: it is a privilege grant, and the same
	// argument as RoleInvite -- you are being given something to do.
	MinterAdded: {
		subject: 'You can now mint $1',
		paragraphs: [
			'You were made a minter of $1 on Reciprocal Reviews.',
			"Minters decide when new tokens enter a currency, which makes this authority over the supply that every holder's balance is denominated in. Venues short of tokens will ask you to approve a mint.",
			'<rr-button href="{origin}/currency/$2">Open the currency</rr-button>'
		]
	},
	// $1 currency name.
	MinterRemoved: {
		subject: 'You are no longer a minter of $1',
		paragraphs: [
			'You were removed as a minter of $1 on Reciprocal Reviews, so you can no longer approve mints for it.',
			'If that was not expected, you can reply to this message.'
		]
	},

	// ---- Exchange rates ------------------------------------------------------------
	//
	// All six take the arguments public._notify_exchange writes:
	//   $1 who acted (the proposer, for ExchangePending)   $2 the currency converted from
	//   $3 the currency converted to   $4 amount_from   $5 amount_to
	//   $6 their note or reason, omitted when blank   $7 a currency the reader mints
	//
	// Consequential, all of them: a proposal waits on every minter of both currencies, so
	// one who never hears of it holds it open for the rest, and the others change what the
	// reader's currency can be converted into.
	ExchangeProposed: {
		subject: '$1 proposed an exchange rate between $2 and $3',
		paragraphs: [
			'$1 proposed that scholars be able to convert <strong>$4 $2</strong> tokens into <strong>$5 $3</strong> tokens.',
			'$6',
			'You are a minter of one of these currencies, so this needs your answer. A rate takes effect only when every minter of both currencies approves it, and you can decline it with a reason.',
			'<rr-button href="{origin}/currency/$7/exchange#proposals">Review the proposal</rr-button>'
		],
		omitWhenBlank: [6]
	},
	ExchangePending: {
		subject: 'An exchange rate between $2 and $3 is waiting for you',
		paragraphs: [
			'$1 proposed that scholars be able to convert <strong>$4 $2</strong> tokens into <strong>$5 $3</strong> tokens, and it is still waiting for your answer.',
			'$6',
			'A rate takes effect only when every minter of both currencies approves it, so the other minters are waiting on you. You can approve it, or decline it with a reason.',
			'<rr-button href="{origin}/currency/$7/exchange#proposals">Review the proposal</rr-button>'
		],
		omitWhenBlank: [6]
	},
	ExchangeApproved: {
		subject: 'Scholars can now convert $2 to $3',
		paragraphs: [
			'Every minter of $2 and $3 has approved the exchange rate, so it is now in effect: scholars can convert <strong>$4 $2</strong> tokens into <strong>$5 $3</strong> tokens.',
			'Converting destroys the $2 tokens and creates $3 tokens, so the supply of each currency will change as scholars convert. Any minter of either currency can end the rate at any time.',
			'<rr-button href="{origin}/currency/$7/exchange">See the rate</rr-button>'
		]
	},
	ExchangeDeclined: {
		subject: '$1 declined the exchange rate between $2 and $3',
		paragraphs: [
			'$1 declined the proposal to let scholars convert <strong>$4 $2</strong> tokens into <strong>$5 $3</strong> tokens, so it will not take effect.',
			'$6',
			'Any minter of either currency can propose a different rate.',
			'<rr-button href="{origin}/currency/$7/exchange">Open the exchange page</rr-button>'
		],
		omitWhenBlank: [6]
	},
	ExchangeWithdrawn: {
		subject: '$1 withdrew the exchange rate proposed between $2 and $3',
		paragraphs: [
			'$1 withdrew their proposal to let scholars convert <strong>$4 $2</strong> tokens into <strong>$5 $3</strong> tokens. Nothing changed, and you no longer need to answer it.',
			'<rr-button href="{origin}/currency/$7/exchange">Open the exchange page</rr-button>'
		]
	},
	ExchangeEnded: {
		subject: '$1 ended the exchange rate from $2 to $3',
		paragraphs: [
			'$1 ended the rate that let scholars convert <strong>$4 $2</strong> tokens into <strong>$5 $3</strong> tokens. Scholars can no longer convert at it; tokens already converted stay as they are.',
			'$6',
			'Any minter of either currency can end a rate. Agreeing a new one takes every minter of both.',
			'<rr-button href="{origin}/currency/$7/exchange">Open the exchange page</rr-button>'
		],
		omitWhenBlank: [6]
	},

	// ---- Currency mergers ----------------------------------------------------------
	//
	// The first five take the same arguments as the exchange rate emails above, with $2 the
	// currency that is retired and $3 the one that survives. Once a merger is complete $7 is
	// the surviving currency, since the other has no exchange page left to answer on.
	//
	// None can be switched off: a merger replaces every balance in a currency and cannot be
	// undone, so a minter who never hears of the proposal, or a holder who never hears of
	// the result, has had something decided for them unseen.
	MergerProposed: {
		subject: '$1 proposed merging $2 into $3',
		paragraphs: [
			'$1 proposed that <strong>$2</strong> be merged into <strong>$3</strong>, with every <strong>$4 $2</strong> tokens replaced by <strong>$5 $3</strong> tokens.',
			'$6',
			'You are a minter of one of these currencies, so this needs your answer. If every minter of both approves, $2 is retired for good: its tokens are replaced, each holder rounded up, its venues move to $3 with their prices converted, and its minters join the minters of $3. A merger cannot be undone.',
			'<rr-button href="{origin}/currency/$7/exchange#proposals">Review the proposal</rr-button>'
		],
		omitWhenBlank: [6]
	},
	MergerPending: {
		subject: 'A merger of $2 into $3 is waiting for you',
		paragraphs: [
			'$1 proposed that <strong>$2</strong> be merged into <strong>$3</strong>, with every <strong>$4 $2</strong> tokens replaced by <strong>$5 $3</strong> tokens, and it is still waiting for your answer.',
			'$6',
			'A merger begins only when every minter of both currencies approves it, so the other minters are waiting on you. You can approve it, or decline it with a reason. A merger cannot be undone.',
			'<rr-button href="{origin}/currency/$7/exchange#proposals">Review the proposal</rr-button>'
		],
		omitWhenBlank: [6]
	},
	MergerDeclined: {
		subject: '$1 declined the merger of $2 into $3',
		paragraphs: [
			'$1 declined the proposal to merge <strong>$2</strong> into <strong>$3</strong> at <strong>$4 $2</strong> tokens for <strong>$5 $3</strong> tokens, so it will not happen.',
			'$6',
			'Any minter of either currency can propose a merger on different terms.',
			'<rr-button href="{origin}/currency/$7/exchange">Open the exchange page</rr-button>'
		],
		omitWhenBlank: [6]
	},
	MergerWithdrawn: {
		subject: '$1 withdrew the proposed merger of $2 into $3',
		paragraphs: [
			'$1 withdrew their proposal to merge <strong>$2</strong> into <strong>$3</strong> at <strong>$4 $2</strong> tokens for <strong>$5 $3</strong> tokens. Nothing changed, and you no longer need to answer it.',
			'<rr-button href="{origin}/currency/$7/exchange">Open the exchange page</rr-button>'
		]
	},
	MergerComplete: {
		subject: '$2 has been merged into $3',
		paragraphs: [
			'Every minter of both currencies approved, and the merger is complete: <strong>$2</strong> is now part of <strong>$3</strong>. Every <strong>$4 $2</strong> tokens were replaced by <strong>$5 $3</strong> tokens, with each holder rounded up.',
			'The venues that used $2 now use $3, with their prices converted, and the minters of $2 are now minters of $3 alongside its own. $2 keeps its history but can no longer be minted, paid or converted.',
			'<rr-button href="{origin}/currency/$7">Open $3</rr-button>'
		]
	},
	// $1 the retired currency, $2 the surviving one, $3 amount_from, $4 amount_to,
	// $5 what the reader held, $6 what they hold in its place, $7 the surviving currency's
	// id, $8 the reader's own id.
	MergerBalance: {
		subject: 'Your $1 tokens are now $2 tokens',
		paragraphs: [
			'The minters of <strong>$1</strong> and <strong>$2</strong> agreed to merge $1 into $2, so the two communities now share one currency.',
			'You held <strong>$5 $1</strong> tokens. They were replaced by <strong>$6 $2</strong> tokens, at $3 $1 for $4 $2, rounded up in your favor.',
			'There is nothing you need to do. Your $2 tokens work at every venue that used $1, whose prices were converted at the same rate.',
			'<rr-button href="{origin}/scholar/$8">See your tokens</rr-button>'
		]
	},
	// $1 venue title, $2 the retired currency, $3 the surviving one, $4 amount_from,
	// $5 amount_to, $6 every price that changed, $7 the venue's path.
	MergerPrices: {
		subject: "$1's prices were converted from $2 to $3",
		paragraphs: [
			"The minters of <strong>$2</strong> and <strong>$3</strong> agreed to merge $2 into $3, so <strong>$1</strong> now uses $3. Its reserve and everyone's balances were replaced at $4 $2 for $5 $3.",
			'Its prices were converted at the same rate, rounded up to a whole token. What changed: $6.',
			'Rounding can leave a price slightly higher than you would choose, so please check them. Charges and payments still awaiting approval were converted too.',
			'<rr-button href="{origin}/venue/$7/settings">Review the venue\'s prices</rr-button>'
		],
		omitWhenBlank: [6]
	},

	// ---- Venue governance ------------------------------------------------------------
	//
	// Things that change what somebody holds, is paid, or is responsible for. The platform
	// could do all of these silently: a role could be deleted out from under its volunteers,
	// priority-0 authority could move between roles, and somebody could be made an admin of a
	// venue, all without a word to anyone affected.

	// $1 the volunteer's name, $2 role name, $3 venue title, $4 venue path.
	//
	// Answering an invitation used to be deliberately silent, on the reasoning that the people
	// who would be told are the ones who sent it. But sending an invitation and learning
	// whether it was taken up are days apart, and DESIGN.md's own user stories name wanting to
	// "quickly get information about who agrees" as the thing an editor is doing here.
	InviteAccepted: {
		subject: '$1 accepted the $2 role at $3',
		paragraphs: [
			'$1 accepted your invitation to the $2 role at $3.',
			'<rr-button href="{origin}/venue/$4/volunteers">See all volunteers</rr-button>'
		],
		optional: true,
		section: 'venues'
	},
	InviteDeclined: {
		subject: '$1 declined the $2 role at $3',
		paragraphs: [
			'$1 declined your invitation to the $2 role at $3.',
			'<rr-button href="{origin}/venue/$4/volunteers">See all volunteers</rr-button>'
		],
		// The answer to a question is one subscription, whichever way it comes back.
		silencedBy: 'InviteAccepted'
	},
	// $1 the volunteer's name, $2 role name, $3 venue title, $4 venue path.
	VolunteerPaused: {
		subject: '$1 paused volunteering at $3',
		paragraphs: [
			'$1 is no longer available for the $2 role at $3, so they will not appear as assignable.',
			'<rr-button href="{origin}/venue/$4/volunteers">See all volunteers</rr-button>'
		],
		// Default OFF. Real capacity news for whoever is assigning papers this week, and too
		// frequent at a venue with many volunteers to impose on everybody who runs it.
		optional: true,
		defaultOn: false,
		section: 'venues'
	},
	VolunteerResumed: {
		subject: '$1 resumed volunteering at $3',
		paragraphs: [
			'$1 is available again for the $2 role at $3.',
			'<rr-button href="{origin}/venue/$4/volunteers">See all volunteers</rr-button>'
		],
		silencedBy: 'VolunteerPaused'
	},
	// $1 venue title, $2 venue path, $3 the message the venue is displaying.
	VenueDeactivated: {
		subject: '$1 is no longer active',
		paragraphs: [
			'$1 has been switched off on Reciprocal Reviews. It is not accepting submissions, and this is the message it is showing:',
			'{fixed}"$3"',
			'<rr-button href="{origin}/venue/$2">Open the venue</rr-button>'
		],
		optional: true,
		section: 'venues'
	},
	VenueReactivated: {
		subject: '$1 is active again',
		paragraphs: [
			'$1 is live again on Reciprocal Reviews and is accepting submissions.',
			'<rr-button href="{origin}/venue/$2">Open the venue</rr-button>'
		],
		// VenueApproved fires when a steward approves a proposal, which DESIGN.md is explicit
		// is NOT the moment a venue launches. This is that moment, and it shares the
		// deactivation's control because going quiet and coming back are one subscription.
		silencedBy: 'VenueDeactivated'
	},
	// $1 role name, $2 the new amount, $3 venue title, $4 venue path.
	CompensationChanged: {
		subject: 'Compensation changed for the $1 role at $3',
		paragraphs: [
			'The compensation for the $1 role at $3 is now $2 tokens per submission.',
			'This applies to work compensated from now on.',
			'<rr-button href="{origin}/venue/$4">See roles and rates</rr-button>'
		],
		optional: true,
		section: 'venues'
	},
	// $1 venue title, $2 venue path. Consequential: administering a venue is authority over
	// its roles, its submissions and its money.
	VenueAdminAdded: {
		subject: 'You are now an administrator of $1',
		paragraphs: [
			"You were made an administrator of $1 on Reciprocal Reviews. Administrators configure a venue's roles and compensation, approve its transactions, and can assign anyone to any submission.",
			'<rr-button href="{origin}/venue/$2">Open the venue</rr-button>'
		]
	},
	VenueAdminRemoved: {
		subject: 'You are no longer an administrator of $1',
		paragraphs: [
			'You were removed as an administrator of $1 on Reciprocal Reviews.',
			'If that was not expected, you can reply to this message.'
		]
	},
	// $1 role name, $2 venue title, $3 venue path. Consequential: the role is gone and every
	// volunteer record in it went with it, which no amount of visiting the page would have
	// explained after the fact.
	RoleDeleted: {
		subject: 'The $1 role at $2 was deleted',
		paragraphs: [
			'The $1 role at $2 was deleted, and the volunteer records in it went with it. You are no longer volunteering for it.',
			'<rr-button href="{origin}/venue/$3">See the remaining roles</rr-button>'
		]
	},
	// $1 role name, $2 venue title, $3 venue path. Consequential: at priority 0 a role carries
	// the venue's editorial authority, so this hands it over or takes it away.
	RolePriorityChanged: {
		subject: 'The $1 role at $2 is now its top role',
		paragraphs: [
			"The $1 role at $2 is now the venue's top-priority role. Its holders are the venue's editors: new submissions are assigned to them, they approve assignments, and they mark submissions done.",
			'<rr-button href="{origin}/venue/$3">Open the venue</rr-button>'
		]
	},
	// $1 venue title, $2 the new path, $3 the old one. Consequential: every link anyone has
	// already pasted into a reviewing platform stops working the moment this changes, and the
	// people who pasted them are exactly these recipients.
	VenueAddressChanged: {
		subject: 'The web address of $1 changed',
		paragraphs: [
			'{fixed}The Reciprocal Reviews address of $1 changed from /venue/$3 to /venue/$2.',
			"Any links you have already put into your reviewing platform's email templates point at the old address and will no longer resolve. The transaction templates on the venue page carry the new ones:",
			'<rr-button href="{origin}/venue/$2">Open the venue</rr-button>'
		]
	},

	// ---- Proposals, stewardship and the account ----------------------------------------

	// $1 venue title, $2 supporter's name, $3 proposal id.
	ProposalSupported: {
		subject: 'Someone supported your proposal for $1',
		paragraphs: [
			'$2 added their support to your proposal to bring $1 onto Reciprocal Reviews. Stewards weigh community support when deciding on a proposal.',
			'<rr-button href="{origin}/venues/proposal/$3">See the proposal</rr-button>'
		],
		optional: true,
		section: 'community'
	},
	// Consequential: stewardship is authority over the whole platform, not one venue.
	StewardAppointed: {
		subject: 'You are now a Reciprocal Reviews steward',
		paragraphs: [
			"You were made a steward of Reciprocal Reviews. Stewards approve and decline venue proposals, appoint other stewards, and receive the platform's integrity alerts.",
			'<rr-button href="{origin}/about">Read about stewards</rr-button>'
		]
	},
	StewardRemoved: {
		subject: 'You are no longer a Reciprocal Reviews steward',
		paragraphs: [
			'You were removed as a steward of Reciprocal Reviews.',
			'If that was not expected, you can reply to this message.'
		]
	},

	// ---- The scheduled reminders (supabase/functions/remind) --------------------------
	//
	// These bodies used to be written inline in the cron and POSTed straight to Resend, which
	// meant they were the one family of mail nobody could switch off, that never appeared in
	// public.emails, that got no delivery reconciliation, and that was missing from the data
	// export DESIGN.md promises counts every message a scholar was sent. Moving them here
	// fixes all four at once, because all four are consequences of going through the table.
	//
	// Two of them deliberately reuse a preference rather than owning one: chasing a thing is
	// the same subscription as being told about it, and offering "tell me about submissions
	// needing an editor" and "remind me about submissions needing an editor" as separate
	// checkboxes would be a worse settings page, not a more capable one.

	// $1 is the scholar's own last status, $2 their id, $3 their topics, $4 their methods, each
	// "(none yet)" when blank. Sent at most monthly, and only to someone whose profile has gone
	// stale -- see getStaleStatusReminder.
	AvailabilityReminder: {
		subject: 'Update your reviewing profile',
		paragraphs: [
			"This is a friendly reminder to keep your reviewing profile on Reciprocal Reviews current. Editors read it when choosing reviewers. Here's what it says now:",
			'Topics you can evaluate: $3',
			'Methods you can evaluate: $4',
			'Status: $1',
			'Are these still the topics and methods you can evaluate, and is your status up to date?',
			'<rr-button href="{origin}/scholar/$2">Update your profile</rr-button>'
		],
		// The purest courtesy the platform sends: a periodic nudge about a field nobody is
		// waiting on. It was also, before this, the only mail with no venue-level cadence to
		// turn down and no preference to switch off.
		optional: true,
		section: 'reviewing'
	},
	// $1 is a count, $2 the recipient's own id.
	TransactionsPending: {
		subject: 'Approve proposed transactions',
		paragraphs: [
			'You have $1 proposed transaction(s) that require your approval.',
			'<rr-button href="{origin}/scholar/$2">Review transactions</rr-button>'
		],
		// Goes to a venue's admins and its currency's minters together, so for any one of them
		// it is the group's queue rather than a personal obligation.
		optional: true,
		section: 'tokens'
	},
	// $1 is a count, $2 the charged scholar's own id.
	SubmissionChargeReminder: {
		subject: 'Approve your submission charge',
		paragraphs: [
			"You have $1 proposed charge(s) awaiting your approval — typically your share of a submission's cost. The submission may not proceed to review until every author has paid.",
			'<rr-button href="{origin}/scholar/$2">Review charges</rr-button>'
		]
		// Consequential, like the SubmissionCharged notice it chases. Nobody opts out of being
		// told they owe money, and this is the reminder that exists precisely because the
		// first notice can be missed.
	},
	// $1 is the charge's purpose as recorded on the transaction, $2 the venue's title, $3 the
	// amount, $4 the charged scholar's own id. Sent by an admin of the venue being paid, from
	// its transactions table, when the scheduled SubmissionChargeReminder is off or too slow.
	SubmissionChargeNudge: {
		subject: 'Your share of a submission charge is still waiting',
		paragraphs: [
			'An admin of $2 asked us to remind you that a $3-token charge awaits your approval: "$1".',
			'{fixed}Only you can approve a charge to your own tokens, and the editor may wait for every author to pay before review begins.',
			'<rr-button href="{origin}/scholar/$4">Review the charge</rr-button>'
		]
		// Consequential, for the same reason as SubmissionChargeReminder.
	},
	// $2 is the venue's title, $3 its path. $1, $4 and $5 count submissions with pending
	// requests by the tier that put them in front of this recipient, as request_compensation
	// chooses it: their own approving role, its editors for want of an approver, and its admins
	// for want of either. A count of zero is passed blank, and its paragraph is left out.
	// $6, $7 and $8 list the submissions behind $1, $4 and $5, each a CompensationListPayload as
	// JSON. A list is blank when its count is, or when its details could not be read; the count
	// and the link to every submission still stand without it.
	CompensationPending: {
		subject: 'Compensation requests await your approval',
		paragraphs: [
			'$1 submission(s) at $2 have completed work whose compensation is awaiting your approval.',
			'$6',
			"$4 submission(s) at $2 have compensation requests that fell to you as an editor, because no one assigned to them holds the role that approves the requester's work.",
			'$7',
			"$5 submission(s) at $2 have compensation requests that fell to you as one of the venue's admins, because no one assigned to them holds the role that approves the requester's work, and they have no editor.",
			'$8',
			'If someone else has compensated a request since this was sent, its submission page will say so.',
			'<rr-button href="{origin}/venue/$3/submissions">See all submissions</rr-button>'
		],
		omitWhenBlank: [1, 4, 5, 6, 7, 8],
		compensationListArgs: [6, 7, 8],
		// The same news as CompensationRequested, arriving later. One control governs both.
		silencedBy: 'CompensationRequested'
	},
	// $1 is a count, $2 the venue's title, $3 its path.
	SubmissionsReady: {
		subject: 'Submissions may be ready to mark done',
		paragraphs: [
			'$1 submission(s) at $2 have all of their reviewing work compensated and may be ready to be marked done, which also settles editor compensation.',
			'<rr-button href="{origin}/venue/$3/submissions">See the submissions</rr-button>'
		],
		optional: true,
		section: 'venues'
	},

	// Contact-email ownership verification (#27). Sent through the normal branded pipeline
	// directly to the (still unverified) candidate address — the one message we're allowed
	// to send to an unverified email. $1 is the verification URL.
	//
	// The 24 hours below restates public.email_verifications.expires_at, which is the source
	// of truth for it. Prose cannot read a column default, so the number lives in both places
	// on purpose; src/email/templates.unit.ts asserts this half.
	VerifyEmail: {
		subject: 'Verify your Reciprocal Reviews contact email',
		paragraphs: [
			'Confirm this address to receive Reciprocal Reviews notifications. This link expires in 24 hours:',
			'<rr-button href="$1">Verify your email</rr-button>',
			'If you did not request this, you can safely ignore this email.'
		],
		// $1 is the whole verification link, so it must stay clickable. It is safe to trust
		// because request_email_verification builds it inside the database from the
		// `site_url` vault secret and a token only the database knows — no part of it comes
		// from the caller.
		urlArgs: [1]
	}
} satisfies Record<string, Email>;

export type EmailType = keyof typeof Emails;

/**
 * Every `silencedBy` names a real template. Purely a compile-time check -- see the note on
 * `Email.silencedBy` for why the field itself cannot carry this type. A unit test makes the
 * stronger assertion this cannot express: that the target is itself `optional`.
 */
type AssertSilencedBy = {
	[K in EmailType]: (typeof Emails)[K] extends { silencedBy: infer S }
		? S extends EmailType
			? K
			: never
		: K;
}[EmailType];
// Fails to compile if any `silencedBy` is not an EmailType.
const _assertSilencedBy: AssertSilencedBy = 'VerifyEmail';
void _assertSilencedBy;

/**
 * The subset of templates a scholar may silence — the keys marked `optional` above, derived
 * rather than restated so the two cannot drift. These are the values
 * `public.notification_settings.event` is meant to hold, and the settings interface is
 * generated from them, so a new preference is one flag plus one locale string.
 */
export type OptionalEmailType = {
	[K in EmailType]: (typeof Emails)[K] extends { optional: true } ? K : never;
}[EmailType];

/** Who an email a venue can reword goes to, in the order its settings list them. */
export const VenueEmailGroups = ['reviewers', 'authors', 'editors'] as const;

/** What it is about, in the order its settings list them. `reviewing` is for papers reviewed here. */
export const VenueEmailTopics = [
	'reviewing',
	'assignments',
	'volunteering',
	'payments',
	'thanks',
	'venue'
] as const;

export type VenueEmail = {
	to: (typeof VenueEmailGroups)[number];
	topic: (typeof VenueEmailTopics)[number];
	/**
	 * What a venue calls each argument when it writes its own wording: `{paper}` for the first,
	 * and so on. Null for one it can't use, such as an id that only makes sense in a link. Every
	 * email also has `{venue}`, whether or not an argument gives it.
	 */
	names: (string | null)[];
	/** Other emails with the same wording, and different fixed paragraphs. */
	also?: EmailType[];
	/** Names that link somewhere: to an address, or the venue's page, given by another argument. */
	links?: Record<string, { to: 'mail' | 'venue'; arg: number }>;
	/** What to say if a venue's wording leaves out a name its reader needs, such as an amount. */
	keep?: Record<string, string>;
	/** Arguments that quote what a person wrote, for a preview to say so. */
	quotes?: number[];
	/** Arguments a preview leaves blank, where at most one of several is ever given. */
	unsaid?: number[];
};

/**
 * The emails a venue can reword (#59, #295, #328): every one sent for a venue, except
 * VolunteerDigest, TransactionsPending and SubmissionChargeReminder, which can cover several
 * venues at once, and those about currencies.
 *
 * What it rewords is the subject and the paragraphs `isFixed` leaves. The others -- the button,
 * and what the reader needs to know whatever a venue would rather say -- stay in our words,
 * before its message if they open the email and after it otherwise. `public.email_templates` is a
 * generated copy of the keys (src/email/wordingSeeds.ts).
 */
export const VenueEmails = {
	ReviewInvited: {
		to: 'reviewers',
		topic: 'reviewing',
		names: ['paper', 'venue', 'role', null, 'due date', 'answer date'],
		also: ['ReviewInvitedByEmail']
	},
	ReviewReminder: {
		to: 'reviewers',
		topic: 'reviewing',
		names: ['paper', 'venue', 'role', null, 'due date', 'answer date'],
		also: ['ReviewReminderByEmail']
	},
	ReviewInvitationCancelled: {
		to: 'reviewers',
		topic: 'reviewing',
		names: ['paper', 'venue', 'role']
	},
	ReviewOfferAccepted: { to: 'reviewers', topic: 'reviewing', names: ['paper', 'role'] },
	RemovedFromPaper: { to: 'reviewers', topic: 'reviewing', names: ['paper', 'venue', 'role'] },
	DueDateChanged: {
		to: 'reviewers',
		topic: 'reviewing',
		names: ['paper', 'venue', 'role', 'due date']
	},
	ExtensionDeclined: {
		to: 'reviewers',
		topic: 'reviewing',
		names: ['paper', 'venue', 'role', 'due date']
	},
	ReviewDueSoon: {
		to: 'reviewers',
		topic: 'reviewing',
		names: ['paper', 'venue', 'role', 'due date']
	},
	ReviewOverdue: {
		to: 'reviewers',
		topic: 'reviewing',
		names: ['paper', 'venue', 'role', 'due date']
	},
	ReviewReturned: {
		to: 'reviewers',
		topic: 'reviewing',
		names: ['paper', 'venue', null, null, null, 'due date'],
		keep: { 'due date': "It's now due by $6." }
	},
	ReviewWithheld: {
		to: 'reviewers',
		topic: 'reviewing',
		names: ['paper', 'venue'],
		unsaid: [7, 8]
	},
	MessageToReviewer: { to: 'reviewers', topic: 'reviewing', names: ['paper', 'venue'] },
	NewFileVersion: { to: 'reviewers', topic: 'reviewing', names: ['paper', 'venue'] },
	AccessibleVersionAdded: { to: 'reviewers', topic: 'reviewing', names: ['paper', 'venue'] },
	WithdrawnAssignment: { to: 'reviewers', topic: 'reviewing', names: ['paper', 'venue'] },
	AuthorListed: {
		to: 'authors',
		topic: 'reviewing',
		names: ['paper', 'venue', null, null, 'author']
	},
	AuthorInvited: { to: 'authors', topic: 'reviewing', names: [null, 'paper', 'venue', 'author'] },
	AuthorLinked: {
		to: 'authors',
		topic: 'reviewing',
		names: ['paper', null, null, 'author', 'orcid']
	},
	MessageToAuthors: { to: 'authors', topic: 'reviewing', names: ['paper', 'venue'] },
	PaperReturned: { to: 'authors', topic: 'reviewing', names: ['paper', 'venue'] },
	DecisionToReviewer: {
		to: 'reviewers',
		topic: 'reviewing',
		names: ['paper', 'venue', null, null, 'decision'],
		keep: { decision: 'They decided: $5.' }
	},
	ReviewNotNeeded: { to: 'reviewers', topic: 'reviewing', names: ['paper', 'venue'] },
	DecisionReleased: { to: 'authors', topic: 'reviewing', names: ['paper', 'venue'] },
	DecisionRecommended: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	DecisionToClose: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	DecisionCorrected: { to: 'authors', topic: 'reviewing', names: ['paper', 'venue'] },
	DecisionCorrectedByOther: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	DecisionChanged: {
		to: 'reviewers',
		topic: 'reviewing',
		names: ['paper', 'venue', null, null, 'decision']
	},
	PaperRejected: { to: 'authors', topic: 'reviewing', names: ['paper', 'venue'], unsaid: [6, 7] },
	AuthorChangeProposed: {
		to: 'authors',
		topic: 'reviewing',
		names: ['paper', 'venue', null, null, 'author']
	},
	AuthorChangeApproved: { to: 'authors', topic: 'reviewing', names: ['paper', 'venue'] },
	AuthorChangeDeclined: { to: 'authors', topic: 'reviewing', names: ['paper', 'venue'] },
	AuthorRemoved: { to: 'authors', topic: 'reviewing', names: ['paper', 'venue'] },
	NewFilesAllowed: { to: 'authors', topic: 'reviewing', names: ['paper', 'venue'] },
	AccessibleVersionRequested: { to: 'authors', topic: 'reviewing', names: ['paper', 'venue'] },
	SubmissionWithdrawn: {
		to: 'authors',
		topic: 'reviewing',
		names: ['paper', 'venue', 'author'],
		unsaid: [7, 8]
	},
	PaperSentBack: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	PaperRejectedByOther: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	ReviewInvitationAccepted: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	ReviewInvitationDeclined: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	ReviewerConflicted: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	ExtensionRequested: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	ReviewSubmitted: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	ReviewOverdueToEditors: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	MessageFromReviewer: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	MessageFromAuthors: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	MessageAmongEditors: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	MessageAmongReviewers: { to: 'reviewers', topic: 'reviewing', names: ['paper', 'venue'] },
	DiscussionOpened: { to: 'reviewers', topic: 'reviewing', names: ['paper', 'venue'] },
	ReviewRevised: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	AuthorChangeRequested: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	AuthorDisowned: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	AuthorIsAssigned: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	WithdrawalClosed: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	WithdrawalToClose: { to: 'editors', topic: 'reviewing', names: ['paper', 'venue'] },
	RefundNeedsApproval: { to: 'editors', topic: 'reviewing', names: ['manuscript', 'venue'] },
	AssignmentApproved: {
		to: 'reviewers',
		topic: 'assignments',
		names: ['assigner', null, 'role', null, null, 'paper'],
		links: { assigner: { to: 'mail', arg: 2 } },
		keep: { paper: '<strong>$6</strong>' }
	},
	SubmissionsAssigned: {
		to: 'reviewers',
		topic: 'assignments',
		names: ['number', 'venue', null, 'assigner', null],
		links: { assigner: { to: 'mail', arg: 5 } }
	},
	SubmissionsAssignedEditor: {
		to: 'reviewers',
		topic: 'assignments',
		names: ['number', 'venue', null, 'assigner', null],
		links: { assigner: { to: 'mail', arg: 5 } }
	},
	SubmissionAssignedEditor: {
		to: 'reviewers',
		topic: 'assignments',
		names: ['paper', 'venue']
	},
	SubmissionHandedOff: {
		to: 'reviewers',
		topic: 'assignments',
		names: ['paper', 'venue']
	},
	AssignmentRemoved: {
		to: 'reviewers',
		topic: 'assignments',
		names: ['editor', null, 'role'],
		links: { editor: { to: 'mail', arg: 2 } }
	},
	OfferDeclined: {
		quotes: [5],
		to: 'reviewers',
		topic: 'assignments',
		names: ['editor', null, 'role', 'paper'],
		links: { editor: { to: 'mail', arg: 2 } }
	},
	CallForVolunteers: {
		quotes: [4],
		to: 'reviewers',
		topic: 'volunteering',
		names: ['venue', 'sender', 'sender role', null, 'role']
	},
	RoleInvite: {
		to: 'reviewers',
		topic: 'volunteering',
		names: ['role', null, 'venue'],
		links: { venue: { to: 'venue', arg: 2 } }
	},
	RoleEnrolled: {
		to: 'reviewers',
		topic: 'volunteering',
		names: ['role', 'venue']
	},
	RoleRemoved: {
		to: 'reviewers',
		topic: 'volunteering',
		names: ['role', 'venue']
	},
	RoleDeleted: {
		to: 'reviewers',
		topic: 'volunteering',
		names: ['role', 'venue']
	},
	RolePriorityChanged: {
		to: 'reviewers',
		topic: 'volunteering',
		names: ['role', 'venue']
	},
	WorkCompensated: {
		to: 'reviewers',
		topic: 'payments',
		names: ['role', 'tokens'],
		keep: { tokens: 'You were paid $2 tokens.' }
	},
	AssignmentClosedUnpaid: {
		to: 'reviewers',
		topic: 'payments',
		names: ['editor', null, 'role', 'paper', 'venue'],
		links: { editor: { to: 'mail', arg: 2 } }
	},
	ClaimDeclined: {
		quotes: [5],
		to: 'reviewers',
		topic: 'payments',
		names: ['editor', null, 'role', 'paper'],
		links: { editor: { to: 'mail', arg: 2 } }
	},
	CompensationChanged: {
		to: 'reviewers',
		topic: 'payments',
		names: ['role', 'tokens', 'venue'],
		keep: { tokens: 'It is now $2 tokens per submission.' }
	},
	TokensReceived: {
		quotes: [4],
		to: 'reviewers',
		topic: 'payments',
		names: ['tokens', 'currency', 'giver'],
		keep: { tokens: 'You received $1 $2 tokens.' }
	},
	ThanksReceived: {
		quotes: [1],
		to: 'reviewers',
		topic: 'thanks',
		names: []
	},
	SubmissionDone: {
		to: 'authors',
		topic: 'thanks',
		names: ['paper', 'venue']
	},
	ThanksShared: {
		to: 'authors',
		topic: 'thanks',
		names: []
	},
	ThanksDeclined: {
		quotes: [1],
		to: 'authors',
		topic: 'thanks',
		names: []
	},
	SubmissionCharged: {
		to: 'authors',
		topic: 'payments',
		names: ['paper', 'venue', 'tokens'],
		keep: { tokens: 'Your share is $3 tokens.' }
	},
	SubmissionChargeNudge: {
		to: 'authors',
		topic: 'payments',
		names: ['charge', 'venue', 'tokens'],
		keep: { tokens: 'The charge is $3 tokens.' }
	},
	SubmissionRefunded: {
		to: 'authors',
		topic: 'payments',
		names: ['paper', 'manuscript', 'tokens']
	},
	SubmissionNeedsEditor: {
		to: 'editors',
		topic: 'assignments',
		names: ['paper', 'venue']
	},
	SubmissionsNeedEditors: {
		to: 'editors',
		topic: 'assignments',
		names: ['number', 'venue']
	},
	SubmissionEditorConflicted: {
		to: 'editors',
		topic: 'assignments',
		names: ['paper', 'venue']
	},
	SubmissionClaimed: {
		to: 'editors',
		topic: 'assignments',
		names: ['paper', 'editor']
	},
	NewOffer: {
		quotes: [5],
		to: 'editors',
		topic: 'assignments',
		names: ['paper', 'role']
	},
	ConflictDeclared: {
		to: 'editors',
		topic: 'assignments',
		names: ['paper']
	},
	SubmissionIDChanged: {
		to: 'editors',
		topic: 'assignments',
		names: ['paper', 'editor', 'old ID', 'new ID']
	},
	SubmissionsReady: {
		to: 'editors',
		topic: 'assignments',
		names: ['number', 'venue']
	},
	UnmatchedNameJoined: {
		to: 'editors',
		topic: 'assignments',
		names: ['scholar', 'venue', null, null, 'matches']
	},
	NewVolunteer: {
		to: 'editors',
		topic: 'volunteering',
		names: ['volunteer', 'role', 'venue', null, null, 'top role']
	},
	InviteAccepted: {
		to: 'editors',
		topic: 'volunteering',
		names: ['volunteer', 'role', 'venue']
	},
	InviteDeclined: {
		to: 'editors',
		topic: 'volunteering',
		names: ['volunteer', 'role', 'venue']
	},
	VolunteerPaused: {
		to: 'editors',
		topic: 'volunteering',
		names: ['volunteer', 'role', 'venue']
	},
	VolunteerResumed: {
		to: 'editors',
		topic: 'volunteering',
		names: ['volunteer', 'role', 'venue']
	},
	CompensationRequested: {
		quotes: [3],
		to: 'editors',
		topic: 'payments',
		names: [null, null, null, 'scholar', 'role', 'paper', 'approving role'],
		also: ['CompensationRequestedToEditors', 'CompensationRequestedToAdmins']
	},
	CompensationPending: {
		to: 'editors',
		topic: 'payments',
		names: [null, 'venue']
	},
	TransactionApproved: {
		to: 'editors',
		topic: 'payments',
		names: ['purpose', 'tokens', 'currency', 'approver', null],
		links: { approver: { to: 'mail', arg: 5 } },
		keep: { tokens: 'It was for $2 $3 tokens.' }
	},
	TransactionDeclinedVenue: {
		quotes: [7],
		to: 'editors',
		topic: 'payments',
		names: ['purpose', 'tokens', 'currency', 'venue', 'decliner', null],
		links: { decliner: { to: 'mail', arg: 6 } },
		keep: { tokens: 'It was for $2 $3 tokens.' }
	},
	TokensMinted: {
		to: 'editors',
		topic: 'payments',
		names: ['tokens', 'currency', 'venue'],
		keep: { tokens: '$1 $2 tokens were minted.' }
	},
	VenueOutOfTokens: {
		to: 'editors',
		topic: 'payments',
		names: ['tokens', 'role', 'shortfall', null, 'venue'],
		keep: { shortfall: 'The venue is short $3 tokens.' }
	},
	ThanksPendingReview: {
		to: 'editors',
		topic: 'thanks',
		names: []
	},
	VenueAdminAdded: {
		to: 'editors',
		topic: 'venue',
		names: ['venue']
	},
	VenueAdminRemoved: {
		to: 'editors',
		topic: 'venue',
		names: ['venue']
	},
	VenueDeactivated: {
		quotes: [3],
		to: 'editors',
		topic: 'venue',
		names: ['venue']
	},
	VenueReactivated: {
		to: 'editors',
		topic: 'venue',
		names: ['venue']
	},
	VenueAddressChanged: {
		to: 'editors',
		topic: 'venue',
		names: ['venue', 'new address', 'old address']
	}
} satisfies Partial<Record<EmailType, VenueEmail>>;

export type VenueEmailType = keyof typeof VenueEmails;

export const isVenueEmail = (key: string): key is VenueEmailType => Object.hasOwn(VenueEmails, key);

/** Every event with a wording a venue can change, and whose wording that is. */
export const VenueEmailEvents: { event: EmailType; template: VenueEmailType }[] = Object.keys(
	VenueEmails
)
	.filter(isVenueEmail)
	.flatMap((template) => {
		const { also = [] }: VenueEmail = VenueEmails[template];
		return [template, ...also].map((event) => ({ event, template }));
	});

export function venueEmailFor(event: string): VenueEmailType | undefined {
	return VenueEmailEvents.find((row) => row.event === event)?.template;
}

/** Whether a paragraph of `event` stays as it is when a venue words the rest. */
export function isFixed(event: EmailType, paragraph: string): boolean {
	const template = venueEmailFor(event);
	// What only this version of a shared wording says.
	if (template !== undefined && template !== event)
		return isFixed(template, paragraph) || !Emails[template].paragraphs.includes(paragraph);
	const { omitWhenBlank = [] }: Email = Emails[event];
	if (template !== undefined) {
		// Said only if the venue's wording leaves its name out, so it's the venue's to move.
		const { keep = {} }: VenueEmail = VenueEmails[template];
		if (Object.values(keep).includes(paragraph)) return false;
	}
	return (
		paragraph.startsWith(FIXED) ||
		paragraph.startsWith('<rr-button') ||
		// Sent to some and not others, such as what became of their tokens.
		[...paragraph.matchAll(/\$(\d+)/g)].some((match) => omitWhenBlank.includes(Number(match[1])))
	);
}

/** A subject and a Markdown message, with names such as `{paper}` where values go. */
export type Wording = { subject: string; body: string };

/** Our own wording of an email, as a venue would write it. */
export function defaultWording(template: VenueEmailType, paymentFree = false): Wording {
	const { names }: VenueEmail = VenueEmails[template];
	const { subject, paragraphs, unpaidParagraphs }: Email = Emails[template];
	const named = (text: string) =>
		text
			// A name that links somewhere carries its link with it (`links`).
			.replace(/<a href="[^"]*">(\$\d+)<\/a>/g, '$1')
			.replace(/<\/?strong>/g, '**')
			.replace(/\$(\d+)/g, (_, digits) => `{${names[Number(digits) - 1]}}`);
	return {
		subject: named(subject),
		body: named(
			((paymentFree && unpaidParagraphs) || paragraphs)
				.filter((paragraph) => !isFixed(template, paragraph))
				.join('\n\n')
		)
	};
}

/** The names a venue can use in an email's wording. */
export function namesIn(template: VenueEmailType): string[] {
	const { names }: VenueEmail = VenueEmails[template];
	const own = names.filter((name) => name !== null);
	return own.includes('venue') ? own : [...own, 'venue'];
}

/** What looks like a name in this text and isn't one, so would be sent as written. */
export function unknownNames(template: VenueEmailType, text: string): string[] {
	const known = namesIn(template);
	return [...new Set([...text.matchAll(/\{([^{}\n]*)\}/g)].map((match) => match[1]))].filter(
		(name) => !known.includes(name)
	);
}

/** The `optional` keys as a value, for rendering one control per silenceable notice. */
export const OptionalEmails = (Object.keys(Emails) as EmailType[]).filter(
	(key) => 'optional' in Emails[key]
) as OptionalEmailType[];

/**
 * The preference key governing a template, or undefined if the template is consequential and
 * cannot be silenced.
 *
 * This is the function the whole registry exists to answer, and the reason the `optional` mark
 * is worth anything: every producer used to be responsible for consulting
 * `public.notification_settings` itself (and exactly one of them ever did). The SQL seeds
 * below are generated from this, so the database answers it the same way.
 */
export function preferenceFor(event: EmailType): OptionalEmailType | undefined {
	const email = Emails[event] as Email;
	if (email.silencedBy) return preferenceFor(email.silencedBy as EmailType);
	return 'optional' in email ? (event as OptionalEmailType) : undefined;
}

/** Whether a preference is on for a scholar who has never expressed an opinion about it. */
export function defaultFor(preference: OptionalEmailType): boolean {
	return (Emails[preference] as Email).defaultOn !== false;
}

/**
 * Every silenceable template paired with the preference that governs it -- the exact contents
 * of `public.optional_emails`. Exported so a unit test can assert the seeded table matches,
 * because the database reading a stale copy of this map would silently send mail a scholar
 * turned off.
 */
export const EmailPreferences: { event: EmailType; preference: OptionalEmailType }[] = (
	Object.keys(Emails) as EmailType[]
)
	.map((event) => ({ event, preference: preferenceFor(event) }))
	.filter((row): row is { event: EmailType; preference: OptionalEmailType } => !!row.preference);

/**
 * The controls to render, grouped and ordered for the profile. Derived rather than listed, so
 * a template marked `optional` appears without anyone editing a second place.
 */
export const NotificationPreferences = NotificationSectionKeys.map((section) => ({
	section,
	preferences: OptionalEmails.filter((key) => (Emails[key] as Email).section === section)
}));

/**
 * Escape a value for safe inclusion in HTML. The message bodies are later
 * wrapped in a branded HTML shell (supabase/functions/_shared/emailShell.ts)
 * before being sent, and the templates themselves embed intentional markup
 * (<a>, <strong>). Argument values, however, can carry user-supplied content
 * (venue titles, decline reasons, etc.), so we escape them at substitution time
 * so they render as text rather than markup.
 */
function escapeArg(value: string): string {
	return value
		.replace(/&/g, '&amp;')
		.replace(/</g, '&lt;')
		.replace(/>/g, '&gt;')
		.replace(/"/g, '&quot;')
		.replace(/'/g, '&#39;');
}

/**
 * Neutralize URL schemes so an argument cannot become a clickable link.
 *
 * Escaping alone is not enough: `paragraphsToHtml`
 * (supabase/functions/_shared/emailShell.ts) auto-links bare `https://` text when the
 * body is rendered, and no character in a URL needs escaping — so an argument carrying
 * `https://example.invalid` would arrive as a real anchor inside genuinely branded mail
 * from notifications@reciprocal.reviews. Since argument values can originate from
 * scholar-supplied content (venue titles, decline reasons, notes), that is a phishing
 * vector regardless of who is allowed to send.
 *
 * `https://x` becomes `https[:]//x` — the auto-link pattern requires a literal `://`, so
 * the text renders visibly but inertly. Templates opt specific positions out via
 * `urlArgs` when the argument is a server-generated link.
 */
export function defangURLs(value: string): string {
	return value.replace(/\b(https?|ftp):\/\//gi, '$1[:]//');
}

/**
 * The digest list a VolunteerDigest carries: exactly what public.volunteer_digest_candidates returns
 * in its `digest` column, already ranked and capped (supabase/schemas/volunteer_digests.sql).
 */
export type VolunteerDigestPayload = {
	groups: {
		venue: string;
		path: string;
		role: string;
		items: { title: string; matches: string[] }[];
		more: number;
	}[];
};

/** A slug or a uuid -- what `coalesce(slug, id::text)` can produce, and nothing that could
 * climb out of the path it is placed in. */
const VENUE_PATH = /^[a-z0-9-]+$/;

function isCount(value: unknown): value is number {
	return typeof value === 'number' && Number.isInteger(value) && value >= 0;
}

/**
 * Render a digest payload as body text: one block per venue and role, one line per submission,
 * and the link to volunteer. Throws on anything malformed, so a bad payload fails delivery visibly
 * (the `resend` function answers 400 and the row is marked failed) instead of mailing
 * something half-rendered.
 *
 * Every string in the payload came from a scholar -- venue and role names, titles, expertise
 * keywords -- so each is escaped and defanged exactly as an ordinary argument would be. Only
 * the link is built here, from the origin and a path checked against VENUE_PATH.
 */
export function formatVolunteerDigest(json: string, base: string): string {
	const payload = JSON.parse(json) as VolunteerDigestPayload;
	const text = (value: unknown) => {
		if (typeof value !== 'string') throw new Error('VolunteerDigest: expected a string');
		return defangURLs(escapeArg(value));
	};
	if (!payload || !Array.isArray(payload.groups) || payload.groups.length === 0)
		throw new Error('VolunteerDigest: no groups');

	return payload.groups
		.map((group) => {
			if (typeof group.path !== 'string' || !VENUE_PATH.test(group.path))
				throw new Error('VolunteerDigest: bad venue path');
			if (!isCount(group.more) || !Array.isArray(group.items))
				throw new Error('VolunteerDigest: bad group');
			const lines = group.items.map((item) => {
				if (!Array.isArray(item.matches)) throw new Error('VolunteerDigest: bad item');
				// A title is one line whatever its author typed, or it would split the list.
				const title =
					item.title === '' ? 'Untitled submission' : text(item.title.replace(/\s+/g, ' '));
				const matches =
					item.matches.length > 0 ? ` (matches ${item.matches.map(text).join(', ')})` : '';
				return `• ${title}${matches}`;
			});
			// Blocks, not lines: the shell renders the bullets as a real list and the link as a
			// button (see paragraphsToHtml), so the call to action stays visible below a long list.
			// A venue's title and a role's name can both be blank (each defaults to ''), which
			// would leave "Offer at" pointing at nothing, so each falls back to plain words.
			const venue =
				typeof group.venue === 'string' && group.venue.trim() !== ''
					? text(group.venue.trim())
					: 'this venue';
			const role =
				typeof group.role === 'string' && group.role.trim() !== ''
					? ` · ${text(group.role.trim())}`
					: '';
			return [
				`<strong>${venue}</strong>${role}`,
				lines.join('\n'),
				...(group.more > 0 ? [`…and ${group.more} more on the submissions page.`] : []),
				`<rr-button href="${base}/venue/${group.path}/submissions">Volunteer at ${venue}</rr-button>`
			].join('\n\n');
		})
		.join('\n\n');
}

/**
 * A submission as its readers know it: the manuscript ID their venue's reviewing system uses,
 * then its title. Either can be missing from an imported submission, and a title is one line
 * whatever its author typed.
 */
export function submissionLabel(externalid: string, title: string): string {
	const parts = [externalid, title].map((part) => part.replace(/\s+/g, ' ').trim());
	return parts.filter((part) => part !== '').join(': ') || 'Untitled submission';
}

/** How many submissions one list in a CompensationPending reminder names. */
export const COMPENSATION_LIST_MAX = 10;

/** The submissions behind one of the counts in a CompensationPending reminder. */
export type CompensationListPayload = {
	/** The venue's path segment. */
	path: string;
	items: {
		/** The submission's own id, which its page is reached by. */
		id: string;
		externalid: string;
		title: string;
		requests: { scholar: string; role: string }[];
	}[];
	/** How many more submissions there are than `items` names. */
	more: number;
};

function isRecord(value: unknown): value is Record<string, unknown> {
	return typeof value === 'object' && value !== null;
}

function isCompensationItem(value: unknown): value is CompensationListPayload['items'][number] {
	return (
		isRecord(value) &&
		typeof value.id === 'string' &&
		// The same shape as a venue path: nothing that could climb out of the URL.
		VENUE_PATH.test(value.id) &&
		typeof value.externalid === 'string' &&
		typeof value.title === 'string' &&
		Array.isArray(value.requests) &&
		value.requests.every(
			(request) =>
				isRecord(request) && typeof request.scholar === 'string' && typeof request.role === 'string'
		)
	);
}

function isCompensationList(value: unknown): value is CompensationListPayload {
	return (
		isRecord(value) &&
		typeof value.path === 'string' &&
		VENUE_PATH.test(value.path) &&
		isCount(value.more) &&
		Array.isArray(value.items) &&
		value.items.length > 0 &&
		value.items.every(isCompensationItem)
	);
}

/**
 * Render a compensation list as body text: each submission, who is asking and for which role,
 * and a button to its page, where the request can be answered. Like formatVolunteerDigest, it
 * throws on a malformed payload so delivery fails visibly, and escapes and defangs every
 * scholar-supplied string.
 */
export function formatCompensationList(json: string, base: string): string {
	const payload: unknown = JSON.parse(json);
	if (!isCompensationList(payload)) throw new Error('CompensationPending: bad list');
	const text = (value: string) => defangURLs(escapeArg(value));

	return [
		...payload.items.flatMap((item) => {
			const requests = item.requests.map(
				// A scholar who has not given a name yet, as in the request email.
				({ scholar, role }) => `${text(scholar.trim() || 'A scholar')} (${text(role)})`
			);
			const name = item.externalid.trim() === '' ? 'the submission' : text(item.externalid.trim());
			return [
				`<strong>${text(submissionLabel(item.externalid, item.title))}</strong>` +
					(requests.length > 0 ? `\nRequested by ${requests.join(', ')}` : ''),
				`<rr-button href="${base}/venue/${payload.path}/submission/${item.id}">Open ${name}</rr-button>`
			];
		}),
		...(payload.more > 0 ? [`…and ${payload.more} more on the submissions page.`] : [])
	].join('\n\n');
}

/**
 * Where a recipient of this event can turn it off, or undefined when they can't: the event is
 * consequential, or the mail has no scholar to point at (a steward notice, a proposal's editors).
 *
 * Goes through /login with a return path, because the controls only render on the scholar's
 * own profile while signed in, and mail is often read where the reader isn't. The anchor is the
 * section of the GOVERNING preference, so a template silenced by another lands on the control
 * that actually silences it.
 */
export function settingsUrlFor(
	event: string,
	scholar: string | null | undefined,
	origin: string = DEFAULT_ORIGIN
): string | undefined {
	if (!scholar || !(event in Emails)) return undefined;
	const preference = preferenceFor(event as EmailType);
	if (!preference) return undefined;
	const section = (Emails[preference] as Email).section;
	const base = (origin || DEFAULT_ORIGIN).replace(/\/+$/, '');
	return signInUrl(base, `/scholar/${encodeURIComponent(scholar)}#notifications-${section}`);
}

/** A link that signs the reader in, if they aren't already, and then takes them to `next` -- a
 * path on this site. The login page sends a reader who is already signed in straight on. */
export function signInUrl(base: string, next: string): string {
	return `${base}/login?next=${encodeURIComponent(next)}`;
}

/**
 * Paths a reader can use without signing in, so a button to one is left as it is. Mirrors the
 * public prefixes in src/lib/auth/requiresAuth.ts, which an edge function cannot import; a unit
 * test holds the two together. `/verify` matters most: the email-verification link has to work
 * from a signed-out inbox.
 */
export const PUBLIC_PATHS = [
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

/** An invitation to review by an emailed link, which its reader can decline without an account.
 * An invitation to an account has the same address with an id in it, and does need one. */
const EMAILED_INVITATION = /^\/invitation\/[0-9a-f]{64}$/;

/**
 * Send every button that leads into the application through sign-in (#191). Nearly every page
 * an email points at -- a submission, a venue's transactions, the reader's own profile with the
 * invitation to accept on it -- shows nothing useful to someone signed out, and mail is often
 * read where the reader isn't signed in: the button looked broken. Done here, over the rendered
 * message, rather than in each template, so a new template cannot forget it; the digest's buttons
 * are built at send time and pass through here too.
 */
function throughSignIn(message: string, base: string): string {
	return message.replace(/<rr-button href="([^"]*)">/g, (button, href: string) => {
		if (!href.startsWith(`${base}/`)) return button;
		const path = href.slice(base.length);
		const bare = path.replace(/[?#].*$/, '');
		if (
			EMAILED_INVITATION.test(bare) ||
			PUBLIC_PATHS.some((prefix) => bare === prefix || bare.startsWith(`${prefix}/`))
		)
			return button;
		return `<rr-button href="${signInUrl(base, path)}">`;
	});
}

/** Where the application lives, when the caller doesn't say. Production, so a
 * project that never configured the `site_url` vault secret keeps sending the
 * links it always sent. */
export const DEFAULT_ORIGIN = 'https://reciprocal.reviews';

/**
 * The venue a message is about, as its row reads when the message is sent. Never from whoever
 * queued the message: `reviewSystemURL` becomes a link in branded mail.
 */
export type EmailContext = {
	venue?: string;
	reviewSystemURL?: string;
	/** Whether the venue pays nothing for reviewing. */
	paymentFree?: boolean;
};

/** The same rule as the database's venues_review_system_url_check. */
const REVIEW_SYSTEM_URL = /^https?:\/\/[^\s()<>"'`\\]+$/;

/** A paragraph that begins `{present:N}` is sent only when argument N has a value, and one
 * that begins `{blank:N}` only when it is blank: a choice between two wordings, where
 * `omitWhenBlank` can only leave one out. */
const CONDITION = /\{(present|blank):(\d+)\}/g;

const FIXED = '{fixed}';

export function renderEmail(
	template: EmailType,
	args: string[],
	origin: string = DEFAULT_ORIGIN,
	context: EmailContext = {},
	/** Which paragraphs to include. All of them, unless a venue words some itself. */
	choose: (paragraphs: string[]) => string[] = (paragraphs) => paragraphs
): { subject: string; message: string } {
	// Get the email template.
	const email: Email = Emails[template];
	const urlArgs = new Set<number>(email.urlArgs ?? []);
	const digestArg = email.digestArg;
	const compensationListArgs = new Set<number>(email.compensationListArgs ?? []);
	const blank = new Set(
		(email.omitWhenBlank ?? []).filter((n) => (args[n - 1] ?? '').trim() === '')
	);
	const system = REVIEW_SYSTEM_URL.test(context.reviewSystemURL ?? '')
		? context.reviewSystemURL
		: undefined;
	const body = (context.paymentFree && email.unpaidParagraphs) || email.paragraphs;
	const paragraphs = choose(body)
		.filter(
			(paragraph) =>
				(system !== undefined || !paragraph.includes('{system}')) &&
				![...paragraph.matchAll(/\$(\d+)/g)].some((match) => blank.has(Number(match[1]))) &&
				[...paragraph.matchAll(CONDITION)].every(
					([, when, n]) => ((args[Number(n) - 1] ?? '').trim() === '') === (when === 'blank')
				)
		)
		.map((paragraph) => paragraph.replace(CONDITION, '').replace(FIXED, ''));

	// The origin is substituted into the template text, NOT passed through the
	// argument path: every argument has its URL scheme defanged unless the
	// template declares that position trusted, so an origin arriving as an
	// argument would render as `https[:]//…` and the links would all be dead.
	// It comes from the database (the `site_url` vault secret), never from a
	// caller, which is what makes putting it directly into the prose safe.
	const base = (origin || DEFAULT_ORIGIN).replace(/\/+$/, '');

	// Substitute every `$n` in one pass. A single pass (rather than one `replace` per
	// argument) matters twice over: `String.replace` with a string needle replaces only
	// the FIRST occurrence, so a template mentioning `$1` twice would keep a literal
	// placeholder; and replacing `$1` before `$10` would corrupt the longer placeholder.
	// An unknown `$n` is left as written rather than becoming "undefined".
	// The venue's name and address go in the same pass, so neither can smuggle in a `$n`.
	const substitute = (text: string, transform: (value: string, position: number) => string) =>
		text.replace(/\$(\d+)|\{venue\}|\{system\}/g, (placeholder, digits) => {
			if (placeholder === '{venue}')
				return defangURLs(escapeArg(context.venue?.trim() || 'the venue'));
			if (placeholder === '{system}') return escapeArg(system ?? '');
			const index = Number(digits) - 1;
			return index >= 0 && index < args.length
				? transform(args[index], Number(digits))
				: placeholder;
		});

	// The message is rendered as branded HTML at send time, so its args are HTML-escaped
	// and have their URL schemes defanged unless the template declares that position as a
	// trusted link. The subject is a plain-text email header — never linkified — so its
	// args are substituted raw.
	// Resolve {origin} in the template BEFORE arguments are substituted, so an
	// argument value that happens to contain the literal text isn't expanded.
	const subject = substitute(email.subject.replaceAll('{origin}', base), (value) => value);
	const message = throughSignIn(
		substitute(paragraphs.join('\n\n').replaceAll('{origin}', base), (value, position) =>
			position === digestArg
				? formatVolunteerDigest(value, base)
				: compensationListArgs.has(position)
					? formatCompensationList(value, base)
					: urlArgs.has(position)
						? escapeArg(value)
						: defangURLs(escapeArg(value))
		),
		base
	);

	// The "automated email" footer is added by the branded shell at send time
	// (supabase/functions/_shared/emailShell.ts), so it isn't appended here.

	return { subject, message };
}
