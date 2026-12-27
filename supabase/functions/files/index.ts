import 'edge-runtime';
import { createClient } from 'supabase';
import { createHash } from 'node:crypto';
import type { Database } from '../../../src/data/database.ts';
import { requireSecretKey } from '../_shared/auth.ts';
import { corsHeaders } from '../_shared/cors.ts';
import { FILE_TYPES, FileEnds, looksLike } from '../_shared/files.ts';

/**
 * Move files authors send with a paper in and out of private storage (#59).
 *
 * The bucket has no policies, so nobody's own session reaches it. This function can, with the
 * project's secret key, and decides nothing itself: it asks a database function AS ITS CALLER,
 * and signs a link only once that has agreed. The database function checks access and writes the
 * download log, so there is no link without a log entry.
 *
 * - `start` { draft or submission, kind, alternative, name, size }: a link to upload one file to.
 * - `finish` { file }: read what arrived, and accept or refuse it.
 * - `download` { file }: a link that works for a minute.
 * - `remove` { files }: delete them. Only the database asks, from private.sweep_files.
 *
 * Links are returned without the server's address, because the address this function knows the
 * project by is not always one a browser can reach.
 */

const BUCKET = 'submission-files';

/** Long enough to follow the link, and too short to pass on. */
const DOWNLOAD_SECONDS = 60;

const reply = (body: unknown, status = 200) =>
	new Response(JSON.stringify(body), {
		status,
		headers: { ...corsHeaders, 'Content-Type': 'application/json' }
	});

/** Refuse with a code the app has words for: a database function's, or `mismatch`. */
const refuse = (code: string | undefined, status = 400) =>
	reply({ code: code ?? 'failed' }, status);

const text = (value: unknown) => (typeof value === 'string' ? value : '');

const relative = (link: string) => {
	const { pathname, search } = new URL(link, 'http://localhost');
	// The client library puts the storage service's path in front; its API returns links without.
	return `${pathname.startsWith('/storage/v1') ? '' : '/storage/v1'}${pathname}${search}`;
};

async function handle(request: Request): Promise<Response> {
	const url = Deno.env.get('SUPABASE_URL') ?? '';
	const secret = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
	const server = createClient<Database>(url, secret, {
		auth: { persistSession: false, autoRefreshToken: false }
	});
	const bucket = server.storage.from(BUCKET);

	const body = await request.json().catch(() => null);
	if (typeof body !== 'object' || body === null) return refuse('request');

	if (body.action === 'remove') {
		const denied = await requireSecretKey(request, corsHeaders);
		if (denied) return denied;
		const files = Array.isArray(body.files) ? body.files.map(text).slice(0, 1000) : [];
		if (files.length === 0) return reply({ removed: 0 });
		// Says nothing of files that were never uploaded, which are as gone as the rest.
		const { error } = await bucket.remove(files);
		if (error) throw error;
		const { error: noted } = await server.rpc('files_removed', { _files: files });
		if (noted) throw noted;
		return reply({ removed: files.length });
	}

	// The caller, with the public key and session their browser sent.
	const caller = createClient<Database>(url, request.headers.get('apikey') ?? '-', {
		auth: { persistSession: false, autoRefreshToken: false },
		global: { headers: { Authorization: request.headers.get('Authorization') ?? '' } }
	});
	const file = text(body.file);

	if (body.action === 'start') {
		const upload = {
			_kind: text(body.kind),
			_name: text(body.name),
			_size: typeof body.size === 'number' ? body.size : 0,
			_alternative: body.alternative === true
		};
		const { data: id, error } = await (typeof body.submission === 'string'
			? caller.rpc('start_version_upload', { _submission: body.submission, ...upload })
			: caller.rpc('start_file_upload', { _draft: text(body.draft), ...upload }));
		if (error) return refuse(error.code);
		const { data: row, error: rowError } = await caller.rpc('check_file_upload', { _file: id });
		if (rowError) return refuse(rowError.code);
		const { data: link, error: linkError } = await bucket.createSignedUploadUrl(id);
		if (linkError) throw linkError;
		return reply({ file: id, link: relative(link.signedUrl), type: FILE_TYPES[row[0].format] });
	}

	if (body.action === 'finish') {
		const { data: rows, error } = await caller.rpc('check_file_upload', { _file: file });
		if (error) return refuse(error.code);
		const [expected] = rows;

		const stored = await fetch(`${url}/storage/v1/object/${BUCKET}/${file}`, {
			headers: { apikey: secret, Authorization: `Bearer ${secret}` }
		});
		// Nothing has arrived, so the link can still be used.
		if (!stored.ok || stored.body === null) {
			await stored.body?.cancel();
			return refuse('missing');
		}
		const ends = new FileEnds();
		const hash = createHash('sha256');
		for await (const chunk of stored.body) {
			ends.add(chunk);
			hash.update(chunk);
		}

		if (ends.size !== expected.size || !looksLike(expected.format, ends)) {
			const { error: rejected } = await server.rpc('reject_file_upload', { _file: file });
			if (rejected) throw rejected;
			return refuse('mismatch');
		}
		const { error: finished } = await server.rpc('finish_file_upload', {
			_file: file,
			_sha256: hash.digest('hex')
		});
		if (finished) {
			// Its paper can no longer take it, so it isn't waiting for another try.
			await server.rpc('reject_file_upload', { _file: file });
			return refuse(finished.code);
		}
		return reply({ file });
	}

	if (body.action === 'download') {
		const { data: rows, error } = await caller.rpc('open_file', { _file: file });
		if (error) return refuse(error.code);
		const { data: link, error: linkError } = await bucket.createSignedUrl(file, DOWNLOAD_SECONDS, {
			download: rows[0].name
		});
		if (linkError) throw linkError;
		return reply({ link: relative(link.signedUrl) });
	}

	return refuse('request');
}

Deno.serve(async (request) => {
	if (request.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
	try {
		return await handle(request);
	} catch (error) {
		// No names or links: only what went wrong.
		console.error('files:', error instanceof Error ? error.message : JSON.stringify(error));
		return refuse('failed', 500);
	}
});
