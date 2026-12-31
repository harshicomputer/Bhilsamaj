
drop policy if exists matrimony_applications_verified_insert on public.matrimony_applications;
create policy matrimony_applications_verified_insert on public.matrimony_applications
for insert to authenticated
with check (
  submitted_by_user_id=(select auth.uid())
  and consent=true and directory_consent=true
  and status='प्राप्त' and review_note is null
  and length(regexp_replace(coalesce(mobile,''),'[^0-9]','','g'))=10
  and right(regexp_replace(coalesce(auth.jwt() ->> 'phone',''),'[^0-9]','','g'),10)=regexp_replace(coalesce(mobile,''),'[^0-9]','','g')
  and ((applicant_type='युवक' and date_of_birth + interval '21 years' <= current_date)
    or (applicant_type='युवती' and date_of_birth + interval '18 years' <= current_date))
);

create or replace function public.guard_matrimony_application_age()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.status='स्वीकृत' and not (
    (new.applicant_type='युवक' and new.date_of_birth + interval '21 years' <= current_date)
    or (new.applicant_type='युवती' and new.date_of_birth + interval '18 years' <= current_date)
  ) then
    raise exception 'इस परिचय के अनुमोदन के लिए युवक की आयु 21 वर्ष और युवती की आयु 18 वर्ष पूर्ण होना आवश्यक है।';
  end if;
  return new;
end;
$$;
revoke all on function public.guard_matrimony_application_age() from public, anon, authenticated;
drop trigger if exists guard_matrimony_application_age on public.matrimony_applications;
create trigger guard_matrimony_application_age
before insert or update of applicant_type,date_of_birth,status on public.matrimony_applications
for each row execute function public.guard_matrimony_application_age();

create or replace function public.get_matrimony_directory(
  p_gender text default null,
  p_search text default null,
  p_min_age integer default null,
  p_max_age integer default null,
  p_education text default null,
  p_occupation text default null,
  p_district text default null,
  p_tehsil text default null,
  p_gotra text default null,
  p_has_photo boolean default null
)
returns table (
  profile_id uuid,
  profile_code text,
  gender text,
  full_name text,
  age integer,
  father_name text,
  father_occupation text,
  mother_name text,
  mother_occupation text,
  own_gotra text,
  mother_gotra text,
  grandmother_gotra text,
  education text,
  occupation text,
  district text,
  tehsil text,
  has_photo boolean,
  photo_path text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null or not exists (
    select 1 from public.member_accounts a where a.user_id = v_uid and a.status = 'approved'
  ) then raise exception 'परिचय देखने के लिए समिति द्वारा स्वीकृत लॉगिन आवश्यक है।'; end if;
  return query
    select p.id, p.profile_code, p.applicant_type, p.full_name,
      extract(year from age(current_date, p.date_of_birth))::integer,
      p.father_name, p.father_occupation, p.mother_name, p.mother_occupation,
      p.own_gotra, p.mother_gotra, p.grandmother_gotra, p.education, p.occupation,
      p.district, p.tehsil, p.photo_visible and p.photo_path is not null,
      case when p.photo_visible then p.photo_path else null end
    from public.matrimony_profiles p
    where p.status = 'स्वीकृत' and p.active and p.directory_consent_at is not null
      and p.owner_user_id is not null
      and exists(select 1 from public.member_accounts owner_account where owner_account.user_id=p.owner_user_id and owner_account.status='approved')
      and ((p.applicant_type='युवक' and p.date_of_birth + interval '21 years' <= current_date)
        or (p.applicant_type='युवती' and p.date_of_birth + interval '18 years' <= current_date))
      and p.owner_user_id <> v_uid
      and (p_gender is null or p.applicant_type = p_gender)
      and (p_min_age is null or extract(year from age(current_date, p.date_of_birth)) >= p_min_age)
      and (p_max_age is null or extract(year from age(current_date, p.date_of_birth)) <= p_max_age)
      and (p_education is null or p.education ilike '%' || p_education || '%')
      and (p_occupation is null or p.occupation ilike '%' || p_occupation || '%')
      and (p_district is null or p.district ilike '%' || p_district || '%')
      and (p_tehsil is null or p.tehsil ilike '%' || p_tehsil || '%')
      and (p_gotra is null or p.own_gotra ilike '%' || p_gotra || '%')
      and (p_has_photo is null or (p.photo_visible and p.photo_path is not null) = p_has_photo)
      and (p_search is null or concat_ws(' ',p.full_name,p.district,p.tehsil,p.education,p.occupation,p.own_gotra) ilike '%' || p_search || '%')
    order by p.created_at desc
    limit 200;
end;
$$;
revoke all on function public.get_matrimony_directory(text,text,integer,integer,text,text,text,text,text,boolean) from public, anon;
grant execute on function public.get_matrimony_directory(text,text,integer,integer,text,text,text,text,text,boolean) to authenticated;

create or replace function public.send_matrimony_interest(p_target_profile_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_from_profile uuid;
  v_request uuid;
begin
  if v_uid is null or not exists (select 1 from public.member_accounts a where a.user_id=v_uid and a.status='approved') then
    raise exception 'रुचि भेजने के लिए स्वीकृत सदस्य लॉगिन आवश्यक है।';
  end if;
  select p.id into v_from_profile
  from public.matrimony_profiles p
  where p.owner_user_id=v_uid and p.status='स्वीकृत' and p.active
    and ((p.applicant_type='युवक' and p.date_of_birth + interval '21 years' <= current_date)
      or (p.applicant_type='युवती' and p.date_of_birth + interval '18 years' <= current_date))
  limit 1;
  if v_from_profile is null then raise exception 'रुचि भेजने के लिए आपका स्वीकृत सक्रिय परिचय आवश्यक है।'; end if;
  if not exists (
    select 1 from public.matrimony_profiles p
    where p.id=p_target_profile_id and p.status='स्वीकृत' and p.active and p.owner_user_id is not null
      and exists(select 1 from public.member_accounts owner_account where owner_account.user_id=p.owner_user_id and owner_account.status='approved')
      and ((p.applicant_type='युवक' and p.date_of_birth + interval '21 years' <= current_date)
        or (p.applicant_type='युवती' and p.date_of_birth + interval '18 years' <= current_date))
  ) then raise exception 'यह परिचय अभी उपलब्ध नहीं है।'; end if;
  if v_from_profile = p_target_profile_id then raise exception 'अपने ही परिचय को रुचि नहीं भेज सकते।'; end if;
  insert into public.interest_requests(from_profile_id,to_profile_id,requester_user_id)
  values(v_from_profile,p_target_profile_id,v_uid)
  returning id into v_request;
  insert into public.profile_activity_logs(actor_user_id,profile_id,interest_request_id,event)
  values(v_uid,v_from_profile,v_request,'interest_sent');
  return v_request;
end;
$$;
revoke all on function public.send_matrimony_interest(uuid) from public, anon;
grant execute on function public.send_matrimony_interest(uuid) to authenticated;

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

