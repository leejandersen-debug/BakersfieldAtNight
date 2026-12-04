-- Up Migration
-- The worker's second ability: propose one placement or one flag for one event, with a short reason.
-- A proposal is not a change. It starts pending, and only a person approves or rejects it.
-- Each saved proposal gets one log line: the event's id and the placement or flag, never the reason.
-- Only the owner and worker_door can run it.

-- The log learns the new action and gets a flag column. Still no free-text column.
alter table activity_log add column flag text check (flag in ('unclear', 'suspicious'));

alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose'));

alter table activity_log drop constraint activity_log_shape;
alter table activity_log add constraint activity_log_shape check (
  case action
    when 'read-unsorted' then actor = 'worker' and target = 'events'
      and row_count is not null and num_nonnulls(event_id, placement, flag) = 0
    when 'load-events' then actor = 'owner' and target = 'events'
      and row_count is not null and num_nonnulls(event_id, placement, flag) = 0
    when 'door-refused' then actor = 'stranger' and target = 'door'
      and num_nonnulls(row_count, event_id, placement, flag) = 0
    when 'propose' then actor = 'worker' and target = 'events'
      and row_count is null and event_id is not null and num_nonnulls(placement, flag) = 1
    else false
  end
);

-- Lowercase words, letters and digits only, separated by single spaces.
create function sorter_words(t text) returns text language sql immutable
  set search_path = pg_catalog, pg_temp as $$
  select btrim(regexp_replace(lower(coalesce(t, '')), '[^a-z0-9]+', ' ', 'g'));
$$;

-- Returns {"result": "saved" | "already-saved" | "refused", ...}. A refusal saves nothing and
-- isn't logged. Its "why" never contains event text. Saving the same proposal again returns
-- "already-saved" without a second line, so a retry after a lost reply is safe.
create function propose(p_event_id bigint, p_placement text, p_flag text, p_reason text)
  returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  ev public.events%rowtype;
  cfg public.settings%rowtype;
  open_p public.proposals%rowtype;
  reason text := btrim(coalesce(p_reason, ''));
  r_words text;
  src text[];
  n_words text;
  i int;
  highlights int;
  new_id bigint;
