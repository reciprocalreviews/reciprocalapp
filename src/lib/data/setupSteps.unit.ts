import { readdirSync, readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { hashForStep, SETUP_STEPS, setupSteps, stepForHash } from './setupSteps';

describe('stepForHash', () => {
	it('opens each step from its own hash', () => {
		for (const step of SETUP_STEPS) expect(stepForHash(hashForStep(step.id))).toBe(step.id);
	});

	it('opens the first step without a hash, or with one it does not know', () => {
		expect(stepForHash('')).toBe('name');
		expect(stepForHash('#')).toBe('name');
		expect(stepForHash('#nonsense')).toBe('name');
		expect(stepForHash('#constructor')).toBe('name');
	});

	it('keeps links to headings that used to be steps of their own', () => {
		expect(stepForHash('#hosting')).toBe('reviewing');
		expect(stepForHash('#submission-questions')).toBe('reviewing');
		expect(stepForHash('#between-reviewers')).toBe('forms');
		expect(stepForHash('#who-decides')).toBe('decisions');
		expect(stepForHash('#visibility')).toBe('reviewing');
		expect(stepForHash('#emails')).toBe('emails');
		expect(stepForHash('#preference-levels')).toBe('reviewing');
		expect(stepForHash('#decline-reasons')).toBe('reviewing');
		expect(stepForHash('#templates')).toBe('connect');
		expect(stepForHash('#bulk-import')).toBe('connect');
	});

	it('knows every heading on the page, so a link copied from one opens its step', () => {
		const folder = 'src/routes/[[lang]]/venue/[venueid]/settings';
		const anchors = readdirSync(folder)
			.filter((name) => name.endsWith('.svelte'))
			.flatMap((name) => [
				...readFileSync(`${folder}/${name}`, 'utf8').matchAll(/<Subheader\b[^>]*?\sid="([^"]+)"/g)
			])
			.map((match) => match[1]);
		expect(anchors).toContain('invitations');
		const first = SETUP_STEPS[0].id;
		expect(anchors.filter((anchor) => stepForHash(`#${anchor}`) === first)).toEqual([]);
	});

	it('leaves review forms and decisions out for a venue that reviews elsewhere', () => {
		const all = setupSteps(true).map(({ id }) => id);
		const elsewhere = setupSteps(false).map(({ id }) => id);
		expect(all.filter((id) => !elsewhere.includes(id))).toEqual(['forms', 'decisions']);
	});

	it('keeps the hash other pages link to for activating a venue', () => {
		expect(hashForStep('activate')).toBe('#status');
	});
});
