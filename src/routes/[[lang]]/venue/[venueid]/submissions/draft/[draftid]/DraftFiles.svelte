<script lang="ts">
	import type {
		DraftFile,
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
	import {
		accessibleLimits,
		fileSize,
		formatOf,
		outdated,
		type FileLimits
	} from '#lib/data/fileKinds.js';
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

	/** One place for a file: a kind's own, or the accessible version of its PDF. */
	const place = (kind: string, alternative: boolean) => (alternative ? `${kind}-accessible` : kind);

	/** Which places have a file on its way. */
	let busy = $state<Record<string, boolean>>({});
	$effect(() => {
		uploading = Object.values(busy).filter(Boolean).length;
	});

	/** What was found in each place's PDF, since this page was opened. */
	let checks = $state<Record<string, PDFCheck | undefined>>({});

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

	async function send(
		kind: FileKindRow,
		alternative: boolean,
		file: File,
		onProgress: (sent: number) => void
	) {
		const at = place(kind.id, alternative);
		const before = checks[at];
		const check = formatOf(file.name) === 'pdf' ? new PDFCheck(file) : undefined;
		checks[at] = check;
		const result = await db().uploadDraftFile(draft, kind.id, alternative, file, onProgress);
		// The draft still has the file it had.
		if (result.error && checks[at] === check) checks[at] = before;
		return result;
	}

	async function inspect(file: DraftFile) {
		const { data, error } = await db().getFileAddress(file.id);
		if (error) return addError(error);
		if (data) checks[place(file.kind, file.alternative)] = new PDFCheck(fetchFile(data));
	}

	async function remove(file: DraftFile) {
		if (!(await handle(db().removeDraftFile(file.id)))) return;
		checks[place(file.kind, file.alternative)] = undefined;
		// Its accessible version went with it.
		if (!file.alternative) checks[place(file.kind, true)] = undefined;
	}

	const takes = (limits: FileLimits) =>
		locale()
			.page.submissionDraft.files.takes.replace(
				'{formats}',
				limits.formats.map((format) => locale().view.fileKinds.format[format]).join(', ')
			)
			.replace('{size}', limits.max_mb.toString());

	async function download(file: DraftFile) {
		const { data, error } = await db().getFileAddress(file.id);
		if (error) return addError(error);
		// Sent as an attachment, so the page stays where it is.
		if (data) location.assign(data);
	}
</script>

{#snippet slot(kind: FileKindRow, index: number, alternative: boolean)}
	{@const at = place(kind.id, alternative)}
	{@const file = files.find((f) => f.kind === kind.id && f.alternative === alternative)}
	{@const testid = alternative ? 'draft-accessible' : 'draft-file'}
	{@const check = checks[at]}
	{#snippet chooser()}
		<FileUpload
			kind={alternative ? accessibleLimits(kind) : kind}
			label={(l) =>
				file ? l.page.submissionDraft.files.replace : l.page.submissionDraft.files.choose}
			labelledby="file-{at}"
			send={(chosen, onProgress) => send(kind, alternative, chosen, onProgress)}
			bind:busy={() => busy[at] ?? false, (on) => (busy[at] = on)}
			{testid}
			{index}
		/>
	{/snippet}
	{#if file}
		<div class="row">
			<span class="name" data-testid="{testid}-name-{index}">{file.original_name}</span>
			<span>{fileSize(file.size)}</span>
			<Button
				small
				strings={(l) => l.page.submissionDraft.button.download}
				action={() => download(file)}
				testid="{testid}-download-{index}"
			/>
			{#if file.format === 'pdf' && !check}
				<Button
					small
					strings={(l) => l.page.submissionDraft.button.checkFile}
					action={() => inspect(file)}
					testid="{testid}-check-{index}"
				/>
			{/if}
			{@render chooser()}
			<Button
				small
				strings={(l) => l.page.submissionDraft.button.removeFile}
				active={!busy[at]}
				action={() => remove(file)}
				testid="{testid}-remove-{index}"
			/>
		</div>
		{#if outdated(kind, file)}
			<Feedback warning inline={false} text={(l) => l.page.submissionDraft.files.outdated} />
		{/if}
	{:else}
		<div class="row">{@render chooser()}</div>
	{/if}
	{#if check}
		<PDFReport
			{check}
			authors={kind.audience === 'assigned' ? authors : null}
			testid="{testid}-report-{index}"
			about={reports === 'off' ? 'names' : 'all'}
		/>
	{/if}
	{#if reports === 'acknowledge' && file?.format === 'pdf'}
		<!-- The report has to be there to have been read, but not to have found nothing, or even
		     to have worked. -->
		<Checkbox
			on={file.acknowledged}
			active={!busy[at] && (file.acknowledged || check?.result !== undefined)}
			change={(on) => db().acknowledgeReport(file.id, on)}
			label={(l) => l.page.submissionDraft.files.read}
			testid="{testid}-read-{index}"
		/>
	{/if}
{/snippet}

{#each kinds as kind, index (kind.id)}
	<div class="file" role="group" aria-labelledby="file-{kind.id}" data-testid="draft-file-{index}">
		<div id="file-{kind.id}">
			<strong>{kind.name}</strong>
			{#if !kind.required}<Text path={(l) => l.page.submissionDraft.optional} />{/if}
		</div>
		{#if kind.guidance !== ''}<div>{kind.guidance}</div>{/if}
		{@render slot(kind, index, false)}
		<Tip border={false}>
			{takes(kind)}
			{locale().page.submissionDraft.files.audience[kind.audience]}
		</Tip>
	</div>
	{#if files.some((f) => f.kind === kind.id && !f.alternative && f.format === 'pdf')}
		{@const at = place(kind.id, true)}
		<div
			class="file accessible"
			role="group"
			aria-labelledby="file-{at}"
			data-testid="draft-accessible-{index}"
		>
			<div id="file-{at}">
				<strong>
					{locale().page.submissionDraft.files.accessible.header.replace('{name}', () => kind.name)}
				</strong>
				<Text path={(l) => l.page.submissionDraft.optional} />
			</div>
			<div><Text path={(l) => l.page.submissionDraft.files.accessible.about} /></div>
			{@render slot(kind, index, true)}
			<Tip border={false}>
				{takes(accessibleLimits(kind))}
				{#if kind.audience === 'assigned'}
					{locale().page.submissionDraft.files.accessible.names}
				{/if}
			</Tip>
		</div>
	{/if}
{/each}

<style>
	.file {
		width: 100%;
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
	}

	.accessible {
		/* Its indent comes out of its width. */
		box-sizing: border-box;
		padding-inline-start: var(--spacing);
		border-inline-start: var(--border-width) solid var(--border-color);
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
