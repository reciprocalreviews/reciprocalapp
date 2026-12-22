// The pager lives beside the edge functions (supabase/functions/_shared/allRows.ts) because
// the `remind` function needs it too, and Deno only bundles files under supabase/functions.
//
// Re-exported here so application code keeps importing it from one place.
export * from '../../../supabase/functions/_shared/allRows';
