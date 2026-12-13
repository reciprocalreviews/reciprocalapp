import { REALTIME_SUBSCRIBE_STATES } from '@supabase/supabase-js';

/** A `subscribe()` status handler that calls `callback` whenever a channel rejoins after
 * its first join. Postgres Changes aren't buffered: whatever changed while the socket was
 * down (a laptop asleep, a network handoff) is simply never delivered, and supabase-js
 * rejoins without saying so. A later SUBSCRIBED is that rejoin, so the page refetches once
 * instead of staying out of date until the scholar's next action. Realtime Replay would not
 * help: it replays Broadcast only, and our messages are refetch signals, not data. */
export function onRejoin(callback: () => void) {
	let joined = false;
	return (status: REALTIME_SUBSCRIBE_STATES) => {
		if (status !== REALTIME_SUBSCRIBE_STATES.SUBSCRIBED) return;
		if (joined) callback();
		joined = true;
	};
}
