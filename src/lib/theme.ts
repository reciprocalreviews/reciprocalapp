/**
 * The reader's colour theme, chosen with the emoji at the end of the nav row.
 *
 * Three settings rather than two, so a reader who tried the dark theme can go back to
 * following their device instead of being pinned to light. "auto" is stored as nothing at
 * all: it is the default, and a missing key is what every reader starts with.
 *
 * The stored value is applied before the first paint by a script in `src/app.html`, which
 * reads the same key. Keep the two in step.
 */

export type Theme = 'light' | 'dark' | 'auto';

/** The `localStorage` key, also read by the script in `src/app.html`. */
export const THEME_KEY = 'rr-theme';

/** The order a click moves through. */
const CYCLE: Theme[] = ['light', 'dark', 'auto'];

/** The setting after this one. */
export function nextTheme(theme: Theme): Theme {
	return CYCLE[(CYCLE.indexOf(theme) + 1) % CYCLE.length];
}

/** Interpret a stored value; anything that is not an explicit choice means "auto". */
export function parseTheme(stored: string | null | undefined): Theme {
	return stored === 'light' || stored === 'dark' ? stored : 'auto';
}

/** The setting in force in this browser. Storage can be absent or refuse access. */
export function readTheme(): Theme {
	try {
		return parseTheme(localStorage.getItem(THEME_KEY));
	} catch {
		return 'auto';
	}
}

/** Put a setting into force on the page now, and remember it for the next one. */
export function applyTheme(theme: Theme): void {
	const root = document.documentElement;
	if (theme === 'auto') delete root.dataset.theme;
	else root.dataset.theme = theme;
	try {
		if (theme === 'auto') localStorage.removeItem(THEME_KEY);
		else localStorage.setItem(THEME_KEY, theme);
	} catch {
		// Not remembered, but still in force for this page; nothing worth telling anyone.
	}
}
