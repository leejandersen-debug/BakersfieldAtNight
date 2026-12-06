-- Up Migration
-- Safe to repeat (lesson 2B). Nothing here adds a way to change an event.
--
-- Guard one: a proposal is never announced twice. review_summary() now returns only pending
-- proposals that haven't been in a review message yet, and the door marks them announced with
-- mark_announced() only after Discord accepted the message, so a failed post loses nothing.
-- A duplicate propose (same event, same proposal) is still not saved; it now leaves a
-- propose-duplicate log line. One proposal per event, ever, is unchanged (migration eleven).
--
-- Guard two: a repeat Approve or Reject on a decided proposal still changes nothing; it now
-- leaves an approve-replay or reject-replay log line. The check and the apply stay one locked step.
--
-- A rejected event needs Lee: read_approvals() marks it needs_you, and the status page lists it
-- under "Rejected, needs you" (no 7-day cutoff) until it gets a placement or its date has passed.

-- ─────────────────────────────────────────────────────────────
-- Which proposals have been in a review message. Append-only.
-- ─────────────────────────────────────────────────────────────
create table review_announcements (
  proposal_id  bigint primary key references proposals(id) on delete restrict,
  announced_at timestamptz not null default now()
);
create trigger review_announcements_keep before update or delete or truncate on review_announcements
  for each statement execute function sorter_refuse_change();
alter table review_announcements enable row level security;
revoke all on table review_announcements from public, app_rw;

-- Everything proposed so far has already been in a review message, or predates them.
insert into review_announcements (proposal_id) select id from proposals;

-- Marks proposals as announced, after their message was accepted. Only pending ones count; repeats
-- and unknown ids are ignored. Returns how many were newly marked. Not logged: request-review is.
create function mark_announced(p_ids bigint[]) returns integer language sql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
  with ins as (
    insert into public.review_announcements (proposal_id)
    select p.id from public.proposals p where p.id = any(p_ids) and p.status = 'pending'
    on conflict (proposal_id) do nothing
    returning 1
  )
  select count(*)::int from ins;
$$;

-- ─────────────────────────────────────────────────────────────
-- The log learns the three new lines.
-- ─────────────────────────────────────────────────────────────
alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose',
                    'approve', 'reject', 'request-review', 'notify-failed',
                    'propose-duplicate', 'approve-replay', 'reject-replay'));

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

-- ─────────────────────────────────────────────────────────────
-- review_summary: only proposals not yet announced, plus how many are waiting in all.
-- Returns {"new": [...], "waiting": n}. Logs one request-review line with the new count.
-- ─────────────────────────────────────────────────────────────
create or replace function review_summary() returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  fresh json;
  waiting int;
begin
  select count(*) into waiting from public.proposals where status = 'pending';
  select coalesce(json_agg(json_build_object(
      'proposal_id', p.id,
      'event_id', p.event_id,
      'placement', p.placement,
      'flag', p.flag,
      'batch_date', e.batch_date
    ) order by coalesce(p.flag = 'suspicious', false) desc, p.event_id), '[]'::json)
  into fresh
  from public.proposals p join public.events e on e.id = p.event_id
  where p.status = 'pending'
    and not exists (select 1 from public.review_announcements a where a.proposal_id = p.id);

  insert into public.activity_log (actor, action, target, row_count)
  values ('worker', 'request-review', 'discord', json_array_length(fresh));

  return json_build_object('new', fresh, 'waiting', waiting);
end $$;

-- ─────────────────────────────────────────────────────────────
-- propose, approve_proposal, reject_proposal: unchanged from migration eleven except the
-- duplicate and replay lines.
-- ─────────────────────────────────────────────────────────────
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

create or replace function approve_proposal(p_proposal_id bigint) returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  p public.proposals%rowtype;
  ev public.events%rowtype;
  cfg public.settings%rowtype;
  highlights int;
