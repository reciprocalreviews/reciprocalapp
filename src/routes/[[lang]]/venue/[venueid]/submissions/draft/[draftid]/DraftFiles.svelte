<script lang="ts">
	import type {
		DraftFile,
		FileKindID,
		FileKindRow,
		PDFReportSetting,
		ScholarID,
		SubmissionDraftID
	} from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import FileUpload from '#lib/components/FileUpload.svelte';
	import PDFReport from '#lib/components/PDFReport.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { fileProblem, fileSize, formatOf } from '#lib/data/fileKinds.js';
	import { fetchFile } from '#lib/data/fileTransfer.js';
	import { PDFCheck } from '#lib/data/PDFCheck.svelte.js';
	import type { DraftPerson } from '#lib/data/submissionDraft.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { addError, handle } from '#routes/feedback.svelte.js';

	let {
		draft,
		kinds,
		files,
		people,
		reports,
		uploading = $bindable(0)
	}: {
		draft: SubmissionDraftID;
		kinds: FileKindRow[];
		files: DraftFile[];
		/** Who the draft says wrote the paper. */
		people: DraftPerson[];
		/** What the venue makes of the reports on PDFs */
		reports: PDFReportSetting;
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

	/** What was found in each kind's PDF, since this page was opened. */
	let checks = $state<Record<FileKindID, PDFCheck | undefined>>({});

	/** The names of authors listed by their accounts, which the draft doesn't hold. */
	let accounts = $state<Record<ScholarID, string>>({});
	const unnamed = $derived(
		people.flatMap(({ scholar }) => (scholar === null || scholar in accounts ? [] : scholar))
	);
	$effect(() => {
		// Only a report needs them.
		if (unnamed.length === 0 || !Object.values(checks).some(Boolean)) return;
		db()
			.getScholarNames(unnamed)
			.then(({ data, error }) => {
				if (error) return addError(error);
				for (const { id, name } of data ?? []) accounts[id] = name ?? '';
			});
	});
	const authors = $derived(
		people.map((person) =>
			person.scholar === null ? person.name : (accounts[person.scholar] ?? '')
		)
	);

	async function send(kind: FileKindRow, file: File, onProgress: (sent: number) => void) {
		const before = checks[kind.id];
		const check = formatOf(file.name) === 'pdf' ? new PDFCheck(file) : undefined;
		checks[kind.id] = check;
		const result = await db().uploadDraftFile(draft, kind.id, file, onProgress);
		// The draft still has the file it had.
		if (result.error && checks[kind.id] === check) checks[kind.id] = before;
		return result;
	}

	async function inspect(file: DraftFile) {
		const { data, error } = await db().getFileAddress(file.id);
		if (error) return addError(error);
		if (data) checks[file.kind] = new PDFCheck(fetchFile(data));
	}

	async function remove(file: DraftFile) {
		if (await handle(db().removeDraftFile(file.id))) checks[file.kind] = undefined;
	}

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
		send={(file, onProgress) => send(kind, file, onProgress)}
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
				{#if file.format === 'pdf' && !checks[kind.id]}
					<Button
						small
						strings={(l) => l.page.submissionDraft.button.checkFile}
						action={() => inspect(file)}
						testid="draft-file-check-{index}"
					/>
				{/if}
				{@render chooser(kind, index, true)}
				<Button
					small
					strings={(l) => l.page.submissionDraft.button.removeFile}
					active={!busy[kind.id]}
					action={() => remove(file)}
					testid="draft-file-remove-{index}"
				/>
			</div>
			{#if fileProblem(kind, { name: `.${file.format}`, size: file.size })}
				<Feedback warning inline={false} text={(l) => l.page.submissionDraft.files.outdated} />
			{/if}
		{:else}
			<div class="row">{@render chooser(kind, index, false)}</div>
		{/if}
		{#if checks[kind.id]}
			{@const check = checks[kind.id]}
			{#if check}<PDFReport
					{check}
					authors={kind.audience === 'assigned' ? authors : null}
					testid="draft-file-report-{index}"
					about={reports === 'off' ? 'names' : 'all'}
				/>{/if}
		{/if}
		{#if reports === 'acknowledge' && file?.format === 'pdf'}
			<!-- The report has to be there to have been read, but not to have found nothing, or even
			     to have worked. -->
			<Checkbox
				on={file.acknowledged}
				active={!busy[kind.id] && (file.acknowledged || checks[kind.id]?.result !== undefined)}
				change={(on) => db().acknowledgeReport(file.id, on)}
				label={(l) => l.page.submissionDraft.files.read}
				testid="draft-file-read-{index}"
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
		gap: var(--spacing-half) var(--spacing);
	}

	.name {
		overflow-wrap: anywhere;
	}
</style>
