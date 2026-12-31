
-- Do not let a verified applicant attach a private photo owned by another account.
drop policy if exists matrimony_applications_verified_insert on public.matrimony_applications;
create policy matrimony_applications_verified_insert on public.matrimony_applications
for insert to authenticated
with check (
  submitted_by_user_id=(select auth.uid())
  and consent=true and directory_consent=true
  and status='प्राप्त' and review_note is null
  and length(regexp_replace(coalesce(mobile,''),'[^0-9]','','g'))=10
  and right(regexp_replace(coalesce(auth.jwt() ->> 'phone',''),'[^0-9]','','g'),10)=regexp_replace(coalesce(mobile,''),'[^0-9]','','g')
  and (photo_path is null or photo_path like 'profiles/'||(select auth.uid())::text||'/%')
  and ((applicant_type='युवक' and date_of_birth + interval '21 years' <= current_date)
    or (applicant_type='युवती' and date_of_birth + interval '18 years' <= current_date))
);
