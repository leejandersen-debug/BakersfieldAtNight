-- Up Migration
-- The kill switch (lesson: one action that stops the worker, from anywhere, even mid-run).
--
-- The switch is one value in the settings row: kill_switch, off unless Lee turns it on from the
-- signed-in status page (set_kill_switch, status_approver only). The door can read it but never set it.
--
-- Every worker ability checks it first, in the database, so every copy of the door (local or hosted)
-- sees the same value, read fresh on every call:
--   read_unsorted, propose, review_summary and mark_announced are now thin wrappers. Their first
--   statement is worker_may_run(); only if that says yes do they run the old body (renamed *_unchecked,
--   callable by no role). The door also calls kill_switch_check() before it even looks at the input.
-- worker_may_run() takes a share lock on the settings row, and set_kill_switch() an update lock, so
-- pressing STOP waits for any worker call already inside the database to finish, and every later call
-- is refused. Nothing is left half done, and nothing lands after the switch line.
-- A missing row or a null value counts as ON: if the switch can't be read, the worker doesn't run.
--
-- New log lines: kill-switch-on and kill-switch-off (owner, target settings) and one
-- refused-kill-switch line (worker, target door) for every call refused while the switch is on.
-- Approve and Reject don't check the switch: it stops the worker, not Lee.

alter table settings add column kill_switch boolean not null default false;

alter table activity_log drop constraint activity_log_target_check;
alter table activity_log add constraint activity_log_target_check
  check (target in ('events', 'door', 'proposals', 'discord', 'settings'));

alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose',
                    'approve', 'reject', 'request-review', 'notify-failed',
                    'propose-duplicate', 'approve-replay', 'reject-replay',
                    'propose-refused',
                    'page-sent', 'page-held', 'page-failed',
                    'kill-switch-on', 'kill-switch-off', 'refused-kill-switch'));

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
    -- A page to Lee's alerts channel. A suspicious page names the event and its proposal; a count
    -- page holds the count it saw. Nothing else: no record text, no reason.
    when 'page-sent' then actor = 'alarm' and target = 'discord'
      and num_nonnulls(placement, flag, before_value, after_value, status_code, refused_why) = 0
      and case when page_kind = 'suspicious' then event_id is not null and proposal_id is not null and row_count is null
               else event_id is null and proposal_id is null and row_count is not null end
    -- A count page held back by its kind's cooldown (at most one line per cooldown).
    when 'page-held' then actor = 'alarm' and target = 'discord' and page_kind <> 'suspicious'
      and row_count is not null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why) = 0
    -- A page that Discord didn't accept: the status code if there was one, never the address.
    when 'page-failed' then actor = 'alarm' and target = 'discord' and row_count is null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, refused_why) = 0
    -- Lee turned the kill switch on or off. Nothing else on the line.
    when 'kill-switch-on' then actor = 'owner' and target = 'settings'
      and num_nonnulls(row_count, event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    when 'kill-switch-off' then actor = 'owner' and target = 'settings'
      and num_nonnulls(row_count, event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    -- A worker call turned back because the switch was on (or couldn't be read). Nothing else.
    when 'refused-kill-switch' then actor = 'worker' and target = 'door'
      and num_nonnulls(row_count, event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    else false
  end
  and ((action = 'propose-refused') = (refused_why is not null))
  and ((action in ('page-sent', 'page-held', 'page-failed')) = (page_kind is not null))
);

-- ─────────────────────────────────────────────────────────────
-- The check. True only when the settings row exists and the switch is positively off.
-- Otherwise it writes one refused-kill-switch line (kept when the caller's transaction commits) and
-- answers false. Callable by no role: only the wrappers below and kill_switch_check() use it.
-- ─────────────────────────────────────────────────────────────
create function worker_may_run() returns boolean language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  stopped boolean;
begin
  -- Fresh on every call, and held until this call commits: STOP waits for it.
  select s.kill_switch into stopped from public.settings s for share;
  if not found or stopped is distinct from false then
    insert into public.activity_log (actor, action, target) values ('worker', 'refused-kill-switch', 'door');
    return false;
  end if;
  return true;
end $$;
revoke all on function worker_may_run() from public, app_rw;

-- The door's first step in every ability, before it checks the input.
-- Answers {"result": "running"} or {"result": "stopped"} (and logs the refusal).
create function kill_switch_check() returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
begin
  if public.worker_may_run() then
    return json_build_object('result', 'running');
  end if;
  return json_build_object('result', 'stopped');
end $$;

-- ─────────────────────────────────────────────────────────────
-- The four worker functions keep their names and inputs; the old bodies move aside unchanged.
-- ─────────────────────────────────────────────────────────────
alter function read_unsorted() rename to read_unsorted_unchecked;
alter function propose(bigint, text, text, text) rename to propose_unchecked;
alter function review_summary() rename to review_summary_unchecked;
alter function mark_announced(bigint[]) rename to mark_announced_unchecked;
revoke all on function read_unsorted_unchecked(), propose_unchecked(bigint, text, text, text),
  review_summary_unchecked(), mark_announced_unchecked(bigint[]) from public, app_rw, worker_door;

create function read_unsorted() returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
begin
  if not public.worker_may_run() then return json_build_object('result', 'stopped'); end if;
  return public.read_unsorted_unchecked();
end $$;

create function propose(p_event_id bigint, p_placement text, p_flag text, p_reason text)
  returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
begin
  if not public.worker_may_run() then return json_build_object('result', 'stopped'); end if;
  return public.propose_unchecked(p_event_id, p_placement, p_flag, p_reason);
end $$;

create function review_summary() returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
begin
  if not public.worker_may_run() then return json_build_object('result', 'stopped'); end if;
  return public.review_summary_unchecked();
end $$;

-- Now answers {"result": "marked", "count": n} or {"result": "stopped"} (it used to be a bare count).
create function mark_announced(p_ids bigint[]) returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
begin
  if not public.worker_may_run() then return json_build_object('result', 'stopped'); end if;
  return json_build_object('result', 'marked', 'count', public.mark_announced_unchecked(p_ids));
end $$;

-- ─────────────────────────────────────────────────────────────
-- Lee's side. set_kill_switch waits for any worker call already inside the database, flips the
-- switch and logs it, all in one step. Pressing the same state again changes and logs nothing.
-- Answers {"result": "on" | "off" | "already-on" | "already-off" | "refused", "at": ...}.
-- ─────────────────────────────────────────────────────────────
create function set_kill_switch(p_on boolean) returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  was boolean;
  stamp timestamptz;
begin
  if p_on is null then
    raise exception 'the switch must be on or off' using errcode = '22023';
  end if;
  select s.kill_switch into was from public.settings s for update;
  if not found then
    -- The worker is already refused. Recreating settings is a person's job, not a button's.
    return json_build_object('result', 'refused', 'why', 'The settings row is missing, so the worker is already stopped. Fix the database before resuming.');
  end if;
  if was = p_on then
    return json_build_object('result', case when p_on then 'already-on' else 'already-off' end);
  end if;
  update public.settings set kill_switch = p_on;
  insert into public.activity_log (actor, action, target)
  values ('owner', case when p_on then 'kill-switch-on' else 'kill-switch-off' end, 'settings')
  returning at into stamp;
  return json_build_object('result', case when p_on then 'on' else 'off' end, 'at', stamp);
end $$;

-- For the status page: whether the switch is on (a missing row reads as on) and when it last flipped.
create function read_kill_switch() returns json language sql stable security definer
  set search_path = pg_catalog, public, pg_temp as $$
  select json_build_object(
    'on', coalesce((select s.kill_switch from public.settings s), true),
    'missing', not exists (select 1 from public.settings),
    'since', (select max(l.at) from public.activity_log l where l.action in ('kill-switch-on', 'kill-switch-off')));
$$;

revoke all on function kill_switch_check(), read_unsorted(), propose(bigint, text, text, text),
  review_summary(), mark_announced(bigint[]), set_kill_switch(boolean), read_kill_switch() from public, app_rw;
grant execute on function kill_switch_check(), read_unsorted(), propose(bigint, text, text, text),
  review_summary(), mark_announced(bigint[]) to worker_door;
grant execute on function set_kill_switch(boolean) to status_approver;
grant execute on function read_kill_switch() to status_reader;

-- Down Migration

-- Fails on purpose once any kill-switch line exists (log lines can't be deleted).
drop function if exists read_kill_switch();
drop function if exists set_kill_switch(boolean);
drop function if exists mark_announced(bigint[]);
drop function if exists review_summary();
drop function if exists propose(bigint, text, text, text);
drop function if exists read_unsorted();
drop function if exists kill_switch_check();
drop function if exists worker_may_run();
alter function read_unsorted_unchecked() rename to read_unsorted;
alter function propose_unchecked(bigint, text, text, text) rename to propose;
alter function review_summary_unchecked() rename to review_summary;
alter function mark_announced_unchecked(bigint[]) rename to mark_announced;
grant execute on function read_unsorted(), propose(bigint, text, text, text), review_summary(),
  mark_announced(bigint[]) to worker_door;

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
    -- A page to Lee's alerts channel. A suspicious page names the event and its proposal; a count
    -- page holds the count it saw. Nothing else: no record text, no reason.
    when 'page-sent' then actor = 'alarm' and target = 'discord'
      and num_nonnulls(placement, flag, before_value, after_value, status_code, refused_why) = 0
      and case when page_kind = 'suspicious' then event_id is not null and proposal_id is not null and row_count is null
               else event_id is null and proposal_id is null and row_count is not null end
    -- A count page held back by its kind's cooldown (at most one line per cooldown).
    when 'page-held' then actor = 'alarm' and target = 'discord' and page_kind <> 'suspicious'
      and row_count is not null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why) = 0
    -- A page that Discord didn't accept: the status code if there was one, never the address.
    when 'page-failed' then actor = 'alarm' and target = 'discord' and row_count is null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, refused_why) = 0
    else false
  end
  and ((action = 'propose-refused') = (refused_why is not null))
  and ((action in ('page-sent', 'page-held', 'page-failed')) = (page_kind is not null))
);
alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose',
                    'approve', 'reject', 'request-review', 'notify-failed',
                    'propose-duplicate', 'approve-replay', 'reject-replay',
                    'propose-refused',
                    'page-sent', 'page-held', 'page-failed'));
alter table activity_log drop constraint activity_log_target_check;
alter table activity_log add constraint activity_log_target_check
  check (target in ('events', 'door', 'proposals', 'discord'));

alter table settings drop column kill_switch;
