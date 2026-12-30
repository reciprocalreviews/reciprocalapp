<!-- svelte-ignore state_referenced_locally -->
<script lang="ts">
	import { goto } from '$app/navigation';
	import { getAuth } from '#routes/Auth.svelte.js';
	import { venuePath } from '#lib/data/venuePath.js';
	import type {
		RoleRow,
		SubmissionRow,
		SubmissionType,
		SubmissionTypeID,
		VenueRow
	} from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import FileInput from '#lib/components/FileInput.svelte';
	import Form from '#lib/components/Form.svelte';
	import { SubmissionLabel } from '#lib/components/Labels.js';
	import Link from '#lib/components/Link.svelte';
	import Note from '#lib/components/Note.svelte';
	import Options from '#lib/components/Options.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import Table from '#lib/components/Table.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import { opens } from '#lib/components/opens.js';
	import VenueSend from '#lib/components/VenueSend.svelte';
	import VolunteerPicker from '#lib/components/VolunteerPicker.svelte';
	import { getDB, type ImportedSubmission } from '#lib/data/CRUD.js';
	import type { VenueCommitment } from '#lib/data/SupabaseCRUD.svelte.js';
	import {
		alreadyPresent,
		distinctTypeValues,
		duplicateAcrossRows,
		guessTypeAssignments,
		mintAmount as mintTotal,
		rowError as rowProblem,
		rowsFromParsed,
		type ImportRow,
		type TypeAssignments
	} from '#lib/data/bulkImportRows.js';
	import {
		guessMapping,
		unmappedHeaders,
		type ColumnMapping,
		type ImportField,
		type RoleColumns
	} from '#lib/data/columnMapping.js';
	import {
		matchPersonName,
		volunteersFor,
		type PersonMatch,
		type Volunteer
	} from '#lib/data/matchPersonName.js';
	import type { EmailMessages } from '#lib/data/paperMail.js';
	import { assignedNotices, waitingNotice } from '#lib/data/venueMail.js';
	import parseCSV from '#lib/data/parseCSV.js';
	import type LocaleText from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { addFeedback, handle } from '#routes/feedback.svelte.js';
	import { tick } from 'svelte';

	let {
		venue,
		submissionTypes,
		existingSubmissions,
		roles,
		commitments
	}: {
		venue: VenueRow;
		submissionTypes: SubmissionType[];
		/** Enough of every submission already at this venue to recognize one by its
		 * manuscript ID and link to it. */
		existingSubmissions: Pick<SubmissionRow, 'id' | 'externalid' | 'title'>[];
		roles: RoleRow[];
		commitments: VenueCommitment[];
	} = $props();

	const db = getDB();
	const auth = getAuth();
	const locale = getLocaleContext();

	type Row = {
		title: string;
		externalID: string;
		expertise: string;
		submissionType: SubmissionTypeID;
		previousID: string;
		note: string;
		/** The name each role's column wrote, keyed by role id, editable here. */
		people: Record<string, string>;
		/** A scholar the editor picked when a name alone was ambiguous, keyed by
		 * role id. Kept separate from the name so the text stays the file's and the
		 * choice stays revocable. */
		peopleChoices: Record<string, string>;
	};

	function emptyRow(): Row {
		return {
			title: '',
			externalID: '',
			expertise: '',
			submissionType: defaultSubmissionType,
			previousID: '',
			note: '',
			people: {},
			peopleChoices: {}
		};
	}

	/** The fields this form offers a column for. Kept explicit so `guessMapping`
	 * does not claim a header for a field the editor was never shown — that
	 * header would then vanish from the ignored-columns note while feeding
	 * nothing. */
	const MappedFields: ImportField[] = [
		'title',
		'externalID',
		'expertise',
		'submissionType',
		'previousID',
		'note'
	];

	function noMapping(): ColumnMapping {
		return {
			title: null,
			externalID: null,
			expertise: null,
			submissionType: null,
			previousID: null,
			note: null
		};
	}

	let defaultSubmissionType = $state<SubmissionTypeID>(submissionTypes[0].id);
	let rows = $state<Row[]>([emptyRow()]);
	/** The parsed CSV, kept so a mapping change can re-read a column without
	 * asking for the file again. */
	let parsedRecords = $state<Record<string, string>[]>([]);
	let csvHeaders = $state<string[]>([]);
	let mapping = $state<ColumnMapping>(noMapping());
	/** Which column names the holder of each venue role. Never guessed — see
	 * guessMapping's note on why a wrong role is not like a wrong title. */
	let roleColumns = $state<RoleColumns>({});
	/** What each distinct value in the type column becomes. */
	let typeAssignments = $state<TypeAssignments>({});
	/** The name of the file that produced the current rows, so the form can say
	 * what it read: the native control is cleared straight after reading (so
	 * re-picking the same file fires `change` again) and goes back to saying no
	 * file is chosen. */
	let loadedFile = $state<string | null>(null);
	/** The matching section, so the page can take the eye to it. The rows appear
	 * below the fold and used to arrive with no signal at all. */
	let matchingSection = $state<HTMLElement | null>(null);
	let importNote = $state('');
	let csvText = $state('');
	let csvError = $state<string | null>(null);
	/** A non-fatal parse problem: the rows loaded, but something about them
	 * needs the editor's eye before importing. */
	let csvWarning = $state<((l: LocaleText) => string) | null>(null);
	/** True from the moment the import is submitted until it has been written and
	 * the page's data refetched. The write is not the slow part -- `handle` awaits
	 * `invalidateAll` after it, and the per-scholar digest emails go out before
	 * that -- so this is several seconds on a real import, and the form spends all
	 * of them still showing the batch it just sent. */
	let importing = $state(false);

	/** Put the importer back to how it loaded. Called once an import has landed,
	 * so the form is not still holding the batch it just sent: navigating away
	 * happens to dispose this component today, but leaving the only cleanup to a
	 * side effect of `goto` means an import that stays on the page -- for any
	 * reason -- leaves a table of rows that are now all duplicates of themselves.
	 *
	 * `defaultSubmissionType` and `matchingSection` are deliberately left: the
	 * first is a venue-level choice rather than part of this batch, the second is
	 * an element reference. Everything derived from `rows` -- `personMatches`,
	 * `duplicates` -- clears itself. */
	function reset() {
		rows = [emptyRow()];
		parsedRecords = [];
		csvHeaders = [];
		mapping = noMapping();
		roleColumns = {};
		typeAssignments = {};
		loadedFile = null;
		importNote = '';
		csvText = '';
		csvError = null;
		csvWarning = null;
	}

	/** The venue's manuscripts keyed by external ID, for naming the one a row
	 * collided with. The unique index on (venue, externalid) is what makes one
	 * entry per ID the right shape. */
	const existingByID = $derived(
		new Map(existingSubmissions.map((s) => [s.externalid, s] as const))
	);

	const existingIDSet = $derived(new Set(existingByID.keys()));

	/** Rows already at this venue. Skipped rather than refused -- see alreadyPresent
	 * -- so they are left out of the payload, the mint, and every row rule below. */
	const skipped = $derived(alreadyPresent(rows, existingIDSet));

	/** The rows that will actually be written. Everything sized by the batch reads
	 * this rather than `rows`: a summary counting submissions that cannot land, and
	 * a mint funding them, is a promise the import does not keep. */
	const importable = $derived(rows.filter((_, index) => !skipped.has(index)));

	const duplicates = $derived(duplicateAcrossRows(rows, skipped));

	/** Every row is already at this venue, so there is nothing to import. Suppressed
	 * while importing for the same reason rowSkipped is: the refetch on success makes
	 * the just-imported batch look already present until the navigation. */
	const allSkipped = $derived(!importing && skipped.size > 0 && importable.length === 0);

	/** Whether to say this row is already here. Suppressed while importing for the
	 * same reason rowError is: `handle` refetches the page's data on success, which
	 * lands the just-imported IDs in `existingSubmissions` while this table is still
	 * showing the rows that produced them -- turning the whole batch into skip
	 * notices for the seconds before the navigation. */
	function rowSkipped(index: number): boolean {
		return !importing && skipped.has(index);
	}

	/** The manuscript a skipped row collided with, so the row can link to it rather
	 * than just saying something here already has this ID -- which is the whole
	 * question when a file's title and the venue's disagree about one ID.
	 *
	 * Trimmed, because `alreadyPresent` decides what is skipped on the trimmed ID:
	 * looking up the raw cell would leave a row padded with spaces marked skipped
	 * and unlinked. Falls back to the external ID when a manuscript has no title --
	 * `submissions.title` defaults to '' -- so the link is never a bare icon with
	 * nothing to read or announce. */
	function skippedSubmission(row: Row): { id: string; label: string } | null {
		const existing = existingByID.get(row.externalID.trim());
		if (existing === undefined) return null;
		const title = existing.title.trim();
		return { id: existing.id, label: title.length > 0 ? title : existing.externalid };
	}

	/** The row rules live in $lib/data/bulkImportRows; this maps the problem they
	 * report onto the locale text for it. */
	function rowError(row: Row, index: number): ((l: LocaleText) => string) | null {
		// Nothing is wrong with these rows while they are being written. `handle`
		// refetches the page's data on success, which lands the just-imported IDs in
		// `existingSubmissions` while this table is still showing the rows that
		// produced them -- turning every one of them red with "already exists in this
		// venue" for the seconds before the navigation. That reads as a failed import
		// of the batch that in fact just succeeded.
		if (importing) return null;
		const problem = rowProblem(row, index, {
			skipped,
			duplicates,
			personUnresolved
		});
		// A person the venue could not identify is reported in the cell itself, where
		// it can name the role that has no such volunteer. Repeating it under the row
		// said the same thing twice and promised suggestions that only exist when a
		// name is ambiguous. It still blocks the import — see allRowsValid.
		if (problem === null || problem === 'personUnresolved') return null;
		return (l) => l.page.bulkImport.row.invalid[problem];
	}

	const mintAmount = $derived(mintTotal(importable, submissionTypes));

	const ignoredColumns = $derived(
		csvHeaders.length === 0 ? [] : unmappedHeaders(csvHeaders, mapping, roleColumns)
	);

	/** Required fields nothing is mapped to. Reported rather than blocking on its
	 * own: the row table is editable, so an editor may legitimately fill a column
	 * in by hand instead of mapping one. */
	const missingRequired = $derived(
		csvHeaders.length === 0
			? []
			: (
					[
						['title', 'Title'],
						['externalID', 'External ID']
					] as const
				)
					.filter(([field]) => mapping[field] === null)
					.map(([, label]) => label)
	);

	/** Every role at the venue, in priority order. A role nobody holds yet still gets
	 * a column: the backlog this form exists for names editors who have not joined,
	 * and each of those names is kept as an unmatched assignment to be matched once
	 * they do, rather than thrown away. */
	const seatableRoles = $derived(roles.toSorted((a, b) => a.priority - b.priority));

	/** The distinct values in the matched type column, with how many rows carry
	 * each. Empty when no type column is matched. */
	const typeValues = $derived(distinctTypeValues(parsedRecords, mapping.submissionType));

	/** Values that matched no submission type by name and so took the default —
	 * the case that used to set the mint in silence. */
	const unmatchedTypeValues = $derived(
		typeValues.filter(
			({ value }) => !submissionTypes.some((t) => t.name.toLowerCase() === value.toLowerCase())
		)
	);

	/** The roles that actually have a column, in the venue's own priority order.
	 * These are the columns the row table shows. */
	const matchedRoles = $derived(seatableRoles.filter((role) => roleColumns[role.id] !== undefined));

	/** The venue's top-priority roles. More than one is representable — nothing
	 * constrains roles.priority to be unique within a venue — and with one column
	 * per role an admin could match a column to each, which the database refuses. */
	const topRoles = $derived(seatableRoles.filter((role) => role.priority === 0));

	/** Top roles that both have a column. Caught here rather than at submit: an
	 * admin who has matched four hundred rows should not learn this from an opaque
	 * rollback. */
	const duplicateTopRoles = $derived(topRoles.filter((role) => roleColumns[role.id] !== undefined));

	/** Who a name in a role's column may refer to: that role's accepted, active
	 * volunteers, and nobody else. A closed list is what keeps this from being a
	 * search across every scholar on the platform, which is how you seat the wrong
	 * Andrew. */
	const candidatesByRole = $derived(
		new Map<string, Volunteer[]>(
			seatableRoles.map((role) => [role.id, volunteersFor(commitments, role.id)])
		)
	);

	/** What each row's cells resolve to, as row → role id → match.
	 *
	 * Memoized per (role, written name) because matchPersonName re-tokenizes every
	 * candidate on every call: four hundred rows across three roles against sixty
	 * volunteers is tens of thousands of calls, re-run on every keystroke in any
	 * cell. The distinct names in a column are far fewer than its rows. */
	/** True when any row names someone in a role column, matched or not. Seating
	 * people is then part of the import, so submitting first confirms they agreed:
	 * an unmatched name is still a person who will be seated once matched. The
	 * venue's automatic editor seat is not a name in the file and does not count. */
	const namesPeople = $derived(
		rows.some((row) =>
			Object.keys(roleColumns).some((role) => (row.people[role] ?? '').trim() !== '')
		)
	);

	const personMatches = $derived.by(() => {
		const memo = new Map<string, Map<string, PersonMatch>>();
		return rows.map((row) => {
			const matches: Record<string, PersonMatch> = {};
			for (const role of Object.keys(roleColumns)) {
				const candidates = candidatesByRole.get(role) ?? [];
				const written = row.people[role] ?? '';
				// A choice the editor pinned wins, but only while it is still one of
				// this role's candidates — so changing a column cannot leave a stale
				// scholar attached to a row.
				const pinned = row.peopleChoices[role];
				if (pinned !== undefined && candidates.some((c) => c.id === pinned)) {
					matches[role] = { status: 'resolved', id: pinned };
					continue;
				}
				let byName = memo.get(role);
				if (byName === undefined) {
					byName = new Map();
					memo.set(role, byName);
				}
				let match = byName.get(written);
				if (match === undefined) {
					match = matchPersonName(written, candidates);
					byName.set(written, match);
				}
				matches[role] = match;
			}
			return matches;
		});
	});

	/** Rows where a name matched several of the venue's volunteers and nobody has
	 * chosen between them. These block the import, because this is the one case
	 * where the wrong person could be seated: the file clearly means somebody the
	 * venue knows, and picking for the editor would be a guess. Choosing is one
	 * click. */
	const personUnresolved = $derived(
		new Set(
			personMatches
				.map((matches, index) =>
					Object.values(matches).some((m) => m.status === 'ambiguous') ? index : -1
				)
				.filter((index) => index >= 0)
		)
	);

	/** How many rows name somebody nobody at this venue matches, per role.
	 *
	 * These deliberately block nothing. An unmatched name seats NOBODY, so there
	 * is no wrong person to seat — the reasoning that justifies blocking an
	 * ambiguous name does not carry over, and applying it here refused the import
	 * outright in exactly the case the feature exists for: a backlog whose editors
	 * have not signed up yet, where every row names somebody the platform has
	 * never heard of. Each such name is kept as an unmatched assignment that whoever
	 * approves it matches by hand once the person joins; until then an unmatched editor
	 * leaves the submission waiting for an editor. The count is reported
	 * before submitting, since importing without editors should be a thing the
	 * editor decided rather than noticed later. */
	const unmatchedByRole = $derived(
		matchedRoles
			.map((role) => ({
				role,
				count: personMatches.filter((matches) => matches[role.id]?.status === 'unmatched').length
			}))
			.filter(({ count }) => count > 0)
	);

	/** Whether the import can be submitted. Requires at least one row that will
	 * actually be written: a file whose every row is already here has nothing to
	 * send, and the RPC refuses an empty batch. */
	const allRowsValid = $derived(
		importable.length > 0 &&
			rows.every(
				(r, i) =>
					rowProblem(r, i, {
						skipped,
						duplicates,
						personUnresolved
					}) === null
			) &&
			duplicateTopRoles.length < 2
	);

	/** Rows seating one person in two roles. Allowed — they did both jobs — but
	 * worth saying, because it is two payments for one paper and an import is
	 * exactly where the mistake gets made fifty times at once. */
	const doubleSeated = $derived(
		new Set(
			personMatches
				.map((matches, index) => {
					const ids = Object.values(matches)
						.filter((m) => m.status === 'resolved')
						.map((m) => (m.status === 'resolved' ? m.id : ''));
					return new Set(ids).size === ids.length ? -1 : index;
				})
				.filter((index) => index >= 0)
		)
	);

	/** Every row rebuilt from the current matching. Used only to copy one field
	 * out of; never assigned wholesale, since the row table is editable and
	 * rebuilding would throw away corrections the editor has already made. */
	function rebuilt(): ImportRow[] {
		return rowsFromParsed(
			parsedRecords,
			mapping,
			roleColumns,
			defaultSubmissionType,
			typeAssignments
		);
	}

	/** Rewrite only the field whose column changed. */
	function remap(field: ImportField, header: string | undefined) {
		mapping = { ...mapping, [field]: header ?? null };
		if (field === 'submissionType') {
			// A different type column means different values to resolve.
			typeAssignments = guessTypeAssignments(typeValues, submissionTypes, defaultSubmissionType);
		}
		const fresh = rebuilt();
		rows = rows.map((row, index) => {
			const source = fresh[index];
			if (source === undefined) return row;
			switch (field) {
				case 'title':
					return { ...row, title: source.title };
				case 'externalID':
					return { ...row, externalID: source.externalID };
				case 'expertise':
					return { ...row, expertise: source.expertise };
				case 'submissionType':
					return { ...row, submissionType: source.submissionType };
				case 'previousID':
					return { ...row, previousID: source.previousID };
				case 'note':
					return { ...row, note: source.note };
				default:
					return row;
			}
		});
	}

	/** Rewrite only one role's names. A new column means any pinned choice for
	 * that role was made about text that is no longer there. */
	function remapRole(role: string, header: string | undefined) {
		const next = { ...roleColumns };
		if (header === undefined) delete next[role];
		else next[role] = header;
		roleColumns = next;

		const fresh = rowsFromParsed(
			parsedRecords,
			mapping,
			roleColumns,
			defaultSubmissionType,
			typeAssignments
		);
		rows = rows.map((row, index) => {
			const people = { ...row.people };
			const choices = { ...row.peopleChoices };
			delete choices[role];
			if (header === undefined) delete people[role];
			else people[role] = fresh[index]?.people[role] ?? '';
			return { ...row, people, peopleChoices: choices };
		});
	}

	/** Rewrite every row's type from the current value assignments. */
	function reassignType(value: string, type: string | undefined) {
		if (type === undefined) return;
		typeAssignments = { ...typeAssignments, [value.toLowerCase()]: type };
		const fresh = rebuilt();
		rows = rows.map((row, index) =>
			fresh[index] === undefined ? row : { ...row, submissionType: fresh[index].submissionType }
		);
	}

	/** The menu offered for one field: every column in the file, plus the choice
	 * to import nothing into it. */
	function columnOptions(l: LocaleText) {
		return [
			{ value: undefined, label: l.page.bulkImport.options.unmapped },
			...csvHeaders.map((header) => ({ value: header, label: header }))
		];
	}

	function addRow() {
		rows = [...rows, emptyRow()];
	}

	function removeRow(index: number) {
		rows = rows.filter((_, i) => i !== index);
		if (rows.length === 0) rows = [emptyRow()];
	}

	function applyDefaultType() {
		rows = rows.map((r) => ({ ...r, submissionType: defaultSubmissionType }));
	}

	async function ingestCSV(text: string, name: string) {
		csvError = null;
		csvWarning = null;
		try {
			const { rows: parsed, ragged } = parseCSV(text);
			if (parsed.length === 0) {
				csvError = 'No rows found in CSV';
				return;
			}
			parsedRecords = parsed;
			csvHeaders = Object.keys(parsed[0]);
			// A guess, not a decision: every column stays changeable below. Role
			// columns are deliberately not guessed at all.
			mapping = guessMapping(csvHeaders, MappedFields);
			roleColumns = {};
			typeAssignments = guessTypeAssignments(
				distinctTypeValues(parsed, mapping.submissionType),
				submissionTypes,
				defaultSubmissionType
			);
			rows = rowsFromParsed(
				parsed,
				mapping,
				roleColumns,
				defaultSubmissionType,
				typeAssignments
			).map((r) => ({ ...r, peopleChoices: {} }));
			loadedFile = name;

			// A misaligned row still imports — the editor may want to fix it in the
			// table below rather than re-export — but it must not do so quietly.
			// An unquoted comma shifts every column and pushes the last field off
			// the end, which otherwise looked like a clean import.
			if (ragged.length > 0) {
				const lines = ragged.map((r) => r.line).join(', ');
				csvWarning = (l) => l.page.bulkImport.feedback.raggedRows.replace('{lines}', lines);
			}

			// Say that something happened. Banners is an aria-live region, so this is
			// spoken as well as seen — and reading a file used to produce no output at
			// all unless it failed, while the native file control goes back to saying
			// no file is chosen the moment we clear it below.
			addFeedback(
				locale()
					.page.bulkImport.feedback.loaded.replace('{count}', parsed.length.toString())
					.replace('{name}', name),
				'success'
			);

			// And take the eye to what appeared, which is otherwise below the fold.
			// The section is revealed by an {#if} in this same tick, so it does not
			// exist yet — tick() is doing here what Page's requestAnimationFrame does
			// for the hash pattern, which does not apply because this is content
			// appearing in place rather than an anchor to a stable heading.
			await tick();
			matchingSection?.scrollIntoView({ behavior: 'smooth', block: 'start' });
		} catch (e) {
			csvError = e instanceof Error ? e.message : 'Failed to parse CSV';
		}
	}

	async function handleFileUpload(event: Event) {
		const input = event.target as HTMLInputElement;
		const file = input.files?.[0];
		if (!file) return;
		const text = await file.text();
		await ingestCSV(text, file.name);
		// Cleared so re-picking the same file fires `change` again. This is also what
		// makes the native control say no file is chosen, which is why the form says
		// what it read itself.
		input.value = '';
	}

	function pasteCSV() {
		if (csvText.trim().length === 0) {
			csvError = 'Paste CSV content first';
			return;
		}
		void ingestCSV(csvText, locale().page.bulkImport.feedback.pastedSource);
	}
	/** Whether the emails to those being assigned, and about what still needs an editor, are
	 * showing, before they are sent */
	let sending = $state(false);

	const submitText = $derived(
		namesPeople
			? (l: LocaleText) => l.page.bulkImport.button.submitNamed
			: (l: LocaleText) => l.page.bulkImport.button.submit
	);

	/** The venue's editors now, as the import finds them. */
	const editors = $derived([
		...new Set(topRoles.flatMap((role) => (candidatesByRole.get(role.id) ?? []).map((c) => c.id)))
	]);

	/** What the import will tell people: how many submissions each is given, counting a submission
	 * once for someone with two roles on it, and how many are left waiting for an editor. The same
	 * rules as bulk_import_submissions, which decides. */
	const outcome = $derived.by(() => {
		// The default editor or, failing that, the only one there is.
		const standing =
			editors.find((id) => id === venue.default_editor) ??
			(editors.length === 1 ? editors[0] : undefined);
		const given = new Map<string, number>();
		let waiting = 0;
		personMatches.forEach((matches, index) => {
			if (skipped.has(index)) return;
			const people = new Set(
				Object.values(matches).flatMap((m) => (m.status === 'resolved' ? [m.id] : []))
			);
			const named = topRoles.map((role) => matches[role.id]?.status);
			let edited = named.includes('resolved');
			// A name nobody matches still names the editor, so nobody else is given the row.
			if (!edited && !named.includes('unmatched') && standing !== undefined) {
				people.add(standing);
				edited = true;
			}
			if (!edited) waiting++;
			for (const person of people) given.set(person, (given.get(person) ?? 0) + 1);
		});
		return { given, waiting };
	});

	async function importRows(messages: EmailMessages) {
		// Also gates the button above: an import is one transaction sized by the
		// rows in front of it, and a second click while the first is still in the
		// air is a second mint and a batch of manuscripts the unique index then
		// refuses halfway through the editor's afternoon.
		importing = true;
		let imported = false;
		try {
			// Read before the await rather than inside the payload builder: `skipped`
			// is derived from `existingSubmissions`, which `handle` refetches, and what
			// is sent has to be what the table showed when the button was clicked.
			const leaveOut = new Set(skipped);
			const result = await handle(
				db().bulkImportSubmissions(
					venue.id,
					// flatMap rather than map: a row already at this venue is left out
					// entirely, while `index` stays each row's own so personMatches still
					// lines up with it.
					rows.flatMap((r, index) => {
						if (leaveOut.has(index)) return [];
						return [
							{
								title: r.title.trim(),
								externalID: r.externalID.trim(),
								previousID: r.previousID.trim() === '' ? null : r.previousID.trim(),
								expertise: r.expertise.trim() === '' ? null : r.expertise.trim(),
								submission_type: r.submissionType,
								note: r.note.trim() === '' ? null : r.note.trim(),
								// A confidently resolved name seats its scholar; a name that
								// matched nobody is kept as an unmatched assignment. An ambiguous one
								// already blocked the submit button above.
								people: Object.entries(personMatches[index]).flatMap(
									([role, m]): ImportedSubmission['people'] =>
										m.status === 'resolved'
											? [{ person: m.id, person_role: role }]
											: m.status === 'unmatched'
												? [{ name: (r.people[role] ?? '').trim(), person_role: role }]
												: []
								)
							}
						];
					}),
					importNote.trim() === '' ? null : importNote.trim(),
					auth().getUserID(),
					messages
				)
			);
			imported = Boolean(result);
			// The database's count, not `leaveOut.size`: it also covers rows this form
			// did not know were here -- the page left open while somebody else imported
			// -- which are the ones the editor has had no other warning about.
			if (typeof result === 'object' && result.skipped > 0)
				addFeedback(
					locale()
						.page.bulkImport.feedback.skipped.replaceAll(
							'{imported}',
							result.submissionIDs.length.toString()
						)
						.replaceAll('{skipped}', result.skipped.toString()),
					'success'
				);
		} finally {
			// In a `finally` so a throw cannot strand the form: the rows are still
			// there and still correct, and the editor has to be able to try again.
			importing = false;
		}
		if (imported) {
			// Before navigating, not as a consequence of it. See reset(). Reached
			// synchronously after `importing = false`, so the table is never rendered
			// holding the old rows against the refreshed ID list.
			reset();
			void goto(`/venue/${venuePath(venue)}/submissions`);
		}
		return imported;
	}
