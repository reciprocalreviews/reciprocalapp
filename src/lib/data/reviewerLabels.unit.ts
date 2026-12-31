import { describe, expect, test } from 'vitest';
import en from '../../../static/locales/en.json';
import { LABELS_PER_SET, REVIEWER_LABEL_SETS, reviewerLabel, reviewerName } from './reviewerLabels';

const { names } = en.view.betweenReviewers;

describe('reviewer labels', () => {
	test('each list has exactly as many different words as the database draws from', () => {
		for (const words of [names.letters, names.animals, names.fruits]) {
			expect(words).toHaveLength(LABELS_PER_SET);
			expect(new Set(words.map((word) => word.toLowerCase())).size).toBe(LABELS_PER_SET);
			expect(words.every((word) => word.trim() === word && word !== '')).toBe(true);
		}
	});
	test('says a number as it is', () => {
		expect(reviewerLabel(en, 'numbers', 4)).toBe('4');
		expect(reviewerLabel(en, 'numbers', 57)).toBe('57');
	});
	test('takes a word by its place, and numbers it once the list runs out', () => {
		expect(reviewerLabel(en, 'letters', 1)).toBe('A');
		expect(reviewerLabel(en, 'letters', 26)).toBe('Z');
		expect(reviewerLabel(en, 'letters', 27)).toBe('A 2');
		expect(reviewerLabel(en, 'animals', 52)).toBe(`${names.animals[25]} 2`);
		expect(reviewerLabel(en, 'fruits', 53)).toBe(`${names.fruits[0]} 3`);
	});
	test('never gives two places the same label', () => {
		for (const set of REVIEWER_LABEL_SETS) {
			const labels = Array.from({ length: 99 }, (_, index) => reviewerLabel(en, set, index + 1));
			expect(new Set(labels).size).toBe(99);
		}
	});
	test('follows the role, which stands alone without one', () => {
		const role_name = 'Reviewer';
		expect(reviewerName(en, { role_name, label_set: 'numbers', label_item: 4 })).toBe('Reviewer 4');
		expect(reviewerName(en, { role_name, label_set: null, label_item: null })).toBe('Reviewer');
	});
});
