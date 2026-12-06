-- Up Migration
-- Approvals. Lee approves or rejects one proposal at a time on the private status page.
--
-- Approve is the only way a placement is written: in one transaction the proposal becomes
-- approved, the event gets its placement, and one log line records before and after. A repeat
-- tap changes nothing. A flagged proposal can't be approved (placement buttons come later).
-- Reject marks the proposal rejected and leaves the event alone. A rejected event stays out:
-- the worker never sees it again (one proposal per event, ever).
--
-- New narrow pieces, each for exactly one role:
--   status_approver (via status_login): approve_proposal, reject_proposal, owner_notify_failed
--   status_reader: read_approvals (adds the pending list to the page; still changes nothing)
--   worker_door: review_summary (ids and placements only, for the Discord message), worker_notify_failed
-- Approve and Reject are never given to worker_door.

-- ─────────────────────────────────────────────────────────────
-- One proposal per event, ever. Fails if an event already has two.
-- ─────────────────────────────────────────────────────────────
drop index proposals_one_open_per_event;
create unique index proposals_one_per_event on proposals (event_id);

-- ─────────────────────────────────────────────────────────────
-- The log: new actions, a proposal id, before and after, and a status code. Still no free text:
-- before and after hold only fixed words.
-- ─────────────────────────────────────────────────────────────
alter table activity_log add column proposal_id bigint references proposals(id) on delete restrict;
alter table activity_log add column before_value text
  check (before_value in ('none', 'pending', 'approved', 'rejected', 'highlight', 'regular-listing', 'leave-off'));
alter table activity_log add column after_value text
  check (after_value in ('none', 'pending', 'approved', 'rejected', 'highlight', 'regular-listing', 'leave-off'));
alter table activity_log add column status_code integer check (status_code between 100 and 599);

alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose',
                    'approve', 'reject', 'request-review', 'notify-failed'));
alter table activity_log drop constraint activity_log_target_check;
alter table activity_log add constraint activity_log_target_check
  check (target in ('events', 'door', 'proposals', 'discord'));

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

-- ─────────────────────────────────────────────────────────────
-- read_unsorted: an event with any proposal, rejected included, no longer needs sorting.
-- Otherwise unchanged from migration 1795999137956.
-- ─────────────────────────────────────────────────────────────
create or replace function read_unsorted() returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  found_events json;
begin
  with marked as (
    select e.*, e.source = 'test' as is_test,
      e.placement is null and not exists (
        select 1 from public.proposals p where p.event_id = e.id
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

-- ─────────────────────────────────────────────────────────────
-- propose: refuses any event that already has a proposal (a rejected one too), and logs the new
-- proposal's id. Otherwise unchanged from migration 1796347487514.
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

-- ─────────────────────────────────────────────────────────────
-- For the door's Discord message: every pending proposal as numbers and fixed words only, never
-- a name, a reason or listing text. Suspicious flags first, then by event id. Logs one line.
-- ─────────────────────────────────────────────────────────────
create function review_summary() returns json language plpgsql volatile security definer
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

-- ─────────────────────────────────────────────────────────────
-- A failed Discord post: one line with the status code, if there was one. Never the address.
-- Two functions, so each role can write only its own actor.
-- ─────────────────────────────────────────────────────────────
create function worker_notify_failed(p_status integer) returns void language sql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
  insert into public.activity_log (actor, action, target, status_code)
  values ('worker', 'notify-failed', 'discord', case when p_status between 100 and 599 then p_status end);
$$;

create function owner_notify_failed(p_status integer) returns void language sql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
  insert into public.activity_log (actor, action, target, status_code)
  values ('owner', 'notify-failed', 'discord', case when p_status between 100 and 599 then p_status end);
$$;

-- ─────────────────────────────────────────────────────────────
-- Approve one proposal. Returns {"result": "approved" | "already-approved" | "already-rejected"
-- | "refused", ...}. Only "approved" changed anything. A repeat changes nothing and logs nothing.
-- ─────────────────────────────────────────────────────────────
create function approve_proposal(p_proposal_id bigint) returns json language plpgsql volatile security definer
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

-- ─────────────────────────────────────────────────────────────
-- Reject one proposal. The event is never touched. Returns {"result": "rejected" |
-- "already-rejected" | "already-approved" | "refused", ...}. Only "rejected" changed anything.
-- ─────────────────────────────────────────────────────────────
create function reject_proposal(p_proposal_id bigint) returns json language plpgsql volatile security definer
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

-- ─────────────────────────────────────────────────────────────
-- The status page's pending list: every pending proposal, plus those decided in the last 7 days.
-- Older decided ones are hidden, never deleted. Behind Lee's sign-in only. Changes nothing.
-- ─────────────────────────────────────────────────────────────
create function read_approvals() returns json language sql stable security definer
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

-- The log page shows the new columns.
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

-- ─────────────────────────────────────────────────────────────
-- ACCESS. Functions start out executable by everyone.
-- ─────────────────────────────────────────────────────────────
create role status_approver nologin noinherit;
grant status_approver to status_login with inherit false, set true;
grant usage on schema public to status_approver;

revoke all on function review_summary(), worker_notify_failed(integer), owner_notify_failed(integer),
  approve_proposal(bigint), reject_proposal(bigint), read_approvals() from public, app_rw;

grant execute on function review_summary(), worker_notify_failed(integer) to worker_door;
grant execute on function approve_proposal(bigint), reject_proposal(bigint), owner_notify_failed(integer) to status_approver;
grant execute on function read_approvals() to status_reader;

-- Down Migration

-- Removes Approve, Reject and the review message. Fails on purpose once any new kind of log line
-- exists (log lines can't be deleted, and the old rules don't allow them), or once an approval has
-- written a placement's log line. Placements and decisions are kept.
revoke execute on function read_approvals() from status_reader;
drop function if exists read_approvals();
drop function if exists reject_proposal(bigint);
drop function if exists approve_proposal(bigint);
drop function if exists owner_notify_failed(integer);
drop function if exists worker_notify_failed(integer);
drop function if exists review_summary();
revoke usage on schema public from status_approver;
drop role if exists status_approver;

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

create or replace function read_unsorted() returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  found_events json;
begin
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
alter table activity_log drop constraint activity_log_target_check;
alter table activity_log add constraint activity_log_target_check check (target in ('events', 'door'));
alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose'));
alter table activity_log drop column status_code;
alter table activity_log drop column after_value;
alter table activity_log drop column before_value;
alter table activity_log drop column proposal_id;

drop index proposals_one_per_event;
create unique index proposals_one_open_per_event on proposals (event_id) where status in ('pending', 'approved');
