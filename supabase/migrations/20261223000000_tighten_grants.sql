-- Signed-in users may update every venue column except its id and its currency. A venue's
-- currency changes only when its currency is merged into another (_finish_merger, a definer
-- function); venue_currency_is_fixed (RR037) remains as a second guard. A column-level revoke
-- alone would be a no-op under the table-wide grant, so table UPDATE is revoked and the other
-- columns re-granted. Signed-out visitors never update venues.
revoke update on table public.venues from anon, authenticated;

grant update (title, description, url, welcome_amount, admins, inactive, anonymous_assignments, transaction_reminder_frequency_days, transaction_reminder_time, payment_free, vet_thanks, slug, short_title, review_system_url, relevant_venues, default_editor, role_expertise_prompt, offer_expertise_prompt) on public.venues to authenticated;

-- Privileges in public match production's.
--
-- Production has no default privileges in public: a new table, sequence or function there is
-- granted only what a migration writes out. Local, CI and staging inherited default grants
-- (from 20240804220046_remote_schema.sql and the Supabase image) that handed anon,
-- authenticated and service_role everything on every new object, so they tested against
-- looser permissions than production enforces. This turns those defaults off and revokes,
-- object by object, exactly what production lacks. In production every statement is a no-op.
--
-- PostgreSQL itself still grants EXECUTE on a new function to PUBLIC, so a function that
-- signed-out visitors must not call still needs `revoke execute ... from public, anon`.

alter default privileges for role postgres in schema public
revoke all on tables from anon, authenticated, service_role;

alter default privileges for role postgres in schema public
revoke all on sequences from anon, authenticated, service_role;

alter default privileges for role postgres in schema public
revoke all on functions from anon, authenticated, service_role;

