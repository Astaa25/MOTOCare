-- ============================================================================
-- MIGRASI 0009 (FINAL AUDIT KEAMANAN, KONKURENSI, & PRIVASI):
--   1. Privasi Ketat Profil & Mekanik:
--      - `profiles_select` & `read_mechanics` dibatasi HANYA pemilik & Admin (tidak ada
--        pembacaan email/user_id lintas pengguna saat transaksi aktif maupun selesai)
--      - Data operasional mekanik selama order aktif dipisahkan ke view aman
--        `mechanic_active_dispatch_info` (`security_barrier = true`, tanpa `user_id`/`is_simulation`)
--      - Riwayat pelanggan & antrean/direktori publik memakai view `mechanics_public_directory`
--   2. Pemisahan policy CRUD `vehicles` + trigger `protect_vehicle_sensitive_columns()`
--      (Mekanik HANYA SELECT selama order aktif; pemindahan `owner_id` lewat PATCH diblokir)
--   2b. Perlindungan `service_histories` & `service_reminders` dengan guard eksplisit
--       `vehicle_id is not null and is_own_vehicle(vehicle_id)` + penutupan `read_workshops` unverified
--   3. Pemisahan akses pesanan (`assistance_requests`), notifikasi, & log:
--      - Helper `is_assigned_mechanic_for_vehicle`, `is_assigned_active_mechanic`, `is_bound_mechanic`,
--        dan `can_view_request_logs` mengecualikan transaksi/akun simulasi (`is_simulation = false`,
--        kecuali Admin melalui `is_admin()`)
--      - `read_requests` membatasi akses tabel langsung `assistance_requests` HANYA untuk
--        pemilik non-simulasi (`user_id = auth.uid() and is_simulation = false`), Admin, dan mekanik aktif nyata
--      - `get_pending_requests_for_mechanic()` memakai ringkasan teknis terstruktur, area & koordinat
--        ~1.1 km, filter `is_simulation = false`, dan kedaluwarsa otomatis 15 menit saat `expires_at IS NULL`
--      - `after_insert_assistance_request()` hanya mengirim wilayah kota/kabupaten & bukan transaksi simulasi
--      - Riwayat `SELESAI` mekanik memakai RPC non-PII `get_mechanic_completed_history()` (`ar.is_simulation = false`
--        dan `m.is_simulation = false`)
--   4. Privasi & moderasi tabel `reviews`:
--      - Tabel mentah `reviews` hanya dapat dibaca pemilik & Admin
--      - View aman `reviews_public_summary` (`security_barrier = true`) hanya menampilkan komentar
--        non-simulasi setelah dimoderasi Admin (`is_public_approved = true` via `admin_moderate_review()`)
--      - Trigger `protect_review_sensitive_columns()` mencegah manipulasi relasi & status moderasi
--   5. Integritas alur, simulasi, & konkurensi:
--      - Pra-cek non-destruktif duplikasi aktif + `idx_one_active_request_per_mechanic` +
--        pengecekan tugas aktif di `advance_request()` selaras mengecualikan transaksi simulasi (`is_simulation = false`)
--      - Transisi `SELESAI` pada `advance_request()` wajib melalui `SEDANG_DITANGANI`
--      - Variabel skalar & locking kanonik `advance_request()` + `set_active_vehicle()`
--   6. Pengamanan `expire_stale_requests()` khusus `service_role` + `expire_own_stale_requests()`
--   7. Audit & sapuan katalog `pg_proc` untuk seluruh fungsi `SECURITY DEFINER`, helper & trigger
-- ============================================================================
-- Migrasi ini bersifat idempoten dan tidak menghapus data transaksi maupun akun.

-- ============================================================================
-- 1. FUNGSI HELPER RLS SECURITY DEFINER (OPERASIONAL AKTIF & NON-REKURSIF)
-- ============================================================================
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select auth.uid() is not null
    and exists (
      select 1
      from public.profiles
      where id = auth.uid()
        and role = 'admin'::user_role
    );
$$;

