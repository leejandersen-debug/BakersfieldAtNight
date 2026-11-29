-- Up Migration
-- Initial schema: the app role, user profiles, row-level security and grants.

create extension if not exists pgcrypto;  -- gen_random_uuid()

-- ─────────────────────────────────────────────────────────────
-- APP ROLE
-- The app connects as the table owner, and owners bypass RLS. Each request runs
-- "set local role app_rw" so policies apply. security definer functions run as the owner.
-- ─────────────────────────────────────────────────────────────

do $$
begin
  if not exists (select from pg_roles where rolname = 'app_rw') then
    create role app_rw nologin;
  end if;
end $$;
grant app_rw to current_user;

-- ─────────────────────────────────────────────────────────────
-- USERS
-- ─────────────────────────────────────────────────────────────

create table profiles (
  id            text primary key,
  username      text not null unique,
  display_name  text,
  email         text not null,
  is_admin      boolean not null default false,
  created_at    timestamptz not null default now()
);

-- nullif, because after a transaction-local set_config on a pooled connection
-- the setting reads as '' rather than null.
create function app_user() returns text language sql stable as
  $$ select nullif(current_setting('app.user_id', true), '') $$;

create function app_is_admin() returns boolean language sql stable security definer
  set search_path = public as
  $$ select coalesce((select is_admin from profiles where id = app_user()), false) $$;

-- ─────────────────────────────────────────────────────────────
-- ROW-LEVEL SECURITY
-- ─────────────────────────────────────────────────────────────

-- profiles: everyone can see who exists. Email is hidden from the app role
-- (column grants below); only security definer functions, running as the owner, read it.
alter table profiles enable row level security;
create policy profiles_read  on profiles for select using (true);
create policy profiles_admin on profiles using (app_is_admin());

-- ─────────────────────────────────────────────────────────────
-- GRANTS for app_rw (RLS then narrows the rows)
-- ─────────────────────────────────────────────────────────────

grant usage on schema public to app_rw;
grant select, insert, update, delete on all tables in schema public to app_rw;
grant usage, select on all sequences in schema public to app_rw;
grant execute on all functions in schema public to app_rw;

revoke all on profiles from app_rw;
grant select (id, username, display_name, is_admin, created_at) on profiles to app_rw;
grant update (display_name) on profiles to app_rw;

-- Down Migration

drop table if exists profiles cascade;
drop function if exists app_is_admin(), app_user();
drop owned by app_rw;  -- revokes its remaining privileges (schema, functions, defaults)
drop role if exists app_rw;
