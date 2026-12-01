-- Migrasi 0007_full_audit_integration_fix.sql
-- Audit & Perbaikan Menyeluruh Backend MotoCare:
-- 1. Perbaikan auth.users token null-string & auth.identities agar login GoTrue tidak HTTP 500
-- 2. Pembaruan handle_new_user() agar menyimpan phone_number & auto-buat profil mechanics bila role = 'mechanic'
-- 3. Ekstensi tabel assistance_requests (contact_phone, motorcycle_name, expires_at, rejected_mechanic_ids, accepted_by_user_id)
-- 4. Tabel audit assistance_status_logs & index antiduplikasi pesanan aktif per pelanggan
-- 5. Pengetatan RLS lintas role (pelanggan, mekanik terverifikasi, admin, notifikasi, kendaraan, review, katalog motor)
-- 6. RPC atomik bertransaksi & row-locking: advance_request, cancel_request, expire_stale_requests,
--    update_mechanic_availability, update_mechanic_location, admin_set_mechanic_verified
-- 7. Trigger otomatis notifikasi lintas role & pencatatan riwayat servis saat selesai
-- 8. Aktivasi publikasi Supabase Realtime

-- ============================================================================
-- 1. PERBAIKAN AUTH.USERS & AUTH.IDENTITIES UNTUK AKUN SEEDED
-- ============================================================================
do $$
declare
  v_col text;
  v_cols text[] := array[
    'confirmation_token',
    'recovery_token',
    'email_change_token_new',
    'email_change',
    'email_change_token_current',
    'phone_change',
    'phone_change_token',
    'reauthentication_token'
  ];
begin
  -- Pastikan instance_id standar Supabase
  update auth.users
  set instance_id = '00000000-0000-0000-0000-000000000000'
  where instance_id is distinct from '00000000-0000-0000-0000-000000000000';

  -- Pastikan seluruh kolom string token pada auth.users bernilai '' bukan NULL
  foreach v_col in array v_cols loop
    if exists (
      select 1 from information_schema.columns
      where table_schema = 'auth'
        and table_name = 'users'
        and column_name = v_col
    ) then
      execute format(
        'update auth.users set %I = %L where %I is null',
        v_col, '', v_col
      );
    end if;
  end loop;

  -- Pastikan email_confirmed_at terisi untuk akun demo motocare.id
  update auth.users
  set email_confirmed_at = coalesce(email_confirmed_at, now()),
      raw_app_meta_data = coalesce(raw_app_meta_data, '{"provider":"email","providers":["email"]}'::jsonb),
      updated_at = now()
  where email like '%@motocare.id'
    and (email_confirmed_at is null or raw_app_meta_data is null);

  -- Pastikan auth.identities ada untuk setiap akun auth.users yang belum punya identity email
  insert into auth.identities (
    id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at
  )
  select
    u.id,
    u.id,
    u.id::text,
    jsonb_build_object(
      'sub', u.id::text,
      'email', u.email,
      'email_verified', true,
      'phone_verified', false
    ),
    'email',
    coalesce(u.last_sign_in_at, now()),
    coalesce(u.created_at, now()),
    coalesce(u.updated_at, now())
  from auth.users u
  where u.email is not null
    and not exists (
      select 1 from auth.identities i
      where i.user_id = u.id and i.provider = 'email'
    )
  on conflict do nothing;

  -- Pastikan setiap user di auth.users sudah memiliki profil public.profiles
  insert into public.profiles (id, full_name, email, phone_number, role)
  select
    u.id,
    coalesce(nullif(trim(u.raw_user_meta_data->>'full_name'), ''), split_part(u.email, '@', 1)),
    u.email,
    nullif(trim(coalesce(u.raw_user_meta_data->>'phone_number', u.raw_user_meta_data->>'phone', '')), ''),
    case lower(coalesce(u.raw_user_meta_data->>'role', 'owner'))
      when 'mechanic' then 'mechanic'::user_role
      when 'admin' then 'admin'::user_role
      else 'owner'::user_role
    end
  from auth.users u
  where u.email is not null
  on conflict (id) do nothing;

  -- Pastikan akun mekanik demo utama siap siaga & terverifikasi untuk uji end-to-end
  update public.mechanics m
  set is_verified = true
  from public.profiles p
  where m.user_id = p.id
    and p.email like '%@motocare.id';
end $$;

-- ============================================================================
-- 2. TRIGGER PENDAFTARAN USER BARU (PROFILES + AUTO MECHANICS DRAFT)
-- ============================================================================
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_role user_role;
  v_name text;
  v_phone text;
