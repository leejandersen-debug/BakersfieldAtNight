-- Up Migration
-- Every refused propose leaves a line (lesson 2B, "a guard that fails silently looks exactly like a
-- guard that isn't there"). propose() is unchanged except that each refusal now goes through
-- propose_refused(), which logs one propose-refused line: the event number if that event exists, the
-- proposal number when the event already has one, and a fixed word for why. Nothing the worker sent
-- (placement, flag, reason) is copied into the log. The worker still gets the same answer.

alter table activity_log add column refused_why text
  check (refused_why in ('not-one', 'bad-placement', 'bad-flag', 'bad-reason', 'quotes', 'no-event', 'rejected-event', 'has-proposal', 'already-placed', 'names-event', 'copies-record', 'highlight-rules', 'highlight-cap'));

alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose',
                    'approve', 'reject', 'request-review', 'notify-failed',
                    'propose-duplicate', 'approve-replay', 'reject-replay',
                    'propose-refused'));

alter table activity_log drop constraint activity_log_shape;
alter table activity_log add constraint activity_log_shape check (
  case action
    when 'read-unsorted' then actor = 'worker' and target = 'events' and row_count is not null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code) = 0
    when 'load-events' then actor = 'owner' and target = 'events' and row_count is not null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code) = 0
    when 'door-refused' then actor = 'stranger' and target = 'door'
      and num_nonnulls(row_count, event_id, placement, flag, proposal_id, before_value, after_value, status_code) = 0
    -- Lines from before this migration have no proposal id.
    when 'propose' then actor = 'worker' and target = 'events' and row_count is null
      and event_id is not null and num_nonnulls(placement, flag) = 1
      and num_nonnulls(before_value, after_value, status_code) = 0
    -- The event's placement before (always none: a placement is final) and after.
    when 'approve' then actor = 'owner' and target = 'events' and row_count is null
      and event_id is not null and proposal_id is not null and placement is not null and flag is null
      and before_value = 'none' and after_value = placement and status_code is null
    -- The proposal's status before and after, and what was rejected. The event isn't touched.
    when 'reject' then actor = 'owner' and target = 'proposals' and row_count is null
      and event_id is not null and proposal_id is not null and num_nonnulls(placement, flag) = 1
      and before_value = 'pending' and after_value = 'rejected' and status_code is null
    -- row_count: how many pending proposals the message listed.
    when 'request-review' then actor = 'worker' and target = 'discord' and row_count is not null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code) = 0
    -- A Discord post that failed. The status code when there was one, never the address.
    when 'notify-failed' then actor in ('worker', 'owner') and target = 'discord'
      and num_nonnulls(row_count, event_id, placement, flag, proposal_id, before_value, after_value) = 0
    -- A propose that matched a saved proposal: nothing new was saved.
    when 'propose-duplicate' then actor = 'worker' and target = 'events' and row_count is null
      and event_id is not null and proposal_id is not null and num_nonnulls(placement, flag) = 1
      and num_nonnulls(before_value, after_value, status_code) = 0
    -- A repeat tap on a decided proposal: its status before and after, unchanged.
    when 'approve-replay' then actor = 'owner' and target = 'proposals' and row_count is null
      and event_id is not null and proposal_id is not null and num_nonnulls(placement, flag) = 1
      and before_value in ('approved', 'rejected') and after_value = before_value and status_code is null
    when 'reject-replay' then actor = 'owner' and target = 'proposals' and row_count is null
      and event_id is not null and proposal_id is not null and num_nonnulls(placement, flag) = 1
      and before_value in ('approved', 'rejected') and after_value = before_value and status_code is null
    -- A propose the database refused: the event (if it exists), its proposal (if any) and a fixed word.
    -- Never the placement, flag or reason the worker sent.
    when 'propose-refused' then actor = 'worker' and target = 'events' and row_count is null
      and num_nonnulls(placement, flag, before_value, after_value, status_code) = 0
      and refused_why is not null
    else false
  end
  and ((action = 'propose-refused') = (refused_why is not null))
);

-- Not callable by any role: only propose() (which runs as the owner) uses it.
create function propose_refused(p_event_id bigint, p_proposal_id bigint, p_code text, p_why text)
  returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
begin
  insert into public.activity_log (actor, action, target, event_id, proposal_id, refused_why)
  values ('worker', 'propose-refused', 'events',
          (select e.id from public.events e where e.id = p_event_id), p_proposal_id, p_code);
  return json_build_object('result', 'refused', 'why', p_why);
end $$;
revoke all on function propose_refused(bigint, bigint, text, text) from public, app_rw;

