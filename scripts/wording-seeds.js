/**
 * Print the SQL that seeds which emails a venue can reword, from the email registry.
 *
 * The generator itself lives in src/email/wordingSeeds.ts, next to the registry it reads
 * and inside the typechecked project; this file only transpiles it so it can be run from the
 * command line. Usage: node scripts/wording-seeds.js
 */
import { build } from 'esbuild';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const dir = mkdtempSync(join(tmpdir(), 'rr-seeds-'));
try {
	const outfile = join(dir, 'seeds.mjs');
	await build({
		entryPoints: ['src/email/wordingSeeds.ts'],
		bundle: true,
		format: 'esm',
		platform: 'neutral',
		outfile,
		logLevel: 'silent'
	});
	const { wordingSeedSQL } = await import(pathToFileURL(outfile).href);
	console.log(wordingSeedSQL());
} finally {
	rmSync(dir, { recursive: true, force: true });
}
