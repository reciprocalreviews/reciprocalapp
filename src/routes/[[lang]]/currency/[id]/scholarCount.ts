import type LocaleText from '#lib/locales/Locale.js';

/** "3 scholars", for a bar's count. */
export function scholarCount(locale: LocaleText, count: number): string {
	return count === 1
		? locale.page.currency.health.scholarsOne
		: locale.page.currency.health.scholars.replace('{count}', count.toLocaleString());
}