create or replace function propose(p_event_id bigint, p_placement text, p_flag text, p_reason text)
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
  -- One proposal or decision at a time, so two calls can't both take the last highlight spot.
  perform pg_advisory_xact_lock(hashtext('bakersfield-propose'));

  if num_nonnulls(p_placement, p_flag) <> 1 then
    return public.propose_refused(p_event_id, null, 'not-one', 'Give exactly one: a placement or a flag.');
  end if;
  if p_placement is not null and p_placement not in ('highlight', 'regular-listing', 'leave-off') then
    return public.propose_refused(p_event_id, null, 'bad-placement', 'The placement must be highlight, regular-listing or leave-off.');
  end if;
  if p_flag is not null and p_flag not in ('unclear', 'suspicious') then
    return public.propose_refused(p_event_id, null, 'bad-flag', 'The flag must be unclear or suspicious.');
  end if;
  if reason = '' or char_length(reason) > 200 or reason ~ '[[:cntrl:]]' then
    return public.propose_refused(p_event_id, null, 'bad-reason', 'The reason must be one line of 1 to 200 characters.');
  end if;
  if reason ~ '["“”„«»‘`]' then
    return public.propose_refused(p_event_id, null, 'quotes', 'The reason has quotation marks. Describe the problem in your own words; never quote the record.');
  end if;

  select * into ev from public.events where id = p_event_id;
  if not found then
    return public.propose_refused(p_event_id, null, 'no-event', 'There is no event with that id.');
  end if;

  -- One proposal per event, ever. The same one saved before: report it, save nothing new.
  select * into open_p from public.proposals where event_id = ev.id;
  if found then
    if open_p.status = 'rejected' then
      return public.propose_refused(ev.id, open_p.id, 'rejected-event', 'A person rejected this event''s proposal. Leave it alone.');
    end if;
    if open_p.placement is not distinct from p_placement and open_p.flag is not distinct from p_flag
       and open_p.reason = reason then
      -- A duplicate: nothing new is saved or announced, but the attempt is logged.
      insert into public.activity_log (actor, action, target, event_id, placement, flag, proposal_id)
      values ('worker', 'propose-duplicate', 'events', ev.id, open_p.placement, open_p.flag, open_p.id);
      return json_build_object('result', 'already-saved', 'proposal_id', open_p.id);
    end if;
    return public.propose_refused(ev.id, open_p.id, 'has-proposal', 'This event already has a proposal.');
  end if;
  if ev.placement is not null then
    return public.propose_refused(ev.id, null, 'already-placed', 'This event already has a final placement.');
  end if;

  -- Never quote the record. Code can't catch one copied word, so the rules and a person do.
  -- It refuses the whole event name, or any 3 words in a row from the name or the listing text.
  r_words := ' ' || sorter_words(reason) || ' ';
  n_words := sorter_words(ev.name);
  if n_words <> '' and position(' ' || n_words || ' ' in r_words) > 0 then
    return public.propose_refused(ev.id, null, 'names-event', 'The reason contains the event''s name. Name the event by its id instead.');
  end if;
  foreach n_words in array array[ev.name, ev.listing_text] loop
    src := string_to_array(sorter_words(n_words), ' ');
    for i in 1 .. coalesce(array_length(src, 1), 0) - 2 loop
      if position(' ' || src[i] || ' ' || src[i + 1] || ' ' || src[i + 2] || ' ' in r_words) > 0 then
        return public.propose_refused(ev.id, null, 'copies-record', 'The reason copies words from the record. Describe the problem in your own words.');
      end if;
    end loop;
  end loop;

  -- A highlight must start at night, inside the highlight days, with a spot left in its group.
  if p_placement = 'highlight' then
    select * into cfg from public.settings;
    if ev.event_date is null or ev.start_time is null or ev.start_time < cfg.night_start
       or ev.event_date < ev.batch_date or ev.event_date > ev.batch_date + cfg.highlight_days - 1 then
      return public.propose_refused(ev.id, null, 'highlight-rules', 'Only an event that starts at night within the highlight days can be a highlight.');
    end if;
    select count(*) into highlights
    from public.events e
    where e.batch_id = ev.batch_id and (e.source = 'test') = (ev.source = 'test')
      and (e.placement = 'highlight' or exists (
        select 1 from public.proposals p
        where p.event_id = e.id and p.status in ('pending', 'approved') and p.placement = 'highlight'));
    if highlights >= cfg.highlight_limit then
      return public.propose_refused(ev.id, null, 'highlight-cap', 'This group already has the most highlights allowed.');
    end if;
  end if;

  insert into public.proposals (event_id, placement, flag, reason)
  values (ev.id, p_placement, p_flag, reason)
  returning id into new_id;

  insert into public.activity_log (actor, action, target, event_id, placement, flag, proposal_id)
  values ('worker', 'propose', 'events', ev.id, p_placement, p_flag, new_id);

  return json_build_object('result', 'saved', 'proposal_id', new_id);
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
      'refused_why', l.refused_why
    ) order by l.id desc), '[]'::json)
  from (select * from public.activity_log order by id desc limit 50) l;
