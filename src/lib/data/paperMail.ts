import type { ScholarID, SubmissionID } from '#data/types.js';
import type { LocaleText } from '#lib/locales/Locale.js';
import type { EmailVenue } from '../../email/emailShell';
import {
	defaultWording,
	isVenueEmail,
	venueEmailFor,
	type EmailType,
	type VenueEmailType,
	type Wording
} from '../../email/templates';
import { emailDay } from './invitation';

/** What someone needs to see, and change, the emails they are about to send about a paper. */
export type PaperMail = {
	/** The venue's own wording of any it changed */
	wordings: { template: string; subject: string; body: string }[];
	/** Where replies go */
	replyTo: string[];
	/** Whether the venue pays nothing, when our own wording leaves pay out */
	paymentFree?: boolean;
};

/** An email about to be sent, with its details in the order it takes them. */
export type Notice = {
	event: EmailType;
	args: string[];
	/** What it is about, and who it goes to, for finding out whether it would reach anyone: see
	 * CRUD.emailReaches. Left out for emails that always do. */
	about?: string;
	to?: ScholarID[];
	/** How many people get it with details of their own, when `args` has only the first one's */
	each?: number;
	/** How many people get exactly this */
	all?: number;
	/** How many of it are sent, each with details of its own, when one person may get several */
	copies?: number;
};

/** Emails someone reworded, by whose wording it is. */
export type EmailMessages = Partial<Record<VenueEmailType, Wording>>;

/** How the venue words an email: its own way, or ours. */
export function usualWording(mail: PaperMail, template: VenueEmailType): Wording {
	const row = mail.wordings.find((row) => row.template === template);
	return row
		? { subject: row.subject, body: row.body }
		: defaultWording(template, mail.paymentFree);
}

/** The changed wording of one email, if it was changed. */
export function messageFor(messages: EmailMessages, event: EmailType): Wording | undefined {
	const template = venueEmailFor(event);
	return template === undefined ? undefined : messages[template];
}

/** Only this email's change, for an action whose steps each take only their own. */
export function only(messages: EmailMessages, template: EmailType): EmailMessages {
	const name = venueEmailFor(template);
	const message = messageFor(messages, template);
	return name === undefined || message === undefined ? {} : { [name]: message };
}

/** The emails that differ from how the venue words them, which is all that is sent along. */
export function changedMessages(mail: PaperMail, messages: EmailMessages): EmailMessages {
	const changed: EmailMessages = {};
	for (const template of Object.keys(messages).filter(isVenueEmail)) {
		const message = messages[template];
		const usual = usualWording(mail, template);
		if (message && (message.subject !== usual.subject || message.body !== usual.body))
			changed[template] = { subject: message.subject, body: message.body };
	}
	return changed;
}

/** The database's limits, in public._checked_message and on public.venue_email_templates. */
const fits = (value: string, most: number) =>
	value.trim().length > 0 && value.trim().length <= most;
export const validSubject = (value: string) =>
	fits(value, 200) ? undefined : (l: LocaleText) => l.view.venueEmails.field.subject.invalid;
export const validBody = (value: string) =>
	fits(value, 10000) ? undefined : (l: LocaleText) => l.view.venueEmails.field.body.invalid;

/** Whether every reworded email can be sent. */
export function messagesReady(messages: EmailMessages): boolean {
	return Object.values(messages).every(
		({ subject, body }) => validSubject(subject) === undefined && validBody(body) === undefined
	);
}

/** One notice for each wording, since several people may get the same one. */
export function byTemplate(notices: Notice[]): { template: VenueEmailType; notice: Notice }[] {
	const found = new Map<VenueEmailType, Notice>();
	for (const notice of notices) {
		const template = venueEmailFor(notice.event);
		if (template !== undefined && !found.has(template)) found.set(template, notice);
	}
	return [...found].map(([template, notice]) => ({ template, notice }));
}

/** A wording read back from the database, or null if there is none. */
export function readWording(value: unknown): Wording | null {
	return typeof value === 'object' &&
		value !== null &&
		'subject' in value &&
		'body' in value &&
		typeof value.subject === 'string' &&
		typeof value.body === 'string'
		? { subject: value.subject, body: value.body }
		: null;
}

/** What a paper's emails take: its title and venue, and where the site is. */
export type PaperNames = { paper: string; venue: string; origin: string };

