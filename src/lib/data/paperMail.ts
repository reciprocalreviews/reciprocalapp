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
};

/** An email about to be sent, with its details in the order it takes them. */
export type Notice = { event: EmailType; args: string[] };

/** Emails someone reworded, by whose wording it is. */
export type EmailMessages = Partial<Record<VenueEmailType, Wording>>;

/** How the venue words an email: its own way, or ours. */
export function usualWording(mail: PaperMail, template: VenueEmailType): Wording {
	const row = mail.wordings.find((row) => row.template === template);
	return row ? { subject: row.subject, body: row.body } : defaultWording(template);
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
	event: 'DueDateChanged' | 'ExtensionDeclined',
	{ paper, venue }: PaperNames,
	role: string,
	due: string
): Notice => ({ event, args: [paper, venue, role, emailDay(due), '', ''] });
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

export type { EmailVenue };
