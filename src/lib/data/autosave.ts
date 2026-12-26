/** Where a form that saves itself has got to. `waiting` is a change not yet sent; `failed` keeps
 * the change and can be retried; `stale` means someone else's save won, and is final. */
export type AutosaveStatus = 'saved' | 'waiting' | 'saving' | 'failed' | 'stale';

export type SaveOutcome = 'saved' | 'failed' | 'stale';

/**
 * Saves a value shortly after it stops changing, one save at a time and always the newest.
 *
 * One at a time because each save names the revision it was made from: two in flight would
 * make the second look like somebody else's. A change made during a save is sent after it.
 */
export class Autosave<Value> {
	private pending: { value: Value } | undefined = undefined;
	private timer: ReturnType<typeof setTimeout> | undefined = undefined;
	private running: Promise<void> | undefined = undefined;
	private stopped = false;

	constructor(
		private readonly save: (value: Value) => Promise<SaveOutcome>,
		private readonly report: (status: AutosaveStatus) => void,
		private readonly delay = 1000
	) {}

	/** Note a new value, to be saved once `delay` passes without another. */
	change(value: Value) {
		if (this.stopped) return;
		this.pending = { value };
		clearTimeout(this.timer);
		this.timer = setTimeout(() => this.flush(), this.delay);
		if (this.running === undefined) this.report('waiting');
	}

	/** Save whatever is waiting now. Resolves once nothing is left to send, or a save fails. */
	flush(): Promise<void> {
		clearTimeout(this.timer);
		if (this.running === undefined && this.pending !== undefined && !this.stopped)
			this.running = this.drain().finally(() => (this.running = undefined));
		return this.running ?? Promise.resolve();
	}

	/** Forget anything unsaved and save nothing more. */
	stop() {
		this.stopped = true;
		this.pending = undefined;
		clearTimeout(this.timer);
	}

	private async drain() {
		while (this.pending !== undefined) {
			const { value } = this.pending;
			this.pending = undefined;
			this.report('saving');
			let outcome: SaveOutcome;
			try {
				outcome = await this.save(value);
			} catch {
				outcome = 'failed';
			}
			if (this.stopped) return;
			if (outcome === 'failed') {
				// Keep it for a retry, unless something newer has been typed since.
				this.pending ??= { value };
				this.report('failed');
				return;
			}
			if (outcome === 'stale') {
				this.stop();
				this.report('stale');
				return;
			}
		}
		this.report('saved');
	}
}