/** The emails each action sends, as the database fills them in. */
export const invitationNotice = (
	event: 'ReviewInvited' | 'ReviewReminder',
	{ paper, venue, origin }: PaperNames,
	role: string,
	byEmail: boolean,
	due: string,
	reply: string
): Notice => ({
	event: byEmail ? `${event}ByEmail` : event,
	args: [paper, venue, role, origin, emailDay(due), emailDay(reply)]
});
export const cancelledNotice = ({ paper, venue }: PaperNames, role: string): Notice => ({
	event: 'ReviewInvitationCancelled',
	args: [paper, venue, role]
});
export const removedNotice = ({ paper, venue }: PaperNames, role: string): Notice => ({
	event: 'RemovedFromPaper',
	args: [paper, venue, role]
});
export const dueNotice = (
	event: 'DueDateChanged' | 'ExtensionDeclined' | 'ReviewDueSoon' | 'ReviewOverdue',
	{ paper, venue }: PaperNames,
	role: string,
	due: string
): Notice => ({ event, args: [paper, venue, role, emailDay(due), '', ''] });
/** Asking someone to improve their review. */
export const returnedReviewNotice = ({ paper, venue }: PaperNames, due: string): Notice => ({
	event: 'ReviewReturned',
	args: [paper, venue, '', '', '', emailDay(due)]
});
/** Withholding someone's review: what they are paid for it, that they aren't, that they already were,
 * or null at a venue that pays nobody. */
export const withheldReviewNotice = (
	{ paper, venue }: PaperNames,
	review: string,
	pay: number | 'unpaid' | 'already' | null
): Notice => ({
	event: 'ReviewWithheld',
	args: [
		paper,
		venue,
		'',
		'',
		review,
		typeof pay === 'number' ? pay.toString() : '',
		pay === 'unpaid' ? venue : '',
		pay === 'already' ? venue : ''
	]
});
export const offerNotice = ({ paper }: PaperNames, role: string): Notice => ({
	event: 'ReviewOfferAccepted',
	args: [paper, role, '', '']
});
export const authorsNotice = (
	event:
		| 'PaperReturned'
		| 'PaperRejected'
		| 'AuthorChangeApproved'
		| 'AuthorChangeDeclined'
		| 'AuthorRemoved'
		| 'NewFilesAllowed',
	{ paper, venue }: PaperNames
): Notice => ({ event, args: [paper, venue, '', '', '', '', ''] });
export const listedNotice = ({ paper, venue }: PaperNames, proposer: string): Notice => ({
	event: 'AuthorListed',
	args: [paper, venue, '', '', proposer, '', '']
});
export const authorInvitedNotice = (
	{ paper, venue, origin }: PaperNames,
	submitter: string
): Notice => ({ event: 'AuthorInvited', args: [origin, paper, venue, submitter] });

/** Someone acting on a paper, as its emails name them. */
export type Actor = { name: string; email: string };
/** What the emails about work on any paper take: the paper, its ID and page, and who is acting. */
export type PaperWork = {
	id: SubmissionID;
	title: string;
	/** Its manuscript ID and title */
	label: string;
	venue: string;
	/** The venue's part of its address */
	path: string;
	by: Actor;
};

export const assignedNotice = (paper: PaperWork, role: string, to: ScholarID): Notice => ({
	event: 'AssignmentApproved',
	args: [paper.by.name, paper.by.email, role, paper.path, paper.id, paper.label],
	about: paper.id,
	to: [to]
});
export const unassignedNotice = (paper: PaperWork, role: string, to: ScholarID): Notice => ({
	event: 'AssignmentRemoved',
	args: [paper.by.name, paper.by.email, role, paper.path, paper.id],
	about: paper.id,
	to: [to]
});
/** Declining an offer, or a request to be paid, for a reason. */
export const declinedNotice = (
	event: 'OfferDeclined' | 'ClaimDeclined',
	paper: PaperWork,
	role: string,
	to: ScholarID,
	reason: string
): Notice => ({
	event,
	args: [paper.by.name, paper.by.email, role, paper.title, reason, paper.path, paper.id],
	about: paper.id,
	to: [to]
});

/** What releasing a decision sends: to the paper's authors, to those who reviewed it, and to anyone
 * who hadn't. */