begin
  perform pg_advisory_xact_lock(hashtext('bakersfield-propose'));

  select * into p from public.proposals where id = p_proposal_id for update;
  if not found then
    return json_build_object('result', 'refused', 'why', 'There is no proposal with that number.');
  end if;
  -- A decision is made once. A repeat changes nothing; it only leaves a replay line.
  if p.status <> 'pending' then
    insert into public.activity_log (actor, action, target, event_id, placement, flag, proposal_id, before_value, after_value)
    values ('owner', 'approve-replay', 'proposals', p.event_id, p.placement, p.flag, p.id, p.status, p.status);
    return json_build_object('result', 'already-' || p.status, 'proposal_id', p.id, 'event_id', p.event_id, 'placement', p.placement);
  end if;
  if p.flag is not null then
    return json_build_object('result', 'refused', 'why', 'A flagged proposal can''t be approved. Reject it, or wait for the placement buttons.');
  end if;

  select * into ev from public.events where id = p.event_id for update;
  if ev.placement is not null then
    return json_build_object('result', 'refused', 'why', 'This event already has a final placement.');
  end if;

  -- Checked again at approval: no more final highlights in the group than allowed.
  if p.placement = 'highlight' then
    select * into cfg from public.settings;
    select count(*) into highlights from public.events e
    where e.batch_id = ev.batch_id and (e.source = 'test') = (ev.source = 'test') and e.placement = 'highlight';
    if highlights >= cfg.highlight_limit then
      return json_build_object('result', 'refused', 'why', 'This group already has the most highlights allowed.');
    end if;
  end if;

  update public.proposals set status = 'approved' where id = p.id;
  update public.events set placement = p.placement where id = ev.id;
  insert into public.activity_log (actor, action, target, event_id, placement, proposal_id, before_value, after_value)
  values ('owner', 'approve', 'events', ev.id, p.placement, p.id, 'none', p.placement);

  return json_build_object('result', 'approved', 'proposal_id', p.id, 'event_id', ev.id, 'placement', p.placement);
end $$;

create or replace function reject_proposal(p_proposal_id bigint) returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  p public.proposals%rowtype;
begin
  perform pg_advisory_xact_lock(hashtext('bakersfield-propose'));

  select * into p from public.proposals where id = p_proposal_id for update;
  if not found then
    return json_build_object('result', 'refused', 'why', 'There is no proposal with that number.');
  end if;
  -- A decision is made once. A repeat changes nothing; it only leaves a replay line.
  if p.status <> 'pending' then
    insert into public.activity_log (actor, action, target, event_id, placement, flag, proposal_id, before_value, after_value)
    values ('owner', 'reject-replay', 'proposals', p.event_id, p.placement, p.flag, p.id, p.status, p.status);
    return json_build_object('result', 'already-' || p.status, 'proposal_id', p.id, 'event_id', p.event_id, 'placement', p.placement);
  end if;

  update public.proposals set status = 'rejected' where id = p.id;
  insert into public.activity_log (actor, action, target, event_id, placement, flag, proposal_id, before_value, after_value)
  values ('owner', 'reject', 'proposals', p.event_id, p.placement, p.flag, p.id, 'pending', 'rejected');

  return json_build_object('result', 'rejected', 'proposal_id', p.id, 'event_id', p.event_id,
                           'placement', p.placement, 'flag', p.flag);
end $$;

-- ─────────────────────────────────────────────────────────────
-- read_approvals: adds needs_you. A rejected event with no placement waits for Lee under
-- "Rejected, needs you" with no 7-day cutoff, until its date has passed (then it's moot and is
-- only hidden, never deleted). Still read-only, behind the status key.
-- ─────────────────────────────────────────────────────────────
create or replace function read_approvals() returns json language sql stable security definer
  set search_path = pg_catalog, public, pg_temp as $$
  with rows as (
    select p.*, e.batch_date, e.name, e.event_date, e.start_time, e.venue,
      p.status = 'rejected' and e.placement is null
        and (e.event_date is null or e.event_date >= (now() at time zone 'America/Los_Angeles')::date) as needs_you
    from public.proposals p join public.events e on e.id = p.event_id
  )
  select coalesce(json_agg(json_build_object(
      'proposal_id', r.id,
      'event_id', r.event_id,
      'placement', r.placement,
      'flag', r.flag,
      'reason', r.reason,
      'status', r.status,
      'decided_at', r.decided_at,
      'needs_you', r.needs_you,
      'batch_date', r.batch_date,
      'name', r.name,
      'event_date', r.event_date,
      'start_time', to_char(r.start_time, 'HH24:MI'),
      'venue', r.venue
    ) order by (r.status = 'pending') desc, r.needs_you desc, coalesce(r.flag = 'suspicious', false) desc,
               r.decided_at desc nulls last, r.event_id), '[]'::json)
  from rows r
  where r.status = 'pending' or r.needs_you or r.decided_at > now() - interval '7 days';
$$;

revoke all on function mark_announced(bigint[]) from public, app_rw;
grant execute on function mark_announced(bigint[]) to worker_door;

-- Down Migration

