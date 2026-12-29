import type LocaleText from '#lib/locales/Locale.js';
import type { ButtonText, ConfirmButtonText } from '#lib/locales/Locale.js';

/** What a button says when it opens SendEmail, which asks its question instead. */
export function opens(strings: (locale: LocaleText) => ButtonText | ConfirmButtonText) {
	return (locale: LocaleText): ButtonText => {
		const { label, tip } = strings(locale);
		return { label: `${label}…`, tip };
	};
}
