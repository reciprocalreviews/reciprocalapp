import { describe, expect, test } from 'vitest';
import en from '#locales/en.json';
import type Locale from '../locales/Locale';
import { missingRoleAnswers, offerQuestion, roleQuestion } from './expertisePrompts';

const locale: Locale = en;

describe('roleQuestion', () => {
	test('asks the default, naming the role', () => {
		expect(roleQuestion(null, locale, 'Reviewer')).toBe(
			'Which topics and methods could you evaluate as Reviewer here? List short phrases, separated by commas.'
		);
	});
	test("asks the venue's wording, naming the role wherever it says {role}", () => {
		expect(roleQuestion('As {role}, which subfields can you judge? ({role})', locale, 'AE')).toBe(
			'As AE, which subfields can you judge? (AE)'
		);
	});
	test('treats a blank wording as none', () => {
		expect(roleQuestion('   ', locale, 'Reviewer')).toContain('as Reviewer here?');
	});
});

describe('offerQuestion', () => {
	test('asks the default', () => {
		expect(offerQuestion(null, locale)).toBe(
			'What topical and/or methods expertise do you believe you can evaluate for this submission?'
		);
	});
	test("asks the venue's wording", () => {
		expect(offerQuestion('Which parts of this paper can you judge?', locale)).toBe(
			'Which parts of this paper can you judge?'
		);
	});
});

describe('missingRoleAnswers', () => {
	test('is nothing once both are answered', () => {
		expect(missingRoleAnswers({ expertise: 'surveys', papers: 2 })).toBe(undefined);
	});
	test('names expertise when only that is missing', () => {
		expect(missingRoleAnswers({ expertise: '  ', papers: 2 })).toBe('expertise');
	});
	test('names the limit when only that is missing', () => {
		expect(missingRoleAnswers({ expertise: 'surveys', papers: null })).toBe('papers');
		expect(missingRoleAnswers({ expertise: 'surveys', papers: 0 })).toBe('papers');
	});
	test('names both when neither is given', () => {
		expect(missingRoleAnswers({ expertise: '', papers: null })).toBe('both');
	});
});
