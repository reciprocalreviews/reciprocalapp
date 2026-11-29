// Currency health lives beside the edge functions (supabase/functions/_shared/currencyHealth.ts)
// because the `remind` function's monthly minter digest works out the same alerts the currency
// page shows, and Deno only bundles files under supabase/functions.
//
// Re-exported here so application code keeps importing it from one place.
export * from '../../../supabase/functions/_shared/currencyHealth';
