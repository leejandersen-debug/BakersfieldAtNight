-- Up Migration
-- A test delivery shows every approved event not marked test, including events already sent in a
-- real delivery. It never uses them up and never counts as delivered, so reusing them is safe, and
-- there is always something to try the page with (a fresh link for a test or a viva).
-- A real delivery is unchanged: everything approved since the last real one.
-- Nothing marked test (events) still gets into any delivery: the items guard is unchanged.

create or replace function make_delivery(p_test boolean) returns json language plpgsql volatile security definer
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
      and (is_test or not exists (select 1 from public.delivery_items di where di.event_id = e.id and not di.test));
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
      and (is_test or not exists (select 1 from public.delivery_items di where di.event_id = e.id and not di.test));
  insert into public.activity_log (actor, action, target, row_count, delivery_id, test)
  values ('owner', 'delivery-made', 'deliveries', n, new_id, is_test);
  return json_build_object('result', 'made', 'delivery_id', new_id, 'count', n,
                           'listed', n_listed, 'left_off', n - n_listed, 'test', is_test);
end $$;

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
    -- What a test delivery would show: every approved event not marked test, delivered or not.
    'testable', (select count(*) from public.events e
                 where e.placement is not null and e.source in ('sample', 'recipient')),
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

-- Down Migration

create or replace function make_delivery(p_test boolean) returns json language plpgsql volatile security definer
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
