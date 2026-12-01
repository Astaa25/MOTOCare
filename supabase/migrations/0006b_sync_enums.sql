-- Migrasi 0006b_sync_enums.sql
-- Menyinkronkan seluruh nilai enum (request_status & user_role) sebelum 0007_full_audit_integration_fix.sql.
-- PENTING PostgreSQL: penambahan nilai enum (ALTER TYPE ... ADD VALUE) harus di-commit terpisah
-- sebelum nilai enum baru tersebut dipakai pada query UPDATE/INDEX di skrip 0007.
-- Jalankan skrip ini PERTAMA di SQL Editor, baru lanjutkan ke 0007, lalu 0008.

alter type public.request_status add value if not exists 'MENUNGGU';
alter type public.request_status add value if not exists 'DITERIMA';
alter type public.request_status add value if not exists 'DALAM_PERJALANAN';
alter type public.request_status add value if not exists 'TIBA';
alter type public.request_status add value if not exists 'SEDANG_DITANGANI';
alter type public.request_status add value if not exists 'SELESAI';
alter type public.request_status add value if not exists 'DITOLAK';
alter type public.request_status add value if not exists 'DIBATALKAN';
alter type public.request_status add value if not exists 'KEDALUWARSA';

alter type public.user_role add value if not exists 'owner';
alter type public.user_role add value if not exists 'mechanic';
alter type public.user_role add value if not exists 'admin';

