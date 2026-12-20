// Exchange rate arithmetic lives beside the edge functions
// (supabase/functions/_shared/exchange.ts), as currency health does, so that the weekly
// reminder and the app cannot disagree about a rate.
//
// Re-exported here so application code keeps importing it from one place.
export * from '../../../supabase/functions/_shared/exchange';