export const decisionNotices = (
	paper: PaperWork,
	decision: string,
	reviewed: number,
	unsubmitted: number,
	paysReviewers: boolean,
	/** Whether someone else closes the paper out, and so has to be told */
	othersClose: boolean
): Notice[] => {
	const about = [paper.title, paper.venue, paper.path, paper.id];
	return [
		{ event: 'DecisionReleased', args: about },
		...(reviewed === 0
			? []
			: [{ event: 'DecisionToReviewer' as const, args: [...about, decision], all: reviewed }]),
		...(unsubmitted === 0
			? []
			: [
					{
						event: 'ReviewNotNeeded' as const,
						args: [paper.title, paper.venue, paysReviewers ? paper.venue : ''],
						all: unsubmitted
					}
				]),
		...(othersClose ? [{ event: 'DecisionToClose' as const, args: about }] : [])
	];
};
/** What correcting a decision sends. */
export const correctionNotices = (
	paper: PaperWork,
	/** The new decision, if it isn't the one they were told, and how many reviewers to tell */
	changed: { decision: string; reviewed: number } | null,
	/** Whether someone else edits the paper */
	othersEdit: boolean
): Notice[] => {
	const about = [paper.title, paper.venue, paper.path, paper.id];
	return [
		{ event: 'DecisionCorrected', args: about },
		...(changed === null || changed.reviewed === 0
			? []
			: [
					{
						event: 'DecisionChanged' as const,
						args: [...about, changed.decision],
						all: changed.reviewed
					}
				]),
		...(othersEdit ? [{ event: 'DecisionCorrectedByOther' as const, args: about }] : [])
	];
};
export const recommendedNotice = (paper: PaperWork): Notice => ({
	event: 'DecisionRecommended',
	args: [paper.title, paper.venue, paper.path, paper.id]
});

/** Someone's work, and what it pays. */
export type Payment = { scholar: ScholarID; role: string; amount: number };
/** Everyone paid, in one notice since they share its wording. */
export const paidNotice = (paper: PaperWork, payments: Payment[]): Notice[] =>
	payments.length === 0
		? []
		: [
				{
					event: 'WorkCompensated',
					args: [payments[0].role, payments[0].amount.toString(), paper.path, paper.id],
					about: paper.id,
					to: payments.map(({ scholar }) => scholar),
					each: payments.length
				}
			];
/** What closing a paper sends: to whoever is paid, whoever is removed, and its authors. */
export const closingNotices = (
	paper: PaperWork,
	payments: Payment[],
	removed: Omit<Payment, 'amount'>[],
	authors: ScholarID[]
): Notice[] => [
	...paidNotice(paper, payments),
	...(removed.length === 0
		? []
		: [
				{
					event: 'AssignmentClosedUnpaid' as const,
					args: [
						paper.by.name,
						paper.by.email,
						removed[0].role,
						paper.title,
						paper.venue,
						paper.path
					],
					about: paper.id,
					to: removed.map(({ scholar }) => scholar),
					each: removed.length
				}
			]),
	...(authors.length === 0
		? []
		: [
				{
					event: 'SubmissionDone' as const,
					args: [paper.title, paper.venue, paper.path, paper.id],
					about: paper.id,
					to: authors
				}
			])
];
export const refundedNotice = (
	paper: PaperWork,
	externalID: string,
	payments: Omit<Payment, 'role'>[]
): Notice[] =>
	payments.length === 0
		? []
		: [
				{
					event: 'SubmissionRefunded',
					args: [
						paper.title.trim() || 'a submission',
						externalID,
						payments[0].amount.toString(),
						paper.path
					],
					about: paper.id,
					to: payments.map(({ scholar }) => scholar),
					each: payments.length
				}
			];

/** What answering a thank-you note sends. */
export const thanksNotices = (
	note: { id: string; message: string },
	paper: PaperWork,
	/** Why it is declined, or undefined to approve it */
	reason?: string
): Notice[] =>
	reason === undefined
		? [
				{ event: 'ThanksReceived', args: [note.message, paper.path, paper.id], about: note.id },
				{ event: 'ThanksShared', args: [paper.path, paper.id], about: note.id }
			]
		: [{ event: 'ThanksDeclined', args: [reason, paper.path, paper.id], about: note.id }];

/** Reminding someone of a charge they haven't answered. */
export const chargeNotice = (
	charge: { id: string; purpose: string; amount: number },
	venue: string,
	payer: ScholarID
): Notice => ({
	event: 'SubmissionChargeNudge',
	args: [charge.purpose, venue, charge.amount.toString(), payer],
	about: charge.id
});

export type { EmailVenue };
