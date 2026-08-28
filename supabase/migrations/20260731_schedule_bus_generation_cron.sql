-- Keep a rolling six-month passenger schedule window automatically.
-- The job runs at 02:00 UTC on the first day of every other month.

CREATE EXTENSION IF NOT EXISTS pg_cron;
CREATE SCHEMA IF NOT EXISTS private;

CREATE OR REPLACE FUNCTION private.generate_bus_schedules_for_maintenance(p_days integer DEFAULT 180)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  inserted_count integer;
  days_to_generate integer := least(greatest(coalesce(p_days, 180), 1), 366);
BEGIN
  WITH route_times AS (
    SELECT
      r.origin,
      r.destination,
      r.base_rate_fcfa,
      r.estimated_hours,
      lower(trim(r.departure_days)) AS departure_days,
      time_parts.parts
    FROM public.routes AS r
    CROSS JOIN LATERAL regexp_match(
      lower(trim(r.departure_time)),
      '^([1-9]|1[0-2])(?::([0-5][0-9]))?\s*(am|pm)$'
    ) AS time_parts(parts)
    WHERE r.active = true
      AND r.departure_days IS NOT NULL
      AND trim(r.departure_days) <> ''
      AND r.departure_time IS NOT NULL
      AND r.base_rate_fcfa IS NOT NULL
      AND r.estimated_hours IS NOT NULL
      AND r.estimated_hours > 0
  ), schedule_candidates AS (
    SELECT
      route.origin,
      route.destination,
      route.base_rate_fcfa,
      route.estimated_hours,
      dates.service_day::date + make_time(
        (route.parts[1]::integer % 12) + CASE WHEN route.parts[3] = 'pm' THEN 12 ELSE 0 END,
        coalesce(route.parts[2], '0')::integer,
        0
      ) AS departure_at
    FROM route_times AS route
    CROSS JOIN generate_series(
      current_date,
      current_date + (days_to_generate - 1),
      interval '1 day'
    ) AS dates(service_day)
    WHERE route.departure_days LIKE '%' || lower(to_char(dates.service_day::date, 'FMDay')) || '%'
  ), inserted AS (
    INSERT INTO public.bus_schedules (
      origin, destination, departure_time, arrival_time,
      base_fare_fcfa, available_seats, status
    )
    SELECT
      candidate.origin,
      candidate.destination,
      candidate.departure_at,
      candidate.departure_at + make_interval(hours => candidate.estimated_hours),
      candidate.base_rate_fcfa,
      48,
      'scheduled'
    FROM schedule_candidates AS candidate
    WHERE candidate.departure_at > localtimestamp
      AND NOT EXISTS (
        SELECT 1
        FROM public.bus_schedules AS existing
        WHERE existing.origin = candidate.origin
          AND existing.destination = candidate.destination
          AND existing.departure_time = candidate.departure_at
      )
    RETURNING id
  )
  SELECT count(*)::integer INTO inserted_count FROM inserted;

  RETURN inserted_count;
END;
$$;

REVOKE ALL ON FUNCTION private.generate_bus_schedules_for_maintenance(integer) FROM PUBLIC;

DO $$
DECLARE
  existing_job record;
BEGIN
  FOR existing_job IN
    SELECT jobid FROM cron.job WHERE jobname = 'afriquecon-refresh-bus-schedules'
  LOOP
    PERFORM cron.unschedule(existing_job.jobid);
  END LOOP;
END;
$$;

SELECT cron.schedule(
  'afriquecon-refresh-bus-schedules',
  '0 2 1 */2 *',
  $$SELECT private.generate_bus_schedules_for_maintenance(180);$$
);

-- Populate the initial six-month window immediately as part of setup.
SELECT private.generate_bus_schedules_for_maintenance(180);
