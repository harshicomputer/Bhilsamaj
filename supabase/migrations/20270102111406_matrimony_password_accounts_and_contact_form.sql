alter table public.member_accounts
  add column if not exists must_change_password boolean not null default false;

create or replace function public.ensure_member_account()
returns table (user_id uuid, status text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_phone text;
  v_status text;
begin
  if v_uid is null then raise exception 'कृपया मोबाइल और पासवर्ड से लॉगिन करें।'; end if;
  select u.phone into v_phone
  from auth.users u
  where u.id = v_uid;
  if v_phone is null then raise exception 'लॉगिन मोबाइल नंबर खाते में उपलब्ध नहीं है।'; end if;
  insert into public.member_accounts(user_id, phone_e164, status)
  values (v_uid, v_phone, 'pending')
  on conflict (user_id) do update
    set phone_e164 = excluded.phone_e164, updated_at = now()
  returning member_accounts.status into v_status;
  return query select v_uid, v_status;
end;
$$;
revoke all on function public.ensure_member_account() from public, anon;
grant execute on function public.ensure_member_account() to authenticated;

drop policy if exists matrimony_applications_verified_insert on public.matrimony_applications;
create policy matrimony_applications_verified_insert on public.matrimony_applications
  for insert to authenticated
  with check (
    submitted_by_user_id = (select auth.uid())
    and exists (
      select 1 from public.member_accounts a
      where a.user_id = (select auth.uid()) and a.status in ('pending','approved')
    )
    and consent = true
    and directory_consent = true
    and status = 'प्राप्त'
    and review_note is null
    and length(regexp_replace(coalesce(mobile,''),'[^0-9]','','g')) = 10
    and ((photo_path is null) or photo_path like ('profiles/' || (select auth.uid())::text || '/%'))
    and (
      (applicant_type = 'युवक' and date_of_birth + interval '21 years' <= current_date)
      or (applicant_type = 'युवती' and date_of_birth + interval '18 years' <= current_date)
    )
  );

create or replace function public.submit_matrimony_correction(p_application_id uuid, p_changes jsonb)
returns table (application_number bigint, status text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_application public.matrimony_applications%rowtype;
begin
  if v_uid is null then raise exception 'कृपया लॉगिन करें।'; end if;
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
    and nullif(case when p_changes ? 'full_name' then p_changes->>'full_name' else a.full_name end,'') is not null
    and nullif(case when p_changes ? 'father_name' then p_changes->>'father_name' else a.father_name end,'') is not null
    and nullif(case when p_changes ? 'mother_name' then p_changes->>'mother_name' else a.mother_name end,'') is not null
    and nullif(case when p_changes ? 'own_gotra' then p_changes->>'own_gotra' else a.own_gotra end,'') is not null
    and nullif(case when p_changes ? 'full_address' then p_changes->>'full_address' else a.full_address end,'') is not null
    and nullif(case when p_changes ? 'district' then p_changes->>'district' else a.district end,'') is not null
    and nullif(case when p_changes ? 'tehsil' then p_changes->>'tehsil' else a.tehsil end,'') is not null
    and (
      ((case when p_changes ? 'applicant_type' then p_changes->>'applicant_type' else a.applicant_type end)='युवक'
        and (case when p_changes ? 'date_of_birth' then (p_changes->>'date_of_birth')::date else a.date_of_birth end) + interval '21 years' <= current_date)
      or
      ((case when p_changes ? 'applicant_type' then p_changes->>'applicant_type' else a.applicant_type end)='युवती'
        and (case when p_changes ? 'date_of_birth' then (p_changes->>'date_of_birth')::date else a.date_of_birth end) + interval '18 years' <= current_date)
    )
  returning a.application_number,a.status into application_number,status;
  if not found then raise exception 'मोबाइल या जरूरी जानकारी की जाँच नहीं हुई; आवेदन अपडेट नहीं हुआ।'; end if;
  insert into public.profile_activity_logs(actor_user_id,event)
  values(v_uid,'matrimony_application_corrected');
  return next;
end;
$$;
revoke all on function public.submit_matrimony_correction(uuid,jsonb) from public, anon;
grant execute on function public.submit_matrimony_correction(uuid,jsonb) to authenticated;

create or replace function public.get_my_member_account_status()
returns table (account_status text, must_change_password boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select a.status, a.must_change_password
  from public.member_accounts a
  where a.user_id = (select auth.uid());
$$;
revoke all on function public.get_my_member_account_status() from public, anon;
grant execute on function public.get_my_member_account_status() to authenticated;

create or replace function public.clear_my_password_change_required()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'लॉगिन आवश्यक है।'; end if;
  update public.member_accounts
  set must_change_password = false, updated_at = now()
  where user_id = v_uid;
  if not found then raise exception 'सदस्य खाता नहीं मिला।'; end if;
end;
$$;
revoke all on function public.clear_my_password_change_required() from public, anon;
grant execute on function public.clear_my_password_change_required() to authenticated;

create or replace function public.get_my_matrimony_account_ids()
returns table (
  application_number bigint,
  application_status text,
  profile_code text,
  profile_status text
)
language sql
stable
security definer
set search_path = ''
as $$
  select a.application_number, a.status, p.profile_code, p.status
  from public.matrimony_applications a
  left join public.matrimony_profiles p
    on p.source_application_id = a.id and p.owner_user_id = a.submitted_by_user_id
  where a.submitted_by_user_id = (select auth.uid())
  order by a.created_at desc;
$$;
revoke all on function public.get_my_matrimony_account_ids() from public, anon;
grant execute on function public.get_my_matrimony_account_ids() to authenticated;
