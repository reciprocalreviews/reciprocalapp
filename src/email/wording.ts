// Rendered at send time by the `resend` edge function, so it lives beside it. Kept apart from
// ./templates, which most pages load, because this one brings the Markdown parser with it.
export * from '../../supabase/functions/_shared/wording';
