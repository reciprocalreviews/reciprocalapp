/** What one holder of a role is paid on a submission. The page's copy of
 * public._assignment_pay, which sizes every payout: keep the two in step.
 *
 * A role that shares compensation divides its amount among its approved holders on the
 * submission, paid or not. Each gets amount / n, and amount % n of them get one more token, so
 * 5 between two pays 3 and 2. Who gets a leftover token is a coin toss: holders are ranked by
 * assignment id, a random UUID, which is fair on any one submission and stable across
 * separate payouts. Any other role pays each holder the whole amount. */

export type Holder = {
	id: string;
	created_at: string;
	approved: boolean;
	role: string;
};

/** The holders of a role on a submission that share its pay: the approved ones, and the
 * assignment asked about, ranked as the database ranks them, by id. Lowercase UUIDs compare
 * as strings the way Postgres compares them as uuids. */
export function sharers<H extends Holder>(holders: H[], role: string, assignment: string): H[] {
	return holders
		.filter((h) => h.role === role && (h.approved || h.id === assignment))
		.sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
}

/** What `assignment` pays, given its role's `amount` and whether the role shares it. */
export function shareOf(
	amount: number,
	shares: boolean,
	holders: Holder[],
	assignment: string
): number {
	if (!shares) return amount;
	const self = holders.find((h) => h.id === assignment);
	if (self === undefined) return amount;
	const ranked = sharers(holders, self.role, assignment);
	const n = ranked.length;
	if (n <= 1) return amount;
	const rank = ranked.findIndex((h) => h.id === assignment) + 1;
	return Math.floor(amount / n) + (rank <= amount % n ? 1 : 0);
}
