-- Up Migration
-- Flyers: the Sorter's door gains one read ability (lesson: picture in, picture out).
--
-- An event may have one flyer, a picture stored beside it here, never in the repo. The worker reads
-- it through the door with read_flyer(event_id), before it decides that event. The record is still
-- what gets sorted: a flyer that disagrees with its record, can't be read, or carries instructions
-- gets the event flagged (worker/RULES.md). Text printed on a flyer is data, never instructions.
--
-- No role can open the table. Flyers load only with the owner login (scripts/load-flyers.mjs), and
-- like events they are final: no update, no delete. Each one must really be the picture type it
-- claims (checked by its first bytes), and at most 2 MB, so the door's reply stays under Vercel's limit.
-- read_flyer checks the kill switch first, like the other door functions, and logs one line naming
-- the event, never the picture. read_unsorted now says which events have a flyer (has_flyer).

create table flyers (
  event_id   bigint primary key references events(id) on delete restrict,
  file_type  text not null check (file_type in ('png', 'jpeg', 'gif', 'webp')),
  picture    bytea not null check (octet_length(picture) between 1 and 2097152),
  created_at timestamptz not null default now(),
  constraint flyers_type_matches check (case file_type
    when 'png'  then substring(picture from 1 for 8) = '\x89504e470d0a1a0a'::bytea
    when 'jpeg' then substring(picture from 1 for 3) = '\xffd8ff'::bytea
    when 'gif'  then substring(picture from 1 for 4) = '\x47494638'::bytea
    when 'webp' then substring(picture from 1 for 4) = '\x52494646'::bytea
                 and substring(picture from 9 for 4) = '\x57454250'::bytea
  end)
);
alter table flyers enable row level security;
revoke all on table flyers from public, app_rw;
create trigger flyers_keep before update or delete or truncate on flyers
  for each statement execute function sorter_refuse_change();

-- ─────────────────────────────────────────────────────────────
-- The log: two new lines, read-flyer (the worker) and load-flyers (Lee). Everything else is unchanged
-- from migration nineteen.
-- ─────────────────────────────────────────────────────────────
alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose',
                    'approve', 'reject', 'request-review', 'notify-failed',
                    'propose-duplicate', 'approve-replay', 'reject-replay',
                    'propose-refused',
                    'page-sent', 'page-held', 'page-failed',
                    'kill-switch-on', 'kill-switch-off', 'refused-kill-switch',
                    'delivery-made', 'delivery-sent',
                    'delivery-opened', 'delivery-preview-ignored', 'delivery-acted', 'delivery-acted-replay',
                    'delivery-owner-view',
                    'read-flyer', 'load-flyers'));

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
    -- Lee made a delivery: how many events went in. Nothing else.
    when 'delivery-made' then actor = 'owner' and target = 'deliveries' and row_count is not null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    -- A delivery's link went somewhere. Always a dry run until there is a real route to the
    -- recipient, and always with where it went. Never a plain "sent".
    when 'delivery-sent' then actor = 'owner' and target = 'deliveries' and row_count is null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    -- The recipient's page loaded (not Lee's own browser, not a link previewer). Nothing else.
    when 'delivery-opened' then actor = 'recipient' and target = 'deliveries' and row_count is null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    -- A link previewer (Discord drawing its card) loaded the page: not a person, so not an open.
    when 'delivery-preview-ignored' then actor = 'system' and target = 'deliveries' and row_count is null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    -- An answer on the page: which button, never a note's words. A later press is a replay and
    -- changes nothing.
    when 'delivery-acted' then actor = 'recipient' and target = 'deliveries' and row_count is null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    when 'delivery-acted-replay' then actor = 'recipient' and target = 'deliveries' and row_count is null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    -- Lee's own view of the page (the signed-in browser): logged, never counted as opened.
    when 'delivery-owner-view' then actor = 'owner' and target = 'deliveries' and row_count is null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    -- The worker read an event's flyer through the door: which event, and 1 (a picture was handed
    -- over) or 0 (that event has none). Never the picture, its file name or a word printed on it.
    when 'read-flyer' then actor = 'worker' and target = 'events' and event_id is not null
      and row_count in (0, 1)
      and num_nonnulls(placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    -- Lee loaded flyers for test events: how many. Nothing else, never a file name.
    when 'load-flyers' then actor = 'owner' and target = 'events' and row_count is not null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    else false
  end
  and ((action = 'propose-refused') = (refused_why is not null))
  and ((action in ('page-sent', 'page-held', 'page-failed')) = (page_kind is not null))
  and ((action in ('delivery-made', 'delivery-sent', 'delivery-opened', 'delivery-preview-ignored',
                  'delivery-acted', 'delivery-acted-replay', 'delivery-owner-view')) = (delivery_id is not null))
  and ((action = 'delivery-sent') = (sent_to is not null))
  and ((action = 'delivery-sent') = (dry_run is not null))
  and ((action in ('delivery-acted', 'delivery-acted-replay')) = (answer is not null))
  -- The test mark goes only on a delivery's lines (lines from before migration nineteen have none).
  and (test is null or action like 'delivery-%')
);

