<script lang="ts">
	import type { DraftFile, FileKindID, FileKindRow, SubmissionDraftID } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import FileInput from '#lib/components/FileInput.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { fileEndings, fileProblem, fileSize, type FileProblem } from '#lib/data/fileKinds.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { addError, handle } from '#routes/feedback.svelte.js';

	let {
		draft,
		kinds,
		files,
		uploading = $bindable(0)
	}: {
		draft: SubmissionDraftID;
		kinds: FileKindRow[];
		files: DraftFile[];
		/** How many files are on their way. */
		uploading?: number;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();

	/** Files on their way, by kind: what each is called and how much has been sent, from 0 to 1. */
	let sending = $state<Record<FileKindID, { name: string; sent: number }>>({});
	/** Why the last file chosen for a kind wasn't sent. */
	let refused = $state<Record<FileKindID, FileProblem | undefined>>({});

	const takes = (kind: FileKindRow) =>
		locale()
			.page.submissionDraft.files.takes.replace(
				'{formats}',
				kind.formats.map((format) => locale().view.fileKinds.format[format]).join(', ')
			)
			.replace('{size}', kind.max_mb.toString());

	async function choose(kind: FileKindRow, input: HTMLInputElement) {
		const file = input.files?.[0];
		// So that choosing the same file again, once it is fixed, is noticed.
		input.value = '';
		if (file === undefined || sending[kind.id]) return;
		refused[kind.id] = fileProblem(kind, file);
		if (refused[kind.id]) return;
		sending[kind.id] = { name: file.name, sent: 0 };
		uploading++;
		try {
			await handle(
				db().uploadDraftFile(draft, kind.id, file, (sent) => {
					sending[kind.id] = { name: file.name, sent };
				})
			);
		} finally {
			delete sending[kind.id];
			uploading--;
		}
	}

	async function download(file: DraftFile) {
		const { data, error } = await db().getFileAddress(file.id);
		if (error) return addError(error);
		// Sent as an attachment, so the page stays where it is.
		if (data) location.assign(data);
	}
</script>

{#snippet chooser(kind: FileKindRow, index: number, replacing: boolean)}
	<FileInput
		button
		label={(l) =>
			replacing ? l.page.submissionDraft.files.replace : l.page.submissionDraft.files.choose}
		accept={fileEndings(kind.formats)}
		onChange={(event) => {
			if (event.currentTarget instanceof HTMLInputElement) choose(kind, event.currentTarget);
		}}
		testid="draft-file-input-{index}"
	/>
{/snippet}

{#each kinds as kind, index (kind.id)}
	{@const file = files.find((f) => f.kind === kind.id)}
	{@const underway = sending[kind.id]}
	{@const problem = refused[kind.id]}
	<div class="file" role="group" aria-labelledby="file-{kind.id}" data-testid="draft-file-{index}">
		<div id="file-{kind.id}">
			<strong>{kind.name}</strong>
			{#if !kind.required}<Text path={(l) => l.page.submissionDraft.optional} />{/if}
		</div>
		{#if kind.guidance !== ''}<div>{kind.guidance}</div>{/if}
		{#if file}
			<div class="row">
				<span class="name" data-testid="draft-file-name-{index}">{file.original_name}</span>
				<span>{fileSize(file.size)}</span>
				<Button
					small
					strings={(l) => l.page.submissionDraft.button.download}
					action={() => download(file)}
					testid="draft-file-download-{index}"
				/>
				{#if !underway}{@render chooser(kind, index, true)}{/if}
				<Button
					small
					strings={(l) => l.page.submissionDraft.button.removeFile}
					active={underway === undefined}
					action={() => handle(db().removeDraftFile(file.id))}
					testid="draft-file-remove-{index}"
				/>
			</div>
			{#if fileProblem(kind, { name: `.${file.format}`, size: file.size })}
				<Feedback warning inline={false} text={(l) => l.page.submissionDraft.files.outdated} />
			{/if}
		{/if}
		{#if !file && !underway}
			<div>{@render chooser(kind, index, false)}</div>
		{/if}
		{#if underway}
			<div class="row" data-testid="draft-file-progress-{index}">
				<progress max="1" value={underway.sent} aria-labelledby="file-{kind.id}"></progress>
				<Text
					path={(l) =>
						underway.sent < 1
							? l.page.submissionDraft.files.uploading
							: l.page.submissionDraft.files.checking}
					inputs={{ name: underway.name, percent: Math.floor(underway.sent * 100).toString() }}
				/>
			</div>
		{/if}
		{#if problem}
			<Feedback
				error
				inline={false}
				text={(l) =>
					l.page.submissionDraft.files.problem[problem].replace('{size}', kind.max_mb.toString())}
				testid="draft-file-problem-{index}"
			/>
		{/if}
		<Tip border={false}>
			{takes(kind)}
			{locale().page.submissionDraft.files.audience[kind.audience]}
		</Tip>
	</div>
{/each}

<style>
	.file {
		width: 100%;
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
	}

	.row {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: var(--spacing);
	}

	progress {
		accent-color: var(--salient-color);
	}

	.name {
		overflow-wrap: anywhere;
	}
</style>
