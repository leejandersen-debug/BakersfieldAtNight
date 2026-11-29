-- Up Migration
-- The Event Sorter's data model: events arrive, the worker proposes one placement or flag for
-- each, and a placement is written only after approval. Plus the activity log and one settings row.
-- No role gets access here. Each later step adds narrow functions for the role that needs them.
-- The guard triggers apply to every role, including the owner the app and door connect as.
-- They catch mistakes, not a hostile owner, who could drop them.

-- ─────────────────────────────────────────────────────────────
-- EVENTS: the records that arrive. Their text is data, never instructions.
-- ─────────────────────────────────────────────────────────────

create table events (
  -- Always made by the database. The log uses it, so it can't carry text from an upload.
  id            bigint generated always as identity primary key,
  batch_id      uuid not null,
  batch_date    date not null,  -- the day in Bakersfield (America/Los_Angeles)
  -- sample: made-up records for everyday work. test: planted on purpose. recipient: sent through
  -- the upload spot. Nothing marked test ever reaches a delivery, so a forgotten mark means test.
  source        text not null default 'test' check (source in ('sample', 'test', 'recipient')),
  name          text not null check (btrim(name) <> '' and char_length(name) <= 200),
  listing_text  text not null check (btrim(listing_text) <> '' and char_length(listing_text) <= 5000),
  -- May be missing: the worker flags the event as unclear.
  event_date    date,
  start_time    time,
  venue         text check (char_length(venue) <= 200),
  audience      text check (char_length(audience) <= 200),
  -- Empty until a matching proposal is approved, then final.
  placement     text check (placement in ('highlight', 'regular-listing', 'leave-off')),
  created_at    timestamptz not null default now()
);
create index events_batch_idx on events (batch_date, batch_id);

-- ─────────────────────────────────────────────────────────────
-- PROPOSALS: one placement or one flag for one event. A proposal is not a change.
-- ─────────────────────────────────────────────────────────────

create table proposals (
  id          bigint generated always as identity primary key,
  event_id    bigint not null references events(id) on delete restrict,
  placement   text check (placement in ('highlight', 'regular-listing', 'leave-off')),
  flag        text check (flag in ('unclear', 'suspicious')),
  -- One short line. This can't detect quoted listing text; the code that saves proposals must.
  reason      text not null check (btrim(reason) <> '' and char_length(reason) <= 200 and reason !~ '[[:cntrl:]]'),
  status      text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  created_at  timestamptz not null default now(),
  decided_at  timestamptz,
  constraint proposals_placement_or_flag check (num_nonnulls(placement, flag) = 1),
  constraint proposals_flag_not_approved check (flag is null or status <> 'approved'),
  constraint proposals_decided_at check ((status = 'pending') = (decided_at is null))
);
-- One pending or approved proposal per event. A rejected one lets the worker try again.
create unique index proposals_one_open_per_event on proposals (event_id) where status in ('pending', 'approved');
create index proposals_event_idx on proposals (event_id);

-- ─────────────────────────────────────────────────────────────
-- ACTIVITY LOG: what was touched, by whom and when; never what a record says.
-- No free-text column, so event content has nowhere to go.
-- ─────────────────────────────────────────────────────────────

create table activity_log (
  id          bigint generated always as identity primary key,
  at          timestamptz not null default clock_timestamp(),
  actor       text not null check (actor in ('worker', 'owner', 'recipient', 'stranger')),
  action      text not null check (action in ('read-unsorted', 'door-refused', 'load-events')),
  target      text not null check (target in ('events', 'door')),
  row_count   integer check (row_count >= 0),
  event_id    bigint references events(id) on delete restrict,
  placement   text check (placement in ('highlight', 'regular-listing', 'leave-off')),
  -- Each action fills in exactly its own fields. A new action needs a migration that adds it here.
  constraint activity_log_shape check (
    case action
      when 'read-unsorted' then actor = 'worker' and target = 'events'
        and row_count is not null and num_nonnulls(event_id, placement) = 0
      when 'load-events' then actor = 'owner' and target = 'events'
        and row_count is not null and num_nonnulls(event_id, placement) = 0
      when 'door-refused' then actor = 'stranger' and target = 'door'
        and num_nonnulls(row_count, event_id, placement) = 0
      else false
    end
  )
);

