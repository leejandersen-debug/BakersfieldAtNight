-- Up Migration
-- Test deliveries, Lee's own views, and Fix this needs words (lesson: does it land? Your turn).
--
-- A delivery can be marked test (deliveries.test, set by make_delivery(true), final like the rest).
-- Every log line about a delivery carries its mark in activity_log.test, so a test is plain in the
-- log. A test delivery shows what's approved without using it up: an event goes into a real
-- delivery once (unique among real deliveries' items), and into any number of test deliveries.
-- Nothing marked test (events) can get into any delivery, test or not: the items guard is unchanged.
--
-- Lee's own visits to the page are now a line of their own, delivery-owner-view (actor owner),
-- never counted as opened. At most one per delivery per minute, like opens and previews.
--
-- Fix this must carry words: a first Fix this without a note is refused, and the table says so.

-- ─────────────────────────────────────────────────────────────
-- The test mark
-- ─────────────────────────────────────────────────────────────
alter table deliveries add column test boolean not null default false;
alter table delivery_items add column test boolean not null default false;
alter table delivery_items drop constraint delivery_items_event_id_key;
-- Once per real delivery; test deliveries may repeat an event.
create unique index delivery_items_event_once on delivery_items (event_id) where not test;
alter table activity_log add column test boolean;

alter table delivery_answers add constraint delivery_answers_fix_needs_words
  check (answer <> 'fix-this' or note is not null);

-- ─────────────────────────────────────────────────────────────
-- The log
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

-- ─────────────────────────────────────────────────────────────
-- Lee's side (status_approver)
-- ─────────────────────────────────────────────────────────────
drop function make_delivery();

-- Gathers every approved event not marked test and not yet in a real delivery. p_test makes a test
-- delivery: same events, marked test, and they stay waiting for the next real one.
-- Answers {"result": "made", "delivery_id", "count", "listed", "left_off", "test"} or {"result": "nothing"}.
create function make_delivery(p_test boolean) returns json language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  new_id bigint;
  n integer;
  n_listed integer;
  is_test boolean := coalesce(p_test, false);
begin
  perform pg_advisory_xact_lock(hashtext('make_delivery'));
  select count(*), count(*) filter (where e.placement <> 'leave-off') into n, n_listed
    from public.events e
    where e.placement is not null and e.source in ('sample', 'recipient')
      and not exists (select 1 from public.delivery_items di where di.event_id = e.id and not di.test);
  if n = 0 then
    return json_build_object('result', 'nothing');
  end if;
  insert into public.deliveries (token, test)
  values (rtrim(translate(encode(public.gen_random_bytes(32), 'base64'), '+/', '-_'), '='), is_test)
  returning id into new_id;
  -- The line that picks the records. Marked sample or recipient only: never test.
  insert into public.delivery_items (delivery_id, event_id, placement, test)
    select new_id, e.id, e.placement, is_test
    from public.events e
    where e.placement is not null and e.source in ('sample', 'recipient')
      and not exists (select 1 from public.delivery_items di where di.event_id = e.id and not di.test);
  insert into public.activity_log (actor, action, target, row_count, delivery_id, test)
  values ('owner', 'delivery-made', 'deliveries', n, new_id, is_test);
  return json_build_object('result', 'made', 'delivery_id', new_id, 'count', n,
                           'listed', n_listed, 'left_off', n - n_listed, 'test', is_test);
end $$;

create or replace function mark_delivery_sent(p_delivery_id bigint, p_sent_to text) returns json
  language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  stamp timestamptz;
  is_test boolean;
begin
  if p_sent_to is null or p_sent_to not in ('#maria-delivery', 'own-inbox', 'local-outbox') then
    return json_build_object('result', 'refused', 'why', 'That isn''t a place a delivery can go.');
  end if;
  select d.test into is_test from public.deliveries d where d.id = p_delivery_id;
  if not found then
    return json_build_object('result', 'refused', 'why', 'No such delivery.');
  end if;
  insert into public.activity_log (actor, action, target, delivery_id, sent_to, dry_run, test)
  values ('owner', 'delivery-sent', 'deliveries', p_delivery_id, p_sent_to, true, is_test)
  returning at into stamp;
  return json_build_object('result', 'logged', 'at', stamp);
end $$;

-- ─────────────────────────────────────────────────────────────
-- The recipient's page (delivery_reader)
-- ─────────────────────────────────────────────────────────────

-- A load of the page: p_kind 'opened', 'preview' or 'owner' (Lee's signed-in browser).
create or replace function record_delivery_visit(p_token text, p_kind text) returns json
  language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  d record;
  act text;
begin
  if p_kind is null or p_kind not in ('opened', 'preview', 'owner') then
    return json_build_object('result', 'refused');
  end if;
  if p_token is null or p_token !~ '^[A-Za-z0-9_-]{43}$' then
    return json_build_object('result', 'not-found');
  end if;
  select x.id, x.test into d from public.deliveries x where x.token = p_token;
  if not found then
    return json_build_object('result', 'not-found');
  end if;
  act := case p_kind when 'opened' then 'delivery-opened' when 'preview' then 'delivery-preview-ignored'
                     else 'delivery-owner-view' end;
  perform pg_advisory_xact_lock(hashtext('delivery_visit'), d.id::integer);
  if exists (select 1 from public.activity_log l
             where l.action = act and l.delivery_id = d.id and l.at > clock_timestamp() - interval '1 minute') then
    return json_build_object('result', 'held');
  end if;
  insert into public.activity_log (actor, action, target, delivery_id, test)
  values (case p_kind when 'opened' then 'recipient' when 'preview' then 'system' else 'owner' end,
          act, 'deliveries', d.id, d.test);
  return json_build_object('result', 'logged');
end $$;

-- Looks right or Fix this (which needs words). First answer kept; later presses are replays.
create or replace function record_delivery_answer(p_token text, p_answer text, p_note text) returns json
  language plpgsql volatile security definer
  set search_path = pg_catalog, public, pg_temp as $$
declare
  d record;
  kept record;
  clean text;
begin
  if p_answer is null or p_answer not in ('looks-right', 'fix-this') then
    return json_build_object('result', 'refused', 'why', 'not-an-answer');
  end if;
  if p_token is null or p_token !~ '^[A-Za-z0-9_-]{43}$' then
    return json_build_object('result', 'not-found');
  end if;
  select x.id, x.test into d from public.deliveries x where x.token = p_token;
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
  perform pg_advisory_xact_lock(hashtext('delivery_answer'), d.id::integer);
  select a.answer, a.answered_at into kept from public.delivery_answers a where a.delivery_id = d.id;
  if found then
    -- A replay changes nothing, so a later press is logged whatever it carried.
    insert into public.activity_log (actor, action, target, delivery_id, answer, test)
    values ('recipient', 'delivery-acted-replay', 'deliveries', d.id, p_answer, d.test);
    return json_build_object('result', 'replay', 'delivery_id', d.id,
                             'answer', kept.answer, 'answered_at', kept.answered_at, 'test', d.test);
  end if;
  if p_answer = 'fix-this' and clean is null then
    return json_build_object('result', 'refused', 'why', 'note-missing');
  end if;
  insert into public.delivery_answers (delivery_id, answer, note) values (d.id, p_answer, clean)
  returning answered_at into kept;
  insert into public.activity_log (actor, action, target, delivery_id, answer, test)
  values ('recipient', 'delivery-acted', 'deliveries', d.id, p_answer, d.test);
  return json_build_object('result', 'answered', 'delivery_id', d.id,
                           'answer', p_answer, 'answered_at', kept.answered_at, 'test', d.test);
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
    'test', (select x.test from public.deliveries x where x.id = d.id),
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
-- The status page (status_reader)
-- ─────────────────────────────────────────────────────────────
create or replace function read_deliveries() returns json language sql stable security definer
  set search_path = pg_catalog, public, pg_temp as $$
  select json_build_object(
    -- The funnel, over every delivery: deliveries, not loads or taps. Tests counted apart too.
    'funnel', (select json_build_object(
        'deliveries', count(*),
        'test', count(*) filter (where d.test),
        'sent', count(*) filter (where exists (select 1 from public.activity_log l
                  where l.action = 'delivery-sent' and l.delivery_id = d.id)),
        'opened', count(*) filter (where exists (select 1 from public.activity_log l
                  where l.action = 'delivery-opened' and l.delivery_id = d.id)),
        'acted', count(*) filter (where exists (select 1 from public.delivery_answers a
                  where a.delivery_id = d.id)))
      from public.deliveries d),
    -- The Fix this queue: every note, newest first. Text from outside, for Lee only.
    'notes', coalesce((select json_agg(json_build_object('delivery_id', a.delivery_id, 'note', a.note,
                        'answered_at', a.answered_at, 'test', d.test) order by a.answered_at desc)
                       from public.delivery_answers a join public.deliveries d on d.id = a.delivery_id
                       where a.answer = 'fix-this'), '[]'::json),
    'waiting', (select count(*) from public.events e
                where e.placement is not null and e.source in ('sample', 'recipient')
                  and not exists (select 1 from public.delivery_items di where di.event_id = e.id and not di.test)),
    'deliveries', coalesce((select json_agg(x order by x.id desc) from (
      select d.id, d.token, d.created_at, d.test,
        (select count(*) from public.delivery_items di where di.delivery_id = d.id) as count,
        (select count(*) from public.delivery_items di where di.delivery_id = d.id and di.placement <> 'leave-off') as listed,
        coalesce((select json_agg(json_build_object('at', l.at, 'sent_to', l.sent_to, 'dry_run', l.dry_run) order by l.id)
                  from public.activity_log l where l.action = 'delivery-sent' and l.delivery_id = d.id), '[]'::json) as sends,
        (select count(*) from public.activity_log l where l.action = 'delivery-opened' and l.delivery_id = d.id) as opens,
        (select max(l.at) from public.activity_log l where l.action = 'delivery-opened' and l.delivery_id = d.id) as last_opened_at,
        (select count(*) from public.activity_log l where l.action = 'delivery-preview-ignored' and l.delivery_id = d.id) as previews,
        (select count(*) from public.activity_log l where l.action = 'delivery-owner-view' and l.delivery_id = d.id) as owner_views,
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
      'answer', l.answer,
      'test', l.test
    ) order by l.id desc), '[]'::json)
  from (select * from public.activity_log order by id desc limit 50) l;
$$;

revoke all on function make_delivery(boolean) from public, app_rw;
grant execute on function make_delivery(boolean) to status_approver;

-- Down Migration

-- Fails on purpose once a test delivery or an owner-view line exists (neither can be deleted).
drop function if exists make_delivery(boolean);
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
revoke all on function make_delivery() from public, app_rw;
grant execute on function make_delivery() to status_approver;

create or replace function mark_delivery_sent(p_delivery_id bigint, p_sent_to text) returns json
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

create or replace function record_delivery_visit(p_token text, p_kind text) returns json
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

create or replace function record_delivery_answer(p_token text, p_answer text, p_note text) returns json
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

alter table delivery_answers drop constraint delivery_answers_fix_needs_words;
alter table activity_log drop column test;
drop index delivery_items_event_once;
alter table delivery_items add constraint delivery_items_event_id_key unique (event_id);
alter table delivery_items drop column test;
alter table deliveries drop column test;
