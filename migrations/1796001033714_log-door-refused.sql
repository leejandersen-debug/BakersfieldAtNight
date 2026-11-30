-- Up Migration
-- One log line for each visit the door refuses. It takes no inputs, so nothing about the visitor
-- or what they tried can be saved. Only the owner and worker_door can run it.

create function log_door_refused() returns void language sql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
  insert into public.activity_log (actor, action, target) values ('stranger', 'door-refused', 'door');
$$;

-- Functions start out executable by everyone.
revoke all on function log_door_refused() from public, app_rw;
grant execute on function log_door_refused() to worker_door;

-- Down Migration

-- The door still refuses strangers, but those visits are no longer logged. Log lines are kept.
drop function if exists log_door_refused();