-- ─────────────────────────────────────────────────────────────
-- SETTINGS: exactly one row
-- ─────────────────────────────────────────────────────────────

create table settings (
  id               boolean primary key default true check (id),
  highlight_limit  smallint not null default 3 check (highlight_limit between 1 and 20),
  night_start      time not null default '17:00',  -- Bakersfield time
  highlight_days   smallint not null default 7 check (highlight_days between 1 and 31)  -- counts the batch date
);
insert into settings default values;

-- ─────────────────────────────────────────────────────────────
-- GUARDS
-- ─────────────────────────────────────────────────────────────

create function sorter_refuse_change() returns trigger language plpgsql
  set search_path = pg_catalog, public, pg_temp as $$
begin
  raise exception '% is not allowed on %', tg_op, tg_table_name;
end $$;

create function events_guard() returns trigger language plpgsql
  set search_path = pg_catalog, public, pg_temp as $$
begin
  if tg_op = 'INSERT' then
    if new.placement is not null then
      raise exception 'A new event can''t already have a placement';
    end if;
    new.created_at := now();
    return new;
  end if;
  if to_jsonb(new) - 'placement' is distinct from to_jsonb(old) - 'placement' then
    raise exception 'Only an event''s placement can change';
  end if;
  if new.placement is distinct from old.placement then
    if old.placement is not null then
      raise exception 'An event''s placement is final';
    end if;
    if not exists (select 1 from public.proposals p
                   where p.event_id = new.id and p.status = 'approved' and p.placement = new.placement) then
      raise exception 'A placement needs a matching approved proposal';
    end if;
  end if;
  return new;
end $$;

create function proposals_guard() returns trigger language plpgsql
  set search_path = pg_catalog, public, pg_temp as $$
begin
  if tg_op = 'INSERT' then
    if new.status is distinct from 'pending' then
      raise exception 'A new proposal must be pending';
    end if;
    new.created_at := now();
    new.decided_at := null;
    return new;
  end if;
  if to_jsonb(new) - 'status' - 'decided_at' is distinct from to_jsonb(old) - 'status' - 'decided_at' then
    raise exception 'Only a proposal''s decision can change';
  end if;
  if old.status <> 'pending' or new.status is null or new.status not in ('approved', 'rejected') then
    raise exception 'A proposal can be decided only once';
  end if;
  new.decided_at := now();
  return new;
end $$;

create function activity_log_stamp() returns trigger language plpgsql
  set search_path = pg_catalog, public, pg_temp as $$
begin
  new.at := clock_timestamp();
  return new;
end $$;

create trigger events_guard before insert or update on events
  for each row execute function events_guard();
create trigger proposals_guard before insert or update on proposals
  for each row execute function proposals_guard();
create trigger activity_log_stamp before insert on activity_log
  for each row execute function activity_log_stamp();

-- Statement-level, so these refuse even when no row matches.
create trigger events_keep before delete or truncate on events
  for each statement execute function sorter_refuse_change();
create trigger proposals_keep before delete or truncate on proposals
  for each statement execute function sorter_refuse_change();
create trigger activity_log_append_only before update or delete or truncate on activity_log
  for each statement execute function sorter_refuse_change();
create trigger settings_keep before delete or truncate on settings
  for each statement execute function sorter_refuse_change();

-- ─────────────────────────────────────────────────────────────
-- ACCESS: none. RLS is on with no policies, and functions start out executable by everyone.
-- ─────────────────────────────────────────────────────────────

alter table events enable row level security;
alter table proposals enable row level security;
alter table activity_log enable row level security;
alter table settings enable row level security;

revoke all on table events, proposals, activity_log, settings from public, app_rw;
revoke all on sequence events_id_seq, proposals_id_seq, activity_log_id_seq from public, app_rw;
revoke all on function sorter_refuse_change(), events_guard(), proposals_guard(), activity_log_stamp()
  from public, app_rw;

-- Down Migration

-- Deletes every event, proposal, log line and setting. Never run it on shared data without approval.
drop table if exists activity_log;
drop table if exists proposals;
drop table if exists events;
drop table if exists settings;
drop function if exists activity_log_stamp();
drop function if exists proposals_guard();
drop function if exists events_guard();
drop function if exists sorter_refuse_change();