begin
  v_role := case lower(coalesce(new.raw_user_meta_data->>'role', 'owner'))
    when 'mechanic' then 'mechanic'::user_role
    when 'admin' then 'admin'::user_role
    else 'owner'::user_role
  end;
  v_name := coalesce(nullif(trim(new.raw_user_meta_data->>'full_name'), ''), split_part(new.email, '@', 1));
  v_phone := nullif(trim(coalesce(new.raw_user_meta_data->>'phone_number', '')), '');

  insert into public.profiles (id, full_name, email, phone_number, role)
  values (new.id, v_name, new.email, v_phone, v_role)
  on conflict (id) do update set
    full_name = excluded.full_name,
    email = excluded.email,
    phone_number = coalesce(excluded.phone_number, public.profiles.phone_number);

  -- Jika user mendaftar sebagai mekanik baru, buat baris profil mekanik (belum terverifikasi admin)
  if v_role = 'mechanic'::user_role then
    insert into public.mechanics (
      user_id, full_name, phone_number, specialties, service_area, is_available, is_verified, is_simulation
    )
    values (
      new.id,
      v_name,
      coalesce(v_phone, '-'),
      array['Servis Darurat', 'Tambal Ban', 'Aki & Kelistrikan']::text[],
      'Kota Lhokseumawe',
      false,
      false,
      false
    )
    on conflict (user_id) do nothing;
  end if;

  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ============================================================================
-- 3. EKSTENSI TABEL ASSISTANCE_REQUESTS & TABEL AUDIT STATUS
-- ============================================================================
alter table public.assistance_requests
  add column if not exists city_regency text,
  add column if not exists landmark text,
  add column if not exists idempotency_key text unique,
  add column if not exists contact_phone text,
  add column if not exists motorcycle_name text,
  add column if not exists expires_at timestamptz,
  add column if not exists rejected_mechanic_ids uuid[] not null default '{}'::uuid[],
  add column if not exists accepted_by_user_id uuid references auth.users(id) on delete set null;

-- Hilangkan default city_regency statis agar tidak memalsukan lokasi di luar Lhokseumawe
alter table public.assistance_requests
  alter column city_regency drop default;

-- Bersihkan duplikat status aktif lama bila ada agar pembuatan index unik aman
with ranked_active as (
  select
    id,
    row_number() over (partition by user_id order by requested_at desc) as rn
  from public.assistance_requests
  where status in ('MENUNGGU'::request_status, 'DITERIMA'::request_status, 'DALAM_PERJALANAN'::request_status, 'TIBA'::request_status, 'SEDANG_DITANGANI'::request_status)
)
update public.assistance_requests ar
set status = 'KEDALUWARSA'::request_status,
    updated_at = now()
from ranked_active ra
where ar.id = ra.id
  and ra.rn > 1;

-- Pastikan hanya ada maksimal 1 pesanan aktif per pelanggan pada saat bersamaan
create unique index if not exists idx_one_active_request_per_user
  on public.assistance_requests(user_id)
  where status in ('MENUNGGU'::request_status, 'DITERIMA'::request_status, 'DALAM_PERJALANAN'::request_status, 'TIBA'::request_status, 'SEDANG_DITANGANI'::request_status);

create index if not exists idx_assistance_requests_mechanic_status
  on public.assistance_requests(mechanic_id, status);

create table if not exists public.assistance_status_logs (
  id uuid primary key default uuid_generate_v4(),
  request_id uuid not null references public.assistance_requests(id) on delete cascade,
  actor_user_id uuid references auth.users(id) on delete set null,
  actor_role text,
  from_status text,
  to_status text not null,
  note text,
  created_at timestamptz not null default now()
);

create index if not exists idx_assistance_status_logs_request
  on public.assistance_status_logs(request_id, created_at desc);

alter table public.assistance_status_logs enable row level security;

-- Trigger sebelum insert: snapshot kendaraan & no HP + paksa status awal MENUNGGU
create or replace function public.before_insert_assistance_request()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_vehicle_name text;
  v_profile_phone text;
begin
  if new.latitude is null or new.longitude is null or new.latitude = 0 or new.longitude = 0 then
    raise exception 'Koordinat lokasi GPS aktual wajib diisi.';
  end if;

  if new.motorcycle_name is null or trim(new.motorcycle_name) = '' then
    select trim(concat_ws(' ', brand, model))
    into v_vehicle_name
    from public.vehicles
    where id = new.vehicle_id;
    new.motorcycle_name := coalesce(nullif(v_vehicle_name, ''), 'Sepeda Motor');
  end if;

  if new.contact_phone is null or trim(new.contact_phone) = '' then
    select phone_number into v_profile_phone
    from public.profiles
    where id = new.user_id;
    new.contact_phone := nullif(trim(coalesce(v_profile_phone, '')), '');
  end if;

  new.status := 'MENUNGGU'::request_status;
  new.mechanic_id := null;
  new.accepted_by_user_id := null;
  new.accepted_at := null;
  new.completed_at := null;
  new.expires_at := coalesce(new.expires_at, now() + interval '15 minutes');
  new.rejected_mechanic_ids := '{}'::uuid[];
  return new;
