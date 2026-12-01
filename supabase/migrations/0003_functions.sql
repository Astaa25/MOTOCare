-- Migrasi 0003_functions.sql
-- Fungsi RPC Terotentikasi MotoCare untuk Skema Produksi assistance_requests & mechanics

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
begin
  if auth.uid() is null then
    raise exception 'Akses ditolak: sesi tidak valid.';
  end if;

  select * into v_req
  from public.assistance_requests
  where id = p_id;

  if not found then
    raise exception 'Permintaan bantuan tidak ditemukan.';
  end if;

  if v_req.user_id != auth.uid() then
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
  v_mechanic_id uuid;
  v_target_status request_status;
begin
  if auth.uid() is null then
    raise exception 'Akses ditolak: sesi tidak valid.';
  end if;

  select id into v_mechanic_id
  from public.mechanics
  where user_id = auth.uid() and is_verified = true;

  if v_mechanic_id is null and not public.is_admin() then
    raise exception 'Akses ditolak: Anda bukan mekanik terverifikasi.';
  end if;

  v_target_status := (
    case upper(trim(p_new))
      when 'ACCEPTED' then 'DITERIMA'
      when 'DITERIMA' then 'DITERIMA'
      when 'REJECTED' then 'DITOLAK'
      when 'DITOLAK' then 'DITOLAK'
      when 'ON_THE_WAY' then 'DALAM_PERJALANAN'
      when 'DALAM_PERJALANAN' then 'DALAM_PERJALANAN'
      when 'IN_PROGRESS' then 'SEDANG_DITANGANI'
      when 'SEDANG_DITANGANI' then 'SEDANG_DITANGANI'
      when 'COMPLETED' then 'SELESAI'
      when 'SELESAI' then 'SELESAI'
      else upper(trim(p_new))
    end
  )::request_status;

  select * into v_req
  from public.assistance_requests
  where id = p_id
  for update;

  if not found then
    raise exception 'Permintaan bantuan tidak ditemukan.';
  end if;

  if v_req.status::text = 'MENUNGGU' and v_target_status::text = 'DITERIMA' then
    update public.assistance_requests
    set status = v_target_status,
        mechanic_id = v_mechanic_id,
        accepted_at = now(),
        estimated_cost = coalesce(p_estimated_cost, estimated_cost),
        updated_at = now()
    where id = p_id and status = 'MENUNGGU'::request_status and mechanic_id is null;
    return jsonb_build_object('id', p_id, 'status', v_target_status::text);
  end if;

  if v_req.mechanic_id != v_mechanic_id and not public.is_admin() then
    raise exception 'Akses ditolak: Anda bukan mekanik yang ditugaskan.';
  end if;

  update public.assistance_requests
  set status = v_target_status,
      estimated_cost = coalesce(p_estimated_cost, estimated_cost),
      completed_at = case when v_target_status::text = 'SELESAI' then now() else completed_at end,
      updated_at = now()
  where id = p_id;

  return jsonb_build_object('id', p_id, 'status', v_target_status::text);
end;
$$;

-- Pembaruan koordinat GPS montir secara real-time saat sedang bertugas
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

-- Penetapan kendaraan aktif secara atomik per pengguna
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

  perform 1 from public.vehicles where owner_id = v_owner_id for update;

  update public.vehicles
  set is_active = false, updated_at = now()
  where owner_id = v_owner_id and is_active = true and id != p_vehicle_id;

  update public.vehicles
  set is_active = true, updated_at = now()
  where id = p_vehicle_id and owner_id = v_owner_id
  returning * into v_result;

  return to_jsonb(v_result);
end;
$$;
