/** Whether a key in an invitation's address is an emailed link's secret, rather than the id of an
 * invitation to an account. */
export function isEmailedKey(key: string): boolean {
	return /^[0-9a-f]{64}$/.test(key);
}

/** Due dates are whole days, written the same way on the page as in the emails the database writes,
 * which means in UTC. A day here is `YYYY-MM-DD`, as a date input has it. */

const DAY = 24 * 60 * 60 * 1000;

/** The day this many days from now. */
export function dayIn(days: number, now: Date = new Date()): string {
	return new Date(now.getTime() + days * DAY).toISOString().slice(0, 10);
}

/** The end of a day, which is when something due that day is due. */
export function endOfDay(day: string): string {
	return `${day}T23:59:59.000Z`;
}

/** The day a due date falls on. */
export function dayOf(date: string): string {
	return new Date(date).toISOString().slice(0, 10);
}

/** Whether something can be due on this day: from tomorrow to a year away. */
export function validDueDay(day: string, now: Date = new Date()): boolean {
	return /^\d{4}-\d{2}-\d{2}$/.test(day) && day > dayIn(0, now) && day <= dayIn(365, now);
}

/** Whether a due date has gone by. */
export function isPast(date: string, now: Date = new Date()): boolean {
	return new Date(date).getTime() < now.getTime();
}

/** A due date, to show. */
export function showDay(date: string, locale?: string): string {
	return new Date(date).toLocaleDateString(locale, { timeZone: 'UTC', dateStyle: 'medium' });
}

/** A due date as the database writes it in an email, which is always in English. */
export function emailDay(date: string): string {
	return new Date(date).toLocaleDateString('en-US', { timeZone: 'UTC', dateStyle: 'long' });
}
