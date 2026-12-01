-- =============================================================================
-- Migration 0010: Align idx_one_active_request_per_user with simulation isolation
--
-- Alasan migrasi:
-- Pada 0007_full_audit_integration_fix.sql, indeks unik parsial
-- idx_one_active_request_per_user belum mengecualikan baris is_simulation = true
-- sebagaimana telah diterapkan pada idx_one_active_request_per_mechanic di 0009.
-- Akibatnya, pesanan simulasi yang masih berstatus aktif dapat menghalangi
-- pembuatan pesanan bantuan nyata milik pengguna (error 23505).
-- Migrasi ini non-destruktif (memeriksa duplikasi aktif non-simulasi terlebih
-- dahulu sebelum mengganti indeks).
-- =============================================================================

do $$
declare
  v_dup_count integer;
begin
  select count(*) into v_dup_count
  from (
    select user_id
    from public.assistance_requests
    where coalesce(is_simulation, false) = false
      and status in (
        'MENUNGGU'::public.request_status,
        'DITERIMA'::public.request_status,
        'DALAM_PERJALANAN'::public.request_status,
        'TIBA'::public.request_status,
        'SEDANG_DITANGANI'::public.request_status
      )
    group by user_id
    having count(*) > 1
  ) dup;

  if v_dup_count > 0 then
    raise exception 'MIGRATION_BLOCKED: Terdapat % user dengan lebih dari 1 pesanan aktif non-simulasi.', v_dup_count;
  end if;
end $$;

drop index if exists public.idx_one_active_request_per_user;

create unique index idx_one_active_request_per_user
on public.assistance_requests (user_id)
where coalesce(is_simulation, false) = false
  and status in (
    'MENUNGGU'::public.request_status,
    'DITERIMA'::public.request_status,
    'DALAM_PERJALANAN'::public.request_status,
    'TIBA'::public.request_status,
    'SEDANG_DITANGANI'::public.request_status
  );

notify pgrst, 'reload schema';

