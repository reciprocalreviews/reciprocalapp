import { describe, expect, test } from 'vitest';
import { Emails, defaultWording } from '../../email/templates';
import { renderWording } from '../../email/wording';
import { emailDay } from './invitation';
import {
	authorInvitedNotice,
	authorsNotice,
	byTemplate,
	cancelledNotice,
	changedMessages,
	invitationNotice,
	listedNotice,
	messagesReady,
	offerNotice,
	readWording,
	removedNotice,
	returnedReviewNotice,
	withheldReviewNotice,
	usualWording,
	type PaperMail
} from './paperMail';

const names = { paper: 'A Paper', venue: 'A Venue', origin: 'https://example.org' };
const ours: PaperMail = { wordings: [], replyTo: [] };
const theirs: PaperMail = {
	wordings: [{ template: 'ReviewInvited', subject: 'Please', body: 'Do.' }],
	replyTo: []
};

describe('what is sent along', () => {
	test("an email starts from the venue's wording, or ours", () => {
		expect(usualWording(theirs, 'ReviewInvited')).toEqual({ subject: 'Please', body: 'Do.' });
		expect(usualWording(ours, 'ReviewInvited')).toEqual(defaultWording('ReviewInvited'));
	});

	test('only what was changed goes', () => {
		const same = usualWording(theirs, 'ReviewInvited');
		expect(changedMessages(theirs, { ReviewInvited: same })).toEqual({});
		expect(changedMessages(theirs, {})).toEqual({});
		const mine = { subject: 'Please', body: 'Do it.' };
		expect(changedMessages(theirs, { ReviewInvited: mine, PaperReturned: undefined })).toEqual({
			ReviewInvited: mine
		});
	});

	test('an empty or endless one waits', () => {
		expect(messagesReady({})).toBe(true);
		expect(messagesReady({ PaperReturned: { subject: 'a', body: 'b' } })).toBe(true);
		expect(messagesReady({ PaperReturned: { subject: ' ', body: 'b' } })).toBe(false);
		expect(messagesReady({ PaperReturned: { subject: 'a', body: 'b'.repeat(10001) } })).toBe(false);
	});

	test('a saved wording is read back', () => {
		expect(readWording({ subject: 'a', body: 'b', more: 1 })).toEqual({ subject: 'a', body: 'b' });
		for (const value of [null, 'a', {}, { subject: 'a' }, { subject: 1, body: 'b' }])
			expect(readWording(value)).toBeNull();
	});
});

describe('what is shown', () => {
	const due = '2027-03-15T23:59:59.000Z';
	const reply = '2027-02-01T23:59:59.000Z';
	const all = [
		invitationNotice('ReviewInvited', names, 'Reviewer', false, due, reply),
		invitationNotice('ReviewInvited', names, 'Reviewer', true, due, reply),
		invitationNotice('ReviewReminder', names, 'Reviewer', false, due, reply),
		invitationNotice('ReviewReminder', names, 'Reviewer', true, due, reply),
		cancelledNotice(names, 'Reviewer'),
		removedNotice(names, 'Reviewer'),
		offerNotice(names, 'Reviewer'),
		returnedReviewNotice(names, due),
		withheldReviewNotice(names, 'r', 5),
		withheldReviewNotice(names, '', null),
		authorsNotice('PaperReturned', names),
		authorsNotice('PaperRejected', names),
		authorsNotice('AuthorChangeApproved', names),
		authorsNotice('AuthorChangeDeclined', names),
		authorsNotice('AuthorRemoved', names),
		authorsNotice('NewFilesAllowed', names),
		listedNotice(names, 'Ana'),
		authorInvitedNotice(names, 'Ana')
	];

	test.each(all.map((notice) => [notice.event, notice] as const))(
		'%s has every detail filled in',
		(event, notice) => {
			const [{ template }] = byTemplate([notice]);
			const { subject, bodyHtml } = renderWording(
				event,
				notice.args,
				defaultWording(template),
				names.origin
			);
			expect(subject).toContain('A Paper');
			expect(subject + bodyHtml).not.toMatch(/undefined|\{[a-z ]+\}|\$\d/);
			expect(event in Emails).toBe(true);
		}
	);

	test('withholding a review says one thing about pay, or nothing where nobody is paid', () => {
		const shown = (pay: Parameters<typeof withheldReviewNotice>[2]) => {
			const { event, args } = withheldReviewNotice(names, 'r', pay);
			const { bodyHtml } = renderWording(
				event,
				args,
				defaultWording('ReviewWithheld'),
				names.origin
			);
			return [/You were paid 5/, /A Venue isn't paying/, /already paid you/].map((said) =>
				said.test(bodyHtml)
			);
		};
		expect(shown(5)).toEqual([true, false, false]);
		expect(shown('unpaid')).toEqual([false, true, false]);
		expect(shown('already')).toEqual([false, false, true]);
		expect(shown(null)).toEqual([false, false, false]);
	});

	test('dates read as the database writes them', () => {
		expect(emailDay(due)).toBe('March 15, 2027');
	});

	test('people who get the same email see it once', () => {
		expect(byTemplate([all[0], all[1], all[4]]).map(({ template }) => template)).toEqual([
			'ReviewInvited',
			'ReviewInvitationCancelled'
		]);
	});
});
