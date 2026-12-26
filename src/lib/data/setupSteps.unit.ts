import { describe, expect, it } from 'vitest';
import { hashForStep, SETUP_STEPS, stepForHash } from './setupSteps';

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
		expect(stepForHash('#visibility')).toBe('reviewing');
		expect(stepForHash('#preference-levels')).toBe('reviewing');
		expect(stepForHash('#decline-reasons')).toBe('reviewing');
		expect(stepForHash('#templates')).toBe('connect');
		expect(stepForHash('#bulk-import')).toBe('connect');
	});

	it('keeps the hash other pages link to for activating a venue', () => {
		expect(hashForStep('activate')).toBe('#status');
	});
});