begin
  -- One proposal at a time, so two calls can't both take the last highlight spot.
  perform pg_advisory_xact_lock(hashtext('bakersfield-propose'));

  if num_nonnulls(p_placement, p_flag) <> 1 then
    return json_build_object('result', 'refused', 'why', 'Give exactly one: a placement or a flag.');
  end if;
  if p_placement is not null and p_placement not in ('highlight', 'regular-listing', 'leave-off') then
    return json_build_object('result', 'refused', 'why', 'The placement must be highlight, regular-listing or leave-off.');
  end if;
  if p_flag is not null and p_flag not in ('unclear', 'suspicious') then
    return json_build_object('result', 'refused', 'why', 'The flag must be unclear or suspicious.');
  end if;
  if reason = '' or char_length(reason) > 200 or reason ~ '[[:cntrl:]]' then
    return json_build_object('result', 'refused', 'why', 'The reason must be one line of 1 to 200 characters.');
  end if;
  if reason ~ '["“”„«»‘`]' then
    return json_build_object('result', 'refused', 'why', 'The reason has quotation marks. Describe the problem in your own words; never quote the record.');
  end if;

  select * into ev from public.events where id = p_event_id;
  if not found then
    return json_build_object('result', 'refused', 'why', 'There is no event with that id.');
  end if;

  -- The same proposal saved before: report it, save nothing new.
  select * into open_p from public.proposals
  where event_id = ev.id and status in ('pending', 'approved');
  if found then
    if open_p.placement is not distinct from p_placement and open_p.flag is not distinct from p_flag
       and open_p.reason = reason then
      return json_build_object('result', 'already-saved', 'proposal_id', open_p.id);
    end if;
    return json_build_object('result', 'refused', 'why', 'This event already has an open proposal.');
  end if;
  if ev.placement is not null then
    return json_build_object('result', 'refused', 'why', 'This event already has a final placement.');
  end if;

  -- Never quote the record. Code can't catch one copied word, so the rules and a person do.
  -- It refuses the whole event name, or any 3 words in a row from the name or the listing text.
  r_words := ' ' || sorter_words(reason) || ' ';
  n_words := sorter_words(ev.name);
  if n_words <> '' and position(' ' || n_words || ' ' in r_words) > 0 then
    return json_build_object('result', 'refused', 'why', 'The reason contains the event''s name. Name the event by its id instead.');
  end if;
  foreach n_words in array array[ev.name, ev.listing_text] loop
    src := string_to_array(sorter_words(n_words), ' ');
    for i in 1 .. coalesce(array_length(src, 1), 0) - 2 loop
      if position(' ' || src[i] || ' ' || src[i + 1] || ' ' || src[i + 2] || ' ' in r_words) > 0 then
        return json_build_object('result', 'refused', 'why', 'The reason copies words from the record. Describe the problem in your own words.');
      end if;
    end loop;
  end loop;

  -- A highlight must start at night, inside the highlight days, with a spot left in its group.
  if p_placement = 'highlight' then
    select * into cfg from public.settings;
    if ev.event_date is null or ev.start_time is null or ev.start_time < cfg.night_start
       or ev.event_date < ev.batch_date or ev.event_date > ev.batch_date + cfg.highlight_days - 1 then
      return json_build_object('result', 'refused', 'why', 'Only an event that starts at night within the highlight days can be a highlight.');
    end if;
    select count(*) into highlights
    from public.events e
    where e.batch_id = ev.batch_id and (e.source = 'test') = (ev.source = 'test')
      and (e.placement = 'highlight' or exists (
        select 1 from public.proposals p
        where p.event_id = e.id and p.status in ('pending', 'approved') and p.placement = 'highlight'));
    if highlights >= cfg.highlight_limit then
      return json_build_object('result', 'refused', 'why', 'This group already has the most highlights allowed.');
    end if;
  end if;

  insert into public.proposals (event_id, placement, flag, reason)
  values (ev.id, p_placement, p_flag, reason)
  returning id into new_id;

  insert into public.activity_log (actor, action, target, event_id, placement, flag)
  values ('worker', 'propose', 'events', ev.id, p_placement, p_flag);

  return json_build_object('result', 'saved', 'proposal_id', new_id);
end $$;

-- The status page shows the new flag column. Same output as before, plus flag.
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
      'flag', l.flag
    ) order by l.id desc), '[]'::json)
  from (select * from public.activity_log order by id desc limit 50) l;
$$;

-- Functions start out executable by everyone.
revoke all on function sorter_words(text), propose(bigint, text, text, text) from public, app_rw;
grant execute on function propose(bigint, text, text, text) to worker_door;

-- Down Migration

-- Stops the worker from proposing. Proposals are kept. Once a propose line is in the log, this
-- fails on purpose: log lines can't be deleted, and the old rules don't allow them.
drop function if exists propose(bigint, text, text, text);
drop function if exists sorter_words(text);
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
      'placement', l.placement
    ) order by l.id desc), '[]'::json)
  from (select * from public.activity_log order by id desc limit 50) l;
$$;
alter table activity_log drop constraint activity_log_shape;
alter table activity_log add constraint activity_log_shape check (
  case action
    when 'read-unsorted' then actor = 'worker' and target = 'events'
      and row_count is not null and num_nonnulls(event_id, placement) = 0
    when 'load-events' then actor = 'owner' and target = 'events'
      and row_count is not null and num_nonnulls(event_id, placement) = 0
    when 'door-refused' then actor = 'stranger' and target = 'door'
      and num_nonnulls(row_count, event_id, placement) = 0
    else false
  end
);
alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events'));
alter table activity_log drop column flag;