create or replace function public.is_own_vehicle(p_vehicle_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select p_vehicle_id is not null
    and auth.uid() is not null
    and exists (
      select 1
      from public.vehicles v
      where v.id = p_vehicle_id
        and v.owner_id = auth.uid()
    );
$$;

-- Akses kendaraan Customer oleh mekanik dibatasi HANYA selama pekerjaan aktif nyata berlangsung
create or replace function public.is_assigned_mechanic_for_vehicle(p_vehicle_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select p_vehicle_id is not null
    and auth.uid() is not null
    and exists (
      select 1
      from public.assistance_requests ar
      join public.vehicles v on v.id = ar.vehicle_id
      join public.mechanics m on m.id = ar.mechanic_id
      where ar.vehicle_id = p_vehicle_id
        and m.user_id = auth.uid()
        and coalesce(ar.is_simulation, false) = false
        and coalesce(v.is_simulation, false) = false
        and coalesce(m.is_simulation, false) = false
        and ar.status in (
          'DITERIMA'::request_status,
          'DALAM_PERJALANAN'::request_status,
          'TIBA'::request_status,
          'SEDANG_DITANGANI'::request_status
        )
    );
$$;

-- Mekanik hanya boleh mengakses baris `assistance_requests` nyata yang aktif ditugaskan ke dirinya
-- (berdasarkan `p_request_id` serta `is_simulation = false`).
create or replace function public.is_assigned_active_mechanic(p_request_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select p_request_id is not null
    and auth.uid() is not null
    and exists (
      select 1
      from public.assistance_requests ar
      join public.mechanics m on m.id = ar.mechanic_id
      where ar.id = p_request_id
        and m.user_id = auth.uid()
        and coalesce(ar.is_simulation, false) = false
        and coalesce(m.is_simulation, false) = false
        and ar.status in (
          'DITERIMA'::request_status,
          'DALAM_PERJALANAN'::request_status,
          'TIBA'::request_status,
          'SEDANG_DITANGANI'::request_status
        )
    );
$$;

-- Customer hanya boleh mengakses data operasional (HP/GPS) mekanik pada pesanan nyata yang aktif
-- Setelah SELESAI, Customer melihat nama/area/rating mekanik lewat `mechanics_public_directory`
create or replace function public.is_bound_mechanic(p_mechanic_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select p_mechanic_id is not null
    and auth.uid() is not null
    and exists (
      select 1
      from public.assistance_requests ar
      join public.mechanics m on m.id = ar.mechanic_id
      where ar.mechanic_id = p_mechanic_id
        and ar.user_id = auth.uid()
        and coalesce(ar.is_simulation, false) = false
        and coalesce(m.is_simulation, false) = false
        and ar.status in (
          'DITERIMA'::request_status,
          'DALAM_PERJALANAN'::request_status,
          'TIBA'::request_status,
          'SEDANG_DITANGANI'::request_status
        )
    );
$$;

-- Log status tertutup untuk transaksi simulasi (kecuali Admin); hanya terbuka bagi pemilik
-- transaksi nyata (`is_simulation = false`) atau mekanik nyata selama order nyata AKTIF.
create or replace function public.can_view_request_logs(p_request_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select p_request_id is not null
    and auth.uid() is not null
    and exists (
      select 1
      from public.assistance_requests ar
      left join public.mechanics m on m.id = ar.mechanic_id
      where ar.id = p_request_id
        and (
          public.is_admin()
          or (
            coalesce(ar.is_simulation, false) = false
            and (
              ar.user_id = auth.uid()
              or (
                m.user_id = auth.uid()
                and coalesce(m.is_simulation, false) = false
                and ar.status in (
                  'DITERIMA'::request_status,
                  'DALAM_PERJALANAN'::request_status,
                  'TIBA'::request_status,
                  'SEDANG_DITANGANI'::request_status
                )
              )
            )
          )
        )
    );
$$;

-- ============================================================================
-- 2. PROTEKSI PENDAFTARAN USER BARU & KOLOM SENSITIF (PROFILES / MECHANICS)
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
    else 'owner'::user_role
  end;

  v_name := coalesce(
    nullif(trim(coalesce(new.raw_user_meta_data->>'full_name', '')), ''),
    split_part(new.email, '@', 1)
  );
  v_phone := nullif(
    trim(coalesce(new.raw_user_meta_data->>'phone_number', new.raw_user_meta_data->>'phone', '')),
    ''
  );

  insert into public.profiles (id, full_name, email, phone_number, role)
  values (new.id, v_name, new.email, v_phone, v_role)
  on conflict (id) do update set
    full_name = excluded.full_name,
    email = excluded.email,
    phone_number = coalesce(excluded.phone_number, public.profiles.phone_number);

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

create or replace function public.protect_profile_sensitive_columns()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is not null and not public.is_admin() then
    if new.id is distinct from old.id then
      raise exception 'Akses ditolak: identitas profil (id) tidak dapat diubah.';
    end if;
    if new.role is distinct from old.role then
      raise exception 'Akses ditolak: peran akun tidak dapat diubah secara langsung.';
    end if;
    if new.email is distinct from old.email then
      raise exception 'Akses ditolak: email profil disinkronkan melalui autentikasi.';
    end if;
    if new.is_simulation is distinct from old.is_simulation then
      raise exception 'Akses ditolak: atribut sistem is_simulation tidak dapat diubah.';
    end if;
    if new.created_at is distinct from old.created_at then
      raise exception 'Akses ditolak: waktu pembuatan akun tidak dapat diubah.';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_protect_profile_role on public.profiles;
drop trigger if exists trg_protect_profile_sensitive_columns on public.profiles;
create trigger trg_protect_profile_sensitive_columns
  before update on public.profiles
  for each row execute function public.protect_profile_sensitive_columns();

create or replace function public.protect_mechanic_sensitive_columns()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  -- Validasi rentang koordinat berlaku universal (termasuk Admin & service_role)
  -- Menolak NaN, Infinity, -Infinity, dan angka di luar rentang geografis valid.
  if (new.latitude is distinct from old.latitude) or (new.longitude is distinct from old.longitude) then
    if new.latitude is not null and not (new.latitude >= -90.0 and new.latitude <= 90.0) then
      raise exception 'Koordinat latitude tidak valid (harus angka finite antara -90 dan 90).';
    end if;
    if new.longitude is not null and not (new.longitude >= -180.0 and new.longitude <= 180.0) then
      raise exception 'Koordinat longitude tidak valid (harus angka finite antara -180 dan 180).';
    end if;
  end if;

  if auth.uid() is not null and not public.is_admin() then
    if new.id is distinct from old.id then
      raise exception 'Akses ditolak: identitas mekanik (id) tidak dapat diubah.';
    end if;
    if new.user_id is distinct from old.user_id then
      raise exception 'Akses ditolak: keterkaitan akun (user_id) mekanik tidak dapat diubah.';
    end if;
    if new.is_verified is distinct from old.is_verified then
      raise exception 'Akses ditolak: status verifikasi mekanik hanya dapat diubah oleh Administrator.';
    end if;
    if new.is_simulation is distinct from old.is_simulation then
      raise exception 'Akses ditolak: atribut sistem is_simulation tidak dapat diubah.';
    end if;
    if new.created_at is distinct from old.created_at then
      raise exception 'Akses ditolak: waktu pembuatan data mekanik tidak dapat diubah.';
    end if;
    if new.rating_avg is distinct from old.rating_avg and pg_trigger_depth() <= 1 then
      raise exception 'Akses ditolak: rating mekanik dihitung otomatis dari ulasan pelanggan.';
    end if;

    if (new.is_available is distinct from old.is_available)
       or (new.latitude is distinct from old.latitude)
       or (new.longitude is distinct from old.longitude) then
      if not exists (
        select 1 from public.profiles
        where id = auth.uid() and role = 'mechanic'::user_role
      ) then
        raise exception 'Akses ditolak: akun Anda tidak memiliki peran mekanik aktif.';
      end if;
    end if;
  end if;

  return new;
end;
$$;

drop trigger if exists trg_protect_mechanic_verification on public.mechanics;
drop trigger if exists trg_protect_mechanic_sensitive_columns on public.mechanics;
create trigger trg_protect_mechanic_sensitive_columns
  before update on public.mechanics
  for each row execute function public.protect_mechanic_sensitive_columns();

drop function if exists public.protect_profile_role();
drop function if exists public.protect_mechanic_verification();

create or replace function public.protect_vehicle_sensitive_columns()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is not null and not public.is_admin() then
    if new.id is distinct from old.id then
      raise exception 'Akses ditolak: identitas kendaraan (id) tidak dapat diubah.';
    end if;
    if new.owner_id is distinct from old.owner_id then
      raise exception 'Akses ditolak: kepemilikan kendaraan (owner_id) tidak dapat dipindahkan.';
    end if;
    if new.is_simulation is distinct from old.is_simulation then
      raise exception 'Akses ditolak: atribut sistem is_simulation kendaraan tidak dapat diubah.';
    end if;
    if new.created_at is distinct from old.created_at then
      raise exception 'Akses ditolak: waktu pembuatan data kendaraan tidak dapat diubah.';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_protect_vehicle_sensitive_columns on public.vehicles;
create trigger trg_protect_vehicle_sensitive_columns
  before update on public.vehicles
  for each row execute function public.protect_vehicle_sensitive_columns();

-- Amankan fungsi timestamp agar memiliki search_path eksplisit
create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = pg_catalog
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

-- Trigger notifikasi insert permintaan bantuan: kirim hanya area kota/kabupaten (bukan alamat jalan lengkap)
-- dan jangan kirim notifikasi untuk transaksi simulasi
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

  if coalesce(new.is_simulation, false) = false then
    insert into public.notifications (user_id, request_id, title, message, notification_type)
    select
      m.user_id,
      new.id,
      'Permintaan Bantuan Baru: ' || new.issue_category,
      coalesce(nullif(trim(new.motorcycle_name), ''), 'Sepeda Motor') || ' membutuhkan bantuan di area ' ||
        coalesce(nullif(trim(new.city_regency), ''), 'wilayah layanan MotoCare') || '.',
      'REQUEST_STATUS'
    from public.mechanics m
    where m.user_id is not null
      and m.is_verified = true
      and m.is_available = true
      and coalesce(m.is_simulation, false) = false
      and m.user_id <> new.user_id;
  end if;

  return new;
end;
$$;

-- Pastikan rating rata-rata mekanik hanya dihitung dari ulasan nyata (non-simulasi)
create or replace function public.after_insert_review_update_rating()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.mechanic_id is not null and coalesce(new.is_simulation, false) = false then
    update public.mechanics m
    set rating_avg = coalesce(
      (
        select round(avg(r.rating)::numeric, 2)
        from public.reviews r
        where r.mechanic_id = new.mechanic_id
          and coalesce(r.is_simulation, false) = false
      ),
      m.rating_avg
    ),
    updated_at = now()
    where m.id = new.mechanic_id;
  end if;
  return new;
end;
$$;

-- Kolom moderasi komentar ulasan publik (agar komentar bebas tidak tampil publik sebelum disetujui Admin)
alter table public.reviews
  add column if not exists is_public_approved boolean not null default false,
  add column if not exists moderated_at timestamptz;

create or replace function public.protect_review_sensitive_columns()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is not null and not public.is_admin() then
    if new.id is distinct from old.id then
      raise exception 'Akses ditolak: identitas ulasan (id) tidak dapat diubah.';
    end if;
    if new.user_id is distinct from old.user_id then
      raise exception 'Akses ditolak: pemilik ulasan (user_id) tidak dapat diubah.';
    end if;
    if new.request_id is distinct from old.request_id then
      raise exception 'Akses ditolak: keterkaitan pesanan (request_id) tidak dapat diubah.';
    end if;
    if new.mechanic_id is distinct from old.mechanic_id then
      raise exception 'Akses ditolak: target mekanik ulasan tidak dapat diubah.';
    end if;
    if new.workshop_id is distinct from old.workshop_id then
      raise exception 'Akses ditolak: target bengkel ulasan tidak dapat diubah.';
    end if;
    if new.is_simulation is distinct from old.is_simulation then
      raise exception 'Akses ditolak: atribut sistem is_simulation ulasan tidak dapat diubah.';
    end if;
    if new.created_at is distinct from old.created_at then
      raise exception 'Akses ditolak: waktu pembuatan ulasan tidak dapat diubah.';
    end if;
    if (new.is_public_approved is distinct from old.is_public_approved)
       or (new.moderated_at is distinct from old.moderated_at) then
      raise exception 'Akses ditolak: status moderasi komentar ulasan hanya dapat diubah oleh Administrator.';
    end if;
    -- Jika pengguna menyunting teks komentar, kembalikan status moderasi agar ditinjau ulang
    if new.comment is distinct from old.comment then
      new.is_public_approved := false;
      new.moderated_at := null;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_protect_review_sensitive_columns on public.reviews;
create trigger trg_protect_review_sensitive_columns
  before update on public.reviews
  for each row execute function public.protect_review_sensitive_columns();

drop trigger if exists trg_after_insert_review_update_rating on public.reviews;
create trigger trg_after_insert_review_update_rating
  after insert or update on public.reviews
  for each row execute function public.after_insert_review_update_rating();

-- ============================================================================
-- 3. CONSTRAINT INTEGRITAS KONKURENSI MEKANIK & POLICY RLS KETAT
-- ============================================================================
-- Pra-cek integritas non-destruktif sebelum pembuatan index unik:
-- Tidak menghapus atau mengubah data transaksi; membatalkan migrasi jika ada duplikasi aktif.
do $$
declare
  v_dup_mech integer;
  v_dup_veh integer;
begin
  select count(*) into v_dup_mech
  from (
    select mechanic_id
    from public.assistance_requests
    where mechanic_id is not null
      and coalesce(is_simulation, false) = false
      and status in (
        'DITERIMA'::request_status,
        'DALAM_PERJALANAN'::request_status,
        'TIBA'::request_status,
        'SEDANG_DITANGANI'::request_status
      )
    group by mechanic_id
    having count(*) > 1
  ) dup_m;

  if v_dup_mech > 0 then
    raise exception 'Ditemukan % mekanik dengan > 1 pesanan aktif nyata; rapikan data transaksi secara manual sebelum membuat idx_one_active_request_per_mechanic.', v_dup_mech;
  end if;

  select count(*) into v_dup_veh
  from (
    select owner_id
    from public.vehicles
    where is_active = true
    group by owner_id
    having count(*) > 1
  ) dup_v;

  if v_dup_veh > 0 then
    raise exception 'Ditemukan % pemilik dengan > 1 kendaraan aktif; selaraskan kendaraan aktif terlebih dahulu.', v_dup_veh;
  end if;
end $$;

-- Partial unique index: jamin maksimal 1 pesanan aktif nyata (is_simulation = false) per mekanik
-- agar transaksi simulasi tidak menghalangi pesanan nyata maupun menggagalkan pembuatan index.
-- (Catatan: idx_one_active_vehicle_per_owner sudah ada dari 0008, tidak diduplikasi)
drop index if exists public.idx_one_active_request_per_mechanic;
create unique index idx_one_active_request_per_mechanic
  on public.assistance_requests(mechanic_id)
  where mechanic_id is not null
    and coalesce(is_simulation, false) = false
    and status in (
      'DITERIMA'::request_status,
      'DALAM_PERJALANAN'::request_status,
      'TIBA'::request_status,
      'SEDANG_DITANGANI'::request_status
    );

do $$
declare
  r record;
begin
  for r in
    select schemaname, tablename, policyname
    from pg_policies
    where schemaname = 'public'
      and tablename in (
        'profiles',
        'vehicles',
        'mechanics',
        'workshops',
        'assistance_requests',
        'assistance_status_logs',
        'service_histories',
        'service_reminders',
        'notifications',
        'tutorials',
        'reviews',
        'motorcycle_catalog'
      )
  loop
    execute format('drop policy if exists %I on %I.%I;', r.policyname, r.schemaname, r.tablename);
  end loop;
end $$;

-- Setelah policy lama dihapus, hapus fungsi helper lama yang status-blind / terbuka
drop function if exists public.is_assigned_mechanic_id(uuid);
drop function if exists public.can_verified_mechanic_view_pending(uuid[]);
drop function if exists public.is_bound_counterparty(uuid);

alter table public.profiles enable row level security;
alter table public.profiles no force row level security;
alter table public.vehicles enable row level security;
alter table public.vehicles no force row level security;
alter table public.mechanics enable row level security;
alter table public.mechanics no force row level security;
alter table public.workshops enable row level security;
alter table public.workshops no force row level security;
alter table public.assistance_requests enable row level security;
alter table public.assistance_requests no force row level security;
alter table public.assistance_status_logs enable row level security;
alter table public.assistance_status_logs no force row level security;
alter table public.service_histories enable row level security;
alter table public.service_histories no force row level security;
alter table public.service_reminders enable row level security;
alter table public.service_reminders no force row level security;
alter table public.notifications enable row level security;
alter table public.notifications no force row level security;
alter table public.tutorials enable row level security;
alter table public.tutorials no force row level security;
alter table public.reviews enable row level security;
alter table public.reviews no force row level security;
alter table public.motorcycle_catalog enable row level security;
alter table public.motorcycle_catalog no force row level security;

-- PROFILES: Ketat hanya pemilik akun & Admin (email/role/identitas profil tidak dibuka lintas user)
create policy profiles_select on public.profiles
  for select
  to authenticated
  using (
    id = auth.uid()
    or is_admin()
  );

create policy profiles_update on public.profiles
  for update
  to authenticated
  using (id = auth.uid() or is_admin())
  with check (id = auth.uid() or is_admin());

-- VEHICLES: Pemilik & Admin boleh CRUD penuh; mekanik HANYA SELECT selama order aktif;
-- pemindahan owner_id melalui PATCH diblokir oleh WITH CHECK & trigger protect_vehicle_sensitive_columns.
create policy vehicles_select on public.vehicles
  for select
  to authenticated
  using (
    owner_id = auth.uid()
    or is_admin()
    or is_assigned_mechanic_for_vehicle(vehicles.id)
  );

create policy vehicles_insert on public.vehicles
  for insert
  to authenticated
  with check (
    (owner_id = auth.uid() and coalesce(is_simulation, false) = false)
    or is_admin()
  );

create policy vehicles_update on public.vehicles
  for update
  to authenticated
  using (owner_id = auth.uid() or is_admin())
  with check (
    is_admin()
    or (
      owner_id = auth.uid()
      and coalesce(is_simulation, false) = false
    )
  );

create policy vehicles_delete on public.vehicles
  for delete
  to authenticated
  using (owner_id = auth.uid() or is_admin());

-- NOTIFICATIONS
create policy own_notifications_select on public.notifications
  for select
  to authenticated
  using (user_id = auth.uid() or is_admin());

create policy own_notifications_insert on public.notifications
  for insert
  to authenticated
  with check (user_id = auth.uid() or is_admin());

create policy own_notifications_update on public.notifications
  for update
  to authenticated
  using (user_id = auth.uid() or is_admin())
  with check (user_id = auth.uid() or is_admin());

create policy own_notifications_delete on public.notifications
  for delete
  to authenticated
  using (user_id = auth.uid() or is_admin());

-- SERVICE_HISTORIES (tolak eksplisit vehicle_id NULL & data simulasi bagi non-Admin)
create policy service_histories_select on public.service_histories
  for select
  to authenticated
  using (
    is_admin()
    or (
      vehicle_id is not null
      and coalesce(is_simulation, false) = false
      and is_own_vehicle(vehicle_id)
    )
  );

create policy service_histories_insert on public.service_histories
  for insert
  to authenticated
  with check (
    is_admin()
    or (
      vehicle_id is not null
      and coalesce(is_simulation, false) = false
      and is_own_vehicle(vehicle_id)
    )
  );

create policy service_histories_update on public.service_histories
  for update
  to authenticated
  using (
    is_admin()
    or (
      vehicle_id is not null
      and coalesce(is_simulation, false) = false
      and is_own_vehicle(vehicle_id)
    )
  )
  with check (
    is_admin()
    or (
      vehicle_id is not null
      and coalesce(is_simulation, false) = false
      and is_own_vehicle(vehicle_id)
    )
  );

create policy service_histories_delete on public.service_histories
  for delete
  to authenticated
  using (
    is_admin()
    or (
      vehicle_id is not null
      and coalesce(is_simulation, false) = false
      and is_own_vehicle(vehicle_id)
    )
  );

-- SERVICE_REMINDERS (tolak eksplisit vehicle_id NULL bagi non-Admin)
create policy service_reminders_select on public.service_reminders
  for select
  to authenticated
  using (is_admin() or (vehicle_id is not null and is_own_vehicle(vehicle_id)));

create policy service_reminders_insert on public.service_reminders
  for insert
  to authenticated
  with check (is_admin() or (vehicle_id is not null and is_own_vehicle(vehicle_id)));

create policy service_reminders_update on public.service_reminders
  for update
  to authenticated
  using (is_admin() or (vehicle_id is not null and is_own_vehicle(vehicle_id)))
  with check (is_admin() or (vehicle_id is not null and is_own_vehicle(vehicle_id)));

create policy service_reminders_delete on public.service_reminders
  for delete
  to authenticated
  using (is_admin() or (vehicle_id is not null and is_own_vehicle(vehicle_id)));

-- WORKSHOPS (pertahankan batasan 0002: hanya mitra terverifikasi atau Admin)
create policy read_workshops on public.workshops
  for select
  to authenticated
  using (is_verified_partner = true or is_admin());

create policy admin_workshops_insert on public.workshops
  for insert
  to authenticated
  with check (is_admin());

create policy admin_workshops_update on public.workshops
  for update
  to authenticated
  using (is_admin())
  with check (is_admin());

create policy admin_workshops_delete on public.workshops
  for delete
  to authenticated
  using (is_admin());

-- TUTORIALS
create policy read_tutorials on public.tutorials
  for select
  to authenticated
  using (true);

create policy admin_tutorials_insert on public.tutorials
  for insert
  to authenticated
  with check (is_admin());

create policy admin_tutorials_update on public.tutorials
  for update
  to authenticated
  using (is_admin())
  with check (is_admin());

create policy admin_tutorials_delete on public.tutorials
  for delete
  to authenticated
  using (is_admin());

-- MOTORCYCLE_CATALOG
create policy read_motorcycle_catalog on public.motorcycle_catalog
  for select
  to anon, authenticated
  using (true);

create policy admin_motorcycle_catalog_write on public.motorcycle_catalog
  for all
  to authenticated
  using (is_admin())
  with check (is_admin());

-- MECHANICS: Tabel mentah hanya pemilik baris & Admin (mencegah paparan user_id / is_simulation)
create policy read_mechanics on public.mechanics
  for select
  to authenticated
  using (
    user_id = auth.uid()
    or is_admin()
  );

create policy update_own_mechanic on public.mechanics
  for update
  to authenticated
  using (
    (
      user_id = auth.uid()
      and exists (
        select 1 from public.profiles p
        where p.id = auth.uid() and p.role = 'mechanic'::user_role
      )
    )
    or is_admin()
  )
  with check (
    (
      user_id = auth.uid()
      and exists (
        select 1 from public.profiles p
        where p.id = auth.uid() and p.role = 'mechanic'::user_role
      )
    )
    or is_admin()
  );

create policy admin_mechanics_insert on public.mechanics
  for insert
  to authenticated
  with check (is_admin());

create policy admin_mechanics_delete on public.mechanics
  for delete
  to authenticated
  using (is_admin());

-- Public-safe non-PII directory view untuk mekanik terverifikasi (tanpa user_id, HP, lat/lng)
-- Pemilik view adalah owner migrasi (postgres) dengan `security_barrier = true`
-- agar kolom pribadi & baris belum terverifikasi tetap terfilter sebelum predikat user.
drop view if exists public.mechanics_public_directory;
create or replace view public.mechanics_public_directory
with (security_barrier = true)
as
select
  m.id,
  m.full_name as display_name,
  m.specialties,
  m.service_area,
  m.is_available,
  m.rating_avg
from public.mechanics m
where m.is_verified = true
  and coalesce(m.is_simulation, false) = false;

revoke all on public.mechanics_public_directory from public, anon;
grant select on public.mechanics_public_directory to authenticated;

-- View operasional aman khusus Customer dengan pesanan AKTIF untuk melacak & menghubungi mekanik
-- (tanpa user_id, is_verified, is_simulation, created_at). Otomatis kosong setelah SELESAI.
drop view if exists public.mechanic_active_dispatch_info;
create or replace view public.mechanic_active_dispatch_info
with (security_barrier = true)
as
select
  m.id,
  m.full_name,
  m.phone_number,
  m.specialties,
  m.service_area,
  m.latitude,
  m.longitude,
  m.is_available,
  m.rating_avg
from public.mechanics m
where public.is_bound_mechanic(m.id);

revoke all on public.mechanic_active_dispatch_info from public, anon;
grant select on public.mechanic_active_dispatch_info to authenticated;

-- ASSISTANCE_REQUESTS (Insert oleh pemilik; perubahan status WAJIB lewat RPC resmi)
-- Mekanik hanya boleh membaca baris tabel mentah saat aktif ditugaskan (`is_assigned_active_mechanic`).
-- Antrean MENUNGGU dan riwayat SELESAI untuk mekanik dipisahkan melalui RPC khusus tanpa PII.
create policy read_requests on public.assistance_requests
  for select
  to authenticated
  using (
    is_admin()
    or (
      user_id = auth.uid()
      and coalesce(is_simulation, false) = false
    )
    or is_assigned_active_mechanic(assistance_requests.id)
  );

create policy insert_own_request on public.assistance_requests
  for insert
  to authenticated
  with check (
    user_id = auth.uid()
    and coalesce(is_simulation, false) = false
    and status = 'MENUNGGU'::request_status
    and mechanic_id is null
    and vehicle_id is not null
    and is_own_vehicle(vehicle_id)
  );

create policy admin_requests_update on public.assistance_requests
  for update
  to authenticated
  using (is_admin())
  with check (is_admin());

create policy admin_requests_delete on public.assistance_requests
  for delete
  to authenticated
  using (is_admin());

-- ASSISTANCE_STATUS_LOGS
create policy read_status_logs on public.assistance_status_logs
  for select
  to authenticated
  using (is_admin() or can_view_request_logs(request_id));

-- REVIEWS (Tabel mentah dibatasi pemilik & Admin agar `user_id`/`request_id` tidak bocor;
-- pembacaan publik terautentikasi memakai view aman `reviews_public_summary`).
create policy read_reviews on public.reviews
  for select
  to authenticated
  using (user_id = auth.uid() or is_admin());

create policy insert_own_review on public.reviews
  for insert
  to authenticated
  with check (
    user_id = auth.uid()
    and coalesce(is_simulation, false) = false
    and coalesce(is_public_approved, false) = false
    and moderated_at is null
    and (
      request_id is null
      or exists (
        select 1
        from public.assistance_requests ar
        where ar.id = request_id
          and ar.user_id = auth.uid()
          and ar.status = 'SELESAI'::request_status
          and coalesce(ar.is_simulation, false) = false
      )
    )
  );

create policy update_own_review on public.reviews
  for update
  to authenticated
  using (user_id = auth.uid() or is_admin())
  with check (
    (user_id = auth.uid() or is_admin())
    and (
      is_admin()
      or (
        coalesce(is_simulation, false) = false
        and (
          request_id is null
          or exists (
            select 1
            from public.assistance_requests ar
            where ar.id = request_id
              and ar.user_id = auth.uid()
              and ar.status = 'SELESAI'::request_status
              and coalesce(ar.is_simulation, false) = false
          )
        )
      )
    )
  );

drop view if exists public.reviews_public_summary;
create or replace view public.reviews_public_summary
with (security_barrier = true)
as
select
  r.id,
  r.mechanic_id,
  r.workshop_id,
  r.rating,
  case
    when coalesce(r.is_public_approved, false) = true
      then nullif(btrim(r.comment), '')
    else null
  end as comment,
  coalesce(r.is_public_approved, false) as is_comment_moderated,
  r.created_at
from public.reviews r
where coalesce(r.is_simulation, false) = false;

revoke all on public.reviews_public_summary from public, anon;
grant select on public.reviews_public_summary to authenticated;

drop function if exists public.mask_text_pii(text, integer);

-- ============================================================================
-- 4. AUDIT & HARDENING SELURUH 6 RPC INTI + EXPIRY ATOMIK
-- ============================================================================

-- 4a. set_active_vehicle(): kunci deterministik ORDER BY id ASC anti-deadlock
create or replace function public.set_active_vehicle(p_vehicle_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_owner_id uuid;
  v_exists_after_lock boolean;
  v_result public.vehicles%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Akses ditolak: sesi pengguna tidak valid.';
  end if;

  if p_vehicle_id is null then
    raise exception 'ID kendaraan wajib diisi.';
  end if;

  -- Baca owner terlebih dahulu tanpa lock agar urutan lock deterministik tidak terbalik
  select owner_id into v_owner_id
  from public.vehicles
  where id = p_vehicle_id;

  if not found then
    raise exception 'Kendaraan tidak ditemukan.';
  end if;

  if v_owner_id is distinct from auth.uid() then
    raise exception 'Akses ditolak: Anda bukan pemilik kendaraan ini.';
  end if;

  -- Kunci seluruh baris milik owner secara deterministik berdasarkan id ASC untuk mencegah deadlock
  perform id
  from public.vehicles
  where owner_id = v_owner_id
  order by id asc
  for update;

  -- Re-verifikasi keberadaan baris target pasca lock
  select exists (
    select 1
    from public.vehicles
    where id = p_vehicle_id
      and owner_id = v_owner_id
  ) into v_exists_after_lock;

  if not coalesce(v_exists_after_lock, false) then
    raise exception 'Kendaraan tidak ditemukan atau akses berubah.';
  end if;

  update public.vehicles
  set is_active = false,
      updated_at = now()
  where owner_id = v_owner_id
    and is_active = true
    and id <> p_vehicle_id;

  update public.vehicles
  set is_active = true,
      updated_at = now()
  where id = p_vehicle_id
    and owner_id = v_owner_id
  returning * into v_result;

  return to_jsonb(v_result);
end;
$$;

-- 4b. cancel_request(): hanya pemilik permintaan atau Admin
create or replace function public.cancel_request(p_id uuid, p_reason text default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_req record;
  v_mech_user_id uuid;
  v_is_admin boolean;
begin
  if auth.uid() is null then
    raise exception 'Akses ditolak: sesi tidak valid.';
  end if;

  if p_id is null then
    raise exception 'ID permintaan wajib diisi.';
  end if;

  v_is_admin := public.is_admin();

  select * into v_req
  from public.assistance_requests
  where id = p_id
  for update;

  if not found then
    raise exception 'Permintaan bantuan tidak ditemukan.';
  end if;

  if coalesce(v_req.is_simulation, false) and not v_is_admin then
    raise exception 'Akses ditolak: transaksi simulasi tidak dapat diproses melalui alur pesanan nyata.';
  end if;

  if v_req.user_id is distinct from auth.uid() and not v_is_admin then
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
    case when v_is_admin then 'admin' else 'owner' end,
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

-- 4c. admin_set_mechanic_verified(): khusus Administrator
create or replace function public.admin_set_mechanic_verified(p_mechanic_id uuid, p_verified boolean)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user_id uuid;
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Akses ditolak: hanya administrator yang berhak memverifikasi mekanik.';
  end if;

  if p_mechanic_id is null or p_verified is null then
    raise exception 'Parameter id mekanik dan status verifikasi wajib diisi.';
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

-- 4d. update_mechanic_location(): khusus role mekanik & koordinat valid
create or replace function public.update_mechanic_location(p_lat double precision, p_lng double precision)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then
    raise exception 'Akses ditolak: sesi tidak valid.';
  end if;

  if not exists (
    select 1
    from public.profiles
    where id = auth.uid()
      and role = 'mechanic'::user_role
  ) then
    raise exception 'Akses ditolak: hanya akun dengan peran mekanik yang dapat memperbarui lokasi.';
  end if;

  if p_lat is null or not (p_lat >= -90.0 and p_lat <= 90.0) then
    raise exception 'Koordinat latitude tidak valid (harus angka finite antara -90 dan 90).';
  end if;

  if p_lng is null or not (p_lng >= -180.0 and p_lng <= 180.0) then
    raise exception 'Koordinat longitude tidak valid (harus angka finite antara -180 dan 180).';
  end if;

  update public.mechanics
  set latitude = p_lat,
      longitude = p_lng,
      updated_at = now()
  where user_id = auth.uid()
    and coalesce(is_simulation, false) = false;

  if not found then
    raise exception 'Profil mekanik nyata tidak ditemukan untuk akun ini.';
  end if;
end;
$$;

-- 4e. update_mechanic_availability(): khusus role mekanik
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

  if p_available is null then
    raise exception 'Status ketersediaan mekanik wajib diisi.';
  end if;

  if not exists (
    select 1
    from public.profiles
    where id = auth.uid()
      and role = 'mechanic'::user_role
  ) then
    raise exception 'Akses ditolak: hanya akun dengan peran mekanik yang dapat mengubah status siaga.';
  end if;

  update public.mechanics
  set is_available = p_available,
      updated_at = now()
  where user_id = auth.uid()
    and coalesce(is_simulation, false) = false;

  if not found then
    raise exception 'Profil mekanik nyata tidak ditemukan untuk akun ini.';
  end if;
end;
$$;

-- 4f. advance_request():
--   - Validasi p_estimated_cost (tolak negatif, NaN, Infinity, -Infinity, > Rp 50.000.000)
--   - Lock urutan tetap `mechanics FOR UPDATE` -> `assistance_requests FOR UPDATE`
--   - Cek otorisasi sebelum idempotent return
--   - Kedaluwarsa tersimpan permanen via RETURN (bukan RAISE EXCEPTION)
--   - Tidak mencatat penolakan/log duplikat pada cabang DITOLAK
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
  v_mech_id uuid := null;
  v_mech_user_id uuid := null;
  v_mech_name text := null;
  v_mech_verified boolean := false;
  v_mech_available boolean := false;
  v_mech_sim boolean := false;
  v_assigned_mech_name text := null;
  v_target_status request_status;
  v_is_admin boolean;
  v_has_mech_role boolean;
  v_new_rejected uuid[];
  v_note text;
begin
  if auth.uid() is null then
    raise exception 'Akses ditolak: sesi tidak valid.';
  end if;

  if p_id is null then
    raise exception 'ID permintaan wajib diisi.';
  end if;

  -- Validasi nilai biaya sebelum mengakses/mengubah data apa pun (terima NULL)
  if p_estimated_cost is not null and (
    p_estimated_cost = 'NaN'::numeric
    or not (p_estimated_cost >= 0::numeric and p_estimated_cost <= 50000000::numeric)
  ) then
    raise exception 'Estimasi biaya tidak valid (harus angka finite antara Rp 0 hingga Rp 50.000.000).';
  end if;

  v_is_admin := public.is_admin();

  select exists (
    select 1 from public.profiles
    where id = auth.uid() and role = 'mechanic'::user_role
  ) into v_has_mech_role;

  -- Hierarki lock kanonik: kunci baris mekanik terlebih dahulu (`FOR UPDATE`)
  -- Memakai variabel skalar terpisah agar Admin tanpa baris `mechanics` atau Customer
  -- tidak memicu SQLSTATE 55000 (unassigned RECORD).
  select id, user_id, full_name, is_verified, is_available, coalesce(is_simulation, false)
  into v_mech_id, v_mech_user_id, v_mech_name, v_mech_verified, v_mech_available, v_mech_sim
  from public.mechanics
  where user_id = auth.uid()
  for update;

  if (v_mech_id is null or not coalesce(v_has_mech_role, false)) and not v_is_admin then
    raise exception 'Akses ditolak: Anda bukan mekanik terdaftar.';
  end if;

  if not v_is_admin and v_mech_sim then
    raise exception 'Akses ditolak: akun mekanik simulasi tidak dapat memproses transaksi nyata.';
  end if;

  if not v_is_admin and coalesce(v_mech_verified, false) = false then
    raise exception 'Akses ditolak: akun mekanik Anda belum diverifikasi oleh admin.';
  end if;

  v_target_status := (
    case upper(trim(coalesce(p_new, '')))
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
      else upper(trim(coalesce(p_new, '')))
    end
  )::request_status;

  if v_target_status not in (
    'DITERIMA'::request_status,
    'DITOLAK'::request_status,
    'DALAM_PERJALANAN'::request_status,
    'TIBA'::request_status,
    'SEDANG_DITANGANI'::request_status,
    'SELESAI'::request_status
  ) then
    raise exception 'Transisi status % tidak diizinkan melalui RPC ini.', v_target_status;
  end if;

  -- Kunci baris pesanan kedua (urutan mechanics -> assistance_requests)
  select * into v_req
  from public.assistance_requests
  where id = p_id
  for update;

  if not found then
    raise exception 'Permintaan bantuan tidak ditemukan.';
  end if;

  if coalesce(v_req.is_simulation, false) and not v_is_admin then
    raise exception 'Akses ditolak: transaksi simulasi tidak dapat diproses melalui alur pesanan nyata.';
  end if;

  -- Validasi otorisasi pemanggil SEBELUM mengembalikan status idempoten apa pun
  if v_target_status in (
    'DALAM_PERJALANAN'::request_status,
    'TIBA'::request_status,
    'SEDANG_DITANGANI'::request_status,
    'SELESAI'::request_status
  ) then
    if not v_is_admin and (v_mech_id is null or v_req.mechanic_id is distinct from v_mech_id) then
      raise exception 'Akses ditolak: Anda bukan mekanik yang ditugaskan pada pesanan ini.';
    end if;
    if v_req.status = v_target_status then
      return jsonb_build_object(
        'id', v_req.id,
        'status', v_req.status::text,
        'mechanic_id', v_req.mechanic_id,
        'unchanged', true
      );
    end if;
  elsif v_target_status = 'DITERIMA'::request_status then
    if v_req.status = 'DITERIMA'::request_status then
      if v_is_admin or (v_mech_id is not null and v_req.mechanic_id = v_mech_id) then
        return jsonb_build_object(
          'id', v_req.id,
          'status', v_req.status::text,
          'mechanic_id', v_req.mechanic_id,
          'unchanged', true
        );
      end if;
      raise exception 'Pesanan ini sudah diterima oleh mekanik lain atau statusnya tidak lagi menunggu.';
    end if;
  elsif v_target_status = 'DITOLAK'::request_status then
    if v_req.status = 'DITOLAK'::request_status then
      if v_is_admin then
        return jsonb_build_object(
          'id', v_req.id,
          'status', v_req.status::text,
          'mechanic_id', v_req.mechanic_id,
          'unchanged', true
        );
      end if;
      raise exception 'Akses ditolak: pesanan dengan status DITOLAK tidak dapat diakses.';
    end if;
    if v_req.status <> 'MENUNGGU'::request_status
       and not v_is_admin
       and (v_mech_id is null or v_req.mechanic_id is distinct from v_mech_id) then
      raise exception 'Akses ditolak: Anda bukan mekanik yang ditugaskan pada pesanan ini.';
    end if;
  end if;

  -- Tolak lebih awal jika mekanik sebelumnya sudah menolak order MENUNGGU ini
  if v_req.status = 'MENUNGGU'::request_status
     and not v_is_admin
     and v_mech_id is not null
     and v_mech_id = any(coalesce(v_req.rejected_mechanic_ids, '{}'::uuid[])) then
    if v_target_status = 'DITOLAK'::request_status then
      return jsonb_build_object(
        'id', p_id,
        'status', 'MENUNGGU',
        'rejected_by', v_mech_id,
        'already_rejected', true,
        'unchanged', true
      );
    end if;
    raise exception 'Anda telah menolak pesanan ini sebelumnya.';
  end if;

  -- Kedaluwarsa atomik TANPA RAISE EXCEPTION agar status, log, dan notifikasi TERSIMPAN (commit)
  if v_req.status = 'MENUNGGU'::request_status
     and (
       (v_req.expires_at is not null and v_req.expires_at < now())
       or (v_req.expires_at is null and v_req.requested_at < now() - interval '15 minutes')
     ) then
    update public.assistance_requests
    set status = 'KEDALUWARSA'::request_status,
        updated_at = now()
    where id = p_id
      and status = 'MENUNGGU'::request_status;

    insert into public.assistance_status_logs (
      request_id, actor_user_id, actor_role, from_status, to_status, note
    ) values (
      p_id, null, 'system', 'MENUNGGU', 'KEDALUWARSA',
      'Permintaan melewati batas waktu tunggu dan otomatis ditandai kedaluwarsa.'
    );

    insert into public.notifications (user_id, request_id, title, message, notification_type)
    values (
      v_req.user_id,
      p_id,
      'Permintaan Bantuan Kedaluwarsa',
      'Permintaan ' || v_req.issue_category || ' melewati batas waktu tunggu tanpa mekanik yang menerima.',
      'REQUEST_STATUS'
    );

    return jsonb_build_object(
      'id', p_id,
      'status', 'KEDALUWARSA',
      'mechanic_id', null,
      'expired', true,
      'message', 'Permintaan bantuan sudah melewati batas waktu tunggu.'
    );
  end if;

  -- A. MEKANIK MENERIMA PESANAN (ATOMIC LOCKING)
  if v_target_status = 'DITERIMA'::request_status then
    if v_req.status <> 'MENUNGGU'::request_status or v_req.mechanic_id is not null then
      raise exception 'Pesanan ini sudah diterima oleh mekanik lain atau statusnya tidak lagi menunggu.';
    end if;

    if v_mech_id is null or not coalesce(v_has_mech_role, false) then
      raise exception 'Hanya akun mekanik yang dapat menerima pesanan ini.';
    end if;

    if not coalesce(v_mech_available, false) then
      raise exception 'Aktifkan status Siaga Mekanik terlebih dahulu sebelum menerima pesanan.';
    end if;

    -- Pemeriksaan pesanan aktif dilakukan SETELAH `mechanics FOR UPDATE` terkunci
    -- dan konsisten dengan `idx_one_active_request_per_mechanic` (`is_simulation = false`).
    if exists (
      select 1 from public.assistance_requests ar
      where ar.mechanic_id = v_mech_id
        and ar.id <> p_id
        and coalesce(ar.is_simulation, false) = false
        and ar.status in (
          'DITERIMA'::request_status,
          'DALAM_PERJALANAN'::request_status,
          'TIBA'::request_status,
          'SEDANG_DITANGANI'::request_status
        )
    ) then
      raise exception 'Selesaikan tugas aktif Anda terlebih dahulu sebelum menerima pesanan baru.';
    end if;

    update public.assistance_requests
    set status = 'DITERIMA'::request_status,
        mechanic_id = v_mech_id,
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
      'Pesanan diterima oleh mekanik ' || coalesce(v_mech_name, 'Mekanik Mitra')
    );

    insert into public.notifications (user_id, request_id, title, message, notification_type)
    values (
      v_req.user_id,
      p_id,
      'Mekanik Ditemukan: ' || coalesce(v_mech_name, 'Mekanik Mitra'),
      'Mekanik ' || coalesce(v_mech_name, 'Mitra MotoCare') || ' telah menerima permintaan Anda dan bersiap menuju lokasi.',
      'REQUEST_STATUS'
    );

    return jsonb_build_object(
      'id', p_id,
      'status', 'DITERIMA',
      'mechanic_id', v_mech_id,
      'mechanic_name', v_mech_name
    );
  end if;

  -- B. MEKANIK MENOLAK PESANAN (DISTRIBUSI PER-MEKANIK TANPA DUPLIKASI LOG)
  if v_target_status = 'DITOLAK'::request_status then
    if v_req.status = 'MENUNGGU'::request_status then
      if (v_mech_id is null or not coalesce(v_has_mech_role, false)) and v_is_admin then
        update public.assistance_requests
        set status = 'DITOLAK'::request_status,
            rejection_reason = coalesce(nullif(trim(p_rejection_reason), ''), 'Ditolak oleh admin'),
            updated_at = now()
        where id = p_id;

        insert into public.assistance_status_logs (
          request_id, actor_user_id, actor_role, from_status, to_status, note
        ) values (
          p_id, auth.uid(), 'admin', v_req.status::text, 'DITOLAK',
          coalesce(nullif(trim(p_rejection_reason), ''), 'Ditolak oleh admin')
        );

        return jsonb_build_object('id', p_id, 'status', 'DITOLAK');
      end if;

      if v_mech_id is null then
        raise exception 'Hanya akun mekanik yang dapat menolak pesanan ini.';
      end if;

      -- Hanya tambahkan & catat log jika v_mech_id belum ada pada array
      if v_mech_id = any(coalesce(v_req.rejected_mechanic_ids, '{}'::uuid[])) then
        return jsonb_build_object(
          'id', p_id,
          'status', 'MENUNGGU',
          'rejected_by', v_mech_id,
          'already_rejected', true,
          'unchanged', true
        );
      end if;

      v_new_rejected := array_append(coalesce(v_req.rejected_mechanic_ids, '{}'::uuid[]), v_mech_id);

      update public.assistance_requests
      set rejected_mechanic_ids = v_new_rejected,
          updated_at = now()
      where id = p_id;

      insert into public.assistance_status_logs (
        request_id, actor_user_id, actor_role, from_status, to_status, note
      ) values (
        p_id, auth.uid(), 'mechanic', v_req.status::text, 'MENUNGGU',
        'Ditolak oleh mekanik ' || coalesce(v_mech_name, 'Mekanik Mitra') ||
          coalesce(': ' || nullif(trim(p_rejection_reason), ''), '') ||
          ' (tetap tersedia untuk mekanik lain)'
      );

      return jsonb_build_object(
        'id', p_id,
        'status', 'MENUNGGU',
        'rejected_by', v_mech_id
      );
    elsif v_mech_id is not null
      and v_req.mechanic_id = v_mech_id
      and v_req.status in ('DITERIMA'::request_status, 'DALAM_PERJALANAN'::request_status) then
      v_new_rejected := case
        when v_mech_id = any(coalesce(v_req.rejected_mechanic_ids, '{}'::uuid[]))
          then coalesce(v_req.rejected_mechanic_ids, '{}'::uuid[])
        else array_append(coalesce(v_req.rejected_mechanic_ids, '{}'::uuid[]), v_mech_id)
      end;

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
        'Mekanik ' || coalesce(v_mech_name, 'Mekanik Mitra') || ' membatalkan pengantaran; dikembalikan ke pencarian mekanik.'
      );

      insert into public.notifications (user_id, request_id, title, message, notification_type)
      values (
        v_req.user_id,
        p_id,
        'Mencari Mekanik Pengganti',
        'Mekanik sebelumnya berhalangan. Sistem sedang mencarikan mekanik lain untuk Anda.',
        'REQUEST_STATUS'
      );

      return jsonb_build_object('id', p_id, 'status', 'MENUNGGU', 'released_by', v_mech_id);
    else
      raise exception 'Pesanan dengan status % tidak dapat ditolak oleh Anda.', v_req.status;
    end if;
  end if;

  -- C. VALIDASI HAK AKSES & URUTAN STATUS TAHAPAN PENGERJAAN
  if (v_mech_id is null or v_req.mechanic_id is distinct from v_mech_id) and not v_is_admin then
    raise exception 'Akses ditolak: Anda bukan mekanik yang ditugaskan pada pesanan ini.';
  end if;

  if v_target_status = 'DALAM_PERJALANAN'::request_status and v_req.status <> 'DITERIMA'::request_status then
    raise exception 'Status tidak valid: hanya pesanan DITERIMA yang bisa berubah ke DALAM_PERJALANAN.';
  elsif v_target_status = 'TIBA'::request_status and v_req.status not in ('DITERIMA'::request_status, 'DALAM_PERJALANAN'::request_status) then
    raise exception 'Status tidak valid untuk TIBA.';
  elsif v_target_status = 'SEDANG_DITANGANI'::request_status and v_req.status not in ('DITERIMA'::request_status, 'DALAM_PERJALANAN'::request_status, 'TIBA'::request_status) then
    raise exception 'Status tidak valid: pekerjaan hanya dapat dimulai setelah mekanik menerima/menuju lokasi.';
  elsif v_target_status = 'SELESAI'::request_status and v_req.status <> 'SEDANG_DITANGANI'::request_status then
    raise exception 'Status tidak valid: pekerjaan harus berstatus SEDANG_DITANGANI terlebih dahulu sebelum diselesaikan.';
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

  if v_target_status = 'SELESAI'::request_status and v_req.vehicle_id is not null then
    if v_req.mechanic_id is not null then
      select m.full_name into v_assigned_mech_name
      from public.mechanics m
      where m.id = v_req.mechanic_id;
    end if;

    insert into public.service_histories (
      vehicle_id, custom_workshop_name, service_date, km_at_service,
      service_type, work_description, labor_cost, parts_cost, is_simulation
    )
    select
      v.id,
      coalesce(v_assigned_mech_name, v_mech_name, 'Mekanik Darurat MotoCare'),
      current_date,
      v.current_km,
      'Darurat: ' || v_req.issue_category,
      v_req.issue_description,
      coalesce(p_estimated_cost, v_req.final_cost, v_req.estimated_cost, 0),
      0,
      coalesce(v_req.is_simulation, false)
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

-- 4g. expire_stale_requests(): KHUSUS BACKEND / SCHEDULER (service_role / postgres)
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
  if auth.uid() is not null and not public.is_admin() then
    raise exception 'Akses ditolak: kedaluwarsa massal hanya dapat dijalankan oleh scheduler atau layanan backend.';
  end if;

  for v_row in
    select id, user_id, issue_category
    from public.assistance_requests
    where status = 'MENUNGGU'::request_status
      and coalesce(is_simulation, false) = false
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

-- 4h. expire_own_stale_requests(): hanya kedaluwarsakan pesanan milik pemanggil sendiri
create or replace function public.expire_own_stale_requests()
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
    raise exception 'Akses ditolak: sesi tidak valid.';
  end if;

  for v_row in
    select id, user_id, issue_category
    from public.assistance_requests
    where user_id = auth.uid()
      and status = 'MENUNGGU'::request_status
      and coalesce(is_simulation, false) = false
      and (
        (expires_at is not null and expires_at < now())
        or (expires_at is null and requested_at < now() - interval '15 minutes')
      )
    for update skip locked
  loop
    update public.assistance_requests
    set status = 'KEDALUWARSA'::request_status,
        updated_at = now()
    where id = v_row.id
      and user_id = auth.uid();

    insert into public.assistance_status_logs (
      request_id, actor_user_id, actor_role, from_status, to_status, note
    ) values (
      v_row.id, auth.uid(), 'owner', 'MENUNGGU', 'KEDALUWARSA',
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

-- 4i. get_pending_requests_for_mechanic(): daftar antrean MENUNGGU minim-data tanpa PII pelanggan
--     (mengaburkan alamat ke level kota/kabupaten & koordinat ke ~1.1 km sebelum pesanan diterima)
drop function if exists public.get_pending_requests_for_mechanic();
create or replace function public.get_pending_requests_for_mechanic()
returns table (
  id uuid,
  issue_category text,
  issue_description text,
  motorcycle_name text,
  city_regency text,
  manual_address text,
  latitude double precision,
  longitude double precision,
  estimated_cost numeric,
  status text,
  requested_at timestamptz,
  expires_at timestamptz
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_mech_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Akses ditolak: sesi tidak valid.';
  end if;

  select m.id
  into v_mech_id
  from public.mechanics m
  join public.profiles p on p.id = m.user_id
  where m.user_id = auth.uid()
    and p.role = 'mechanic'::user_role
    and coalesce(m.is_simulation, false) = false
    and m.is_verified = true
    and m.is_available = true;

  if v_mech_id is null then
    return;
  end if;

  -- Mekanik dengan tugas aktif tidak perlu melihat antrean panggilan baru
  if exists (
    select 1
    from public.assistance_requests active_ar
    where active_ar.mechanic_id = v_mech_id
      and coalesce(active_ar.is_simulation, false) = false
      and active_ar.status in (
        'DITERIMA'::request_status,
        'DALAM_PERJALANAN'::request_status,
        'TIBA'::request_status,
        'SEDANG_DITANGANI'::request_status
      )
  ) then
    return;
  end if;

  return query
  select
    ar.id,
    ar.issue_category,
    (
      'Keluhan ' || coalesce(nullif(btrim(ar.issue_category), ''), 'Servis Darurat') ||
      case
        when nullif(btrim(ar.motorcycle_name), '') is not null
          then ' • Unit: ' || btrim(ar.motorcycle_name)
        else ''
      end ||
      ' • Area: ' || coalesce(nullif(btrim(ar.city_regency), ''), 'Wilayah Layanan MotoCare') ||
      ' (deskripsi lengkap terbuka setelah panggilan diterima)'
    )::text as issue_description,
    ar.motorcycle_name,
    ar.city_regency,
    ('Area ' || coalesce(nullif(trim(ar.city_regency), ''), 'Layanan MotoCare'))::text as manual_address,
    case
      when ar.latitude is not null then round(ar.latitude::numeric, 2)::double precision
      else null
    end as latitude,
    case
      when ar.longitude is not null then round(ar.longitude::numeric, 2)::double precision
      else null
    end as longitude,
    ar.estimated_cost,
    ar.status::text,
    ar.requested_at,
    ar.expires_at
  from public.assistance_requests ar
  where ar.status = 'MENUNGGU'::request_status
    and coalesce(ar.is_simulation, false) = false
    and (
      (ar.expires_at is not null and ar.expires_at > now())
      or (ar.expires_at is null and ar.requested_at >= now() - interval '15 minutes')
    )
    and not (v_mech_id = any(coalesce(ar.rejected_mechanic_ids, '{}'::uuid[])))
  order by ar.requested_at desc
  limit 20;
end;
$$;

-- 4j. get_mechanic_completed_history(): riwayat pekerjaan SELESAI mekanik TANPA PII pelanggan
--     (mengecualikan user_id, contact_phone, manual_address lengkap, lat/lng, vehicle_id, dan akun simulasi)
drop function if exists public.get_mechanic_completed_history(integer);
create or replace function public.get_mechanic_completed_history(p_limit integer default 20)
returns table (
  id uuid,
  mechanic_id uuid,
  issue_category text,
  motorcycle_name text,
  city_regency text,
  manual_address text,
  estimated_cost numeric,
  final_cost numeric,
  status text,
  requested_at timestamptz,
  completed_at timestamptz
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_mech_id uuid;
  v_safe_limit integer;
begin
  if auth.uid() is null then
    raise exception 'Akses ditolak: sesi tidak valid.';
  end if;

  select m.id
  into v_mech_id
  from public.mechanics m
  join public.profiles p on p.id = m.user_id
  where m.user_id = auth.uid()
    and p.role = 'mechanic'::user_role
    and coalesce(m.is_simulation, false) = false;

  if v_mech_id is null then
    return;
  end if;

  v_safe_limit := least(greatest(coalesce(p_limit, 20), 1), 50);

  return query
  select
    ar.id,
    ar.mechanic_id,
    ar.issue_category,
    ar.motorcycle_name,
    ar.city_regency,
    ('Wilayah ' || coalesce(nullif(trim(ar.city_regency), ''), 'Layanan MotoCare'))::text as manual_address,
    ar.estimated_cost,
    ar.final_cost,
    ar.status::text,
    ar.requested_at,
    ar.completed_at
  from public.assistance_requests ar
  where ar.mechanic_id = v_mech_id
    and ar.status = 'SELESAI'::request_status
    and coalesce(ar.is_simulation, false) = false
  order by ar.completed_at desc nulls last, ar.requested_at desc
  limit v_safe_limit;
end;
$$;

-- 4k. admin_moderate_review(): persetujuan moderasi komentar ulasan publik khusus Admin
create or replace function public.admin_moderate_review(p_review_id uuid, p_approved boolean)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Akses ditolak: hanya administrator yang berhak memoderasi ulasan publik.';
  end if;

  if p_review_id is null or p_approved is null then
    raise exception 'Parameter id ulasan dan status persetujuan wajib diisi.';
  end if;

  update public.reviews
  set is_public_approved = p_approved,
      moderated_at = case when p_approved then now() else null end
  where id = p_review_id;

  if not found then
    raise exception 'Ulasan tidak ditemukan.';
  end if;
end;
$$;

-- ============================================================================
-- 5. PENGETATAN HAK EXECUTE & SAPUAN KATALOG pg_proc (SECURITY DEFINER & TRIGGER)
-- ============================================================================
do $$
declare
  fn_sig text;
  v_oid oid;
  v_allowed_auth_oids oid[] := array[]::oid[];
  v_allowed_service_oids oid[] := array[]::oid[];
  rec record;
  v_internal_only text[] := array[
    'public.handle_new_user()',
    'public.set_updated_at()',
    'public.before_insert_vehicle()',
    'public.before_update_vehicle()',
    'public.after_delete_vehicle()',
    'public.before_insert_assistance_request()',
    'public.after_insert_assistance_request()',
    'public.after_insert_review_update_rating()',
    'public.protect_profile_sensitive_columns()',
    'public.protect_mechanic_sensitive_columns()',
    'public.protect_vehicle_sensitive_columns()',
    'public.protect_review_sensitive_columns()',
    'public.get_my_profile_role()',
    'public.get_mechanic_verified_flag(uuid)'
  ];
  v_service_only text[] := array[
    'public.expire_stale_requests()'
  ];
  v_authenticated_only text[] := array[
    'public.is_admin()',
    'public.is_own_vehicle(uuid)',
    'public.is_assigned_mechanic_for_vehicle(uuid)',
    'public.is_assigned_active_mechanic(uuid)',
    'public.is_bound_mechanic(uuid)',
    'public.can_view_request_logs(uuid)',
    'public.cancel_request(uuid, text)',
    'public.advance_request(uuid, text, numeric, text)',
    'public.expire_own_stale_requests()',
    'public.get_pending_requests_for_mechanic()',
    'public.get_mechanic_completed_history(integer)',
    'public.update_mechanic_location(double precision, double precision)',
    'public.update_mechanic_availability(boolean)',
    'public.admin_set_mechanic_verified(uuid, boolean)',
    'public.admin_moderate_review(uuid, boolean)',
    'public.set_active_vehicle(uuid)'
  ];
begin
  foreach fn_sig in array v_internal_only loop
    v_oid := to_regprocedure(fn_sig)::oid;
    if v_oid is not null then
      execute format('revoke all on function %s from public, anon, authenticated;', fn_sig);
    end if;
  end loop;

  foreach fn_sig in array v_service_only loop
    v_oid := to_regprocedure(fn_sig)::oid;
    if v_oid is not null then
      v_allowed_service_oids := array_append(v_allowed_service_oids, v_oid);
      execute format('revoke all on function %s from public, anon, authenticated;', fn_sig);
      execute format('grant execute on function %s to service_role;', fn_sig);
    end if;
  end loop;

  foreach fn_sig in array v_authenticated_only loop
    v_oid := to_regprocedure(fn_sig)::oid;
    if v_oid is not null then
      v_allowed_auth_oids := array_append(v_allowed_auth_oids, v_oid);
      execute format('revoke all on function %s from public, anon;', fn_sig);
      execute format('grant execute on function %s to authenticated;', fn_sig);
    end if;
  end loop;

  -- Sapuan defensif atas seluruh fungsi `SECURITY DEFINER` & trigger di schema `public`
  -- menggunakan OID (`to_regprocedure`) agar kebal terhadap `search_path` dan overload lama.
  for rec in
    select
      p.oid,
      format(
        '%I.%I(%s)',
        n.nspname,
        p.proname,
        pg_get_function_identity_arguments(p.oid)
      ) as fq_sig,
      p.prorettype = 'trigger'::regtype as is_trigger
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and (p.prosecdef = true or p.prorettype = 'trigger'::regtype)
  loop
    if rec.is_trigger or not (
      rec.oid = any(v_allowed_auth_oids)
      or rec.oid = any(v_allowed_service_oids)
    ) then
      execute format('revoke all on function %s from public, anon, authenticated;', rec.fq_sig);
    else
      execute format('revoke all on function %s from public, anon;', rec.fq_sig);
    end if;
  end loop;
end $$;

notify pgrst, 'reload schema';
