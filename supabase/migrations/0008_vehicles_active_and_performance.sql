-- Migrasi 0008_vehicles_active_and_performance.sql
-- Sistem Motor Aktif Atomik, Normalisasi Plat Kapital, & Indeks Performa Query MotoCare

-- ============================================================================
-- 1. KOLOM IS_ACTIVE & CONSTRAINTS PADA TABEL PUBLIC.VEHICLES
-- ============================================================================
alter table public.vehicles
  add column if not exists is_active boolean not null default false;

-- Normalisasi plat nomor lama agar seluruhnya kapital rapi & non-empty
update public.vehicles
set license_plate = nullif(upper(trim(license_plate)), '')
where license_plate is not null;

-- Backfill: pastikan setiap pemilik yang memiliki kendaraan punya tepat 1 motor aktif
with ranked_vehicles as (
  select
    id,
    owner_id,
    row_number() over (
      partition by owner_id
      order by coalesce(is_active, false) desc, created_at asc, id asc
    ) as rn
  from public.vehicles
)
update public.vehicles v
set is_active = (rv.rn = 1)
from ranked_vehicles rv
where v.id = rv.id;

-- Paksa maksimal hanya 1 kendaraan aktif per owner secara atomic di database level
create unique index if not exists idx_one_active_vehicle_per_owner
  on public.vehicles(owner_id)
  where is_active = true;

-- ============================================================================
-- 2. TRIGGER NORMALISASI PLAT KAPITAL & PENGELOLAAN MOTOR AKTIF OTOMATIS
-- ============================================================================
create or replace function public.before_insert_vehicle()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_has_active boolean;
begin
  -- Pastikan plat nomor selalu tersimpan kapital
  new.license_plate := nullif(upper(trim(coalesce(new.license_plate, ''))), '');

  select exists(
    select 1 from public.vehicles
    where owner_id = new.owner_id and is_active = true
  ) into v_has_active;

  if not v_has_active then
    -- Motor pertama milik pengguna otomatis aktif
    new.is_active := true;
  elsif coalesce(new.is_active, false) = true then
    -- Pengguna secara eksplisit memilih motor baru ini sebagai motor aktif
    update public.vehicles
    set is_active = false,
        updated_at = now()
    where owner_id = new.owner_id and is_active = true;
  else
    -- Motor ke-2+ TIDAK boleh menggeser motor aktif lama secara otomatis
    new.is_active := false;
  end if;

  return new;
end;
$$;

drop trigger if exists trg_before_insert_vehicle on public.vehicles;
create trigger trg_before_insert_vehicle
  before insert on public.vehicles
  for each row execute function public.before_insert_vehicle();

create or replace function public.before_update_vehicle()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  new.license_plate := nullif(upper(trim(coalesce(new.license_plate, ''))), '');
  return new;
end;
$$;

drop trigger if exists trg_before_update_vehicle on public.vehicles;
create trigger trg_before_update_vehicle
  before update on public.vehicles
  for each row execute function public.before_update_vehicle();

create or replace function public.after_delete_vehicle()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_next_id uuid;
begin
  if old.is_active then
    select id into v_next_id
    from public.vehicles
    where owner_id = old.owner_id
    order by created_at asc, id asc
    limit 1;

    if v_next_id is not null then
      update public.vehicles
      set is_active = true,
          updated_at = now()
      where id = v_next_id;
    end if;
  end if;
  return old;
end;
$$;

drop trigger if exists trg_after_delete_vehicle on public.vehicles;
create trigger trg_after_delete_vehicle
  after delete on public.vehicles
  for each row execute function public.after_delete_vehicle();

-- ============================================================================
-- 3. RPC ATOMIK PEMILIHAN MOTOR AKTIF (ANTI RACE CONDITION & ANTI IDOR)
-- ============================================================================
drop function if exists public.set_active_vehicle(uuid);

create or replace function public.set_active_vehicle(p_vehicle_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_owner_id uuid;
  v_result public.vehicles%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Akses ditolak: sesi pengguna tidak valid.';
  end if;

  select owner_id into v_owner_id
  from public.vehicles
  where id = p_vehicle_id
  for update;

  if not found then
    raise exception 'Kendaraan tidak ditemukan.';
  end if;

  if v_owner_id != auth.uid() then
    raise exception 'Akses ditolak: Anda bukan pemilik kendaraan ini.';
  end if;

  -- Kunci baris kendaraan pemilik untuk mencegah benturan concurrent request
  perform 1
  from public.vehicles
  where owner_id = v_owner_id
  for update;

  update public.vehicles
  set is_active = false,
      updated_at = now()
  where owner_id = v_owner_id
    and is_active = true
    and id != p_vehicle_id;

  update public.vehicles
  set is_active = true,
      updated_at = now()
  where id = p_vehicle_id
    and owner_id = v_owner_id
  returning * into v_result;

  return to_jsonb(v_result);
end;
$$;

grant execute on function public.set_active_vehicle(uuid) to authenticated;

-- ============================================================================
-- 4. PERKUAT SNAPSHOT KENDARAAN PER ORDER BANTUAN & INDEKS PERFORMA
-- ============================================================================
create or replace function public.before_insert_assistance_request()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_vehicle_name text;
  v_vehicle_owner uuid;
  v_profile_phone text;
begin
  if new.latitude is null or new.longitude is null or new.latitude = 0 or new.longitude = 0 then
    raise exception 'Koordinat lokasi GPS aktual wajib diisi.';
  end if;

  select
    owner_id,
    trim(concat_ws(
      ' ',
      brand,
      model,
      nullif('• ' || nullif(trim(coalesce(color, '')), ''), '• '),
      nullif('(' || nullif(upper(trim(coalesce(license_plate, ''))), '') || ')', '()')
    ))
  into v_vehicle_owner, v_vehicle_name
  from public.vehicles
  where id = new.vehicle_id;

  if v_vehicle_owner is not null and v_vehicle_owner != new.user_id then
    raise exception 'Akses ditolak: kendaraan bukan milik akun Anda.';
  end if;

  if new.motorcycle_name is null or trim(new.motorcycle_name) = '' then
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
  new.is_simulation := false;
  if new.expires_at is null then
    new.expires_at := now() + interval '15 minutes';
  end if;

  return new;
end;
$$;

-- Indeks performa query daftar kendaraan, riwayat servis, pengingat, notifikasi, & order aktif
create index if not exists idx_vehicles_owner_active_created
  on public.vehicles(owner_id, is_active desc, created_at asc);

create index if not exists idx_service_histories_vehicle_date
  on public.service_histories(vehicle_id, service_date desc);

create index if not exists idx_service_reminders_vehicle_status
  on public.service_reminders(vehicle_id, status);

create index if not exists idx_notifications_user_unread_created
  on public.notifications(user_id, is_read, created_at desc);

create index if not exists idx_assistance_requests_user_status_req
  on public.assistance_requests(user_id, status, requested_at desc);

