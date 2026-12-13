-- Up Migration
-- Sent, opened, acted (lesson: does it land for them?).
--
-- Three facts about every delivery, each a line in the log. Sent already exists (delivery-sent).
-- New, all on target deliveries with the delivery's number and nothing else:
--   delivery-opened          (recipient) the page loaded, not in Lee's own browser and not a previewer
--   delivery-preview-ignored (system, a new actor) a link previewer such as Discordbot loaded it
--   delivery-acted           (recipient) Looks right or Fix this, first press: which one, in `answer`
--   delivery-acted-replay    (recipient) any later press: logged, changes nothing
-- At most one opened and one preview line per delivery per minute, so a reload loop can't fill the log.
--
-- The buttons are a door from outside: anyone holding the link can press them. An answer changes
-- nothing in the data: one row in delivery_answers (one per delivery, final) and one log line. No
-- event, proposal or placement can change. A Fix this note is stored only in delivery_answers and
-- read only by the status page (status_reader). It never goes in the log, and the worker's door has
-- no way to read it. The page's login (delivery_reader) gets exactly two new functions.

-- ─────────────────────────────────────────────────────────────
-- Answers
-- ─────────────────────────────────────────────────────────────
create table delivery_answers (
  delivery_id bigint primary key references deliveries(id) on delete restrict,
  answer      text not null check (answer in ('looks-right', 'fix-this')),
  -- Only with Fix this. Plain text from outside: data, never orders. Escaped wherever it's shown.
  note        text check (note is null or (char_length(note) between 1 and 500)),
  answered_at timestamptz not null default clock_timestamp(),
  check (answer = 'fix-this' or note is null)
);
create trigger delivery_answers_final before update or delete or truncate on delivery_answers
  for each statement execute function sorter_refuse_change();
alter table delivery_answers enable row level security;
revoke all on table delivery_answers from public, app_rw;

-- ─────────────────────────────────────────────────────────────
-- The log
-- ─────────────────────────────────────────────────────────────
alter table activity_log add column answer text check (answer in ('looks-right', 'fix-this'));

alter table activity_log drop constraint activity_log_actor_check;
alter table activity_log add constraint activity_log_actor_check
  check (actor in ('worker', 'owner', 'recipient', 'stranger', 'alarm', 'system'));

alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose',
                    'approve', 'reject', 'request-review', 'notify-failed',
                    'propose-duplicate', 'approve-replay', 'reject-replay',
                    'propose-refused',
                    'page-sent', 'page-held', 'page-failed',
                    'kill-switch-on', 'kill-switch-off', 'refused-kill-switch',
                    'delivery-made', 'delivery-sent',
                    'delivery-opened', 'delivery-preview-ignored', 'delivery-acted', 'delivery-acted-replay'));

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
    else false
  end
  and ((action = 'propose-refused') = (refused_why is not null))
  and ((action in ('page-sent', 'page-held', 'page-failed')) = (page_kind is not null))
  and ((action in ('delivery-made', 'delivery-sent', 'delivery-opened', 'delivery-preview-ignored',
                  'delivery-acted', 'delivery-acted-replay')) = (delivery_id is not null))
  and ((action = 'delivery-sent') = (sent_to is not null))
  and ((action = 'delivery-sent') = (dry_run is not null))
  and ((action in ('delivery-acted', 'delivery-acted-replay')) = (answer is not null))
);

-- ─────────────────────────────────────────────────────────────
-- The recipient's page (delivery_reader)
-- ─────────────────────────────────────────────────────────────

-- A load of the page: p_kind 'opened' or 'preview'. Answers {"result": "logged"}, {"result": "held"}
-- (a line of the same kind for this delivery in the last minute) or {"result": "not-found"}.
create function record_delivery_visit(p_token text, p_kind text) returns json
  language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  d_id bigint;
  act text;
