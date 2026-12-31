
-- Remove Supabase default table privileges first; RLS does not restrict TRUNCATE.
revoke all on table public.matrimony_applications, public.member_accounts, public.matrimony_profiles,
  public.profile_verifications, public.interest_requests, public.family_consents,
  public.approved_contacts, public.profile_activity_logs
from public, anon, authenticated;

grant select on public.matrimony_applications to authenticated;
grant insert (
  submitted_by_user_id, applicant_type, full_name, date_of_birth, complexion,
  father_name, father_occupation, mother_name, mother_occupation,
  own_gotra, mother_gotra, grandmother_gotra, education, occupation,
  mobile, alternate_mobile, full_address, district, tehsil, photo_path,
  consent, directory_consent, photo_directory_consent
) on public.matrimony_applications to authenticated;
grant update on public.matrimony_applications to authenticated;
grant select on public.member_accounts to authenticated;
grant select on public.matrimony_profiles to authenticated;
grant select on public.profile_verifications to authenticated;
