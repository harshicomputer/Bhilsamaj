
create or replace function public.submit_matrimony_correction(p_application_id uuid, p_changes jsonb)
returns table (application_number bigint, status text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_phone text;
  v_application public.matrimony_applications%rowtype;
begin
  if v_uid is null then raise exception 'कृपया मोबाइल OTP से लॉगिन करें।'; end if;
  if jsonb_typeof(p_changes) <> 'object' then raise exception 'सुधार जानकारी सही प्रारूप में नहीं है।'; end if;
  if exists (
    select 1 from jsonb_object_keys(p_changes) as key_name
    where key_name not in (
      'applicant_type','full_name','date_of_birth','complexion',
      'father_name','father_occupation','mother_name','mother_occupation',
      'own_gotra','mother_gotra','grandmother_gotra','education','occupation',
      'mobile','alternate_mobile','full_address','district','tehsil',
      'photo_path','photo_directory_consent'
    )
  ) then raise exception 'सुधार अनुरोध में अनधिकृत फ़ील्ड है।'; end if;
  select u.phone into v_phone from auth.users u
  where u.id=v_uid and u.phone_confirmed_at is not null;
  if v_phone is null then raise exception 'मोबाइल OTP सत्यापित नहीं है।'; end if;
  select * into v_application from public.matrimony_applications a
  where a.id=p_application_id and a.submitted_by_user_id=v_uid
    and a.status='सुधार हेतु वापस' for update;
  if not found then raise exception 'यह आवेदन सुधार के लिए उपलब्ध नहीं है।'; end if;
  if jsonb_typeof(p_changes->'applicant_type')='string'
     and p_changes->>'applicant_type' not in ('युवक','युवती') then raise exception 'आवेदक का प्रकार सही नहीं है।'; end if;
  if p_changes ? 'photo_path' and p_changes->>'photo_path' is not null
     and (p_changes->>'photo_path') not like 'profiles/'||v_uid::text||'/%'
     then raise exception 'फोटो का निजी पथ सही नहीं है।'; end if;
  update public.matrimony_applications a set
    applicant_type=case when p_changes ? 'applicant_type' then p_changes->>'applicant_type' else a.applicant_type end,
    full_name=case when p_changes ? 'full_name' then p_changes->>'full_name' else a.full_name end,
    date_of_birth=case when p_changes ? 'date_of_birth' then (p_changes->>'date_of_birth')::date else a.date_of_birth end,
    complexion=case when p_changes ? 'complexion' then nullif(p_changes->>'complexion','') else a.complexion end,
    father_name=case when p_changes ? 'father_name' then p_changes->>'father_name' else a.father_name end,
    father_occupation=case when p_changes ? 'father_occupation' then nullif(p_changes->>'father_occupation','') else a.father_occupation end,
    mother_name=case when p_changes ? 'mother_name' then p_changes->>'mother_name' else a.mother_name end,
    mother_occupation=case when p_changes ? 'mother_occupation' then nullif(p_changes->>'mother_occupation','') else a.mother_occupation end,
    own_gotra=case when p_changes ? 'own_gotra' then p_changes->>'own_gotra' else a.own_gotra end,
    mother_gotra=case when p_changes ? 'mother_gotra' then nullif(p_changes->>'mother_gotra','') else a.mother_gotra end,
    grandmother_gotra=case when p_changes ? 'grandmother_gotra' then nullif(p_changes->>'grandmother_gotra','') else a.grandmother_gotra end,
    education=case when p_changes ? 'education' then nullif(p_changes->>'education','') else a.education end,
    occupation=case when p_changes ? 'occupation' then nullif(p_changes->>'occupation','') else a.occupation end,
    mobile=case when p_changes ? 'mobile' then p_changes->>'mobile' else a.mobile end,
    alternate_mobile=case when p_changes ? 'alternate_mobile' then nullif(p_changes->>'alternate_mobile','') else a.alternate_mobile end,
    full_address=case when p_changes ? 'full_address' then p_changes->>'full_address' else a.full_address end,
    district=case when p_changes ? 'district' then p_changes->>'district' else a.district end,
    tehsil=case when p_changes ? 'tehsil' then p_changes->>'tehsil' else a.tehsil end,
    photo_path=case when p_changes ? 'photo_path' then p_changes->>'photo_path' else a.photo_path end,
    photo_directory_consent=case when p_changes ? 'photo_directory_consent' then (p_changes->>'photo_directory_consent')::boolean else a.photo_directory_consent end,
    status='प्राप्त', review_note=null
  where a.id=p_application_id
    and length(regexp_replace(coalesce(case when p_changes ? 'mobile' then p_changes->>'mobile' else a.mobile end,''),'[^0-9]','','g'))=10
    and right(regexp_replace(v_phone,'[^0-9]','','g'),10)
        = regexp_replace(coalesce(case when p_changes ? 'mobile' then p_changes->>'mobile' else a.mobile end,''),'[^0-9]','','g')
    and nullif(case when p_changes ? 'full_name' then p_changes->>'full_name' else a.full_name end,'') is not null
    and nullif(case when p_changes ? 'father_name' then p_changes->>'father_name' else a.father_name end,'') is not null
    and nullif(case when p_changes ? 'mother_name' then p_changes->>'mother_name' else a.mother_name end,'') is not null
    and nullif(case when p_changes ? 'own_gotra' then p_changes->>'own_gotra' else a.own_gotra end,'') is not null
    and nullif(case when p_changes ? 'full_address' then p_changes->>'full_address' else a.full_address end,'') is not null
    and nullif(case when p_changes ? 'district' then p_changes->>'district' else a.district end,'') is not null
    and nullif(case when p_changes ? 'tehsil' then p_changes->>'tehsil' else a.tehsil end,'') is not null
  returning a.application_number,a.status into application_number,status;
  if not found then raise exception 'मोबाइल या जरूरी जानकारी की जाँच नहीं हुई; आवेदन अपडेट नहीं हुआ।'; end if;
  insert into public.profile_activity_logs(actor_user_id,event)
  values(v_uid,'matrimony_application_corrected');
  return next;
end;
$$;
revoke all on function public.submit_matrimony_correction(uuid,jsonb) from public, anon;
grant execute on function public.submit_matrimony_correction(uuid,jsonb) to authenticated;

create or replace function public.admin_set_matrimony_profile_active(p_profile_id uuid, p_active boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare v_owner uuid;
begin
  if not public.is_committee_admin() then raise exception 'केवल समिति Admin profile स्थिति बदल सकता है।'; end if;
  select owner_user_id into v_owner from public.matrimony_profiles
  where id=p_profile_id and status='स्वीकृत';
  if not found then raise exception 'स्वीकृत profile नहीं मिला।'; end if;
  if p_active and (v_owner is null or not exists(
    select 1 from public.member_accounts a where a.user_id=v_owner and a.status='approved'
  )) then raise exception 'स्वीकृत सदस्य खाता जुड़ने तक profile सक्रिय नहीं हो सकता।'; end if;
  update public.matrimony_profiles set active=p_active,updated_at=now() where id=p_profile_id;
  if not p_active then
    update public.family_consents set consent=false,withdrawn_at=now(),updated_at=now()
    where profile_id=p_profile_id and consent;
    update public.approved_contacts ac set revoked_at=now()
    from public.interest_requests i
    where ac.request_id=i.id and (i.from_profile_id=p_profile_id or i.to_profile_id=p_profile_id) and ac.revoked_at is null;
  end if;
  insert into public.profile_activity_logs(actor_user_id,profile_id,event)
  values(auth.uid(),p_profile_id,case when p_active then 'admin_profile_activated' else 'admin_profile_deactivated' end);
end;
$$;
revoke all on function public.admin_set_matrimony_profile_active(uuid,boolean) from public, anon;
grant execute on function public.admin_set_matrimony_profile_active(uuid,boolean) to authenticated;