end;
$$;

drop trigger if exists trg_before_insert_assistance_request on public.assistance_requests;
create trigger trg_before_insert_assistance_request
  before insert on public.assistance_requests
  for each row execute function public.before_insert_assistance_request();

-- Trigger setelah insert: catat audit log awal & kirim notifikasi ke mekanik online terverifikasi
create or replace function public.after_insert_assistance_request()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.assistance_status_logs (
    request_id, actor_user_id, actor_role, from_status, to_status, note
  ) values (
    new.id, new.user_id, 'owner', null, new.status::text,
    'Permintaan bantuan dibuat oleh pelanggan.'
  );

  insert into public.notifications (user_id, request_id, title, message, notification_type)
  select
    m.user_id,
    new.id,
    'Permintaan Bantuan Baru: ' || new.issue_category,
    coalesce(nullif(trim(new.motorcycle_name), ''), 'Sepeda Motor') || ' membutuhkan bantuan di ' ||
      coalesce(nullif(trim(new.manual_address), ''), 'lokasi GPS pelanggan') || '.',
    'REQUEST_STATUS'
  from public.mechanics m
  where m.user_id is not null
    and m.is_verified = true
    and m.is_available = true
    and m.user_id <> new.user_id;

  return new;
end;
$$;

drop trigger if exists trg_after_insert_assistance_request on public.assistance_requests;
create trigger trg_after_insert_assistance_request
  after insert on public.assistance_requests
  for each row execute function public.after_insert_assistance_request();

-- ============================================================================
-- 4. TRIGGER RATING MEKANIK OTOMATIS SAAT REVIEW MASUK
-- ============================================================================
create or replace function public.after_insert_review_update_rating()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.mechanic_id is not null then
    update public.mechanics m
    set rating_avg = coalesce(
      (select round(avg(r.rating)::numeric, 2) from public.reviews r where r.mechanic_id = new.mechanic_id),
      m.rating_avg
    ),
    updated_at = now()
    where m.id = new.mechanic_id;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_after_insert_review_update_rating on public.reviews;
create trigger trg_after_insert_review_update_rating
  after insert on public.reviews
  for each row execute function public.after_insert_review_update_rating();

-- ============================================================================
-- 5. PENGETATAN RLS LINTAS ROLE (ANTI-RECURSION SECURITY DEFINER HELPERS)
-- ============================================================================
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.profiles
    where id = auth.uid() and role = 'admin'::user_role
  );
$$;

create or replace function public.get_my_profile_role()
returns user_role
language sql
stable
security definer
set search_path = public
as $$
  select role from public.profiles where id = auth.uid() limit 1;
$$;

create or replace function public.get_mechanic_verified_flag(p_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select is_verified from public.mechanics where id = p_id limit 1;
$$;

create or replace function public.is_bound_counterparty(p_profile_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.assistance_requests ar
    join public.mechanics m on m.id = ar.mechanic_id
    where (
      (ar.user_id = p_profile_id and m.user_id = auth.uid())
      or (m.user_id = p_profile_id and ar.user_id = auth.uid())
    )
    and ar.status in ('DITERIMA'::request_status, 'DALAM_PERJALANAN'::request_status, 'TIBA'::request_status, 'SEDANG_DITANGANI'::request_status, 'SELESAI'::request_status)
  );
$$;

create or replace function public.is_assigned_mechanic_for_vehicle(p_vehicle_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.assistance_requests ar
    join public.mechanics m on m.id = ar.mechanic_id
    where ar.vehicle_id = p_vehicle_id
      and m.user_id = auth.uid()
  );
$$;

create or replace function public.can_verified_mechanic_view_pending(p_rejected uuid[])
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.mechanics m
    where m.user_id = auth.uid()
      and m.is_verified = true
      and not (m.id = any(coalesce(p_rejected, '{}'::uuid[])))
  );
$$;

create or replace function public.is_assigned_mechanic_id(p_mechanic_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.mechanics m
    where m.id = p_mechanic_id and m.user_id = auth.uid()
  );
$$;

-- PROFILES: lihat diri sendiri, admin, atau pasangan pesanan yang sudah terikat
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles
  for select
  using (
    id = auth.uid()
    or is_admin()
    or is_bound_counterparty(profiles.id)
  );

drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles
  for update
  using (id = auth.uid() or is_admin())
  with check (
    is_admin()
    or (
      id = auth.uid()
      and role = get_my_profile_role()
    )
  );

-- VEHICLES: pemilik, admin, dan mekanik yang ditugaskan pada assistance_requests terkait
drop policy if exists own_vehicles on public.vehicles;
create policy own_vehicles on public.vehicles
  for all
  using (
    owner_id = auth.uid()
    or is_admin()
    or is_assigned_mechanic_for_vehicle(vehicles.id)
  )
  with check (owner_id = auth.uid() or is_admin());

