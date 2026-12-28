// What Markdown means here lives beside the edge functions
// (supabase/functions/_shared/markdown.ts), because the `resend` function uses it too, for the
// emails a venue words itself. Deno only bundles files under supabase/functions.
//
// Re-exported here so application code imports it from one place, as src/email/templates.ts is.
export * from '../../../supabase/functions/_shared/markdown';