begin
  if p_kind is null or p_kind not in ('opened', 'preview') then
    return json_build_object('result', 'refused');
  end if;
  if p_token is null or p_token !~ '^[A-Za-z0-9_-]{43}$' then
    return json_build_object('result', 'not-found');
  end if;
  select x.id into d_id from public.deliveries x where x.token = p_token;
  if not found then
    return json_build_object('result', 'not-found');
  end if;
  act := case p_kind when 'opened' then 'delivery-opened' else 'delivery-preview-ignored' end;
  -- One at a time per delivery, so two loads in the same instant can't both pass the check.
  perform pg_advisory_xact_lock(hashtext('delivery_visit'), d_id::integer);
  if exists (select 1 from public.activity_log l
             where l.action = act and l.delivery_id = d_id and l.at > clock_timestamp() - interval '1 minute') then
    return json_build_object('result', 'held');
  end if;
  insert into public.activity_log (actor, action, target, delivery_id)
  values (case p_kind when 'opened' then 'recipient' else 'system' end, act, 'deliveries', d_id);
  return json_build_object('result', 'logged');
end $$;

-- Looks right or Fix this. The first answer for a delivery is kept; any later press is a replay
-- that changes nothing. Answers {"result": "answered" | "replay", "delivery_id", "answer",
-- "answered_at"} (a replay gives the answer already kept), {"result": "not-found"} or
-- {"result": "refused", "why"}.
create function record_delivery_answer(p_token text, p_answer text, p_note text) returns json
  language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  d_id bigint;
  kept record;
  clean text;
begin
  if p_answer is null or p_answer not in ('looks-right', 'fix-this') then
    return json_build_object('result', 'refused', 'why', 'not-an-answer');
  end if;
  if p_token is null or p_token !~ '^[A-Za-z0-9_-]{43}$' then
    return json_build_object('result', 'not-found');
  end if;
  select x.id into d_id from public.deliveries x where x.token = p_token;
  if not found then
    return json_build_object('result', 'not-found');
  end if;
  clean := nullif(btrim(coalesce(p_note, '')), '');
  if p_answer <> 'fix-this' then
    clean := null; -- a note goes only with Fix this
  end if;
  if clean is not null and char_length(clean) > 500 then
    return json_build_object('result', 'refused', 'why', 'note-too-long');
  end if;
  perform pg_advisory_xact_lock(hashtext('delivery_answer'), d_id::integer);
  select a.answer, a.answered_at into kept from public.delivery_answers a where a.delivery_id = d_id;
  if found then
    insert into public.activity_log (actor, action, target, delivery_id, answer)
    values ('recipient', 'delivery-acted-replay', 'deliveries', d_id, p_answer);
    return json_build_object('result', 'replay', 'delivery_id', d_id,
                             'answer', kept.answer, 'answered_at', kept.answered_at);
  end if;
  insert into public.delivery_answers (delivery_id, answer, note) values (d_id, p_answer, clean)
  returning answered_at into kept;
  insert into public.activity_log (actor, action, target, delivery_id, answer)
  values ('recipient', 'delivery-acted', 'deliveries', d_id, p_answer);
  return json_build_object('result', 'answered', 'delivery_id', d_id,
                           'answer', p_answer, 'answered_at', kept.answered_at);
end $$;

create or replace function read_delivery(p_token text) returns json language plpgsql stable security definer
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
        'name', e.name, 'venue', e.venue,
        'event_date', e.event_date, 'start_time', e.start_time)
        order by di.placement, e.event_date nulls last, e.start_time nulls last, di.event_id)
      from public.delivery_items di join public.events e on e.id = di.event_id
      where di.delivery_id = d.id and di.placement <> 'leave-off'), '[]'::json),
    'left_off', (select count(*) from public.delivery_items di where di.delivery_id = d.id and di.placement = 'leave-off'),
    -- The answer already given, if any: which button and when. Never the note.
    'answer', (select json_build_object('answer', a.answer, 'answered_at', a.answered_at)
               from public.delivery_answers a where a.delivery_id = d.id));
end $$;