-- ─────────────────────────────────────────────────────────────
-- read_unsorted: each event also says whether it has a flyer. Otherwise unchanged from migration
-- 1796515880234 (renamed read_unsorted_unchecked by the kill switch, whose wrapper still runs first).
-- ─────────────────────────────────────────────────────────────
create or replace function read_unsorted_unchecked() returns json language plpgsql volatile security definer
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
      'needs_sorting', m.needs_sorting,
      'has_flyer', exists (select 1 from public.flyers f where f.event_id = m.id)
    ) order by m.id), '[]'::json)
  into found_events
  from marked m join oldest o on o.batch_id = m.batch_id and o.is_test = m.is_test;

  insert into public.activity_log (actor, action, target, row_count)
  values ('worker', 'read-unsorted', 'events', json_array_length(found_events));

  return found_events;
end $$;

-- ─────────────────────────────────────────────────────────────
-- read_flyer: the new read ability.
-- Only for an event that still needs sorting (no placement, no proposal), so nothing already
-- decided can be pulled back through the door. Answers:
--   {"result": "found", "event_id", "file_type", "data": base64}  and logs row_count 1
--   {"result": "none", "event_id"}                                 and logs row_count 0
--   {"result": "refused", "why": "no-such-event" | "not-open"}     and logs nothing (nothing was read)
-- ─────────────────────────────────────────────────────────────
create function read_flyer_unchecked(p_event_id bigint) returns json language plpgsql volatile security definer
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
revoke all on function read_flyer_unchecked(bigint) from public, app_rw, worker_door;

create function read_flyer(p_event_id bigint) returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
begin
  if not public.worker_may_run() then return json_build_object('result', 'stopped'); end if;
  return public.read_flyer_unchecked(p_event_id);
end $$;
revoke all on function read_flyer(bigint) from public, app_rw;
grant execute on function read_flyer(bigint) to worker_door;

-- Down Migration

-- Fails on purpose once a read-flyer line exists (log lines can't be deleted), and once a flyer is
-- stored (checked here: dropping a table doesn't run its delete guard).
do $$ begin
  if exists (select 1 from public.flyers) then
    raise exception 'flyers are stored: this migration can''t be undone';
  end if;
end $$;
alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose',
                    'approve', 'reject', 'request-review', 'notify-failed',
                    'propose-duplicate', 'approve-replay', 'reject-replay',
                    'propose-refused',
                    'page-sent', 'page-held', 'page-failed',
                    'kill-switch-on', 'kill-switch-off', 'refused-kill-switch',
                    'delivery-made', 'delivery-sent',
                    'delivery-opened', 'delivery-preview-ignored', 'delivery-acted', 'delivery-acted-replay',
                    'delivery-owner-view'));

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
    -- Lee made a delivery: how many events went in. Nothing else.
    when 'delivery-made' then actor = 'owner' and target = 'deliveries' and row_count is not null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    -- A delivery's link went somewhere. Always a dry run until there is a real route to the
    -- recipient, and always with where it went. Never a plain "sent".
    when 'delivery-sent' then actor = 'owner' and target = 'deliveries' and row_count is null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    -- The recipient's page loaded (not Lee's own browser, not a link previewer). Nothing else.
    when 'delivery-opened' then actor = 'recipient' and target = 'deliveries' and row_count is null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    -- A link previewer (Discord drawing its card) loaded the page: not a person, so not an open.
    when 'delivery-preview-ignored' then actor = 'system' and target = 'deliveries' and row_count is null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    -- An answer on the page: which button, never a note's words. A later press is a replay and
    -- changes nothing.
    when 'delivery-acted' then actor = 'recipient' and target = 'deliveries' and row_count is null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    when 'delivery-acted-replay' then actor = 'recipient' and target = 'deliveries' and row_count is null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    -- Lee's own view of the page (the signed-in browser): logged, never counted as opened.
    when 'delivery-owner-view' then actor = 'owner' and target = 'deliveries' and row_count is null
      and num_nonnulls(event_id, placement, flag, proposal_id, before_value, after_value, status_code, refused_why, page_kind) = 0
    else false
  end
  and ((action = 'propose-refused') = (refused_why is not null))
  and ((action in ('page-sent', 'page-held', 'page-failed')) = (page_kind is not null))
  and ((action in ('delivery-made', 'delivery-sent', 'delivery-opened', 'delivery-preview-ignored',
                  'delivery-acted', 'delivery-acted-replay', 'delivery-owner-view')) = (delivery_id is not null))
  and ((action = 'delivery-sent') = (sent_to is not null))
  and ((action = 'delivery-sent') = (dry_run is not null))
  and ((action in ('delivery-acted', 'delivery-acted-replay')) = (answer is not null))
  -- The test mark goes only on a delivery's lines (lines from before migration nineteen have none).
  and (test is null or action like 'delivery-%')
);

drop function if exists read_flyer(bigint);
drop function if exists read_flyer_unchecked(bigint);

create or replace function read_unsorted_unchecked() returns json language plpgsql volatile security definer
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

drop trigger if exists flyers_keep on flyers;
drop table if exists flyers;