-- NOTIFICATIONS: user hanya baca/tandai baca/hapus miliknya; insert lintas user lewat trigger/RPC
drop policy if exists own_notifications on public.notifications;
create policy own_notifications on public.notifications
  for select
  using (user_id = auth.uid() or is_admin());

drop policy if exists own_notifications_insert on public.notifications;
create policy own_notifications_insert on public.notifications
  for insert
  with check (user_id = auth.uid() or is_admin());

drop policy if exists own_notifications_update on public.notifications;
create policy own_notifications_update on public.notifications
  for update
  using (user_id = auth.uid() or is_admin())
  with check (user_id = auth.uid() or is_admin());

drop policy if exists own_notifications_delete on public.notifications;
create policy own_notifications_delete on public.notifications
  for delete
  using (user_id = auth.uid() or is_admin());

-- MECHANICS: publik terverifikasi, milik sendiri, dan admin
drop policy if exists read_mechanics on public.mechanics;
create policy read_mechanics on public.mechanics
  for select
  to authenticated
  using (is_verified = true or user_id = auth.uid() or is_admin());

drop policy if exists update_own_mechanic on public.mechanics;
create policy update_own_mechanic on public.mechanics
  for update
  using (user_id = auth.uid() or is_admin())
  with check (
    is_admin()
    or (
      user_id = auth.uid()
      and is_verified = get_mechanic_verified_flag(id)
    )
  );

drop policy if exists admin_mechanics on public.mechanics;
create policy admin_mechanics on public.mechanics
  for all
  using (is_admin())
  with check (is_admin());

-- ASSISTANCE_REQUESTS: baca sesuai hak akses, insert hanya pemilik, update hanya admin/RPC
drop policy if exists read_requests on public.assistance_requests;
create policy read_requests on public.assistance_requests
  for select
  using (
    user_id = auth.uid()
    or is_admin()
    or is_assigned_mechanic_id(mechanic_id)
    or (
      status = 'MENUNGGU'::request_status
      and can_verified_mechanic_view_pending(rejected_mechanic_ids)
    )
  );

drop policy if exists insert_own_request on public.assistance_requests;
create policy insert_own_request on public.assistance_requests
  for insert
  with check (
    user_id = auth.uid()
    and status = 'MENUNGGU'::request_status
    and mechanic_id is null
    and exists (
      select 1 from public.vehicles v
      where v.id = vehicle_id and v.owner_id = auth.uid()
    )
  );

drop policy if exists admin_requests on public.assistance_requests;
create policy admin_requests on public.assistance_requests
  for update
  using (is_admin())
  with check (is_admin());

-- ASSISTANCE_STATUS_LOGS
drop policy if exists read_status_logs on public.assistance_status_logs;
create policy read_status_logs on public.assistance_status_logs
  for select
  using (
    is_admin()
    or exists (
      select 1 from public.assistance_requests ar
      left join public.mechanics m on m.id = ar.mechanic_id
      where ar.id = request_id
        and (ar.user_id = auth.uid() or m.user_id = auth.uid())
    )
  );

-- REVIEWS: hanya boleh menilai pesanan selesai milik sendiri
drop policy if exists insert_own_review on public.reviews;
create policy insert_own_review on public.reviews
  for insert
  with check (
    user_id = auth.uid()
    and (
      request_id is null
      or exists (
        select 1 from public.assistance_requests ar
        where ar.id = request_id
          and ar.user_id = auth.uid()
          and ar.status = 'SELESAI'::request_status
      )
    )
  );

-- PASTIKAN KOLOM DETAIL KENDARAAN & TABEL KATALOG ADA (Aman bila 0006 belum dijalankan)
alter table public.vehicles
  add column if not exists color text,
  add column if not exists category text,
  add column if not exists engine_cc integer,
  add column if not exists transmission text,
  add column if not exists fuel_type text,
  add column if not exists photo_url text;

create table if not exists public.motorcycle_catalog (
  id uuid primary key default uuid_generate_v4(),
  brand text not null,
  model text not null,
  category text not null,
  engine_cc integer not null,
  transmission text not null,
  fuel_type text not null,
  default_color text not null,
  photo_url text not null,
  created_at timestamptz not null default now(),
  unique (brand, model)
);

-- MOTORCYCLE_CATALOG: boleh dibaca pengguna terotentikasi & anon
alter table public.motorcycle_catalog enable row level security;
drop policy if exists read_motorcycle_catalog on public.motorcycle_catalog;
create policy read_motorcycle_catalog on public.motorcycle_catalog
  for select
  to anon, authenticated
  using (true);

