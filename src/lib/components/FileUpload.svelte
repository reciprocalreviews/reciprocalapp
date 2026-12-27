<script lang="ts">
	import type { FileKindRow } from '#data/types.js';
	import Feedback from '#lib/components/Feedback.svelte';
	import FileInput from '#lib/components/FileInput.svelte';
	import type { Result } from '#lib/data/CRUD.js';
	import { fileEndings, fileProblem, type FileProblem } from '#lib/data/fileKinds.js';
	import type Locale from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { handle } from '#routes/feedback.svelte.js';

	/** Chooses a file of one of a venue's kinds and sends it, showing how far it has got. Goes in a
	 * row that wraps, whose whole width its progress and problems take. */
	let {
		kind,
		label,
		labelledby,
		send,
		done,
		busy = $bindable(false),
		testid,
		index
	}: {
		kind: FileKindRow;
		label: (l: Locale) => string;
		/** The id of what names the kind on the page */
		labelledby: string;
		/** Sends the file, saying from 0 to 1 how much has gone */
		send: (file: File, onProgress: (sent: number) => void) => Promise<Result>;
		/** What to say when it has arrived, if anything */
		done?: string;
		/** Whether a file is on its way */
		busy?: boolean;
		testid: string;
		index: number;
	} = $props();

	/** What the file on its way is called, and how much has been sent. */
	let sending = $state<{ name: string; sent: number }>();
	/** Why the last file chosen wasn't sent. */
	let refused = $state<FileProblem>();

	async function choose(input: HTMLInputElement) {
		const file = input.files?.[0];
		// So that choosing the same file again, once it is fixed, is noticed.
		input.value = '';
		if (file === undefined || sending) return;
		refused = fileProblem(kind, file);
		if (refused) return;
		sending = { name: file.name, sent: 0 };
		busy = true;
		try {
			await handle(
				send(file, (sent) => {
					sending = { name: file.name, sent };
				}),
				done
			);
		} finally {
			sending = undefined;
			busy = false;
		}
	}
</script>

{#if sending}
	{@const { name, sent } = sending}
	<div class="wide progress" data-testid="{testid}-progress-{index}">
		<progress max="1" value={sent} aria-labelledby={labelledby}></progress>
		<Text
			path={(l) =>
				sent < 1 ? l.page.submissionDraft.files.uploading : l.page.submissionDraft.files.checking}
			inputs={{ name, percent: Math.floor(sent * 100).toString() }}
		/>
	</div>
{:else}
	<FileInput
		button
		{label}
		accept={fileEndings(kind.formats)}
		onChange={(event) => {
			if (event.currentTarget instanceof HTMLInputElement) choose(event.currentTarget);
		}}
		testid="{testid}-input-{index}"
	/>
{/if}
{#if refused}
	{@const problem = refused}
	<div class="wide">
		<Feedback
			error
			inline={false}
			text={(l) =>
				l.page.submissionDraft.files.problem[problem].replace('{size}', kind.max_mb.toString())}
			testid="{testid}-problem-{index}"
		/>
	</div>
{/if}

<style>
	.wide {
		/* Below whatever else is in the row */
		order: 1;
		flex-basis: 100%;
	}

	.progress {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: var(--spacing);
		overflow-wrap: anywhere;
	}

	progress {
		accent-color: var(--salient-color);
	}
</style>