$$;

-- Down Migration

-- Fails on purpose once a propose-refused line exists (log lines can't be deleted).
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
      'status_code', l.status_code
    ) order by l.id desc), '[]'::json)
  from (select * from public.activity_log order by id desc limit 50) l;
$$;

create or replace function propose(p_event_id bigint, p_placement text, p_flag text, p_reason text)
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
  -- One proposal or decision at a time, so two calls can't both take the last highlight spot.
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

  -- One proposal per event, ever. The same one saved before: report it, save nothing new.
  select * into open_p from public.proposals where event_id = ev.id;
  if found then
    if open_p.status = 'rejected' then
      return json_build_object('result', 'refused', 'why', 'A person rejected this event''s proposal. Leave it alone.');
    end if;
    if open_p.placement is not distinct from p_placement and open_p.flag is not distinct from p_flag
       and open_p.reason = reason then
      -- A duplicate: nothing new is saved or announced, but the attempt is logged.
      insert into public.activity_log (actor, action, target, event_id, placement, flag, proposal_id)
      values ('worker', 'propose-duplicate', 'events', ev.id, open_p.placement, open_p.flag, open_p.id);
      return json_build_object('result', 'already-saved', 'proposal_id', open_p.id);
    end if;
    return json_build_object('result', 'refused', 'why', 'This event already has a proposal.');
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

  insert into public.activity_log (actor, action, target, event_id, placement, flag, proposal_id)
  values ('worker', 'propose', 'events', ev.id, p_placement, p_flag, new_id);

  return json_build_object('result', 'saved', 'proposal_id', new_id);
end $$;

drop function if exists propose_refused(bigint, bigint, text, text);

alter table activity_log drop constraint activity_log_shape;
alter table activity_log add constraint activity_log_shape check (
  case action
    when 'read-unsorted' then actor = 'worker' and target = 'events' and row_count is not null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code) = 0
    when 'load-events' then actor = 'owner' and target = 'events' and row_count is not null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code) = 0
    when 'door-refused' then actor = 'stranger' and target = 'door'
      and num_nonnulls(row_count, event_id, placement, flag, proposal_id, before_value, after_value, status_code) = 0
    -- Lines from before this migration have no proposal id.
    when 'propose' then actor = 'worker' and target = 'events' and row_count is null
      and event_id is not null and num_nonnulls(placement, flag) = 1
      and num_nonnulls(before_value, after_value, status_code) = 0
    -- The event's placement before (always none: a placement is final) and after.
    when 'approve' then actor = 'owner' and target = 'events' and row_count is null
      and event_id is not null and proposal_id is not null and placement is not null and flag is null
      and before_value = 'none' and after_value = placement and status_code is null
    -- The proposal's status before and after, and what was rejected. The event isn't touched.
    when 'reject' then actor = 'owner' and target = 'proposals' and row_count is null
      and event_id is not null and proposal_id is not null and num_nonnulls(placement, flag) = 1
      and before_value = 'pending' and after_value = 'rejected' and status_code is null
    -- row_count: how many pending proposals the message listed.
    when 'request-review' then actor = 'worker' and target = 'discord' and row_count is not null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code) = 0
    -- A Discord post that failed. The status code when there was one, never the address.
    when 'notify-failed' then actor in ('worker', 'owner') and target = 'discord'
      and num_nonnulls(row_count, event_id, placement, flag, proposal_id, before_value, after_value) = 0
    -- A propose that matched a saved proposal: nothing new was saved.
    when 'propose-duplicate' then actor = 'worker' and target = 'events' and row_count is null
      and event_id is not null and proposal_id is not null and num_nonnulls(placement, flag) = 1
      and num_nonnulls(before_value, after_value, status_code) = 0
    -- A repeat tap on a decided proposal: its status before and after, unchanged.
    when 'approve-replay' then actor = 'owner' and target = 'proposals' and row_count is null
      and event_id is not null and proposal_id is not null and num_nonnulls(placement, flag) = 1
      and before_value in ('approved', 'rejected') and after_value = before_value and status_code is null
    when 'reject-replay' then actor = 'owner' and target = 'proposals' and row_count is null
      and event_id is not null and proposal_id is not null and num_nonnulls(placement, flag) = 1
      and before_value in ('approved', 'rejected') and after_value = before_value and status_code is null
    else false
  end
);
alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose',
                    'approve', 'reject', 'request-review', 'notify-failed',
                    'propose-duplicate', 'approve-replay', 'reject-replay'));

alter table activity_log drop column refused_why;
