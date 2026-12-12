-- Up Migration
-- Deliveries (lesson: the first delivery, a dry run).
--
-- A delivery gathers every event Lee approved since the last delivery, leaving out anything marked
-- test, and gets one long random link (its token). The recipient's page reads one delivery by its
-- token and nothing else, through its own login (delivery_login → delivery_reader), which can do
-- that one thing. It never uses the status page's login, which can approve.
--
-- Nothing marked test can get in, twice over: make_delivery() picks only events marked sample or
-- recipient, and a trigger on delivery_items refuses a test event whatever put it there.
-- Each event goes out once (delivery_items.event_id is unique), so "since the last one" is simply
-- "approved and not yet delivered". Leave-offs go in too (so they don't come back) and are shown
-- only as a count.
--
-- New log lines (owner, target deliveries): delivery-made (row_count = how many events) and
-- delivery-sent (where the link went, and dry_run, which is always true for now). The token never
-- goes in the log.

-- ─────────────────────────────────────────────────────────────
-- Tables
-- ─────────────────────────────────────────────────────────────
create table deliveries (
  id          bigint generated always as identity primary key,
  -- 32 random bytes, base64url without padding: 43 characters. Made by make_delivery() only.
  token       text not null unique check (token ~ '^[A-Za-z0-9_-]{43}$'),
  created_at  timestamptz not null default clock_timestamp()
);

create table delivery_items (
  delivery_id bigint not null references deliveries(id) on delete restrict,
  event_id    bigint not null unique references events(id) on delete restrict,
  placement   text not null check (placement in ('highlight', 'regular-listing', 'leave-off')),
  primary key (delivery_id, event_id)
);

-- The guard: only an approved event that isn't marked test, with its own final placement.
create function delivery_items_guard() returns trigger language plpgsql
  set search_path = pg_catalog, public, pg_temp as $$
declare
  ev record;
begin
  select e.source, e.placement into ev from public.events e where e.id = new.event_id;
  if not found then
    raise exception 'No such event';
  end if;
  if ev.source is distinct from 'sample' and ev.source is distinct from 'recipient' then
    raise exception 'Only events marked sample or recipient can be delivered';
  end if;
  if ev.placement is null or ev.placement <> new.placement then
    raise exception 'Only an approved placement can be delivered';
  end if;
  return new;
end $$;
create trigger delivery_items_guard before insert on delivery_items
  for each row execute function delivery_items_guard();

-- A delivery is final: no updates, no deletes (statement-level, like the other tables).
create trigger deliveries_final before update or delete or truncate on deliveries
  for each statement execute function sorter_refuse_change();
create trigger delivery_items_final before update or delete or truncate on delivery_items
  for each statement execute function sorter_refuse_change();

alter table deliveries enable row level security;
alter table delivery_items enable row level security;
revoke all on table deliveries, delivery_items from public, app_rw;
revoke all on sequence deliveries_id_seq from public, app_rw;
revoke all on function delivery_items_guard() from public, app_rw;

-- ─────────────────────────────────────────────────────────────
-- The log
-- ─────────────────────────────────────────────────────────────
alter table activity_log add column delivery_id bigint references deliveries(id) on delete restrict;
alter table activity_log add column sent_to text
  check (sent_to in ('#maria-delivery', 'own-inbox', 'local-outbox'));
alter table activity_log add column dry_run boolean;

alter table activity_log drop constraint activity_log_target_check;
alter table activity_log add constraint activity_log_target_check
  check (target in ('events', 'door', 'proposals', 'discord', 'settings', 'deliveries'));

alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose',
                    'approve', 'reject', 'request-review', 'notify-failed',
                    'propose-duplicate', 'approve-replay', 'reject-replay',
                    'propose-refused',
                    'page-sent', 'page-held', 'page-failed',
                    'kill-switch-on', 'kill-switch-off', 'refused-kill-switch',
                    'delivery-made', 'delivery-sent'));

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
    else false
  end
  and ((action = 'propose-refused') = (refused_why is not null))
  and ((action in ('page-sent', 'page-held', 'page-failed')) = (page_kind is not null))
  and ((action in ('delivery-made', 'delivery-sent')) = (delivery_id is not null))
  and ((action = 'delivery-sent') = (sent_to is not null))
  and ((action = 'delivery-sent') = (dry_run is not null))
);

