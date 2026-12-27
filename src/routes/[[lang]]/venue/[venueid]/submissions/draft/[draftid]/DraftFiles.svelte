<script lang="ts">
	import type { DraftFile, FileKindID, FileKindRow, SubmissionDraftID } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import FileUpload from '#lib/components/FileUpload.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { fileProblem, fileSize } from '#lib/data/fileKinds.js';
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

	/** Which kinds have a file on its way. */
	let busy = $state<Record<FileKindID, boolean>>({});
	$effect(() => {
		uploading = Object.values(busy).filter(Boolean).length;
	});

	const takes = (kind: FileKindRow) =>
		locale()
			.page.submissionDraft.files.takes.replace(
				'{formats}',
				kind.formats.map((format) => locale().view.fileKinds.format[format]).join(', ')
			)
			.replace('{size}', kind.max_mb.toString());

	async function download(file: DraftFile) {
		const { data, error } = await db().getFileAddress(file.id);
		if (error) return addError(error);
		// Sent as an attachment, so the page stays where it is.
		if (data) location.assign(data);
	}
</script>

{#snippet chooser(kind: FileKindRow, index: number, replacing: boolean)}
	<FileUpload
		{kind}
		label={(l) =>
			replacing ? l.page.submissionDraft.files.replace : l.page.submissionDraft.files.choose}
		labelledby="file-{kind.id}"
		send={(file, onProgress) => db().uploadDraftFile(draft, kind.id, file, onProgress)}
		bind:busy={() => busy[kind.id] ?? false, (on) => (busy[kind.id] = on)}
		testid="draft-file"
		{index}
	/>
{/snippet}

{#each kinds as kind, index (kind.id)}
	{@const file = files.find((f) => f.kind === kind.id)}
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
				{@render chooser(kind, index, true)}
				<Button
					small
					strings={(l) => l.page.submissionDraft.button.removeFile}
					active={!busy[kind.id]}
					action={() => handle(db().removeDraftFile(file.id))}
					testid="draft-file-remove-{index}"
				/>
			</div>
			{#if fileProblem(kind, { name: `.${file.format}`, size: file.size })}
				<Feedback warning inline={false} text={(l) => l.page.submissionDraft.files.outdated} />
			{/if}
		{:else}
			<div class="row">{@render chooser(kind, index, false)}</div>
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
		gap: var(--spacing-half) var(--spacing);
	}

	.name {
		overflow-wrap: anywhere;
	}
</style>
