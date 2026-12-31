
-- Enforce one live application per OTP account and index all foreign keys used by the workflow.
create unique index if not exists matrimony_applications_one_live_application_per_account
  on public.matrimony_applications(submitted_by_user_id)
  where status in ('प्राप्त','जाँचाधीन','सुधार हेतु वापस','स्वीकृत');
create index if not exists matrimony_applications_submitter_idx on public.matrimony_applications(submitted_by_user_id);
create index if not exists member_accounts_approved_by_idx on public.member_accounts(approved_by);
create index if not exists interest_requests_requester_idx on public.interest_requests(requester_user_id);
create index if not exists family_consents_profile_idx on public.family_consents(profile_id);
create index if not exists family_consents_consented_by_idx on public.family_consents(consented_by);
create index if not exists profile_verifications_application_idx on public.profile_verifications(matrimony_application_id);
create index if not exists profile_verifications_profile_idx on public.profile_verifications(profile_id);
create index if not exists profile_verifications_reviewer_idx on public.profile_verifications(reviewed_by);
create index if not exists profile_activity_actor_idx on public.profile_activity_logs(actor_user_id);
create index if not exists profile_activity_profile_idx on public.profile_activity_logs(profile_id);
create index if not exists profile_activity_interest_idx on public.profile_activity_logs(interest_request_id);

drop policy if exists deny_direct_interest_requests on public.interest_requests;
create policy deny_direct_interest_requests on public.interest_requests
  for all to anon, authenticated using (false) with check (false);
drop policy if exists deny_direct_family_consents on public.family_consents;
create policy deny_direct_family_consents on public.family_consents
  for all to anon, authenticated using (false) with check (false);
drop policy if exists deny_direct_approved_contacts on public.approved_contacts;
create policy deny_direct_approved_contacts on public.approved_contacts
  for all to anon, authenticated using (false) with check (false);
drop policy if exists deny_direct_profile_activity_logs on public.profile_activity_logs;
create policy deny_direct_profile_activity_logs on public.profile_activity_logs
  for all to anon, authenticated using (false) with check (false);