-- ─────────────────────────────────────────────────────────────
-- Lee's side (status_approver)
-- ─────────────────────────────────────────────────────────────

-- Gathers every approved event not marked test and not yet delivered into one new delivery.
-- Answers {"result": "made", "delivery_id", "count", "listed", "left_off"} or {"result": "nothing"}
-- (no empty delivery is made). One at a time: two presses can't split or repeat events.
create function make_delivery() returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  new_id bigint;
  n integer;
  n_listed integer;
begin
  -- One at a time, so the count below and the insert see the same events.
  perform pg_advisory_xact_lock(hashtext('make_delivery'));
  select count(*), count(*) filter (where e.placement <> 'leave-off') into n, n_listed
    from public.events e
    where e.placement is not null and e.source in ('sample', 'recipient')
      and not exists (select 1 from public.delivery_items di where di.event_id = e.id);
  if n = 0 then
    return json_build_object('result', 'nothing');
  end if;
  insert into public.deliveries (token)
  values (rtrim(translate(encode(public.gen_random_bytes(32), 'base64'), '+/', '-_'), '='))
  returning id into new_id;
  -- The line that picks the records. Marked sample or recipient only: never test.
  insert into public.delivery_items (delivery_id, event_id, placement)
    select new_id, e.id, e.placement
    from public.events e
    where e.placement is not null and e.source in ('sample', 'recipient')
      and not exists (select 1 from public.delivery_items di where di.event_id = e.id);
  insert into public.activity_log (actor, action, target, row_count, delivery_id)
  values ('owner', 'delivery-made', 'deliveries', n, new_id);
  return json_build_object('result', 'made', 'delivery_id', new_id, 'count', n,
                           'listed', n_listed, 'left_off', n - n_listed);
end $$;

-- Records where a delivery's link went. Always a dry run for now. A repeat is logged again,
-- because each one is a real post or a real email.
-- Answers {"result": "logged", "at"} or {"result": "refused", "why"}.
create function mark_delivery_sent(p_delivery_id bigint, p_sent_to text) returns json
  language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  stamp timestamptz;
begin
  if p_sent_to is null or p_sent_to not in ('#maria-delivery', 'own-inbox', 'local-outbox') then
    return json_build_object('result', 'refused', 'why', 'That isn''t a place a delivery can go.');
  end if;
  if not exists (select 1 from public.deliveries d where d.id = p_delivery_id) then
    return json_build_object('result', 'refused', 'why', 'No such delivery.');
  end if;
  insert into public.activity_log (actor, action, target, delivery_id, sent_to, dry_run)
  values ('owner', 'delivery-sent', 'deliveries', p_delivery_id, p_sent_to, true)
  returning at into stamp;
  return json_build_object('result', 'logged', 'at', stamp);
end $$;

