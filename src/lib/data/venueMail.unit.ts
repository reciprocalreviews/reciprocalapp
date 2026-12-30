import { describe, expect, test } from 'vitest';
import { renderEmail, type EmailType } from '../../email/templates';
import {
	addressNotice,
	adminAddedNotice,
	adminRemovedNotice,
	assignedNotices,
	bulkNotices,
	callNotice,
	decidedNotice,
	roleInviteNotice,
	roleNotice,
	statusNotice,
	tally,
	waitingNotice,
	type VenueNames
} from './venueMail';

const venue: VenueNames = {
	id: 'venue-id',
	title: 'A Venue',
	path: 'a-venue',
	by: { name: 'Ada', email: 'ada@example.org' }
};
const role = { id: 'role-id', name: 'Referee' };
const everything = (event: EmailType, args: string[]) => JSON.stringify(renderEmail(event, args));

describe('details land where each email expects them', () => {
	test('being given several submissions names how many, where, and who did it', () => {
		const [notice] = assignedNotices('SubmissionsAssigned', venue, new Map([['a', 3]]));
		const text = everything(notice.event, notice.args);
		for (const part of ['3', 'A Venue', 'a-venue', 'Ada', 'ada@example.org'])
			expect(text).toContain(part);
	});

	test('a role is named, not swapped with its venue', () => {
		expect(roleInviteNotice(venue, role, ['a'])[0].args).toEqual([
			'Referee',
			'a-venue',
			'A Venue',
			'a'
		]);
		expect(roleNotice('RoleDeleted', venue, role, ['a'])[0].args.slice(0, 3)).toEqual([
			'Referee',
			'A Venue',
			'a-venue'
		]);
	});

	test('declining a transaction gives the reason, and approving has none', () => {
		const transaction = { id: 't', creator: 'a', purpose: 'Gift', amount: 2, currency: 'Coin' };
		const declined = decidedNotice(venue, transaction, 'https://example.org/t', 'Too many');
		expect(declined.event).toBe('TransactionDeclinedVenue');
		expect(everything(declined.event, declined.args)).toContain('Too many');
		// Still a decline while the reason is being written.
		expect(decidedNotice(venue, transaction, '', '').event).toBe('TransactionDeclinedVenue');
		expect(decidedNotice(venue, transaction, '').event).toBe('TransactionApproved');
	});

	test('a call without a name or role still reads as a sentence', () => {
		const [notice] = callNotice(
			{ ...venue, by: { name: ' ', email: '' } },
			role,
			undefined,
			'x',
			4
		);
		expect(notice.args.slice(1, 3)).toEqual(['An editor', 'an administrator']);
		expect(notice.all).toBe(4);
	});
});

describe('how many people get it', () => {
	test('each person has their own count of submissions', () => {
		const counts = tally(['a', 'b', 'a']);
		expect([...counts]).toEqual([
			['a', 2],
			['b', 1]
		]);
		const [notice] = assignedNotices('SubmissionsAssigned', venue, counts);
		expect(notice).toMatchObject({ to: ['a', 'b'], each: 2 });
		expect(notice.args[0]).toBe('2');
	});

	test('nobody means no email', () => {
		expect(roleNotice('RoleDeleted', venue, role, [])).toEqual([]);
		expect(roleInviteNotice(venue, role, [])).toEqual([]);
		expect(assignedNotices('SubmissionsAssigned', venue, new Map())).toEqual([]);
		expect(statusNotice(venue, null, [])).toEqual([]);
		expect(waitingNotice(venue, 2, [])).toEqual([]);
		expect(waitingNotice(venue, 0, ['a'])).toEqual([]);
		// The address it already has is not a change.
		expect(addressNotice(venue, 'a-venue', ['a'])).toEqual([]);
	});

	test('opening and closing are different emails', () => {
		expect(statusNotice(venue, null, ['a'])[0].event).toBe('VenueReactivated');
		expect(statusNotice(venue, 'Closed', ['a'])[0].event).toBe('VenueDeactivated');
	});

	test('what the database counted is shown as counted', () => {
		expect(bulkNotices([{ event: 'SubmissionRefunded', count: 3, args: ['x'] }])).toEqual([
			{ event: 'SubmissionRefunded', args: ['x'], copies: 3 }
		]);
	});

	test('becoming an admin, and no longer being one', () => {
		expect(adminAddedNotice(venue)[0].args).toEqual(['A Venue', 'a-venue']);
		expect(adminRemovedNotice(venue, 'a')[0].to).toEqual(['a']);
	});
});
