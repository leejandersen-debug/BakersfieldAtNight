-- Up Migration
-- Pages (lesson: the gap between something going wrong and Lee finding out).
--
-- check_alarm() decides, as one locked step per kind, whether the door should page Lee's alerts
-- channel, and records the decision in the log. The log is the cooldown: the last page-sent line of a
-- kind says when that kind may page again, so every copy of the door agrees (they share no memory).
--   suspicious       a proposal flagged suspicious: once per event, ever
--   proposal-volume  more than the threshold of propose lines in 10 minutes
--   refusal-volume   more than the threshold of propose-refused lines in 10 minutes
--   stranger-volume  more than the threshold of door-refused lines in 10 minutes
--   notify-failed    more than the threshold (0: any) of failed review messages in 10 minutes
-- Each kind keeps its own cooldown, so a page about one problem can't hide another. A count page held
-- back by its cooldown leaves one page-held line per cooldown, and the next page says so.
-- Thresholds and the cooldown come from the door's settings (one place), passed in on each call.
-- read_last_run() gives the status page the time of the newest read-unsorted line: the line that
-- notices a run that never started.

alter table activity_log drop constraint activity_log_actor_check;
alter table activity_log add constraint activity_log_actor_check
  check (actor in ('worker', 'owner', 'recipient', 'stranger', 'alarm'));

alter table activity_log add column page_kind text
  check (page_kind in ('suspicious', 'proposal-volume', 'refusal-volume', 'stranger-volume', 'notify-failed'));

alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose',
                    'approve', 'reject', 'request-review', 'notify-failed',
                    'propose-duplicate', 'approve-replay', 'reject-replay',
                    'propose-refused',
                    'page-sent', 'page-held', 'page-failed'));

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

-- Counting recent lines by action stays fast as the log grows.
create index activity_log_action_at on activity_log (action, at);

create function check_alarm(p_kind text, p_event_id bigint, p_threshold integer, p_cooldown_minutes integer)
  returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  counted text;
  n integer;
  last_sent timestamptz;
  pid bigint;
  was_held boolean;
begin
  if p_kind is null or p_kind not in ('suspicious', 'proposal-volume', 'refusal-volume', 'stranger-volume', 'notify-failed') then
    raise exception 'unknown alarm kind' using errcode = '22023';
  end if;
  if p_threshold is null or p_threshold < 0 or p_threshold > 100000
     or p_cooldown_minutes is null or p_cooldown_minutes < 1 or p_cooldown_minutes > 1440 then
    raise exception 'bad alarm setting' using errcode = '22023';
  end if;

  -- One kind at a time, so two copies of the door can't both page (or both stay quiet).
  perform pg_advisory_xact_lock(hashtext('bakersfield-alarm:' || p_kind));

  if p_kind = 'suspicious' then
    select id into pid from public.proposals where event_id = p_event_id and flag = 'suspicious';
    if pid is null then
      return json_build_object('send', false, 'why', 'not-suspicious');
    end if;
    if exists (select 1 from public.activity_log
               where action = 'page-sent' and page_kind = 'suspicious' and event_id = p_event_id) then
      return json_build_object('send', false, 'why', 'already-paged');
    end if;
    insert into public.activity_log (actor, action, target, page_kind, event_id, proposal_id)
    values ('alarm', 'page-sent', 'discord', 'suspicious', p_event_id, pid);
    return json_build_object('send', true, 'kind', p_kind, 'event_id', p_event_id, 'proposal_id', pid);
  end if;

  counted := case p_kind when 'proposal-volume' then 'propose'
                         when 'refusal-volume' then 'propose-refused'
                         when 'stranger-volume' then 'door-refused'
                         else 'notify-failed' end;
  select count(*) into n from public.activity_log
  where action = counted and at > now() - interval '10 minutes';
  if n <= p_threshold then
    return json_build_object('send', false, 'count', n);
  end if;

  select max(at) into last_sent from public.activity_log where action = 'page-sent' and page_kind = p_kind;
  if last_sent is not null and last_sent > now() - make_interval(mins => p_cooldown_minutes) then
    if not exists (select 1 from public.activity_log
                   where action = 'page-held' and page_kind = p_kind and at > last_sent) then
      insert into public.activity_log (actor, action, target, page_kind, row_count)
      values ('alarm', 'page-held', 'discord', p_kind, n);
    end if;
    return json_build_object('send', false, 'held', true, 'count', n);
  end if;

  was_held := exists (select 1 from public.activity_log
                      where action = 'page-held' and page_kind = p_kind
                        and (last_sent is null or at > last_sent));
  insert into public.activity_log (actor, action, target, page_kind, row_count)
  values ('alarm', 'page-sent', 'discord', p_kind, n);
  return json_build_object('send', true, 'kind', p_kind, 'count', n, 'threshold', p_threshold, 'held_before', was_held);
end $$;

create function log_page_failed(p_kind text, p_status integer) returns void language sql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
  insert into public.activity_log (actor, action, target, page_kind, status_code)
  values ('alarm', 'page-failed', 'discord', p_kind, case when p_status between 100 and 599 then p_status end);
$$;

create function read_last_run() returns json language sql stable security definer
  set search_path = pg_catalog, public, pg_temp as $$
  select json_build_object('at', max(at)) from public.activity_log where action = 'read-unsorted';
$$;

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
      'page_kind', l.page_kind
    ) order by l.id desc), '[]'::json)
  from (select * from public.activity_log order by id desc limit 50) l;
$$;

revoke all on function check_alarm(text, bigint, integer, integer) from public, app_rw;
revoke all on function log_page_failed(text, integer) from public, app_rw;
revoke all on function read_last_run() from public, app_rw;
grant execute on function check_alarm(text, bigint, integer, integer) to worker_door;
grant execute on function log_page_failed(text, integer) to worker_door;
grant execute on function read_last_run() to status_reader;

-- Down Migration

-- Fails on purpose once any page line exists (log lines can't be deleted).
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

drop function if exists read_last_run();
drop function if exists log_page_failed(text, integer);
drop function if exists check_alarm(text, bigint, integer, integer);
drop index if exists activity_log_action_at;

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
alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose',
                    'approve', 'reject', 'request-review', 'notify-failed',
                    'propose-duplicate', 'approve-replay', 'reject-replay',
                    'propose-refused'));

alter table activity_log drop column page_kind;

alter table activity_log drop constraint activity_log_actor_check;
alter table activity_log add constraint activity_log_actor_check
  check (actor in ('worker', 'owner', 'recipient', 'stranger'));