-- ─────────────────────────────────────────────────────────────
-- The status page (status_reader): the newest deliveries with their links and sends, and how
-- many approved events are waiting for the next one. Behind the status key only.
-- ─────────────────────────────────────────────────────────────
create function read_deliveries() returns json language sql stable security definer
  set search_path = pg_catalog, public, pg_temp as $$
  select json_build_object(
    'waiting', (select count(*) from public.events e
                where e.placement is not null and e.source in ('sample', 'recipient')
                  and not exists (select 1 from public.delivery_items di where di.event_id = e.id)),
    'deliveries', coalesce((select json_agg(x order by x.id desc) from (
      select d.id, d.token, d.created_at,
        (select count(*) from public.delivery_items di where di.delivery_id = d.id) as count,
        (select count(*) from public.delivery_items di where di.delivery_id = d.id and di.placement <> 'leave-off') as listed,
        coalesce((select json_agg(json_build_object('at', l.at, 'sent_to', l.sent_to, 'dry_run', l.dry_run) order by l.id)
                  from public.activity_log l where l.action = 'delivery-sent' and l.delivery_id = d.id), '[]'::json) as sends
      from public.deliveries d order by d.id desc limit 10) x), '[]'::json));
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
      'page_kind', l.page_kind,
      'delivery_id', l.delivery_id,
      'sent_to', l.sent_to,
      'dry_run', l.dry_run
    ) order by l.id desc), '[]'::json)
  from (select * from public.activity_log order by id desc limit 50) l;
$$;

-- ─────────────────────────────────────────────────────────────
-- The recipient's page (delivery_reader): one delivery by its token, and nothing else.
-- Each event is named the way the log names it (its number) with its placement, date and start
-- time. Never its name, venue or listing text. Leave-offs only as a count.
-- Answers null for a token that doesn't match exactly (the page says "not found").
-- ─────────────────────────────────────────────────────────────
create role delivery_reader nologin noinherit;
create role delivery_login nologin noinherit;
grant delivery_reader to delivery_login with inherit false, set true;

create function read_delivery(p_token text) returns json language plpgsql stable security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  d record;
begin
  if p_token is null or p_token !~ '^[A-Za-z0-9_-]{43}$' then
    return null;
  end if;
  select x.id, x.created_at into d from public.deliveries x where x.token = p_token;
  if not found then
    return null;
  end if;
  return json_build_object(
    'delivery_id', d.id,
    'created_at', d.created_at,
    'items', coalesce((select json_agg(json_build_object(
        'event_id', di.event_id, 'placement', di.placement,
        'event_date', e.event_date, 'start_time', e.start_time)
        order by di.placement, e.event_date nulls last, e.start_time nulls last, di.event_id)
      from public.delivery_items di join public.events e on e.id = di.event_id
      where di.delivery_id = d.id and di.placement <> 'leave-off'), '[]'::json),
    'left_off', (select count(*) from public.delivery_items di where di.delivery_id = d.id and di.placement = 'leave-off'));
end $$;

revoke all on function make_delivery(), mark_delivery_sent(bigint, text), read_deliveries(),
  read_delivery(text) from public, app_rw;
grant execute on function make_delivery(), mark_delivery_sent(bigint, text) to status_approver;
grant execute on function read_deliveries() to status_reader;
grant usage on schema public to delivery_reader;
grant execute on function read_delivery(text) to delivery_reader;

-- Down Migration

-- Fails on purpose once any delivery line exists (log lines can't be deleted).
revoke all on function read_delivery(text) from delivery_reader;
revoke usage on schema public from delivery_reader;
drop function if exists read_delivery(text);
drop role if exists delivery_login;
drop role if exists delivery_reader;
drop function if exists read_deliveries();
drop function if exists mark_delivery_sent(bigint, text);
drop function if exists make_delivery();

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

alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose',
                    'approve', 'reject', 'request-review', 'notify-failed',
                    'propose-duplicate', 'approve-replay', 'reject-replay',
                    'propose-refused',
                    'page-sent', 'page-held', 'page-failed',
                    'kill-switch-on', 'kill-switch-off', 'refused-kill-switch'));
alter table activity_log drop constraint activity_log_target_check;
alter table activity_log add constraint activity_log_target_check
  check (target in ('events', 'door', 'proposals', 'discord', 'settings'));
alter table activity_log drop column dry_run;
alter table activity_log drop column sent_to;
alter table activity_log drop column delivery_id;

drop table if exists delivery_items;
drop table if exists deliveries;
drop function if exists delivery_items_guard();
