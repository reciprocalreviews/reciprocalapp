import type { RoleID, ScholarID, TransactionID, VenueID } from '#data/types.js';
import type { BulkEmail } from './CRUD.js';
import type { Actor, Notice } from './paperMail.js';

/** What the emails about a venue, rather than about one paper, take. */
export type VenueNames = {
	id: VenueID;
	title: string;
	/** The venue's part of its address */
	path: string;
	by: Actor;
};

/** Everyone gets the same details, or each gets their own. */
const same = (to: ScholarID[]) => ({ to, all: to.length });
const own = (to: ScholarID[]) => ({ to, each: to.length });
/** No email at all, when there is nobody to send it to. */
const unlessNobody = (to: unknown[], notice: Notice): Notice[] => (to.length === 0 ? [] : [notice]);

type RoleName = { id: RoleID; name: string };

export const roleInviteNotice = (venue: VenueNames, role: RoleName, to: ScholarID[]): Notice[] =>
	unlessNobody(to, {
		event: 'RoleInvite',
		args: [role.name, venue.path, venue.title, to[0]],
		about: role.id,
		...same(to)
	});
/** Being added to a role, taken out of it, or the role being deleted. */
export const roleNotice = (
	event: 'RoleEnrolled' | 'RoleRemoved' | 'RoleDeleted' | 'RolePriorityChanged',
	venue: VenueNames,
	role: RoleName,
	to: ScholarID[]
): Notice[] =>
	unlessNobody(to, {
		event,
		args: [role.name, venue.title, venue.path, to[0]],
		about: role.id,
		...same(to)
	});
/** A call for volunteers. The database decides who gets it, and says how many. */
export const callNotice = (
	venue: VenueNames,
	role: RoleName,
	/** What the venue calls whoever is asking, if they hold its top role */
	title: string | undefined,
	note: string,
	count: number
): Notice[] => [
	{
		event: 'CallForVolunteers',
		args: [
			venue.title,
			venue.by.name.trim() || 'An editor',
			title?.trim() || 'an administrator',
			note.trim(),
			role.name.trim() || 'a volunteer',
			venue.path
		],
		all: count
	}
];

/** Being given several submissions at once: how many each person gets. */
export const assignedNotices = (
	event: 'SubmissionsAssigned' | 'SubmissionsAssignedEditor',
	venue: VenueNames,
	counts: Map<ScholarID, number>
): Notice[] => {
	const to = [...counts.keys()];
	return unlessNobody(to, {
		event,
		args: [
			(counts.get(to[0]) ?? 0).toString(),
			venue.title,
			venue.path,
			venue.by.name,
			venue.by.email
		],
		about: venue.id,
		...own(to)
	});
};
/** Tallies how many times each person appears. */
export function tally(people: ScholarID[]): Map<ScholarID, number> {
	const counts = new Map<ScholarID, number>();
	for (const person of people) counts.set(person, (counts.get(person) ?? 0) + 1);
	return counts;
}
export const waitingNotice = (venue: VenueNames, count: number, to: ScholarID[]): Notice[] =>
	count === 0
		? []
		: unlessNobody(to, {
				event: 'SubmissionsNeedEditors',
				args: [count.toString(), venue.title, venue.path],
				about: venue.id,
				...same(to)
			});
/** What a bulk action sends, as the database counted it. */
export const bulkNotices = (emails: BulkEmail[]): Notice[] =>
	emails.map(({ event, args, count }) => ({ event, args, copies: count }));

/** Someone becoming an admin. Who isn't known until the change is made, when they are looked up. */
export const adminAddedNotice = (venue: VenueNames): Notice[] => [
	{ event: 'VenueAdminAdded', args: [venue.title, venue.path] }
];
export const adminRemovedNotice = (venue: VenueNames, admin: ScholarID): Notice[] => [
	{ event: 'VenueAdminRemoved', args: [venue.title], about: venue.id, to: [admin] }
];
/** Closing or opening the venue, to its editors and admins. */
export const statusNotice = (
	venue: VenueNames,
	inactive: string | null,
	to: ScholarID[]
): Notice[] =>
	unlessNobody(to, {
		event: inactive === null ? 'VenueReactivated' : 'VenueDeactivated',
		args: [venue.title, venue.path, inactive ?? ''],
		about: venue.id,
		...same(to)
	});
export const addressNotice = (venue: VenueNames, next: string, to: ScholarID[]): Notice[] =>
	next === venue.path
		? []
		: unlessNobody(to, {
				event: 'VenueAddressChanged',
				args: [venue.title, next, venue.path],
				about: venue.id,
				...same(to)
			});

/** What deciding a transaction tells whoever proposed it. */
export const decidedNotice = (
	venue: VenueNames,
	transaction: {
		id: TransactionID;
		creator: ScholarID;
		purpose: string;
		amount: number;
		currency: string;
	},
	link: string,
	/** Why it is declined, or undefined to approve it */
	reason?: string
): Notice => {
	const about = [transaction.purpose, transaction.amount.toString(), transaction.currency];
	return {
		about: transaction.id,
		to: [transaction.creator],
		...(reason === undefined
			? {
					event: 'TransactionApproved',
					args: [...about, venue.by.name, venue.by.email, link]
				}
			: {
					event: 'TransactionDeclinedVenue',
					args: [...about, venue.title, venue.by.name, venue.by.email, reason, link]
				})
	};
};
