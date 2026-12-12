-- Up Migration
-- The recipient's page shows each event's name and venue too (Lee, 2026-12-12), the way the
-- reference build's page shows a vendor's name: names, never contents. The listing text stays out.
-- Only read_delivery() changes: same input, same role, two more fields per event. The log, the
-- status page and Discord still name events by number only.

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

-- Down Migration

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
        'event_date', e.event_date, 'start_time', e.start_time)
        order by di.placement, e.event_date nulls last, e.start_time nulls last, di.event_id)
      from public.delivery_items di join public.events e on e.id = di.event_id
      where di.delivery_id = d.id and di.placement <> 'leave-off'), '[]'::json),
    'left_off', (select count(*) from public.delivery_items di where di.delivery_id = d.id and di.placement = 'leave-off'));
end $$;
