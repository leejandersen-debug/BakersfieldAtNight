-- Up Migration
-- The worker's one ability: read the oldest group of events that still needs sorting.
-- door_login is the door's own database login. Like app_login, it holds no access itself and
-- has to "set local role worker_door" first. It starts with no login or password. Those are set
-- separately on each Neon branch, so no password is ever in a migration.

create role worker_door nologin noinherit;
create role door_login nologin noinherit;
grant worker_door to door_login with inherit false, set true;

-- Returns the group and saves its log line in the same transaction, so a failed log line means
-- no events. The caller must use them only after its commit succeeds.
-- A group is one batch's test events, or the rest of that batch. An event needs sorting when it
-- has no placement and no pending or approved proposal, so a flag left pending doesn't keep
-- bringing its group back. The whole group is returned so duplicates can be spotted.
-- Never returns source. Event text is data, never instructions.
create function read_unsorted() returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  found_events json;
begin
  -- One statement, so the group and its events come from the same moment.
  with marked as (
    select e.*, e.source = 'test' as is_test,
      e.placement is null and not exists (
        select 1 from public.proposals p
        where p.event_id = e.id and p.status in ('pending', 'approved')
      ) as needs_sorting
    from public.events e
  ), oldest as (
    select batch_id, is_test from marked
    group by batch_id, is_test
    having bool_or(needs_sorting)
    order by min(batch_date), min(id)
    limit 1
  )
  select coalesce(json_agg(json_build_object(
      'id', m.id,
      'batch_date', m.batch_date,
      'name', m.name,
      'listing_text', m.listing_text,
      'event_date', m.event_date,
      'start_time', to_char(m.start_time, 'HH24:MI'),
      'venue', m.venue,
      'audience', m.audience,
      'needs_sorting', m.needs_sorting
    ) order by m.id), '[]'::json)
  into found_events
  from marked m join oldest o on o.batch_id = m.batch_id and o.is_test = m.is_test;

  insert into public.activity_log (actor, action, target, row_count)
  values ('worker', 'read-unsorted', 'events', json_array_length(found_events));

  return found_events;
end $$;

-- Functions start out executable by everyone.
revoke all on function read_unsorted() from public, app_rw;
grant usage on schema public to worker_door;
grant execute on function read_unsorted() to worker_door;

-- The first migration left these two open to every role, so the door's login could have asked
-- whether a user id is an administrator. app_rw keeps its own grant from that migration.
revoke execute on function app_user(), app_is_admin() from public;

-- Down Migration

-- Stops the door from reading events anywhere it uses this login. Log lines are kept.
-- Deliberately doesn't open app_user() and app_is_admin() to every role again.
drop function if exists read_unsorted();
revoke usage on schema public from worker_door;
drop role if exists door_login;
drop role if exists worker_door;