-- ─────────────────────────────────────────────────────────────
-- The status page (status_reader): each delivery's opens, previews, answer and note.
-- ─────────────────────────────────────────────────────────────
create or replace function read_deliveries() returns json language sql stable security definer
  set search_path = pg_catalog, public, pg_temp as $$
  select json_build_object(
    -- The funnel, over every delivery (not just the newest ten): how many have a sent line, how
    -- many were opened by a person, how many got an answer. Deliveries, not loads or taps.
    'funnel', (select json_build_object(
        'deliveries', count(*),
        'sent', count(*) filter (where exists (select 1 from public.activity_log l
                  where l.action = 'delivery-sent' and l.delivery_id = d.id)),
        'opened', count(*) filter (where exists (select 1 from public.activity_log l
                  where l.action = 'delivery-opened' and l.delivery_id = d.id)),
        'acted', count(*) filter (where exists (select 1 from public.delivery_answers a
                  where a.delivery_id = d.id)))
      from public.deliveries d),
    'waiting', (select count(*) from public.events e
                where e.placement is not null and e.source in ('sample', 'recipient')
                  and not exists (select 1 from public.delivery_items di where di.event_id = e.id)),
    'deliveries', coalesce((select json_agg(x order by x.id desc) from (
      select d.id, d.token, d.created_at,
        (select count(*) from public.delivery_items di where di.delivery_id = d.id) as count,
        (select count(*) from public.delivery_items di where di.delivery_id = d.id and di.placement <> 'leave-off') as listed,
        coalesce((select json_agg(json_build_object('at', l.at, 'sent_to', l.sent_to, 'dry_run', l.dry_run) order by l.id)
                  from public.activity_log l where l.action = 'delivery-sent' and l.delivery_id = d.id), '[]'::json) as sends,
        (select count(*) from public.activity_log l where l.action = 'delivery-opened' and l.delivery_id = d.id) as opens,
        (select max(l.at) from public.activity_log l where l.action = 'delivery-opened' and l.delivery_id = d.id) as last_opened_at,
        (select count(*) from public.activity_log l where l.action = 'delivery-preview-ignored' and l.delivery_id = d.id) as previews,
        (select count(*) from public.activity_log l where l.action = 'delivery-acted-replay' and l.delivery_id = d.id) as replays,
        (select json_build_object('answer', a.answer, 'note', a.note, 'answered_at', a.answered_at)
           from public.delivery_answers a where a.delivery_id = d.id) as answer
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
      'dry_run', l.dry_run,
      'answer', l.answer
    ) order by l.id desc), '[]'::json)
  from (select * from public.activity_log order by id desc limit 50) l;
$$;

revoke all on function record_delivery_visit(text, text), record_delivery_answer(text, text, text)
  from public, app_rw;
grant execute on function record_delivery_visit(text, text), record_delivery_answer(text, text, text)
  to delivery_reader;

-- Down Migration

-- Fails on purpose once any of the new lines exists (log lines can't be deleted).
revoke all on function record_delivery_visit(text, text), record_delivery_answer(text, text, text)
  from delivery_reader;
drop function if exists record_delivery_answer(text, text, text);
drop function if exists record_delivery_visit(text, text);

create or replace function read_delivery(p_token text) returns json language plpgsql stable security definer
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
        'name', e.name, 'venue', e.venue,
        'event_date', e.event_date, 'start_time', e.start_time)
        order by di.placement, e.event_date nulls last, e.start_time nulls last, di.event_id)
      from public.delivery_items di join public.events e on e.id = di.event_id
      where di.delivery_id = d.id and di.placement <> 'leave-off'), '[]'::json),
    'left_off', (select count(*) from public.delivery_items di where di.delivery_id = d.id and di.placement = 'leave-off'));
end $$;

create or replace function read_deliveries() returns json language sql stable security definer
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

alter table activity_log drop constraint activity_log_action_check;
alter table activity_log add constraint activity_log_action_check
  check (action in ('read-unsorted', 'door-refused', 'load-events', 'propose',
                    'approve', 'reject', 'request-review', 'notify-failed',
                    'propose-duplicate', 'approve-replay', 'reject-replay',
                    'propose-refused',
                    'page-sent', 'page-held', 'page-failed',
                    'kill-switch-on', 'kill-switch-off', 'refused-kill-switch',
                    'delivery-made', 'delivery-sent'));

alter table activity_log drop constraint activity_log_actor_check;
alter table activity_log add constraint activity_log_actor_check
  check (actor in ('worker', 'owner', 'recipient', 'stranger', 'alarm'));

alter table activity_log drop column answer;
drop table if exists delivery_answers;