revoke execute on function public._assignment_pay(_assignment uuid) from service_role;
revoke execute on function public._assignment_pay_excluding(_assignment uuid, _excluded uuid[]) from service_role;
revoke execute on function public._authorize_bulk_submissions(_venue uuid) from service_role;
revoke execute on function public._backfill_shortfall_mints() from service_role;
revoke execute on function public._choose_editor(_venue uuid, _authors uuid[], _submission uuid) from service_role;
revoke execute on function public._enroll_volunteer(_caller uuid, _volunteer uuid) from service_role;
revoke execute on function public._exchange_minters(_exchange uuid) from service_role;
revoke execute on function public._finish_merger(_exchange uuid) from service_role;
revoke execute on function public._finish_submission(_submission_id uuid, _closer uuid, _payment_purpose_template text, _mint_purpose_template text) from service_role;
revoke execute on function public._hand_off_editor_on_conflict() from service_role;
revoke execute on function public._live_amount(_currency uuid, _amount integer) from service_role;
revoke execute on function public._live_currency(_currency uuid) from service_role;
revoke execute on function public._merge_step(_exchange uuid, _budget integer) from service_role;
revoke execute on function public._move_tokens(_currency uuid, _from_scholar uuid, _from_venue uuid, _to_scholar uuid, _to_venue uuid, _amount integer, _shortfall_message text, _mint_shortfall boolean, _mint_creator uuid, _mint_purpose text) from service_role;
revoke execute on function public._notify_exchange(_exchange uuid, _event text, _actor uuid, _detail text) from service_role;
revoke execute on function public._notify_new_volunteer(_venueid uuid, _roleid uuid, _scholarid uuid) from service_role;
revoke execute on function public._notify_unmatched_name_joined(_scholar uuid) from service_role;
revoke execute on function public._offer_limit(_role uuid, _scholar uuid) from service_role;
revoke execute on function public._propose_exchange(_kind exchange_kind, _from uuid, _to uuid, _amount_from integer, _amount_to integer, _note text) from service_role;
revoke execute on function public._require_live_currency(_currency uuid) from service_role;
revoke execute on function public._rescale(_amount integer, _from integer, _to integer) from service_role;
revoke execute on function public._seed_decline_reasons() from service_role;
revoke execute on function public._settle_exchange(_exchange uuid, _actor uuid) from service_role;
revoke execute on function public._welcome_volunteer(_welcomer uuid, _scholar uuid, _roleid uuid, _reason text) from service_role;
revoke execute on function public.accept_role_invite(_volunteer_id uuid, _response invited, _expertise text, _papers integer) from service_role;
revoke execute on function public.add_to_role(_role uuid, _scholars uuid[]) from service_role;
revoke execute on function public.add_to_role_and_match(_venue uuid, _name text, _role uuid, _scholar uuid) from service_role;
revoke execute on function public.assign_submissions(_venue uuid, _role uuid, _rows jsonb, _dry_run boolean) from service_role;
revoke execute on function public.assignment_loads(_venue uuid, _scholars uuid[]) from service_role;
revoke execute on function public.audit_log_append_only() from anon, authenticated, service_role;
revoke execute on function public.authors_can_cover(_currency uuid, _scholars uuid[], _amounts integer[]) from service_role;
revoke execute on function public.backfill_orcid_profiles(_limit integer) from service_role;
revoke execute on function public.call_for_volunteers_status(_role uuid) from service_role;
revoke execute on function public.can_approve_assignment(_submission uuid, _role uuid) from anon, service_role;
revoke execute on function public.can_claim_editor_role(_submission uuid, _role uuid) from anon, service_role;
revoke execute on function public.can_scout_volunteers(_venue uuid) from service_role;
revoke execute on function public.can_see_balances(_currency uuid) from service_role;
revoke execute on function public.can_see_submission_authors(_submission uuid) from service_role;
revoke execute on function public.can_see_volunteer(_volunteer uuid) from service_role;
revoke execute on function public.can_staff_role(_role uuid) from service_role;
revoke execute on function public.close_submission(_submission_id uuid, _pay uuid[], _remove uuid[], _payment_purpose_template text, _mint_purpose_template text) from service_role;
revoke execute on function public.close_submissions(_venue uuid, _submissions uuid[], _pay_editors boolean, _payment_purpose_template text, _mint_purpose_template text) from service_role;
revoke execute on function public.completed_counts(_venue uuid, _scholars uuid[]) from service_role;
revoke execute on function public.create_role(_venue uuid, _name text, _description text) from anon, service_role;
revoke execute on function public.create_volunteer(_scholarid uuid, _roleid uuid, _accepted boolean, _compensate boolean, _papers integer, _expertise text) from service_role;
revoke execute on function public.currency_holder_counts(_currency uuid) from service_role;
revoke execute on function public.decline_offer(_assignment uuid, _reason text, _reason_id uuid) from service_role;
revoke execute on function public.decline_venue_proposal(_proposal_id uuid) from service_role;
revoke execute on function public.delete_submissions(_venue uuid, _submissions uuid[]) from service_role;
revoke execute on function public.enforce_assignment_updates() from authenticated, service_role;
revoke execute on function public.enforce_offer_rules() from authenticated, service_role;
revoke execute on function public.ensure_scholar() from service_role;
revoke execute on function public.erase_scholar(_scholar uuid, _note text) from service_role;
revoke execute on function public.export_scholar_data(_scholar uuid) from service_role;
revoke execute on function public.isvenueinactive(_venueid uuid) from anon, authenticated, service_role;
revoke execute on function public.log_audit_event() from service_role;
revoke execute on function public.log_token_event() from service_role;
revoke execute on function public.match_assignments(_venue uuid, _name text, _role uuid, _scholar uuid) from service_role;
revoke execute on function public.my_offer_budget(_role uuid) from service_role;
revoke execute on function public.my_submissions() from service_role;
revoke execute on function public.my_thanks(_submission uuid) from service_role;
revoke execute on function public.notify_submission_id_change() from service_role;
revoke execute on function public.notify_unmatched_name_joined() from service_role;
revoke execute on function public.offer_notice_recipients(_submission uuid, _role uuid) from service_role;
revoke execute on function public.orcid_mirror_health() from service_role;
revoke execute on function public.pay_missed_work(_submission uuid, _role uuid, _scholar uuid, _payment_purpose_template text, _mint_purpose_template text) from service_role;
revoke execute on function public.pending_email_verification() from service_role;
revoke execute on function public.person_name_key(_name text) from anon, authenticated, service_role;
revoke execute on function public.place_offer(_submission uuid, _role uuid, _expertise text, _preference uuid) from service_role;
revoke execute on function public.queue_call_for_volunteers(_role uuid, _note text) from service_role;
revoke execute on function public.queue_email(_event text, _args text[], _scholars uuid[], _proposal uuid, _venue uuid) from service_role;
revoke execute on function public.queue_steward_email(_event text, _args text[]) from service_role;
revoke execute on function public.queue_thanks_emails(_thanks_id uuid, _audience text) from service_role;
revoke execute on function public.refund_submissions(_venue uuid, _submissions uuid[], _purpose_template text) from service_role;
revoke execute on function public.remove_volunteer(_volunteer_id uuid) from service_role;
revoke execute on function public.request_compensation(_venue uuid, _externalid text, _role uuid) from service_role;
revoke execute on function public.request_orcid_refresh(_scholars uuid[], _force boolean) from service_role;
revoke execute on function public.resolve_venue_reply_to() from anon, authenticated, service_role;
revoke execute on function public.scholar_approver_roles() from service_role;
revoke execute on function public.scholar_balances(_currency uuid, _scholars uuid[]) from service_role;
revoke execute on function public.scholar_identity(_meta jsonb) from service_role;
revoke execute on function public.scholar_tasks() from service_role;
revoke execute on function public.set_steward(_scholar uuid, _steward boolean) from service_role;
revoke execute on function public.set_submission_open_to_volunteers(_submission uuid, _open boolean) from service_role;
revoke execute on function public.set_submissions_open_to_volunteers(_venue uuid, _submissions uuid[], _open boolean) from service_role;
revoke execute on function public.settle_exchanges_on_minter_change() from service_role;
revoke execute on function public.steward_inbox() from anon, service_role;
revoke execute on function public.submission_authors(_submissions uuid[]) from service_role;
revoke execute on function public.submission_charges(_submissions uuid[]) from service_role;
revoke execute on function public.submission_has_editor(_submission uuid) from anon, service_role;
revoke execute on function public.submission_offers_closed(_submission uuid) from service_role;
revoke execute on function public.submissions_need_active_venue() from anon, authenticated, service_role;
revoke execute on function public.token_events_append_only() from anon, authenticated, service_role;
revoke execute on function public.transactions_immutable() from anon, authenticated, service_role;
revoke execute on function public.unmatched_name_scholars(_venue uuid, _name text, _role uuid) from service_role;
revoke execute on function public.venue_currency_is_fixed() from anon, authenticated, service_role;
revoke execute on function public.venue_default_editor_is_editor() from service_role;
revoke execute on function public.venue_needs_address_to_activate() from service_role;
revoke execute on function public.venue_reply_to(_venue uuid) from anon, authenticated, service_role;
revoke execute on function public.venue_submission_editors(_venue uuid) from anon, service_role;
revoke execute on function public.venue_volunteer_counts(_venue uuid) from service_role;
revoke execute on function public.volunteers_need_active_venue() from anon, authenticated, service_role;

