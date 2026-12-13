import { REALTIME_SUBSCRIBE_STATES } from '@supabase/supabase-js';
import { describe, expect, it, vi } from 'vitest';
import { onRejoin } from './rejoin';

describe('onRejoin', () => {
	it('ignores the first join and calls back on every rejoin', () => {
		const callback = vi.fn();
		const handle = onRejoin(callback);
		handle(REALTIME_SUBSCRIBE_STATES.SUBSCRIBED);
		expect(callback).not.toHaveBeenCalled();
		handle(REALTIME_SUBSCRIBE_STATES.CHANNEL_ERROR);
		handle(REALTIME_SUBSCRIBE_STATES.SUBSCRIBED);
		handle(REALTIME_SUBSCRIBE_STATES.SUBSCRIBED);
		expect(callback).toHaveBeenCalledTimes(2);
	});

	it('never calls back for errors, timeouts or closing', () => {
		const callback = vi.fn();
		const handle = onRejoin(callback);
		handle(REALTIME_SUBSCRIBE_STATES.CHANNEL_ERROR);
		handle(REALTIME_SUBSCRIBE_STATES.TIMED_OUT);
		handle(REALTIME_SUBSCRIBE_STATES.CLOSED);
		expect(callback).not.toHaveBeenCalled();
	});
});