-- ============================================================================
-- 6. FUNGSI RPC ATOMIK & VALIDASI BACKEND
-- ============================================================================
drop function if exists public.cancel_request(uuid);
drop function if exists public.cancel_request(uuid, text);
drop function if exists public.advance_request(uuid, text);
drop function if exists public.advance_request(uuid, text, numeric, text);

create or replace function public.cancel_request(p_id uuid, p_reason text default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_req record;
  v_mech_user_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Akses ditolak: sesi tidak valid.';
  end if;

  select * into v_req
  from public.assistance_requests
  where id = p_id
  for update;

  if not found then
    raise exception 'Permintaan bantuan tidak ditemukan.';
  end if;

  if v_req.user_id <> auth.uid() and not public.is_admin() then
    raise exception 'Akses ditolak: Anda bukan pemilik permintaan ini.';
  end if;

  if v_req.status::text not in ('MENUNGGU', 'DITERIMA', 'DALAM_PERJALANAN') then
    raise exception 'Permintaan dengan status % tidak dapat dibatalkan.', v_req.status;
  end if;

  update public.assistance_requests
  set status = 'DIBATALKAN'::request_status,
      cancellation_reason = coalesce(nullif(trim(p_reason), ''), 'Dibatalkan oleh pelanggan'),
      updated_at = now()
  where id = p_id;

  insert into public.assistance_status_logs (
    request_id, actor_user_id, actor_role, from_status, to_status, note
  ) values (
    p_id, auth.uid(),
    case when public.is_admin() then 'admin' else 'owner' end,
    v_req.status::text, 'DIBATALKAN',
    coalesce(nullif(trim(p_reason), ''), 'Dibatalkan oleh pelanggan')
  );

  if v_req.mechanic_id is not null then
    select user_id into v_mech_user_id
    from public.mechanics
    where id = v_req.mechanic_id;

    if v_mech_user_id is not null then
      insert into public.notifications (user_id, request_id, title, message, notification_type)
      values (
        v_mech_user_id,
        p_id,
        'Pesanan Dibatalkan Pelanggan',
        'Pelanggan membatalkan permintaan bantuan ' || v_req.issue_category || '.',
        'REQUEST_STATUS'
      );
    end if;
  end if;
end;
$$;

create or replace function public.advance_request(
  p_id uuid,
  p_new text,
  p_estimated_cost numeric default null,
  p_rejection_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_req record;
  v_mech record;
  v_target_status request_status;
  v_is_admin boolean;
  v_new_rejected uuid[];
  v_note text;
begin
  if auth.uid() is null then
    raise exception 'Akses ditolak: sesi tidak valid.';
  end if;

  v_is_admin := public.is_admin();

  select id, user_id, full_name, is_verified, is_available
  into v_mech
  from public.mechanics
  where user_id = auth.uid();

  if v_mech.id is null and not v_is_admin then
    raise exception 'Akses ditolak: Anda bukan mekanik terdaftar.';
  end if;

  if not v_is_admin and coalesce(v_mech.is_verified, false) = false then
    raise exception 'Akses ditolak: akun mekanik Anda belum diverifikasi oleh admin.';
  end if;

  v_target_status := (
    case upper(trim(p_new))
      when 'PENDING' then 'MENUNGGU'
      when 'ACCEPTED' then 'DITERIMA'
      when 'DITERIMA' then 'DITERIMA'
      when 'REJECTED' then 'DITOLAK'
      when 'DITOLAK' then 'DITOLAK'
      when 'ON_THE_WAY' then 'DALAM_PERJALANAN'
      when 'DALAM_PERJALANAN' then 'DALAM_PERJALANAN'
      when 'BERANGKAT' then 'DALAM_PERJALANAN'
      when 'ARRIVED' then 'TIBA'
      when 'TIBA' then 'TIBA'
      when 'IN_PROGRESS' then 'SEDANG_DITANGANI'
      when 'SEDANG_DITANGANI' then 'SEDANG_DITANGANI'
      when 'COMPLETED' then 'SELESAI'
      when 'SELESAI' then 'SELESAI'
      when 'CANCELLED' then 'DIBATALKAN'
      when 'CANCELED' then 'DIBATALKAN'
      when 'DIBATALKAN' then 'DIBATALKAN'
      else upper(trim(p_new))
    end
  )::request_status;

  -- Kunci baris agar tidak ada dua mekanik yang dapat menerima pesanan bersamaan
  select * into v_req
  from public.assistance_requests
  where id = p_id
  for update;

  if not found then
    raise exception 'Permintaan bantuan tidak ditemukan.';
  end if;

  -- Jika status sama, kembalikan secara idempoten
  if v_req.status = v_target_status then
    return jsonb_build_object(
      'id', v_req.id,
      'status', v_req.status::text,
      'mechanic_id', v_req.mechanic_id,
      'unchanged', true
    );
  end if;

  -- Tolak jika permintaan MENUNGGU sudah kedaluwarsa
  if v_req.status = 'MENUNGGU'::request_status
     and v_req.expires_at is not null
     and v_req.expires_at < now() then
    update public.assistance_requests
    set status = 'KEDALUWARSA'::request_status,
        updated_at = now()
    where id = p_id;
    raise exception 'Permintaan bantuan sudah kedaluwarsa.';
  end if;

  -- A. MEKANIK MENERIMA PESANAN (ATOMIC LOCKING)
  if v_target_status = 'DITERIMA'::request_status then
    if v_req.status <> 'MENUNGGU'::request_status or v_req.mechanic_id is not null then
      raise exception 'Pesanan ini sudah diterima oleh mekanik lain atau statusnya tidak lagi menunggu.';
    end if;

    if v_mech.id is null then
      raise exception 'Hanya akun mekanik yang dapat menerima pesanan ini.';
    end if;

    if not coalesce(v_mech.is_available, false) then
      raise exception 'Aktifkan status Siaga Mekanik terlebih dahulu sebelum menerima pesanan.';
    end if;

    if v_mech.id = any(coalesce(v_req.rejected_mechanic_ids, '{}'::uuid[])) then
      raise exception 'Anda telah menolak pesanan ini sebelumnya.';
    end if;

    if exists (
      select 1 from public.assistance_requests ar
      where ar.mechanic_id = v_mech.id
        and ar.id <> p_id
        and ar.status in ('DITERIMA'::request_status, 'DALAM_PERJALANAN'::request_status, 'TIBA'::request_status, 'SEDANG_DITANGANI'::request_status)
    ) then
      raise exception 'Selesaikan tugas aktif Anda terlebih dahulu sebelum menerima pesanan baru.';
    end if;

    update public.assistance_requests
    set status = 'DITERIMA'::request_status,
        mechanic_id = v_mech.id,
        accepted_by_user_id = auth.uid(),
        accepted_at = now(),
        estimated_cost = coalesce(p_estimated_cost, estimated_cost),
        updated_at = now()
    where id = p_id
      and status = 'MENUNGGU'::request_status
      and mechanic_id is null;

    if not found then
      raise exception 'Gagal mengunci pesanan: pesanan telah diambil mekanik lain.';
    end if;

    insert into public.assistance_status_logs (
      request_id, actor_user_id, actor_role, from_status, to_status, note
    ) values (
      p_id, auth.uid(), 'mechanic', v_req.status::text, 'DITERIMA',
      'Pesanan diterima oleh mekanik ' || v_mech.full_name
    );

    insert into public.notifications (user_id, request_id, title, message, notification_type)
    values (
      v_req.user_id,
      p_id,
      'Mekanik Ditemukan: ' || v_mech.full_name,
      'Mekanik ' || v_mech.full_name || ' telah menerima permintaan Anda dan bersiap menuju lokasi.',
      'REQUEST_STATUS'
    );

    return jsonb_build_object(
      'id', p_id,
      'status', 'DITERIMA',
      'mechanic_id', v_mech.id,
      'mechanic_name', v_mech.full_name
    );
  end if;

  -- B. MEKANIK MENOLAK PESANAN (DISTRIBUSI PER-MEKANIK)
  if v_target_status = 'DITOLAK'::request_status then
    if v_req.status = 'MENUNGGU'::request_status then
      if v_mech.id is null and v_is_admin then
        update public.assistance_requests
        set status = 'DITOLAK'::request_status,
            rejection_reason = coalesce(nullif(trim(p_rejection_reason), ''), 'Ditolak oleh admin'),
            updated_at = now()
        where id = p_id;
        return jsonb_build_object('id', p_id, 'status', 'DITOLAK');
      end if;

      v_new_rejected := case
        when v_mech.id = any(coalesce(v_req.rejected_mechanic_ids, '{}'::uuid[]))
          then coalesce(v_req.rejected_mechanic_ids, '{}'::uuid[])
        else array_append(coalesce(v_req.rejected_mechanic_ids, '{}'::uuid[]), v_mech.id)
      end;

      update public.assistance_requests
      set rejected_mechanic_ids = v_new_rejected,
          updated_at = now()
      where id = p_id;

      insert into public.assistance_status_logs (
        request_id, actor_user_id, actor_role, from_status, to_status, note
      ) values (
        p_id, auth.uid(), 'mechanic', v_req.status::text, 'MENUNGGU',
        'Ditolak oleh mekanik ' || v_mech.full_name ||
          coalesce(': ' || nullif(trim(p_rejection_reason), ''), '') ||
          ' (tetap tersedia untuk mekanik lain)'
      );

      return jsonb_build_object(
        'id', p_id,
        'status', 'MENUNGGU',
        'rejected_by', v_mech.id
      );
    elsif v_req.mechanic_id = v_mech.id and v_req.status in ('DITERIMA'::request_status, 'DALAM_PERJALANAN'::request_status) then
      -- Mekanik melepas pesanan yang belum ditangani -> kembalikan ke antrean MENUNGGU
      v_new_rejected := array_append(coalesce(v_req.rejected_mechanic_ids, '{}'::uuid[]), v_mech.id);

      update public.assistance_requests
      set status = 'MENUNGGU'::request_status,
          mechanic_id = null,
          accepted_by_user_id = null,
          accepted_at = null,
          rejected_mechanic_ids = v_new_rejected,
          updated_at = now()
      where id = p_id;

      insert into public.assistance_status_logs (
        request_id, actor_user_id, actor_role, from_status, to_status, note
      ) values (
        p_id, auth.uid(), 'mechanic', v_req.status::text, 'MENUNGGU',
        'Mekanik ' || v_mech.full_name || ' membatalkan pengantaran; dikembalikan ke pencarian mekanik.'
      );

      insert into public.notifications (user_id, request_id, title, message, notification_type)
      values (
        v_req.user_id,
        p_id,
        'Mencari Mekanik Pengganti',
        'Mekanik sebelumnya berhalangan. Sistem sedang mencarikan mekanik lain untuk Anda.',
        'REQUEST_STATUS'
      );

      return jsonb_build_object('id', p_id, 'status', 'MENUNGGU', 'released_by', v_mech.id);
    else
      raise exception 'Pesanan dengan status % tidak dapat ditolak oleh Anda.', v_req.status;
    end if;
  end if;

  -- C. VALIDASI HAK AKSES & URUTAN STATUS TAHAPAN PENGERJAAN
  if v_req.mechanic_id is distinct from v_mech.id and not v_is_admin then
    raise exception 'Akses ditolak: Anda bukan mekanik yang ditugaskan pada pesanan ini.';
  end if;

  if v_target_status = 'DALAM_PERJALANAN'::request_status and v_req.status <> 'DITERIMA'::request_status then
    raise exception 'Status tidak valid: hanya pesanan DITERIMA yang bisa berubah ke DALAM_PERJALANAN.';
  elsif v_target_status = 'TIBA'::request_status and v_req.status not in ('DITERIMA'::request_status, 'DALAM_PERJALANAN'::request_status) then
    raise exception 'Status tidak valid untuk TIBA.';
  elsif v_target_status = 'SEDANG_DITANGANI'::request_status and v_req.status not in ('DITERIMA'::request_status, 'DALAM_PERJALANAN'::request_status, 'TIBA'::request_status) then
    raise exception 'Status tidak valid: pekerjaan hanya dapat dimulai setelah mekanik menerima/menuju lokasi.';
  elsif v_target_status = 'SELESAI'::request_status and v_req.status not in ('SEDANG_DITANGANI'::request_status, 'TIBA'::request_status, 'DALAM_PERJALANAN'::request_status) then
    raise exception 'Status tidak valid: pekerjaan belum dimulai.';
  end if;

  update public.assistance_requests
  set status = v_target_status,
      estimated_cost = coalesce(p_estimated_cost, estimated_cost),
      final_cost = case
        when v_target_status = 'SELESAI'::request_status
          then coalesce(p_estimated_cost, final_cost, estimated_cost, 0)
        else final_cost
      end,
      completed_at = case
        when v_target_status = 'SELESAI'::request_status then now()
        else completed_at
      end,
      updated_at = now()
  where id = p_id;

  v_note := case v_target_status
    when 'DALAM_PERJALANAN'::request_status then 'Mekanik sedang menuju lokasi pelanggan.'
    when 'TIBA'::request_status then 'Mekanik telah tiba di lokasi pelanggan.'
    when 'SEDANG_DITANGANI'::request_status then 'Mekanik memulai penanganan kendaraan.'
    when 'SELESAI'::request_status then 'Penanganan kendaraan selesai oleh mekanik.'
    else 'Perubahan status ke ' || v_target_status::text
  end;

  insert into public.assistance_status_logs (
    request_id, actor_user_id, actor_role, from_status, to_status, note
  ) values (
    p_id, auth.uid(), case when v_is_admin then 'admin' else 'mechanic' end,
    v_req.status::text, v_target_status::text, v_note
  );

  insert into public.notifications (user_id, request_id, title, message, notification_type)
  values (
    v_req.user_id,
    p_id,
    case v_target_status
      when 'DALAM_PERJALANAN'::request_status then 'Mekanik Dalam Perjalanan'
      when 'TIBA'::request_status then 'Mekanik Tiba di Lokasi'
      when 'SEDANG_DITANGANI'::request_status then 'Motor Sedang Ditangani'
      when 'SELESAI'::request_status then 'Pekerjaan Selesai'
      else 'Pembaruan Status Pesanan'
    end,
    v_note,
    'REQUEST_STATUS'
  );

  -- Catat otomatis ke service_histories saat pekerjaan selesai
  if v_target_status = 'SELESAI'::request_status and v_req.vehicle_id is not null then
    insert into public.service_histories (
      vehicle_id, custom_workshop_name, service_date, km_at_service,
      service_type, work_description, labor_cost, parts_cost, is_simulation
    )
    select
      v.id,
      coalesce(v_mech.full_name, 'Mekanik Darurat MotoCare'),
      current_date,
      v.current_km,
      'Darurat: ' || v_req.issue_category,
      v_req.issue_description,
      coalesce(p_estimated_cost, v_req.final_cost, v_req.estimated_cost, 0),
      0,
      false
    from public.vehicles v
    where v.id = v_req.vehicle_id;
  end if;

  return jsonb_build_object(
    'id', p_id,
    'status', v_target_status::text,
    'mechanic_id', v_req.mechanic_id
  );
end;
$$;

create or replace function public.expire_stale_requests()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_row record;
  v_count integer := 0;
begin
  if auth.uid() is null then
    return 0;
  end if;

  for v_row in
    select id, user_id, issue_category
    from public.assistance_requests
    where status = 'MENUNGGU'::request_status
      and (
        (expires_at is not null and expires_at < now())
        or (expires_at is null and requested_at < now() - interval '15 minutes')
      )
    for update skip locked
  loop
    update public.assistance_requests
    set status = 'KEDALUWARSA'::request_status,
        updated_at = now()
    where id = v_row.id;

    insert into public.assistance_status_logs (
      request_id, actor_user_id, actor_role, from_status, to_status, note
    ) values (
      v_row.id, null, 'system', 'MENUNGGU', 'KEDALUWARSA',
      'Permintaan melewati batas waktu tunggu tanpa mekanik yang menerima.'
    );

    insert into public.notifications (user_id, request_id, title, message, notification_type)
    values (
      v_row.user_id,
      v_row.id,
      'Permintaan Bantuan Kedaluwarsa',
      'Permintaan ' || v_row.issue_category || ' melewati batas waktu tunggu. Silakan buat permintaan baru.',
      'REQUEST_STATUS'
    );

    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$$;

create or replace function public.update_mechanic_location(p_lat double precision, p_lng double precision)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then
    return;
  end if;

  update public.mechanics
  set latitude = p_lat,
      longitude = p_lng,
      updated_at = now()
  where user_id = auth.uid();
end;
$$;

create or replace function public.update_mechanic_availability(p_available boolean)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then
    raise exception 'Akses ditolak: sesi tidak valid.';
  end if;

  update public.mechanics
  set is_available = p_available,
      updated_at = now()
  where user_id = auth.uid();

  if not found then
    raise exception 'Profil mekanik tidak ditemukan untuk akun ini.';
  end if;
end;
$$;

create or replace function public.admin_set_mechanic_verified(p_mechanic_id uuid, p_verified boolean)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user_id uuid;
begin
  if not public.is_admin() then
    raise exception 'Akses ditolak: hanya administrator yang berhak memverifikasi mekanik.';
  end if;

  update public.mechanics
  set is_verified = p_verified,
      updated_at = now()
  where id = p_mechanic_id
  returning user_id into v_user_id;

  if not found then
    raise exception 'Data mekanik tidak ditemukan.';
  end if;

  if v_user_id is not null then
    insert into public.notifications (user_id, title, message, notification_type)
    values (
      v_user_id,
      case when p_verified then 'Akun Mekanik Diverifikasi' else 'Status Verifikasi Mekanik Dicabut' end,
      case when p_verified
        then 'Akun mekanik Anda telah diverifikasi oleh Admin dan kini dapat menerima pesanan.'
        else 'Verifikasi akun mekanik Anda sedang ditinjau ulang oleh Admin.' end,
      'SYSTEM'
    );
  end if;
end;
$$;

grant execute on function public.cancel_request(uuid, text) to authenticated;
grant execute on function public.advance_request(uuid, text, numeric, text) to authenticated;
grant execute on function public.expire_stale_requests() to authenticated;
grant execute on function public.update_mechanic_location(double precision, double precision) to authenticated;
grant execute on function public.update_mechanic_availability(boolean) to authenticated;
grant execute on function public.admin_set_mechanic_verified(uuid, boolean) to authenticated;

-- ============================================================================
-- 7. PUBLIKASI REALTIME SUPABASE
-- ============================================================================
do $$
declare
  v_table text;
  v_tables text[] := array[
    'assistance_requests',
    'mechanics',
    'notifications',
    'reviews',
    'assistance_status_logs'
  ];
begin
  foreach v_table in array v_tables loop
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public'
        and tablename = v_table
    ) then
      execute format('alter publication supabase_realtime add table public.%I', v_table);
    end if;
  end loop;
end $$;

