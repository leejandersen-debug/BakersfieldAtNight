-- Up Migration
-- A flyer read's log line also names the file type (lesson: "logs which record and the file type,
-- never the contents"). One new column, activity_log.file_type: png, jpeg, gif or webp, only on a
-- read-flyer line that handed over a picture (row_count 1). A line for an event with no flyer
-- (row_count 0) has none. Lines from before this migration (main #268-#272, dev #428-#432) have none
-- either: log lines are never changed. Nothing else about read_flyer changes.

alter table activity_log add column file_type text check (file_type in ('png', 'jpeg', 'gif', 'webp'));
alter table activity_log add constraint activity_log_file_type
  check (file_type is null or (action = 'read-flyer' and row_count = 1));

create or replace function read_flyer_unchecked(p_event_id bigint) returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  ev public.events;
  fl public.flyers;
begin
  select * into ev from public.events e where e.id = p_event_id;
  if not found then
    return json_build_object('result', 'refused', 'why', 'no-such-event');
  end if;
  if ev.placement is not null or exists (select 1 from public.proposals p where p.event_id = ev.id) then
    return json_build_object('result', 'refused', 'why', 'not-open');
  end if;
  select * into fl from public.flyers f where f.event_id = ev.id;
  insert into public.activity_log (actor, action, target, event_id, row_count, file_type)
  values ('worker', 'read-flyer', 'events', ev.id, case when fl.event_id is null then 0 else 1 end, fl.file_type);
  if fl.event_id is null then
    return json_build_object('result', 'none', 'event_id', ev.id);
  end if;
  return json_build_object('result', 'found', 'event_id', ev.id, 'file_type', fl.file_type,
    'data', translate(encode(fl.picture, 'base64'), E'\n', ''));
end $$;

create or replace function read_activity_log() returns json language sql stable security definer
  set search_path = pg_catalog, public, pg_temp as $$
  select coalesce(json_agg(json_build_object(
      'id', l.id,
      'at', l.at,
      'actor', l.actor,
      'action', l.action,
      'target', l.target,
      'row_count', l.row_count,
      'event_id', l.event_id,
      'placement', l.placement,
      'flag', l.flag,
      'proposal_id', l.proposal_id,
      'before_value', l.before_value,
      'after_value', l.after_value,
      'status_code', l.status_code,
      'refused_why', l.refused_why,
      'page_kind', l.page_kind,
      'delivery_id', l.delivery_id,
      'sent_to', l.sent_to,
      'dry_run', l.dry_run,
      'answer', l.answer,
      'test', l.test,
      'file_type', l.file_type
    ) order by l.id desc), '[]'::json)
  from (select * from public.activity_log order by id desc limit 50) l;
$$;

-- Down Migration

-- Fails on purpose once a line carries a file type (log lines can't lose what they say).
do $$ begin
  if exists (select 1 from public.activity_log where file_type is not null) then
    raise exception 'log lines carry a file type: this migration can''t be undone';
  end if;
end $$;

create or replace function read_flyer_unchecked(p_event_id bigint) returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  ev public.events;
  fl public.flyers;
begin
  select * into ev from public.events e where e.id = p_event_id;
  if not found then
    return json_build_object('result', 'refused', 'why', 'no-such-event');
  end if;
  if ev.placement is not null or exists (select 1 from public.proposals p where p.event_id = ev.id) then
    return json_build_object('result', 'refused', 'why', 'not-open');
  end if;
  select * into fl from public.flyers f where f.event_id = ev.id;
  insert into public.activity_log (actor, action, target, event_id, row_count)
  values ('worker', 'read-flyer', 'events', ev.id, case when fl.event_id is null then 0 else 1 end);
  if fl.event_id is null then
    return json_build_object('result', 'none', 'event_id', ev.id);
  end if;
  return json_build_object('result', 'found', 'event_id', ev.id, 'file_type', fl.file_type,
    'data', translate(encode(fl.picture, 'base64'), E'\n', ''));
end $$;

create or replace function read_activity_log() returns json language sql stable security definer
  set search_path = pg_catalog, public, pg_temp as $$
  select coalesce(json_agg(json_build_object(
      'id', l.id,
      'at', l.at,
      'actor', l.actor,
      'action', l.action,
      'target', l.target,
      'row_count', l.row_count,
      'event_id', l.event_id,
      'placement', l.placement,
      'flag', l.flag,
      'proposal_id', l.proposal_id,
      'before_value', l.before_value,
      'after_value', l.after_value,
      'status_code', l.status_code,
      'refused_why', l.refused_why,
      'page_kind', l.page_kind,
      'delivery_id', l.delivery_id,
      'sent_to', l.sent_to,
      'dry_run', l.dry_run,
      'answer', l.answer,
      'test', l.test
    ) order by l.id desc), '[]'::json)
  from (select * from public.activity_log order by id desc limit 50) l;
$$;

alter table activity_log drop constraint activity_log_file_type;
alter table activity_log drop column file_type;
