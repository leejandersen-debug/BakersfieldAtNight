-- Up Migration
-- The private status page's access: it can read the newest log lines and nothing else.
-- status_login is the page's own database login. Like door_login, it holds no access itself and
-- has to "set local role status_reader" first. It starts with no login or password. Those are set
-- separately on each Neon branch, so no password is ever in a migration.

create role status_reader nologin noinherit;
create role status_login nologin noinherit;
grant status_reader to status_login with inherit false, set true;

-- The 50 newest log lines, newest first. It takes no inputs and changes nothing.
create function read_activity_log() returns json language sql stable security definer
  set search_path = pg_catalog, public, pg_temp as $$
  select coalesce(json_agg(json_build_object(
      'id', l.id,
      'at', l.at,
      'actor', l.actor,
      'action', l.action,
      'target', l.target,
      'row_count', l.row_count,
      'event_id', l.event_id,
      'placement', l.placement
    ) order by l.id desc), '[]'::json)
  from (select * from public.activity_log order by id desc limit 50) l;
$$;

-- Functions start out executable by everyone.
revoke all on function read_activity_log() from public, app_rw;
grant usage on schema public to status_reader;
grant execute on function read_activity_log() to status_reader;

-- Down Migration

-- The status page can't show the log anywhere it uses this login. Log lines are kept.
drop function if exists read_activity_log();
revoke usage on schema public from status_reader;
drop role if exists status_login;
drop role if exists status_reader;