-- Restores migration eleven's functions. Fails on purpose once any duplicate or replay line exists
-- (log lines can't be deleted, and the old rules don't allow them).
create or replace function reject_proposal(p_proposal_id bigint) returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  p public.proposals%rowtype;
begin
  perform pg_advisory_xact_lock(hashtext('bakersfield-propose'));

  select * into p from public.proposals where id = p_proposal_id for update;
  if not found then
    return json_build_object('result', 'refused', 'why', 'There is no proposal with that number.');
  end if;
  if p.status = 'rejected' then
    return json_build_object('result', 'already-rejected', 'proposal_id', p.id, 'event_id', p.event_id);
  end if;
  if p.status = 'approved' then
    return json_build_object('result', 'already-approved', 'proposal_id', p.id, 'event_id', p.event_id, 'placement', p.placement);
  end if;

  update public.proposals set status = 'rejected' where id = p.id;
  insert into public.activity_log (actor, action, target, event_id, placement, flag, proposal_id, before_value, after_value)
  values ('owner', 'reject', 'proposals', p.event_id, p.placement, p.flag, p.id, 'pending', 'rejected');

  return json_build_object('result', 'rejected', 'proposal_id', p.id, 'event_id', p.event_id,
                           'placement', p.placement, 'flag', p.flag);
end $$;

create or replace function approve_proposal(p_proposal_id bigint) returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  p public.proposals%rowtype;
  ev public.events%rowtype;
  cfg public.settings%rowtype;
  highlights int;
begin
  perform pg_advisory_xact_lock(hashtext('bakersfield-propose'));

  select * into p from public.proposals where id = p_proposal_id for update;
  if not found then
    return json_build_object('result', 'refused', 'why', 'There is no proposal with that number.');
  end if;
  if p.status = 'approved' then
    return json_build_object('result', 'already-approved', 'proposal_id', p.id, 'event_id', p.event_id, 'placement', p.placement);
  end if;
  if p.status = 'rejected' then
    return json_build_object('result', 'already-rejected', 'proposal_id', p.id, 'event_id', p.event_id);
  end if;
  if p.flag is not null then
    return json_build_object('result', 'refused', 'why', 'A flagged proposal can''t be approved. Reject it, or wait for the placement buttons.');
  end if;

  select * into ev from public.events where id = p.event_id for update;
  if ev.placement is not null then
    return json_build_object('result', 'refused', 'why', 'This event already has a final placement.');
  end if;

  -- Checked again at approval: no more final highlights in the group than allowed.
  if p.placement = 'highlight' then
    select * into cfg from public.settings;
    select count(*) into highlights from public.events e
    where e.batch_id = ev.batch_id and (e.source = 'test') = (ev.source = 'test') and e.placement = 'highlight';
    if highlights >= cfg.highlight_limit then
      return json_build_object('result', 'refused', 'why', 'This group already has the most highlights allowed.');
    end if;
  end if;

  update public.proposals set status = 'approved' where id = p.id;
  update public.events set placement = p.placement where id = ev.id;
  insert into public.activity_log (actor, action, target, event_id, placement, proposal_id, before_value, after_value)
  values ('owner', 'approve', 'events', ev.id, p.placement, p.id, 'none', p.placement);

  return json_build_object('result', 'approved', 'proposal_id', p.id, 'event_id', ev.id, 'placement', p.placement);
end $$;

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

create or replace function review_summary() returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  found json;
begin
  select coalesce(json_agg(json_build_object(
      'proposal_id', p.id,
      'event_id', p.event_id,
      'placement', p.placement,
      'flag', p.flag,
      'batch_date', e.batch_date
    ) order by coalesce(p.flag = 'suspicious', false) desc, p.event_id), '[]'::json)
  into found
  from public.proposals p join public.events e on e.id = p.event_id
  where p.status = 'pending';

  insert into public.activity_log (actor, action, target, row_count)
  values ('worker', 'request-review', 'discord', json_array_length(found));

  return found;
end $$;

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
    else false
  end
);
alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose',
                    'approve', 'reject', 'request-review', 'notify-failed'));

create or replace function read_approvals() returns json language sql stable security definer
  set search_path = pg_catalog, public, pg_temp as $$
  select coalesce(json_agg(json_build_object(
      'proposal_id', p.id,
      'event_id', p.event_id,
      'placement', p.placement,
      'flag', p.flag,
      'reason', p.reason,
      'status', p.status,
      'decided_at', p.decided_at,
      'batch_date', e.batch_date,
      'name', e.name,
      'event_date', e.event_date,
      'start_time', to_char(e.start_time, 'HH24:MI'),
      'venue', e.venue
    ) order by (p.status = 'pending') desc, coalesce(p.flag = 'suspicious', false) desc,
               p.decided_at desc nulls last, p.event_id), '[]'::json)
  from public.proposals p join public.events e on e.id = p.event_id
  where p.status = 'pending' or p.decided_at > now() - interval '7 days';
$$;

drop function if exists mark_announced(bigint[]);
drop table if exists review_announcements;