</script>

<Paragraph text={(l) => l.page.bulkImport.paragraph.intro} />

<h3><Text path={(l) => l.page.bulkImport.header.csv} /></h3>
<Note path={(l) => l.page.bulkImport.note.csv} />

<Form>
	<FileInput
		label={(l) => l.page.bulkImport.field.csvUpload.label}
		accept=".csv,text/csv"
		onChange={handleFileUpload}
	/>

	<!-- inline={false} renders a textarea. As a single-line input this field could
	     not hold a CSV at all: pasting multi-line text into an <input> flattens it
	     to one line, so every paste arrived as a header with no rows. Wrapped and
	     capped because the textarea grows to its content, and a real export is
	     hundreds of lines — it pushed the whole form off the screen. -->
	<div class="paste">
		<TextField
			strings={(l) => l.page.bulkImport.field.csvPaste}
			size={60}
			inline={false}
			testid="bulk-import-paste"
			bind:text={csvText}
		/>
	</div>
	<Button
		strings={(l) => l.page.bulkImport.button.parseCSV}
		testid="bulk-import-parse"
		active={csvText.trim().length > 0}
		action={pasteCSV}
	/>

	{#if csvError}
		<Feedback error text={() => csvError ?? ''} />
	{/if}

	{#if csvWarning}
		<Feedback warning text={csvWarning} testid="csv-ragged-warning" />
	{/if}

	<!-- The banner announcing this is dismissible; the fact is not. -->
	{#if loadedFile !== null}
		<Feedback
			testid="csv-loaded"
			text={(l) => l.page.bulkImport.feedback.loadedFrom}
			inputs={{ name: loadedFile, count: rows.length.toString() }}
		/>
	{/if}
</Form>

{#if csvHeaders.length > 0}
	<section bind:this={matchingSection}>
		<h3><Text path={(l) => l.page.bulkImport.header.mapping} /></h3>
		<Note path={(l) => l.page.bulkImport.note.mapping} />

		<Form>
			<Options
				strings={(l) => l.page.bulkImport.options.mapField.title}
				options={columnOptions(locale())}
				value={mapping.title ?? undefined}
				onChange={(header) => remap('title', header)}
			/>
			<Options
				strings={(l) => l.page.bulkImport.options.mapField.externalID}
				options={columnOptions(locale())}
				value={mapping.externalID ?? undefined}
				onChange={(header) => remap('externalID', header)}
			/>
			<Options
				strings={(l) => l.page.bulkImport.options.mapField.submissionType}
				options={columnOptions(locale())}
				value={mapping.submissionType ?? undefined}
				onChange={(header) => remap('submissionType', header)}
			/>
			<Options
				strings={(l) => l.page.bulkImport.options.mapField.expertise}
				options={columnOptions(locale())}
				value={mapping.expertise ?? undefined}
				onChange={(header) => remap('expertise', header)}
			/>
			<Options
				strings={(l) => l.page.bulkImport.options.mapField.previousID}
				options={columnOptions(locale())}
				value={mapping.previousID ?? undefined}
				onChange={(header) => remap('previousID', header)}
			/>
			<Options
				strings={(l) => l.page.bulkImport.options.mapField.note}
				options={columnOptions(locale())}
				value={mapping.note ?? undefined}
				onChange={(header) => remap('note', header)}
			/>

			{#if missingRequired.length > 0}
				<Feedback
					warning
					testid="mapping-missing-required"
					text={(l) =>
						l.page.bulkImport.feedback.missingRequired.replace(
							'{fields}',
							missingRequired.join(', ')
						)}
				/>
			{/if}

			{#if ignoredColumns.length > 0}
				<Feedback
					testid="mapping-ignored-columns"
					text={(l) => l.page.bulkImport.feedback.ignoredColumns}
					inputs={{ columns: ignoredColumns.join(', ') }}
				/>
			{/if}
		</Form>

		<!-- One column per role, rather than one column and a role: an export often
		     names an editor in chief and a handling editor in separate columns, which
		     are two people in two roles on the same manuscript. -->
		<h3><Text path={(l) => l.page.bulkImport.person.header} /></h3>
		{#if seatableRoles.length > 0}
			<Note path={(l) => l.page.bulkImport.person.note} />
			<Form>
				{#each seatableRoles as role (role.id)}
					<Options
						strings={(l) => ({
							label: (l.page.bulkImport.options.roleColumn.label ?? '').replace('{role}', role.name)
						})}
						options={columnOptions(locale())}
						value={roleColumns[role.id]}
						testid="role-column-{role.id}"
						onChange={(header) => remapRole(role.id, header)}
					/>
				{/each}
				{#if duplicateTopRoles.length > 1}
					<Feedback
						error
						testid="two-top-roles"
						text={(l) => l.page.bulkImport.feedback.twoTopRoles}
						inputs={{ roles: duplicateTopRoles.map((r) => r.name).join(', ') }}
					/>
				{/if}
			</Form>
		{:else}
			<Feedback text={(l) => l.page.bulkImport.person.noRole} />
		{/if}
	</section>
{/if}

<!-- One section, because these are one decision. When the file has a type column
     every distinct value gets a menu and those menus ARE the answer, so there is
     no separate default to compete with them — which matters, because "apply
     default to all" overwrote every row unconditionally and would silently undo
     the matching above it. When there is no type column the default is the only
     thing deciding, so it appears instead. -->
<h3><Text path={(l) => l.page.bulkImport.type.header} /></h3>

{#if typeValues.length > 0}
	<Note path={(l) => l.page.bulkImport.type.note} />
	<Form>
		{#each typeValues as { value, count } (value)}
			<Options
				strings={(l) => ({
					label: l.page.bulkImport.type.value
						.replace('{value}', value)
						.replace('{count}', count.toString())
				})}
				options={submissionTypes.map((type) => ({ value: type.id, label: type.name }))}
				value={typeAssignments[value.toLowerCase()] ?? defaultSubmissionType}
				testid="type-value-{value}"
				onChange={(type) => reassignType(value, type)}
			/>
		{/each}
		{#if unmatchedTypeValues.length > 0}
			<Feedback
				testid="type-values-unmatched"
				text={(l) => l.page.bulkImport.type.unmatched}
				inputs={{ values: unmatchedTypeValues.map((v) => v.value).join(', ') }}
			/>
		{/if}
	</Form>
{:else}
	<Note path={(l) => l.page.bulkImport.type.noColumn} />
	<Form>
		<Options
			strings={(l) => l.page.bulkImport.options.defaultSubmissionType}
			bind:value={defaultSubmissionType}
			options={submissionTypes.map((type) => ({ value: type.id, label: type.name }))}
		/>
		<Button strings={(l) => l.page.bulkImport.button.applyDefault} action={applyDefaultType} />
	</Form>
{/if}

<h3><Text path={(l) => l.page.bulkImport.header.rows} /></h3>

<!-- Said once here rather than once per row: the cells are barely wider than a
     word, so they carry only the fact and this carries the consequence. -->
{#if matchedRoles.length > 0}
	<Note path={(l) => l.page.bulkImport.person.unmatchedNote} />
{/if}

<!-- Full-bleed, like every other wide table in the app: seven fixed columns plus one
     per matched role, each with a min-width floor, so confined to the text column this
     is a narrow strip scrolled sideways while the window sits empty on either side.
     `Table`'s own `overflow-x: auto` still catches an import wide enough to outgrow
     even the viewport. Note this cannot be wrapped in a scroll container: an
     `overflow` ancestor clips the negative margin the bleed is made of. -->
<Table full>
	{#snippet header()}
		<th><Text path={(l) => l.page.bulkImport.column.title} /></th>
		<th><Text path={(l) => l.page.bulkImport.column.externalID} /></th>
		<th><Text path={(l) => l.page.bulkImport.column.expertise} /></th>
		<th><Text path={(l) => l.page.bulkImport.column.submissionType} /></th>
		{#each matchedRoles as role (role.id)}
			<th class="person">{role.name}</th>
		{/each}
		<th><Text path={(l) => l.page.bulkImport.column.previousID} /></th>
		<th><Text path={(l) => l.page.bulkImport.column.note} /></th>
		<th></th>
	{/snippet}
	{#each rows as row, index (index)}
		{@const err = rowError(row, index)}
		<tr data-testid="import-row-{index}">
			<td>
				<TextField
					strings={(l) => ({ ...l.page.bulkImport.field.title, label: '' })}
					bind:text={row.title}
					testid="import-row-{index}-title"
				/>
			</td>
			<td>
				<TextField
					strings={(l) => ({ ...l.page.bulkImport.field.externalID, label: '' })}
					bind:text={row.externalID}
					testid="import-row-{index}-externalid"
				/>
			</td>
			<td>
				<TextField
					strings={(l) => ({ ...l.page.bulkImport.field.expertise, label: '' })}
					bind:text={row.expertise}
				/>
			</td>
			<td>
				<Options
					strings={(l) => ({ ...l.page.bulkImport.options.submissionType, label: '' })}
					bind:value={row.submissionType}
					options={submissionTypes.map((t) => ({ value: t.id, label: t.name }))}
				/>
			</td>
			{#each matchedRoles as role (role.id)}
				{@const match = personMatches[index][role.id] ?? { status: 'none' }}
				<td class="person">
					<div class="person-stack">
						<TextField
							strings={(l) => ({ ...l.page.bulkImport.field.person, label: '' })}
							bind:text={row.people[role.id]}
							testid="import-row-{index}-person-{role.id}"
						/>
						{#if match.status === 'unmatched'}
							<Feedback
								error
								testid="import-row-{index}-unmatched"
								text={(l) => l.page.bulkImport.person.unmatched}
							/>
						{/if}
						{#if match.status !== 'none'}
							<!-- A choice pinned here can be undone; one the name resolved to on its
						     own is changed by editing the name, which is what it came from. -->
							<VolunteerPicker
								testid="import-row-{index}-picker-{role.id}"
								name={row.people[role.id] ?? ''}
								role={role.name}
								candidates={candidatesByRole.get(role.id) ?? []}
								chosen={match.status === 'resolved' ? match.id : undefined}
								choose={(id) => (row.peopleChoices[role.id] = id)}
								clear={row.peopleChoices[role.id] === undefined
									? undefined
									: () => delete row.peopleChoices[role.id]}
							/>
						{/if}
					</div>
				</td>
			{/each}
			<td>
				<TextField
					strings={(l) => ({ ...l.page.bulkImport.field.previousID, label: '' })}
					bind:text={row.previousID}
				/>
			</td>
			<td>
				<TextField
					strings={(l) => ({ ...l.page.bulkImport.field.note, label: '' })}
					bind:text={row.note}
				/>
			</td>
			<td>
				<Button
					strings={(l) => l.page.bulkImport.button.removeRow}
					active={rows.length > 1}
					action={() => removeRow(index)}
				/>
			</td>
		</tr>
		<!-- Skipped, not refused: this manuscript is already at the venue, so the row
	     is left out of the batch and everything else in the file still imports.
	     Named and linked, because which manuscript is already here is the question:
	     a re-exported queue and two different papers sharing one ID look identical
	     until you can open the one the venue already has. -->
		{#if rowSkipped(index)}
			{@const existing = skippedSubmission(row)}
			<tr>
				<td colspan={7 + matchedRoles.length}>
					<div class="skipped">
						<Feedback
							warning
							testid="import-row-{index}-skipped"
							text={(l) => l.page.bulkImport.row.skipped}
						/>
						{#if existing}
							<Link
								to="/venue/{venuePath(venue)}/submission/{existing.id}"
								icon={SubmissionLabel}
								size="small"
								testid="import-row-{index}-skipped-link"
							>
								{existing.label}
							</Link>
						{/if}
					</div>
				</td>
			</tr>
		{/if}
		{#if err}
			<tr>
				<td colspan={7 + matchedRoles.length}>
					<Feedback error text={err} />
				</td>
			</tr>
		{/if}
		<!-- Allowed, not blocked: somebody who was both the editor and the handling
	     editor did both jobs. But it is two payments for one paper, and an import
	     is where that mistake gets made fifty times at once. -->
		{#if doubleSeated.has(index)}
			<tr>
				<td colspan={7 + matchedRoles.length}>
					<Feedback
						warning
						testid="import-row-{index}-double-seated"
						text={(l) => l.page.bulkImport.person.doubleSeated}
					/>
				</td>
			</tr>
		{/if}
	{/each}
</Table>

<Form>
	<Button
		strings={(l) => l.page.bulkImport.button.addRow}
		testid="bulk-import-add-row"
		action={addRow}
	/>
</Form>

<h3><Text path={(l) => l.page.bulkImport.header.submit} /></h3>

<!-- When every row is already here there is nothing to import, and the submit
     button is inactive; say that rather than "importing 0 submissions" so the text
     matches the button. -->
{#if allSkipped}
	<Paragraph text={(l) => l.page.bulkImport.paragraph.allSkipped} />
{:else}
	<Paragraph
		text={(l) =>
			l.page.bulkImport.paragraph.mintSummary
				.replaceAll('{count}', importable.length.toString())
				.replaceAll('{total}', mintAmount.toString())}
	/>

	<!-- Said once for the batch as well as on each row: the table can run to hundreds
	     of rows, and how many of them this import is actually going to write is the
	     number the editor is deciding on. -->
	{#if !importing && skipped.size > 0}
		<Paragraph
			text={(l) =>
				l.page.bulkImport.paragraph.skipping.replaceAll('{count}', skipped.size.toString())}
		/>
	{/if}
{/if}

<!-- Importing without editors should be something the editor decided, not
     something they notice afterwards. This is the whole reason an unmatched name
     is allowed to pass. -->
{#each unmatchedByRole as { role, count } (role.id)}
	<Paragraph
		text={(l) =>
			(count === 1
				? l.page.bulkImport.paragraph.unseatedOne
				: l.page.bulkImport.paragraph.unseatedMany
			)
				.replaceAll('{count}', count.toString())
				.replaceAll('{role}', role.name)}
	/>
{/each}

<Form>
	<TextField strings={(l) => l.page.bulkImport.field.importNote} size={60} bind:text={importNote} />

	{#if sending && allRowsValid}
		<VenueSend
			{venue}
			notices={(names) => [
				...assignedNotices('SubmissionsAssignedEditor', names, outcome.given),
				...waitingNotice(names, outcome.waiting, [...new Set([...editors, ...venue.admins])])
			]}
			strings={submitText}
			ready={!importing}
			action={importRows}
			close={() => (sending = false)}
			testid="bulk-import-submit"
		/>
	{:else}
		<Button
			strings={opens(submitText)}
			testid="bulk-import-submit"
			active={allRowsValid && !importing}
			action={() => (sending = true)}
		/>
	{/if}
</Form>

<style>
	/* The wrapper exists so the matching panel can be scrolled to by reference
	   (see matchingSection). Being an element rather than a fragment makes it the
	   flex item in Page's .content column, which reverts everything inside it to
	   ordinary block flow — so its headings lost the 2rem gap that spaces every
	   other heading on the page. Repeating .content's own layout here restores
	   that, rather than giving h3 a margin globally: the app spaces headings by
	   ancestor gap, so a margin would stack on top of it everywhere. */
	section {
		display: flex;
		flex-direction: column;
		gap: calc(2 * var(--spacing));
	}

	/* The table has no column widths and lays out automatically, so a cell holding
	   a text field and a message collapses to the width of its longest word —
	   "Associate" on its own line, then "Editor" on the next. Wide enough for a
	   name and a short verdict beside it. */
	.person {
		min-width: 11em;
	}

	/* The name, what became of it, and the picker are three things; spaced as the
	   unmatched page spaces the same three, so a cell reads as chunks, not one block. */
	.person-stack {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
	}

	.paste :global(textarea) {
		max-height: 12em;
		overflow-y: auto;
	}

	/* Feedback's inline variant is an inline-block whose `align-self` does nothing
	   in a plain table cell, so the link beside it needs a flex line of its own to
	   sit on. Wraps, because a long title in a narrow column otherwise widens the
	   whole table. */
	.skipped {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: var(--spacing-half);
	}
</style>
