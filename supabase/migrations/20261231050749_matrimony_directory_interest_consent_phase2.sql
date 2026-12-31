create table if not exists public.interest_requests (
  id uuid primary key default gen_random_uuid(),
  from_profile_id uuid not null references public.matrimony_profiles(id) on delete restrict,
  to_profile_id uuid not null references public.matrimony_profiles(id) on delete restrict,
  requester_user_id uuid not null references public.member_accounts(user_id) on delete restrict,
  status text not null default 'pending' check (status in ('pending','accepted','declined','later')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint interest_requests_no_self_interest check (from_profile_id <> to_profile_id)
);
alter table public.profile_activity_logs
  add constraint profile_activity_logs_interest_request_id_fkey
  foreign key (interest_request_id) references public.interest_requests(id) on delete set null;

create unique index if not exists interest_requests_one_open_pair
  on public.interest_requests(from_profile_id, to_profile_id)
  where status in ('pending','later');
create index if not exists interest_requests_from_profile on public.interest_requests(from_profile_id, created_at desc);
create index if not exists interest_requests_to_profile on public.interest_requests(to_profile_id, created_at desc);
alter table public.interest_requests enable row level security;
revoke all on public.interest_requests from anon, authenticated;

create table if not exists public.family_consents (
  request_id uuid not null references public.interest_requests(id) on delete restrict,
  profile_id uuid not null references public.matrimony_profiles(id) on delete restrict,
  consented_by uuid not null references public.member_accounts(user_id) on delete restrict,
  consent boolean not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  withdrawn_at timestamptz,
  primary key (request_id, profile_id)
);
alter table public.family_consents enable row level security;
revoke all on public.family_consents from anon, authenticated;

create table if not exists public.approved_contacts (
  request_id uuid primary key references public.interest_requests(id) on delete restrict,
  shared_at timestamptz not null default now(),
  revoked_at timestamptz
);
alter table public.approved_contacts enable row level security;
revoke all on public.approved_contacts from anon, authenticated;

create or replace function public.admin_list_member_accounts()
returns table (
  account_user_id uuid,
  phone_e164 text,
  account_status text,
  account_created_at timestamptz,
  approved_at timestamptz,
  profile_code text,
  profile_name text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_committee_admin() then raise exception 'केवल अधिकृत समिति Admin यह सूची देख सकता है।'; end if;
  return query
    select a.user_id, a.phone_e164, a.status, a.created_at, a.approved_at, p.profile_code, p.full_name
    from public.member_accounts a
    left join public.matrimony_profiles p on p.owner_user_id = a.user_id and p.active
    order by a.created_at desc
    limit 500;
end;
$$;
revoke all on function public.admin_list_member_accounts() from public, anon;
grant execute on function public.admin_list_member_accounts() to authenticated;

create or replace function public.admin_set_member_status(p_user_id uuid, p_status text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_committee_admin() then raise exception 'केवल समिति Admin सदस्य स्थिति बदल सकता है।'; end if;
  if p_status not in ('pending','approved','suspended') then raise exception 'अमान्य स्थिति।'; end if;
  update public.member_accounts
    set status = p_status,
        approved_by = case when p_status = 'approved' then auth.uid() else approved_by end,
        approved_at = case when p_status = 'approved' then coalesce(approved_at, now()) else approved_at end,
        suspended_at = case when p_status = 'suspended' then now() else null end,
        updated_at = now()
    where user_id = p_user_id;
  if not found then raise exception 'सदस्य खाता नहीं मिला।'; end if;
  insert into public.profile_activity_logs(actor_user_id, event)
  values (auth.uid(), 'member_account_' || p_status);
end;
$$;
revoke all on function public.admin_set_member_status(uuid,text) from public, anon;
grant execute on function public.admin_set_member_status(uuid,text) to authenticated;

create or replace function public.sync_approved_matrimony_application_to_profile()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_profile_id uuid;
  v_owner uuid;
begin
  if new.status is distinct from old.status then
    if new.status = 'स्वीकृत' and new.directory_consent then
      v_owner := new.submitted_by_user_id;
      if v_owner is not null and exists (
        select 1 from public.matrimony_profiles p
        where p.owner_user_id = v_owner and p.active and p.status = 'स्वीकृत'
      ) then v_owner := null; end if;
      insert into public.matrimony_profiles(
        source_application_id, owner_user_id, applicant_type, full_name, date_of_birth, complexion,
        father_name, father_occupation, mother_name, mother_occupation,
        own_gotra, mother_gotra, grandmother_gotra, education, occupation,
        district, tehsil, photo_path, photo_visible, status, active
      ) values (
        new.id, v_owner, new.applicant_type, new.full_name, new.date_of_birth, new.complexion,
        new.father_name, new.father_occupation, new.mother_name, new.mother_occupation,
        new.own_gotra, new.mother_gotra, new.grandmother_gotra, new.education, new.occupation,
        new.district, new.tehsil,
        case when new.photo_directory_consent then new.photo_path else null end,
        new.photo_directory_consent and new.photo_path is not null,
        'स्वीकृत', true
      )
      on conflict (source_application_id) do update set
        applicant_type = excluded.applicant_type,
        full_name = excluded.full_name,
        date_of_birth = excluded.date_of_birth,
        complexion = excluded.complexion,
        father_name = excluded.father_name,
        father_occupation = excluded.father_occupation,
        mother_name = excluded.mother_name,
        mother_occupation = excluded.mother_occupation,
        own_gotra = excluded.own_gotra,
        mother_gotra = excluded.mother_gotra,
        grandmother_gotra = excluded.grandmother_gotra,
        education = excluded.education,
        occupation = excluded.occupation,
        district = excluded.district,
        tehsil = excluded.tehsil,
        photo_path = excluded.photo_path,
        photo_visible = excluded.photo_visible,
        status = 'स्वीकृत',
        active = true,
        updated_at = now()
      returning id into v_profile_id;
    else
      update public.matrimony_profiles
      set status = new.status,
          active = case when new.status = 'स्वीकृत' then active else false end,
          updated_at = now()
      where source_application_id = new.id
      returning id into v_profile_id;
    end if;
    insert into public.profile_verifications(profile_id, matrimony_application_id, old_status, new_status, review_note, reviewed_by)
    values (v_profile_id, new.id, old.status, new.status, new.review_note, auth.uid());
  end if;
  return new;
end;
$$;
revoke all on function public.sync_approved_matrimony_application_to_profile() from public, anon, authenticated;
drop trigger if exists sync_approved_matrimony_application_to_profile on public.matrimony_applications;
create trigger sync_approved_matrimony_application_to_profile
after update of status on public.matrimony_applications
for each row execute function public.sync_approved_matrimony_application_to_profile();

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
  limit 1;
  if v_from_profile is null then raise exception 'रुचि भेजने के लिए आपका स्वीकृत सक्रिय परिचय आवश्यक है।'; end if;
  if not exists (
    select 1 from public.matrimony_profiles p
    where p.id=p_target_profile_id and p.status='स्वीकृत' and p.active and p.owner_user_id is not null
      and exists(select 1 from public.member_accounts owner_account where owner_account.user_id=p.owner_user_id and owner_account.status='approved')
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

create or replace function public.list_my_matrimony_interests()
returns table (
  request_id uuid,
  direction text,
  request_status text,
  counter_profile_id uuid,
  counter_profile_code text,
  counter_name text,
  counter_gender text,
  counter_age integer,
  counter_education text,
  counter_district text,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null or not exists(select 1 from public.member_accounts a where a.user_id=v_uid and a.status='approved') then
    raise exception 'परिचय देखने के लिए स्वीकृत लॉगिन आवश्यक है।';
  end if;
  return query
    select i.id,
      case when pfrom.owner_user_id=v_uid then 'भेजा गया' else 'प्राप्त' end,
      i.status, pother.id, pother.profile_code, pother.full_name, pother.applicant_type,
      extract(year from age(current_date,pother.date_of_birth))::integer,
      pother.education,pother.district,i.created_at
    from public.interest_requests i
    join public.matrimony_profiles pfrom on pfrom.id=i.from_profile_id
    join public.matrimony_profiles pother on pother.id=case when pfrom.owner_user_id=v_uid then i.to_profile_id else i.from_profile_id end
    where pfrom.owner_user_id=v_uid
       or exists(select 1 from public.matrimony_profiles pt where pt.id=i.to_profile_id and pt.owner_user_id=v_uid)
    order by i.created_at desc
    limit 200;
end;
$$;
revoke all on function public.list_my_matrimony_interests() from public, anon;
grant execute on function public.list_my_matrimony_interests() to authenticated;

create or replace function public.respond_to_matrimony_interest(p_request_id uuid, p_response text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare v_uid uuid := auth.uid(); v_profile uuid;
begin
  if p_response not in ('accepted','declined','later') then raise exception 'अमान्य जवाब।'; end if;
  if v_uid is null or not exists(select 1 from public.member_accounts a where a.user_id=v_uid and a.status='approved') then
    raise exception 'स्वीकृत सदस्य लॉगिन आवश्यक है।';
  end if;
  select i.to_profile_id into v_profile
  from public.interest_requests i
  join public.matrimony_profiles p on p.id=i.to_profile_id
  where i.id=p_request_id and p.owner_user_id=v_uid;
  if v_profile is null then raise exception 'यह अनुरोध आपके परिचय के लिए नहीं है।'; end if;
  update public.interest_requests set status=p_response,updated_at=now()
  where id=p_request_id and status in ('pending','later');
  if not found then raise exception 'अनुरोध पहले ही निपटाया जा चुका है।'; end if;
  insert into public.profile_activity_logs(actor_user_id,profile_id,interest_request_id,event)
  values(v_uid,v_profile,p_request_id,'interest_'||p_response);
end;
$$;
revoke all on function public.respond_to_matrimony_interest(uuid,text) from public, anon;
grant execute on function public.respond_to_matrimony_interest(uuid,text) to authenticated;

create or replace function public.set_matrimony_family_consent(p_request_id uuid, p_consent boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_profile uuid;
  v_count integer;
begin
  if v_uid is null or not exists(select 1 from public.member_accounts a where a.user_id=v_uid and a.status='approved') then
    raise exception 'स्वीकृत सदस्य लॉगिन आवश्यक है।';
  end if;
  select p.id into v_profile
  from public.matrimony_profiles p
  join public.interest_requests i on i.from_profile_id=p.id or i.to_profile_id=p.id
  where i.id=p_request_id and p.owner_user_id=v_uid and p.active and p.status='स्वीकृत' and i.status='accepted'
  limit 1;
  if v_profile is null then raise exception 'संपर्क सहमति केवल स्वीकार किए गए अनुरोध पर दी जा सकती है।'; end if;
  insert into public.family_consents(request_id,profile_id,consented_by,consent,created_at,updated_at,withdrawn_at)
  values(p_request_id,v_profile,v_uid,p_consent,now(),now(),case when p_consent then null else now() end)
  on conflict(request_id,profile_id) do update set
    consented_by=excluded.consented_by,
    consent=excluded.consent,
    updated_at=now(),
    withdrawn_at=case when excluded.consent then null else now() end;
  if p_consent then
    select count(*) into v_count
    from public.family_consents c
    where c.request_id=p_request_id and c.consent and c.withdrawn_at is null;
    if v_count=2 then
      insert into public.approved_contacts(request_id,shared_at,revoked_at)
      values(p_request_id,now(),null)
      on conflict(request_id) do update set shared_at=now(),revoked_at=null;
    end if;
  else
    update public.approved_contacts set revoked_at=now() where request_id=p_request_id;
  end if;
  insert into public.profile_activity_logs(actor_user_id,profile_id,interest_request_id,event)
  values(v_uid,v_profile,p_request_id,case when p_consent then 'contact_consent_given' else 'contact_consent_withdrawn' end);
  return p_consent;
end;
$$;
revoke all on function public.set_matrimony_family_consent(uuid,boolean) from public, anon;
grant execute on function public.set_matrimony_family_consent(uuid,boolean) to authenticated;

create or replace function public.get_my_approved_contacts()
returns table (
  request_id uuid,
  profile_code text,
  full_name text,
  mobile text,
  alternate_mobile text
)
language plpgsql
security definer
set search_path = ''
as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null or not exists(select 1 from public.member_accounts a where a.user_id=v_uid and a.status='approved') then
    raise exception 'स्वीकृत सदस्य लॉगिन आवश्यक है।';
  end if;
  insert into public.profile_activity_logs(actor_user_id,event)
  values(v_uid,'approved_contacts_opened');
  return query
    select i.id,p.profile_code,p.full_name,r.mobile,r.alternate_mobile
    from public.approved_contacts ac
    join public.interest_requests i on i.id=ac.request_id and i.status='accepted'
    join public.matrimony_profiles mine on (mine.id=i.from_profile_id or mine.id=i.to_profile_id) and mine.owner_user_id=v_uid and mine.active and mine.status='स्वीकृत'
    join public.matrimony_profiles p on p.id=case when mine.id=i.from_profile_id then i.to_profile_id else i.from_profile_id end
      and exists(select 1 from public.member_accounts other_account where other_account.user_id=p.owner_user_id and other_account.status='approved')
    join public.matrimony_applications r on r.id=p.source_application_id
    where ac.revoked_at is null and p.active and p.status='स्वीकृत'
      and exists(select 1 from public.family_consents c where c.request_id=i.id and c.profile_id=i.from_profile_id and c.consent and c.withdrawn_at is null)
      and exists(select 1 from public.family_consents c where c.request_id=i.id and c.profile_id=i.to_profile_id and c.consent and c.withdrawn_at is null)
    order by ac.shared_at desc;
end;
$$;
revoke all on function public.get_my_approved_contacts() from public, anon;
grant execute on function public.get_my_approved_contacts() to authenticated;

create or replace function public.set_my_matrimony_profile_active(p_active boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare v_uid uuid := auth.uid(); v_profile uuid;
begin
  if v_uid is null or not exists(select 1 from public.member_accounts a where a.user_id=v_uid and a.status='approved') then
    raise exception 'स्वीकृत सदस्य लॉगिन आवश्यक है।';
  end if;
  select id into v_profile from public.matrimony_profiles where owner_user_id=v_uid and status='स्वीकृत' limit 1;
  if v_profile is null then raise exception 'आपका स्वीकृत परिचय नहीं मिला।'; end if;
  update public.matrimony_profiles set active=p_active,updated_at=now() where id=v_profile;
  if not p_active then
    update public.family_consents set consent=false,withdrawn_at=now(),updated_at=now()
    where profile_id=v_profile and consent;
    update public.approved_contacts ac set revoked_at=now()
    from public.interest_requests i
    where ac.request_id=i.id and (i.from_profile_id=v_profile or i.to_profile_id=v_profile) and ac.revoked_at is null;
  end if;
  insert into public.profile_activity_logs(actor_user_id,profile_id,event)
  values(v_uid,v_profile,case when p_active then 'profile_reactivated' else 'profile_deactivated' end);
  return p_active;
end;
$$;
revoke all on function public.set_my_matrimony_profile_active(boolean) from public, anon;
grant execute on function public.set_my_matrimony_profile_active(boolean) to authenticated;

create or replace function public.can_read_matrimony_photo(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select auth.uid() is not null
    and exists(select 1 from public.member_accounts a where a.user_id=auth.uid() and a.status='approved')
    and exists(select 1 from public.matrimony_profiles p
      where p.photo_path=p_object_name and p.photo_visible and p.active and p.status='स्वीकृत'
        and p.owner_user_id is not null
        and exists(select 1 from public.member_accounts owner_account where owner_account.user_id=p.owner_user_id and owner_account.status='approved'));
$$;
revoke all on function public.can_read_matrimony_photo(text) from public, anon;
grant execute on function public.can_read_matrimony_photo(text) to authenticated;


-- This new flow is separate from the legacy conference registration policies and bucket.
drop policy if exists matrimony_photos_verified_upload on storage.objects;
create policy matrimony_photos_verified_upload on storage.objects
for insert to authenticated
with check (
  bucket_id='matrimony-photos'
  and (storage.foldername(name))[1]='profiles'
  and (storage.foldername(name))[2]=(select auth.uid())::text
  and exists(select 1 from public.member_accounts a where a.user_id=(select auth.uid()) and a.status in ('pending','approved'))
);
drop policy if exists matrimony_photos_approved_member_read on storage.objects;
create policy matrimony_photos_approved_member_read on storage.objects
for select to authenticated
using (bucket_id='matrimony-photos' and public.can_read_matrimony_photo(name));