revoke truncate, references, trigger on table public.audit_log from service_role;
revoke truncate, references, trigger on table public.erasures from service_role;
revoke insert, update, delete, truncate, references, trigger on table public.notification_preferences from service_role;
revoke insert, update, delete, truncate, references, trigger on table public.optional_emails from service_role;
revoke truncate, references, trigger on table public.reconciliations from service_role;
revoke truncate, references, trigger on table public.token_events from service_role;
revoke insert, select, update, delete, truncate, references, trigger on table public.unmatched_assignments from anon;
revoke insert, update, truncate, references, trigger on table public.unmatched_assignments from authenticated;

revoke select, update, usage on sequence public.audit_log_seq_seq from anon;
revoke select, update, usage on sequence public.audit_log_seq_seq from authenticated;
revoke select, update, usage on sequence public.audit_log_seq_seq from service_role;
revoke select, update, usage on sequence public.token_events_seq_seq from anon;
revoke select, update, usage on sequence public.token_events_seq_seq from authenticated;
revoke select, update, usage on sequence public.token_events_seq_seq from service_role;
revoke select, update, usage on sequence public.transactions_seq_seq from anon;
revoke select, update on sequence public.transactions_seq_seq from authenticated;
revoke select, update on sequence public.transactions_seq_seq from service_role;
