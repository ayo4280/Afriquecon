-- =====================================================================
-- AFRIQUE-CON PLC / AFRIQUECON — CONSOLIDATED DATABASE SCHEMA (SNAPSHOT)
-- =====================================================================
-- Generated: 2026-08-07
--
-- This file is a single-file SNAPSHOT of the current, final-state schema,
-- reconstructed by reading:
--   1. supabase/archive/manual-sql/ (the original hand-run setup files —
--      only the parts that are still relied upon by later migrations were
--      carried forward; see notes throughout), and
--   2. every file in supabase/migrations/, applied in chronological order,
--      folding in every later ALTER / CREATE OR REPLACE / DROP so that only
--      the FINAL definition of each object appears below.
--
-- It is meant to let you stand up a byte-for-byte equivalent schema on a
-- fresh empty Supabase/Postgres database in one shot. It is NOT itself a
-- migration and should not be added to supabase/migrations/.
--
-- supabase/migrations/ remains the source of truth for all future
-- incremental schema changes. When it evolves, this snapshot should be
-- regenerated, not hand-edited to drift from the migration history.
--
-- Deliberately EXCLUDED (operational, not schema):
--   - Pure data seed/backfill/generation scripts (route + bus schedule
--     seeding, mock data, one-off DML repairs). See the bottom of this
--     header for the full list of excluded migrations.
--   - Supabase Vault secret values themselves (telegram_bot_token,
--     telegram_admin_chat_id, brevo_api_key, brevo_sender_email, app_url)
--     must be configured separately via the Supabase Dashboard > Vault.
--     Several SECURITY DEFINER functions below read them at runtime.
-- =====================================================================


-- =====================================================================
-- 1. EXTENSIONS
-- =====================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;   -- gen_random_uuid()
CREATE EXTENSION IF NOT EXISTS pg_net;     -- net.http_post() for Telegram/Brevo webhooks
CREATE EXTENSION IF NOT EXISTS pg_cron;    -- scheduled bus-schedule regeneration

-- Supabase Vault (vault.decrypted_secrets) is a Supabase-managed extension,
-- enabled by default on Supabase projects. The following secrets must be
-- populated there for notification functions to operate:
--   telegram_bot_token, telegram_admin_chat_id, brevo_api_key,
--   brevo_sender_email (optional), app_url (optional)

-- Private schema used for internal, non-public-facing maintenance routines
-- (e.g. the scheduled bus-schedule generator).
CREATE SCHEMA IF NOT EXISTS private;


-- =====================================================================
-- 2. TABLES
-- =====================================================================

-- ---------------------------------------------------------------------
-- 2.1 PROFILES (extends auth.users)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.profiles (
  id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  email TEXT,
  phone TEXT,
  telegram_id TEXT,
  full_name TEXT,
  country TEXT,                 -- 'NG' or 'CM'
  auth_provider TEXT,           -- 'email', 'google'
  user_type TEXT DEFAULT 'passenger',
  notification_channel TEXT DEFAULT 'telegram',
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- ---------------------------------------------------------------------
-- 2.2 AGENCIES (branches / offices — public reference data)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.agencies (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  country TEXT NOT NULL,
  city TEXT NOT NULL,
  name TEXT,
  address TEXT,
  phone TEXT,
  email TEXT,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL
);

-- ---------------------------------------------------------------------
-- 2.3 ROUTES (master data — public read)
-- departure_days / departure_time were added later to drive automatic
-- bus-schedule generation (see private.generate_bus_schedules_for_maintenance
-- and public.generate_bus_schedules below).
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.routes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  origin TEXT NOT NULL,
  origin_code TEXT,
  destination TEXT NOT NULL,
  destination_code TEXT,
  base_rate_fcfa DECIMAL(10,2) NOT NULL,
  estimated_hours INTEGER,
  active BOOLEAN DEFAULT TRUE,
  created_at TIMESTAMP DEFAULT NOW(),
  departure_days TEXT,          -- e.g. 'Tuesdays and Fridays'
  departure_time TEXT           -- e.g. '7am', '6:30pm'
);

-- ---------------------------------------------------------------------
-- 2.4 BUS FLEET
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.buses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  bus_number TEXT UNIQUE NOT NULL,
  registration_plate TEXT UNIQUE NOT NULL,
  capacity INTEGER DEFAULT 48,
  condition TEXT DEFAULT 'operational',
  features TEXT[] DEFAULT '{"wifi","ac","reclining_seats"}',
  last_maintenance TIMESTAMP,
  active BOOLEAN DEFAULT TRUE,
  created_at TIMESTAMP DEFAULT NOW()
);

-- ---------------------------------------------------------------------
-- 2.5 BUS SCHEDULES
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.bus_schedules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  bus_id UUID REFERENCES public.buses(id),
  origin TEXT NOT NULL,
  destination TEXT NOT NULL,
  departure_time TIMESTAMP NOT NULL,
  arrival_time TIMESTAMP WITH TIME ZONE NOT NULL,
  base_fare_fcfa DECIMAL(10,2) NOT NULL,
  base_fare_fcfa_non_nigerian DECIMAL(10,2) NOT NULL DEFAULT 0,
  status TEXT DEFAULT 'scheduled',
  available_seats INTEGER DEFAULT 48,
  created_at TIMESTAMP DEFAULT NOW()
);

-- ---------------------------------------------------------------------
-- 2.6 PASSENGER TICKETS
-- schedule_id is TEXT (originally UUID, widened to support mock/text IDs).
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.passenger_tickets (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  ticket_id TEXT UNIQUE NOT NULL,
  schedule_id TEXT,
  user_id UUID REFERENCES auth.users(id),
  passenger_name TEXT NOT NULL,
  passenger_email TEXT,
  passenger_phone TEXT,
  passenger_telegram_id TEXT,
  id_type TEXT,
  id_number TEXT,
  seat_number TEXT NOT NULL,
  ticket_type TEXT,
  is_nigerian BOOLEAN DEFAULT TRUE,
  base_fare_fcfa DECIMAL(10,2) NOT NULL,
  discount_fcfa DECIMAL(10,2) DEFAULT 0,
  luggage_fee_fcfa DECIMAL(10,2) DEFAULT 0,
  discount_percent DECIMAL(5,2) DEFAULT 0,
  total_fcfa DECIMAL(10,2) NOT NULL,
  final_price_fcfa DECIMAL(10,2),   -- legacy pre-total_fcfa column, retained for compatibility
  payment_status TEXT DEFAULT 'pending',
  ticket_status TEXT DEFAULT 'confirmed',
  check_in_time TIMESTAMP,
  reminder_24h_sent BOOLEAN DEFAULT FALSE,
  reminder_2h_sent BOOLEAN DEFAULT FALSE,
  reservation_expires_at TIMESTAMPTZ,   -- 15-minute seat hold, cleared once paid
  payment_reference TEXT,
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- ---------------------------------------------------------------------
-- 2.7 CARGO BOOKINGS
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.cargo_bookings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  booking_id TEXT UNIQUE NOT NULL,
  user_id UUID REFERENCES auth.users(id),
  quote_id TEXT,
  origin TEXT NOT NULL,
  destination TEXT NOT NULL,
  weight_kg DECIMAL(8,2) NOT NULL,
  cargo_type TEXT,
  is_express BOOLEAN DEFAULT FALSE,
  base_rate_fcfa DECIMAL(10,2) NOT NULL,
  surcharges_fcfa DECIMAL(10,2) DEFAULT 0,
  total_fcfa DECIMAL(10,2) NOT NULL,
  currency_used TEXT DEFAULT 'FCFA',
  customer_name TEXT NOT NULL,
  customer_email TEXT NOT NULL,
  customer_phone TEXT NOT NULL,
  customer_telegram_id TEXT,
  recipient_name TEXT NOT NULL,
  recipient_phone TEXT NOT NULL,
  delivery_address TEXT NOT NULL,
  booking_date TIMESTAMP DEFAULT NOW(),
  scheduled_pickup TIMESTAMP,
  estimated_delivery TIMESTAMP,
  actual_delivery TIMESTAMP,
  status TEXT DEFAULT 'pending',
  payment_status TEXT DEFAULT 'pending',
  payment_reference TEXT,
  approval_requested_at TIMESTAMPTZ,   -- set when a 100kg+/Express quote needs manager approval
  approved_at TIMESTAMPTZ,
  approved_by TEXT,
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- Express cargo (< 50kg fast-track) is capped at 50kg. Added NOT VALID so it
-- only applies going forward without failing on any pre-existing rows.
ALTER TABLE public.cargo_bookings
  DROP CONSTRAINT IF EXISTS cargo_bookings_express_weight_limit;
ALTER TABLE public.cargo_bookings
  ADD CONSTRAINT cargo_bookings_express_weight_limit
  CHECK (coalesce(is_express, false) = false OR weight_kg <= 50)
  NOT VALID;

-- ---------------------------------------------------------------------
-- 2.8 CARGO STATUS HISTORY
-- NOTE: this table has policies (see section 6) but RLS itself is never
-- enabled on it anywhere in the migration history — carried forward as-is
-- to match the actual current database state. Flag for review.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.cargo_status_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  booking_id UUID REFERENCES public.cargo_bookings(id) ON DELETE CASCADE,
  status TEXT NOT NULL,
  location TEXT,
  notes TEXT,
  telegram_sent BOOLEAN DEFAULT FALSE,
  timestamp TIMESTAMP DEFAULT NOW(),
  updated_by TEXT
);

-- ---------------------------------------------------------------------
-- 2.9 SEAT INVENTORY
-- Legacy per-seat tracking table. Live seat holds are now primarily
-- managed via passenger_tickets (reservation_expires_at + the unique
-- schedule/seat index) and bus_schedules.available_seats. Retained
-- because nothing ever dropped it.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.seat_inventory (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  schedule_id UUID REFERENCES public.bus_schedules(id) ON DELETE CASCADE,
  seat_number TEXT NOT NULL,
  status TEXT DEFAULT 'available',
  ticket_id UUID REFERENCES public.passenger_tickets(id),
  last_updated TIMESTAMP DEFAULT NOW()
);

-- ---------------------------------------------------------------------
-- 2.10 TELEGRAM MESSAGE LOG
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.telegram_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID REFERENCES auth.users(id),
  telegram_id TEXT NOT NULL,
  message_type TEXT,
  reference_id TEXT,
  message_text TEXT,
  sent_at TIMESTAMP DEFAULT NOW(),
  delivery_confirmed BOOLEAN DEFAULT FALSE,
  response_received BOOLEAN DEFAULT FALSE
);

-- ---------------------------------------------------------------------
-- 2.11 TELEGRAM USERNAME -> CHAT ID MAPPING
-- Written only by the service-role Telegram webhook; never publicly
-- readable/writable (see RLS section — all client-facing policies were
-- deliberately removed).
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.telegram_users (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  username TEXT UNIQUE NOT NULL,
  chat_id BIGINT UNIQUE NOT NULL,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- ---------------------------------------------------------------------
-- 2.12 ADMIN USERS (staff / role directory)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.admin_users (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  email TEXT UNIQUE NOT NULL,
  full_name TEXT NOT NULL,
  role TEXT NOT NULL,        -- 'agent' | 'manager' | 'super_admin'
  branch TEXT,
  active BOOLEAN DEFAULT TRUE,
  created_at TIMESTAMP DEFAULT NOW()
);

-- ---------------------------------------------------------------------
-- 2.13 PAYMENTS (verified payment-provider workflow)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reference text UNIQUE NOT NULL,
  provider text NOT NULL CHECK (provider IN ('paystack', 'flutterwave')),
  booking_type text NOT NULL CHECK (booking_type IN ('cargo', 'passenger')),
  user_id uuid NOT NULL REFERENCES auth.users(id),
  amount numeric(12,2) NOT NULL CHECK (amount >= 0),
  currency text NOT NULL CHECK (currency IN ('NGN', 'XAF')),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'paid', 'failed')),
  provider_transaction_id text,
  verified_at timestamptz,
  provider_payload jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
-- Records are created/updated only by service-role Edge Functions; there is
-- deliberately no client INSERT or UPDATE policy.

-- ---------------------------------------------------------------------
-- 2.14 AI RATE LIMITS (public AI assistant quota guard)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.ai_rate_limits (
  key text PRIMARY KEY,
  window_started_at timestamptz NOT NULL DEFAULT now(),
  request_count integer NOT NULL DEFAULT 0
);

-- ---------------------------------------------------------------------
-- 2.15 TICKET SCAN LOGS (staff verification audit trail)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.ticket_scan_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ticket_id text NOT NULL,
  scanned_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  result text NOT NULL CHECK (result IN ('valid', 'invalid')),
  reason text,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);


-- =====================================================================
-- 3. INDEXES
-- =====================================================================

CREATE UNIQUE INDEX IF NOT EXISTS passenger_tickets_schedule_seat_unique
  ON public.passenger_tickets (schedule_id, seat_number);

CREATE INDEX IF NOT EXISTS passenger_tickets_pending_hold_idx
  ON public.passenger_tickets (reservation_expires_at)
  WHERE payment_status = 'pending';

CREATE INDEX IF NOT EXISTS passenger_tickets_payment_reference_idx
  ON public.passenger_tickets (payment_reference);

CREATE UNIQUE INDEX IF NOT EXISTS cargo_bookings_payment_reference_key
  ON public.cargo_bookings (payment_reference)
  WHERE payment_reference IS NOT NULL;

CREATE INDEX IF NOT EXISTS ticket_scan_logs_ticket_id_idx
  ON public.ticket_scan_logs (ticket_id, created_at DESC);


-- =====================================================================
-- 4. FUNCTIONS
-- (final definitions only — every CREATE OR REPLACE that superseded an
-- earlier version has already been folded in)
-- =====================================================================

-- ---------------------------------------------------------------------
-- 4.1 Auto-create a profile row whenever a new auth user signs up.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.profiles (id, email, full_name, phone, country, telegram_id)
  VALUES (
    NEW.id,
    NEW.email,
    NEW.raw_user_meta_data->>'full_name',
    NEW.raw_user_meta_data->>'phone',
    NEW.raw_user_meta_data->>'country',
    NEW.raw_user_meta_data->>'telegram_id'
  )
  ON CONFLICT (id) DO NOTHING;
  RETURN NEW;
END;
$$;

-- ---------------------------------------------------------------------
-- 4.2 Atomically decrement available seats on a schedule.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.decrement_available_seats(schedule_id_param UUID, seats_to_book INT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE public.bus_schedules
  SET available_seats = available_seats - seats_to_book
  WHERE id = schedule_id_param AND available_seats >= seats_to_book;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Not enough available seats or schedule not found';
  END IF;
END;
$$;

-- ---------------------------------------------------------------------
-- 4.3 Role-based admin helpers (replace hard-coded admin email lists).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.current_admin_role()
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT role
  FROM public.admin_users
  WHERE lower(email) = lower(coalesce(auth.jwt() ->> 'email', ''))
    AND active = true
    AND role IN ('agent', 'manager', 'super_admin')
  LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.has_admin_role(allowed_roles text[])
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT coalesce(public.current_admin_role() = ANY(allowed_roles), false);
$$;

REVOKE ALL ON FUNCTION public.current_admin_role() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.has_admin_role(text[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.current_admin_role() TO authenticated;
GRANT EXECUTE ON FUNCTION public.has_admin_role(text[]) TO authenticated;

-- ---------------------------------------------------------------------
-- 4.4 Telegram identifier resolution (numeric chat ID or @username).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.resolve_telegram_chat_id(identifier text)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  cleaned_identifier text;
  resolved_chat_id bigint;
BEGIN
  cleaned_identifier := nullif(trim(identifier), '');
  IF cleaned_identifier IS NULL THEN
    RETURN NULL;
  END IF;

  IF cleaned_identifier ~ '^-?[0-9]+$' THEN
    BEGIN
      RETURN cleaned_identifier::bigint;
    EXCEPTION WHEN numeric_value_out_of_range THEN
      RETURN NULL;
    END;
  END IF;

  SELECT chat_id
  INTO resolved_chat_id
  FROM public.telegram_users
  WHERE lower(username) = lower(ltrim(cleaned_identifier, '@'))
  LIMIT 1;

  RETURN resolved_chat_id;
END;
$$;

REVOKE ALL ON FUNCTION public.resolve_telegram_chat_id(text) FROM PUBLIC;

-- ---------------------------------------------------------------------
-- 4.5 Fan a Telegram message out to every configured admin chat ID.
-- Vault secret `telegram_admin_chat_id` holds one or more numeric chat
-- IDs, separated by commas or semicolons.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.notify_telegram_admins(
  p_api_url text,
  p_message text,
  p_parse_mode text DEFAULT NULL,
  p_timeout_ms integer DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, vault
AS $$
DECLARE
  raw_ids text;
  chat_id text;
  body jsonb;
BEGIN
  SELECT decrypted_secret INTO raw_ids
  FROM vault.decrypted_secrets
  WHERE name = 'telegram_admin_chat_id'
  LIMIT 1;

  IF raw_ids IS NULL OR btrim(raw_ids) = '' THEN
    RETURN;
  END IF;

  FOREACH chat_id IN ARRAY regexp_split_to_array(raw_ids, '\s*[,;]\s*')
  LOOP
    chat_id := btrim(chat_id);
    CONTINUE WHEN chat_id = '' OR chat_id !~ '^-?[0-9]+$';

    body := jsonb_build_object('chat_id', chat_id, 'text', p_message);
    IF p_parse_mode IS NOT NULL THEN
      body := body || jsonb_build_object('parse_mode', p_parse_mode);
    END IF;

    PERFORM net.http_post(
      url := p_api_url,
      headers := '{"Content-Type":"application/json"}'::jsonb,
      body := body,
      timeout_milliseconds := coalesce(p_timeout_ms, 5000)
    );
  END LOOP;
END;
$$;

REVOKE ALL ON FUNCTION public.notify_telegram_admins(text, text, text, integer) FROM PUBLIC;

-- ---------------------------------------------------------------------
-- 4.6 Telegram payment-confirmation notifier (passenger_tickets / cargo_bookings).
-- Notifies every configured admin chat ID plus the customer, once, when a
-- booking transitions to payment_status = 'paid'.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.notify_telegram()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, vault
AS $$
DECLARE
  bot_token text;
  api_url text;
  msg text;
  new_row jsonb;
  raw_telegram_id text;
  customer_chat_id bigint;
BEGIN
  IF NEW.payment_status IS DISTINCT FROM 'paid'
     OR OLD.payment_status IS NOT DISTINCT FROM 'paid' THEN
    RETURN NEW;
  END IF;

  SELECT decrypted_secret INTO bot_token
  FROM vault.decrypted_secrets
  WHERE name = 'telegram_bot_token'
  LIMIT 1;
  IF bot_token IS NULL OR btrim(bot_token) = '' THEN
    RETURN NEW;
  END IF;

  api_url := 'https://api.telegram.org/bot' || btrim(bot_token) || '/sendMessage';
  new_row := to_jsonb(NEW);

  IF TG_TABLE_NAME = 'passenger_tickets' THEN
    msg := 'New Ticket Booked!' || E'\n' ||
      'Passenger: ' || coalesce(new_row->>'passenger_name', 'Unknown') || E'\n' ||
      'Seat: ' || coalesce(new_row->>'seat_number', 'N/A') || E'\n' ||
      'Type: ' || coalesce(new_row->>'ticket_type', 'standard') || E'\n' ||
      'Amount: ' || coalesce(new_row->>'total_fcfa', '0') || ' FCFA' || E'\n' ||
      'Ticket ID: ' || coalesce(new_row->>'ticket_id', 'N/A');
    raw_telegram_id := new_row->>'passenger_telegram_id';
  ELSIF TG_TABLE_NAME = 'cargo_bookings' THEN
    msg := 'New Cargo Shipment!' || E'\n' ||
      'Sender: ' || coalesce(new_row->>'customer_name', 'Unknown') || E'\n' ||
      'Route: ' || coalesce(new_row->>'origin', '?') || ' -> ' || coalesce(new_row->>'destination', '?') || E'\n' ||
      'Weight: ' || coalesce(new_row->>'weight_kg', '0') || ' kg' || E'\n' ||
      'Amount: ' || coalesce(new_row->>'total_fcfa', '0') || ' FCFA' || E'\n' ||
      'Booking ID: ' || coalesce(new_row->>'booking_id', 'N/A');
    raw_telegram_id := new_row->>'customer_telegram_id';
  ELSE
    RETURN NEW;
  END IF;

  -- Every configured admin gets this, regardless of customer contact info.
  PERFORM public.notify_telegram_admins(api_url, msg, 'Markdown');

  customer_chat_id := public.resolve_telegram_chat_id(raw_telegram_id);
  IF customer_chat_id IS NOT NULL THEN
    PERFORM net.http_post(
      url := api_url,
      headers := '{"Content-Type":"application/json"}'::jsonb,
      body := jsonb_build_object(
        'chat_id', customer_chat_id,
        'text', 'Your booking is confirmed.' || E'\n\n' || msg,
        'parse_mode', 'Markdown'
      )
    );
  END IF;

  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'notify_telegram failed: %', sqlerrm;
  RETURN NEW;
END;
$$;

-- ---------------------------------------------------------------------
-- 4.7 Brevo payment-confirmation email (Afriquecon-branded, includes an
-- e-ticket link for passenger tickets).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.notify_email_brevo()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, vault
AS $$
DECLARE
  brevo_api_key text;
  sender_email text;
  app_url text;
  customer_email text;
  email_subject text;
  email_html text;
  eticket_url text;
BEGIN
  IF NEW.payment_status IS DISTINCT FROM 'paid'
     OR OLD.payment_status IS NOT DISTINCT FROM 'paid' THEN
    RETURN NEW;
  END IF;

  SELECT decrypted_secret INTO brevo_api_key
  FROM vault.decrypted_secrets WHERE name = 'brevo_api_key' LIMIT 1;

  SELECT decrypted_secret INTO sender_email
  FROM vault.decrypted_secrets WHERE name = 'brevo_sender_email' LIMIT 1;

  SELECT decrypted_secret INTO app_url
  FROM vault.decrypted_secrets WHERE name = 'app_url' LIMIT 1;

  sender_email := COALESCE(NULLIF(sender_email, ''), 'noreply@afriquecon.com');
  app_url := rtrim(COALESCE(NULLIF(app_url, ''), 'https://www.afriquecon.com'), '/');

  IF brevo_api_key IS NULL THEN
    RAISE WARNING 'notify_email_brevo: brevo_api_key not found in Vault';
    RETURN NEW;
  END IF;

  IF TG_TABLE_NAME = 'passenger_tickets' THEN
    SELECT email INTO customer_email FROM auth.users WHERE id = NEW.user_id;
    IF customer_email IS NULL THEN RETURN NEW; END IF;

    eticket_url := app_url || '/ticket/' || NEW.ticket_id;
    email_subject := 'Afriquecon: Your Ticket is Confirmed! (TKT: ' || NEW.ticket_id || ')';
    email_html := '<div style="font-family:sans-serif;max-width:600px;margin:0 auto">'
      || '<h2 style="color:#0ea5e9">Ticket Confirmed!</h2>'
      || '<p>Hello <strong>' || COALESCE(NEW.passenger_name, 'Passenger') || '</strong>,</p>'
      || '<p>Your payment of <strong>' || NEW.total_fcfa || ' FCFA</strong> was successful.</p>'
      || '<p><strong>Ticket ID:</strong> ' || NEW.ticket_id || '</p>'
      || '<p><a href="' || eticket_url || '" style="display:inline-block;background:#f59e0b;color:#0A1628;padding:12px 18px;border-radius:8px;text-decoration:none;font-weight:bold">Open your e-ticket and QR code</a></p>'
      || '<p>Save or print the e-ticket and present the QR code at boarding. If the QR code is unavailable, staff can verify the Ticket ID manually.</p>'
      || '<p>Thank you for traveling with Afriquecon!</p></div>';
  ELSIF TG_TABLE_NAME = 'cargo_bookings' THEN
    customer_email := NEW.customer_email;
    IF customer_email IS NULL THEN RETURN NEW; END IF;

    email_subject := 'Afriquecon: Cargo Shipment Booked! (ID: ' || NEW.booking_id || ')';
    email_html := '<div style="font-family:sans-serif;max-width:600px;margin:0 auto">'
      || '<h2 style="color:#0ea5e9">Shipment Confirmed!</h2>'
      || '<p>Hello <strong>' || COALESCE(NEW.customer_name, 'Sender') || '</strong>,</p>'
      || '<p>Your payment of <strong>' || NEW.total_fcfa || ' FCFA</strong> was successful.</p>'
      || '<p><strong>Tracking ID:</strong> ' || NEW.booking_id || '</p>'
      || '<p><strong>Route:</strong> ' || NEW.origin || ' to ' || NEW.destination || '</p>'
      || '<p><strong>Weight:</strong> ' || NEW.weight_kg || ' kg</p>'
      || '<p>Thank you for choosing Afriquecon!</p></div>';
  ELSE
    RETURN NEW;
  END IF;

  PERFORM net.http_post(
    url := 'https://api.brevo.com/v3/smtp/email',
    headers := jsonb_build_object(
      'api-key', brevo_api_key,
      'accept', 'application/json',
      'content-type', 'application/json'
    ),
    body := jsonb_build_object(
      'sender', jsonb_build_object('name', 'Afriquecon', 'email', sender_email),
      'to', jsonb_build_array(jsonb_build_object('email', customer_email)),
      'subject', email_subject,
      'htmlContent', email_html
    )
  );

  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION public.notify_email_brevo() IS
  'Sends Afriquecon-branded payment confirmations; passenger emails include a direct e-ticket/QR link.';

-- ---------------------------------------------------------------------
-- 4.8 Cargo status-change Telegram notification (customer + admin).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.notify_cargo_status_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, vault
AS $$
DECLARE
  shipment record;
  bot_token text;
  admin_chat_id text;
  customer_chat_id bigint;
  api_url text;
  message text;
BEGIN
  SELECT booking_id, origin, destination, customer_telegram_id
  INTO shipment
  FROM public.cargo_bookings
  WHERE id = NEW.booking_id;
  IF shipment IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT decrypted_secret INTO bot_token
  FROM vault.decrypted_secrets WHERE name = 'telegram_bot_token' LIMIT 1;
  IF bot_token IS NULL THEN
    RETURN NEW;
  END IF;

  api_url := 'https://api.telegram.org/bot' || bot_token || '/sendMessage';
  message := 'Shipment update' || E'\n\n' ||
    'Tracking ID: ' || shipment.booking_id || E'\n' ||
    'Route: ' || shipment.origin || ' -> ' || shipment.destination || E'\n' ||
    'Status: ' || replace(initcap(replace(NEW.status, '_', ' ')), '_', ' ') ||
    CASE WHEN NEW.location IS NOT NULL AND NEW.location <> '' THEN E'\nLocation: ' || NEW.location ELSE '' END ||
    CASE WHEN NEW.notes IS NOT NULL AND NEW.notes <> '' THEN E'\nDetails: ' || NEW.notes ELSE '' END;

  customer_chat_id := public.resolve_telegram_chat_id(shipment.customer_telegram_id);
  IF customer_chat_id IS NOT NULL THEN
    PERFORM net.http_post(
      url := api_url,
      headers := '{"Content-Type":"application/json"}'::jsonb,
      body := jsonb_build_object('chat_id', customer_chat_id, 'text', message)
    );
  END IF;

  SELECT decrypted_secret INTO admin_chat_id
  FROM vault.decrypted_secrets WHERE name = 'telegram_admin_chat_id' LIMIT 1;
  IF admin_chat_id IS NOT NULL THEN
    PERFORM net.http_post(
      url := api_url,
      headers := '{"Content-Type":"application/json"}'::jsonb,
      body := jsonb_build_object('chat_id', admin_chat_id, 'text', message)
    );
  END IF;

  RETURN NEW;
END;
$$;

-- ---------------------------------------------------------------------
-- 4.9 Companion customer notifier covering numeric Telegram chat IDs and
-- username-case differences (avoids duplicating notify_telegram's exact
-- username-match notification).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.notify_customer_telegram_by_identifier()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, vault
AS $$
DECLARE
  raw_identifier text;
  mapped_username text;
  customer_chat_id bigint;
  bot_token text;
  api_url text;
  message text;
BEGIN
  IF NEW.payment_status IS DISTINCT FROM 'paid'
     OR OLD.payment_status = 'paid' THEN
    RETURN NEW;
  END IF;

  IF TG_TABLE_NAME = 'cargo_bookings' THEN
    raw_identifier := NEW.customer_telegram_id;
    message := 'Your cargo booking is confirmed.' || E'\n\n' ||
      'Booking ID: ' || coalesce(NEW.booking_id, 'N/A') || E'\n' ||
      'Route: ' || coalesce(NEW.origin, '?') || ' -> ' || coalesce(NEW.destination, '?') || E'\n' ||
      'Amount: ' || coalesce(NEW.total_fcfa::text, '0') || ' FCFA';
  ELSIF TG_TABLE_NAME = 'passenger_tickets' THEN
    raw_identifier := NEW.passenger_telegram_id;
    message := 'Your passenger ticket is confirmed.' || E'\n\n' ||
      'Ticket ID: ' || coalesce(NEW.ticket_id, 'N/A') || E'\n' ||
      'Seat: ' || coalesce(NEW.seat_number, 'N/A') || E'\n' ||
      'Amount: ' || coalesce(NEW.total_fcfa::text, '0') || ' FCFA';
  ELSE
    RETURN NEW;
  END IF;

  raw_identifier := nullif(trim(raw_identifier), '');
  IF raw_identifier IS NULL THEN
    RETURN NEW;
  END IF;

  IF raw_identifier !~ '^-?[0-9]+$' THEN
    SELECT username
    INTO mapped_username
    FROM public.telegram_users
    WHERE lower(username) = lower(ltrim(raw_identifier, '@'))
    LIMIT 1;

    IF mapped_username = ltrim(raw_identifier, '@') THEN
      RETURN NEW;
    END IF;
  END IF;

  customer_chat_id := public.resolve_telegram_chat_id(raw_identifier);
  IF customer_chat_id IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT decrypted_secret
  INTO bot_token
  FROM vault.decrypted_secrets
  WHERE name = 'telegram_bot_token'
  LIMIT 1;
  IF bot_token IS NULL THEN
    RETURN NEW;
  END IF;

  api_url := 'https://api.telegram.org/bot' || bot_token || '/sendMessage';
  PERFORM net.http_post(
    url := api_url,
    headers := '{"Content-Type":"application/json"}'::jsonb,
    body := jsonb_build_object('chat_id', customer_chat_id, 'text', message)
  );

  RETURN NEW;
END;
$$;

-- ---------------------------------------------------------------------
-- 4.10 Large-cargo (100kg+) management approval alert.
-- NOTE: the function is retained (never dropped) but its trigger was
-- intentionally removed in 20260720_use_edge_function_for_large_cargo_alerts —
-- management alerts are now sent by an authenticated Edge Function
-- immediately after a booking is saved, not by this DB trigger. See
-- section 5 for the corresponding (absent) trigger.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.notify_management_large_cargo_request()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, vault
AS $$
DECLARE
  bot_token text;
  admin_chat_id bigint;
  app_url text;
  api_url text;
  message text;
BEGIN
  IF NEW.weight_kg < 100 OR coalesce(NEW.total_fcfa, 0) > 0 THEN
    RETURN NEW;
  END IF;

  SELECT decrypted_secret INTO bot_token
  FROM vault.decrypted_secrets WHERE name = 'telegram_bot_token' LIMIT 1;

  BEGIN
    SELECT nullif(trim(decrypted_secret), '')::bigint INTO admin_chat_id
    FROM vault.decrypted_secrets WHERE name = 'telegram_admin_chat_id' LIMIT 1;
  EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range THEN
    RETURN NEW;
  END;

  SELECT decrypted_secret INTO app_url
  FROM vault.decrypted_secrets WHERE name = 'app_url' LIMIT 1;

  IF bot_token IS NULL OR admin_chat_id IS NULL THEN
    RETURN NEW;
  END IF;

  app_url := coalesce(nullif(rtrim(app_url, '/'), ''), 'https://www.afriquecon.com');
  api_url := 'https://api.telegram.org/bot' || bot_token || '/sendMessage';
  message := 'Large cargo approval required' || E'\n\n' ||
    'Booking: ' || NEW.booking_id || E'\n' ||
    'Route: ' || NEW.origin || ' -> ' || NEW.destination || E'\n' ||
    'Weight: ' || NEW.weight_kg || ' kg' || E'\n' ||
    'Customer: ' || NEW.customer_name || E'\n' ||
    'Phone: ' || NEW.customer_phone || E'\n\n' ||
    'Open the dashboard to set the negotiated price and confirm: ' || app_url || '/admin';

  PERFORM net.http_post(
    url := api_url,
    headers := '{"Content-Type":"application/json"}'::jsonb,
    body := jsonb_build_object('chat_id', admin_chat_id, 'text', message),
    timeout_milliseconds := 15000
  );

  UPDATE public.cargo_bookings
  SET approval_requested_at = coalesce(approval_requested_at, now())
  WHERE id = NEW.id;

  RETURN NEW;
END;
$$;

-- ---------------------------------------------------------------------
-- 4.11 Customer notification + secure payment link once a manager
-- approves a negotiated large-cargo (100kg+) or Express cargo quote.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.notify_customer_large_cargo_approved()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, vault
AS $$
DECLARE
  bot_token text;
  customer_chat_id bigint;
  api_url text;
  app_url text;
  payment_url text;
  telegram_message text;
  brevo_api_key text;
  sender_email text;
  email_subject text;
  email_html text;
BEGIN
  -- Only approval-required cargo should receive this message, once, when it
  -- moves to confirmed with a negotiated amount.
  IF NOT (coalesce(NEW.is_express, false) OR coalesce(NEW.weight_kg, 0) >= 100)
     OR NEW.status IS DISTINCT FROM 'confirmed'
     OR OLD.status = 'confirmed'
     OR coalesce(NEW.total_fcfa, 0) <= 0 THEN
    RETURN NEW;
  END IF;

  UPDATE public.cargo_bookings
  SET approved_at = coalesce(approved_at, now()),
      approved_by = coalesce(approved_by, current_setting('request.jwt.claim.email', true))
  WHERE id = NEW.id;

  SELECT decrypted_secret INTO app_url
  FROM vault.decrypted_secrets WHERE name = 'app_url' LIMIT 1;
  app_url := coalesce(nullif(rtrim(app_url, '/'), ''), 'https://www.afriquecon.com');
  payment_url := app_url || '/cargo/pay/' || NEW.booking_id;

  telegram_message := 'Your Afriquecon cargo quote has been approved.' || E'\n\n' ||
    'Booking: ' || NEW.booking_id || E'\n' ||
    'Route: ' || NEW.origin || ' -> ' || NEW.destination || E'\n' ||
    'Negotiated price: ' || NEW.total_fcfa || ' FCFA' || E'\n\n' ||
    'Pay securely here: ' || payment_url;

  SELECT decrypted_secret INTO bot_token
  FROM vault.decrypted_secrets WHERE name = 'telegram_bot_token' LIMIT 1;
  customer_chat_id := public.resolve_telegram_chat_id(NEW.customer_telegram_id);
  IF bot_token IS NOT NULL AND customer_chat_id IS NOT NULL THEN
    api_url := 'https://api.telegram.org/bot' || bot_token || '/sendMessage';
    PERFORM net.http_post(
      url := api_url,
      headers := '{"Content-Type":"application/json"}'::jsonb,
      body := jsonb_build_object('chat_id', customer_chat_id, 'text', telegram_message),
      timeout_milliseconds := 15000
    );
  END IF;

  SELECT decrypted_secret INTO brevo_api_key
  FROM vault.decrypted_secrets WHERE name = 'brevo_api_key' LIMIT 1;
  SELECT decrypted_secret INTO sender_email
  FROM vault.decrypted_secrets WHERE name = 'brevo_sender_email' LIMIT 1;
  IF brevo_api_key IS NOT NULL AND nullif(NEW.customer_email, '') IS NOT NULL THEN
    sender_email := coalesce(nullif(sender_email, ''), 'asodiya99@gmail.com');
    email_subject := 'Afriquecon: Pay your approved cargo quote (' || NEW.booking_id || ')';
    email_html := '<div style="font-family:Arial,sans-serif;max-width:600px;margin:auto"><h2>Your cargo quote is approved</h2><p>Your negotiated price is <strong>' || NEW.total_fcfa || ' FCFA</strong>.</p><p><a href="' || payment_url || '">Pay your approved quote securely</a></p></div>';
    PERFORM net.http_post(
      url := 'https://api.brevo.com/v3/smtp/email',
      headers := jsonb_build_object('api-key', brevo_api_key, 'accept', 'application/json', 'content-type', 'application/json'),
      body := jsonb_build_object('sender', jsonb_build_object('name', 'Afriquecon', 'email', sender_email), 'to', jsonb_build_array(jsonb_build_object('email', NEW.customer_email)), 'subject', email_subject, 'htmlContent', email_html),
      timeout_milliseconds := 15000
    );
  END IF;

  RETURN NEW;
END;
$$;

-- ---------------------------------------------------------------------
-- 4.12 Enforce Express cargo rules server-side (50kg cap, zeroed pricing
-- pending manual negotiation).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.enforce_express_cargo_on_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF coalesce(NEW.is_express, false) THEN
    IF NEW.weight_kg > 50 THEN
      RAISE EXCEPTION 'Express cargo weight cannot exceed 50kg.';
    END IF;

    NEW.base_rate_fcfa := 0;
    NEW.total_fcfa := 0;
    NEW.status := 'pending';
    NEW.payment_status := 'pending';
  END IF;

  RETURN NEW;
END;
$$;

-- ---------------------------------------------------------------------
-- 4.13 Public cargo tracking RPC. Exposes only non-sensitive fields —
-- no payment_status, names, or status notes — so it is safe to grant to
-- anon.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.track_cargo_shipment(p_booking_id text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  cargo_data record;
  logs_data jsonb;
BEGIN
  SELECT id, booking_id, origin, destination, weight_kg, cargo_type, status, created_at
  INTO cargo_data
  FROM public.cargo_bookings
  WHERE upper(booking_id) = upper(trim(p_booking_id))
  LIMIT 1;

  IF cargo_data IS NULL THEN
    RETURN '[]'::jsonb;
  END IF;

  SELECT coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', log.id,
        'status', log.status,
        'location', log.location,
        'timestamp', log.timestamp
      )
      ORDER BY log.timestamp ASC
    ),
    '[]'::jsonb
  )
  INTO logs_data
  FROM public.cargo_status_log AS log
  WHERE log.booking_id = cargo_data.id;

  RETURN jsonb_build_array(
    jsonb_build_object(
      'booking_id', cargo_data.booking_id,
      'origin', cargo_data.origin,
      'destination', cargo_data.destination,
      'weight_kg', cargo_data.weight_kg,
      'cargo_type', cargo_data.cargo_type,
      'status', cargo_data.status,
      'created_at', cargo_data.created_at,
      'logs', logs_data
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.track_cargo_shipment(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.track_cargo_shipment(text) TO anon, authenticated;

-- ---------------------------------------------------------------------
-- 4.14 Atomically complete a provider-verified payment across payments +
-- the related cargo/passenger booking row.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.complete_verified_payment(
  p_payment_id uuid,
  p_reference text,
  p_booking_type text,
  p_provider_transaction_id text,
  p_provider_payload jsonb
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_booking_type text;
  v_payment_status text;
  v_rows integer;
BEGIN
  SELECT booking_type, status
  INTO v_booking_type, v_payment_status
  FROM public.payments
  WHERE id = p_payment_id AND reference = p_reference
  FOR UPDATE;

  IF NOT FOUND OR v_booking_type IS DISTINCT FROM p_booking_type THEN
    RAISE EXCEPTION 'Payment record does not match the verified payment';
  END IF;

  IF v_booking_type = 'cargo' THEN
    UPDATE public.cargo_bookings
    SET payment_status = 'paid'
    WHERE payment_reference = p_reference;
  ELSIF v_booking_type = 'passenger' THEN
    UPDATE public.passenger_tickets
    SET payment_status = 'paid', reservation_expires_at = null
    WHERE payment_reference = p_reference;
  ELSE
    RAISE EXCEPTION 'Unsupported booking type: %', v_booking_type;
  END IF;

  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    RAISE EXCEPTION 'No booking or ticket found for verified payment';
  END IF;

  IF v_payment_status <> 'paid' THEN
    UPDATE public.payments
    SET status = 'paid',
        provider_transaction_id = p_provider_transaction_id,
        provider_payload = p_provider_payload,
        verified_at = now(),
        updated_at = now()
    WHERE id = p_payment_id;
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.complete_verified_payment(uuid, text, text, text, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.complete_verified_payment(uuid, text, text, text, jsonb) TO service_role;

-- ---------------------------------------------------------------------
-- 4.15 AI assistant rate limiting.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.consume_ai_rate_limit(
  p_key text,
  p_limit integer DEFAULT 10,
  p_window_seconds integer DEFAULT 600
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  current_window timestamptz;
  current_count integer;
BEGIN
  IF p_key IS NULL OR p_key = '' OR p_limit < 1 OR p_window_seconds < 1 THEN
    RETURN false;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext(p_key));
  SELECT window_started_at, request_count
    INTO current_window, current_count
    FROM public.ai_rate_limits
   WHERE key = p_key
   FOR UPDATE;

  IF NOT FOUND OR current_window + make_interval(secs => p_window_seconds) <= now() THEN
    INSERT INTO public.ai_rate_limits(key, window_started_at, request_count)
    VALUES (p_key, now(), 1)
    ON CONFLICT (key) DO UPDATE
      SET window_started_at = excluded.window_started_at,
          request_count = excluded.request_count;
    RETURN true;
  END IF;

  IF current_count >= p_limit THEN
    RETURN false;
  END IF;

  UPDATE public.ai_rate_limits
     SET request_count = current_count + 1
   WHERE key = p_key;
  RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION public.consume_ai_rate_limit(text, integer, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.consume_ai_rate_limit(text, integer, integer) TO service_role;

-- ---------------------------------------------------------------------
-- 4.16 On-demand bus-schedule generator, callable by super admins from
-- the admin dashboard.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.generate_bus_schedules(p_days integer DEFAULT 180)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  inserted_count integer;
  days_to_generate integer := least(greatest(coalesce(p_days, 180), 1), 366);
BEGIN
  IF NOT public.has_admin_role(ARRAY['super_admin']) THEN
    RAISE EXCEPTION 'Only super administrators can generate schedules';
  END IF;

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

REVOKE ALL ON FUNCTION public.generate_bus_schedules(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.generate_bus_schedules(integer) TO authenticated;

-- ---------------------------------------------------------------------
-- 4.17 Internal maintenance version of the generator, invoked only by the
-- scheduled pg_cron job (section 7) — no admin-role check needed since it
-- is never exposed to client roles.
-- ---------------------------------------------------------------------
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


-- =====================================================================
-- 5. TRIGGERS
-- =====================================================================

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

DROP TRIGGER IF EXISTS trg_notify_email_ticket ON public.passenger_tickets;
CREATE TRIGGER trg_notify_email_ticket
  AFTER UPDATE ON public.passenger_tickets
  FOR EACH ROW EXECUTE FUNCTION public.notify_email_brevo();

DROP TRIGGER IF EXISTS trg_notify_email_cargo ON public.cargo_bookings;
CREATE TRIGGER trg_notify_email_cargo
  AFTER UPDATE ON public.cargo_bookings
  FOR EACH ROW EXECUTE FUNCTION public.notify_email_brevo();

DROP TRIGGER IF EXISTS trg_notify_telegram_cargo ON public.cargo_bookings;
CREATE TRIGGER trg_notify_telegram_cargo
  AFTER UPDATE OF payment_status ON public.cargo_bookings
  FOR EACH ROW
  WHEN (NEW.payment_status = 'paid' AND OLD.payment_status IS DISTINCT FROM 'paid')
  EXECUTE FUNCTION public.notify_telegram();

DROP TRIGGER IF EXISTS trg_notify_telegram_ticket ON public.passenger_tickets;
CREATE TRIGGER trg_notify_telegram_ticket
  AFTER UPDATE OF payment_status ON public.passenger_tickets
  FOR EACH ROW
  WHEN (NEW.payment_status = 'paid' AND OLD.payment_status IS DISTINCT FROM 'paid')
  EXECUTE FUNCTION public.notify_telegram();

DROP TRIGGER IF EXISTS trg_notify_cargo_status_update ON public.cargo_status_log;
CREATE TRIGGER trg_notify_cargo_status_update
  AFTER INSERT ON public.cargo_status_log
  FOR EACH ROW EXECUTE FUNCTION public.notify_cargo_status_update();

DROP TRIGGER IF EXISTS trg_notify_customer_telegram_identifier_cargo ON public.cargo_bookings;
CREATE TRIGGER trg_notify_customer_telegram_identifier_cargo
  AFTER UPDATE ON public.cargo_bookings
  FOR EACH ROW EXECUTE FUNCTION public.notify_customer_telegram_by_identifier();

DROP TRIGGER IF EXISTS trg_notify_customer_telegram_identifier_ticket ON public.passenger_tickets;
CREATE TRIGGER trg_notify_customer_telegram_identifier_ticket
  AFTER UPDATE ON public.passenger_tickets
  FOR EACH ROW EXECUTE FUNCTION public.notify_customer_telegram_by_identifier();

-- trg_notify_management_large_cargo_request was dropped in
-- 20260720_use_edge_function_for_large_cargo_alerts.sql and intentionally
-- NOT recreated here — an Edge Function now owns this alert.

DROP TRIGGER IF EXISTS trg_notify_customer_large_cargo_approved ON public.cargo_bookings;
CREATE TRIGGER trg_notify_customer_large_cargo_approved
  AFTER UPDATE OF status, total_fcfa ON public.cargo_bookings
  FOR EACH ROW EXECUTE FUNCTION public.notify_customer_large_cargo_approved();

DROP TRIGGER IF EXISTS trg_enforce_express_cargo_on_insert ON public.cargo_bookings;
CREATE TRIGGER trg_enforce_express_cargo_on_insert
  BEFORE INSERT ON public.cargo_bookings
  FOR EACH ROW EXECUTE FUNCTION public.enforce_express_cargo_on_insert();


-- =====================================================================
-- 6. ROW LEVEL SECURITY
-- =====================================================================

-- ---------------------------------------------------------------------
-- 6.1 profiles
-- ---------------------------------------------------------------------
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own profile" ON public.profiles;
CREATE POLICY "Users can view own profile"
  ON public.profiles FOR SELECT USING (auth.uid() = id);

DROP POLICY IF EXISTS "Users can update own profile" ON public.profiles;
CREATE POLICY "Users can update own profile"
  ON public.profiles FOR UPDATE USING (auth.uid() = id);

DROP POLICY IF EXISTS "Users can insert own profile" ON public.profiles;
CREATE POLICY "Users can insert own profile"
  ON public.profiles FOR INSERT WITH CHECK (auth.uid() = id);

DROP POLICY IF EXISTS "Staff can view profiles" ON public.profiles;
CREATE POLICY "Staff can view profiles"
  ON public.profiles FOR SELECT
  USING (public.has_admin_role(ARRAY['agent', 'manager', 'super_admin']));

-- ---------------------------------------------------------------------
-- 6.2 agencies
-- ---------------------------------------------------------------------
ALTER TABLE public.agencies ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Allow public read access on agencies" ON public.agencies;
CREATE POLICY "Allow public read access on agencies"
  ON public.agencies FOR SELECT TO public USING (true);

-- ---------------------------------------------------------------------
-- 6.3 routes
-- ---------------------------------------------------------------------
ALTER TABLE public.routes ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Routes are public" ON public.routes;
CREATE POLICY "Routes are public"
  ON public.routes FOR SELECT USING (true);

DROP POLICY IF EXISTS "Super admins can update routes" ON public.routes;
CREATE POLICY "Super admins can update routes"
  ON public.routes FOR UPDATE
  USING (public.has_admin_role(ARRAY['super_admin']))
  WITH CHECK (public.has_admin_role(ARRAY['super_admin']));

DROP POLICY IF EXISTS "Super admins can insert routes" ON public.routes;
CREATE POLICY "Super admins can insert routes"
  ON public.routes FOR INSERT
  WITH CHECK (public.has_admin_role(ARRAY['super_admin']));

-- ---------------------------------------------------------------------
-- 6.4 bus_schedules
-- ---------------------------------------------------------------------
ALTER TABLE public.bus_schedules ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Schedules are public" ON public.bus_schedules;
CREATE POLICY "Schedules are public"
  ON public.bus_schedules FOR SELECT USING (true);

DROP POLICY IF EXISTS "Managers can insert schedules" ON public.bus_schedules;
CREATE POLICY "Managers can insert schedules"
  ON public.bus_schedules FOR INSERT
  WITH CHECK (public.has_admin_role(ARRAY['manager', 'super_admin']));

DROP POLICY IF EXISTS "Managers can update schedules" ON public.bus_schedules;
CREATE POLICY "Managers can update schedules"
  ON public.bus_schedules FOR UPDATE
  USING (public.has_admin_role(ARRAY['manager', 'super_admin']))
  WITH CHECK (public.has_admin_role(ARRAY['manager', 'super_admin']));

DROP POLICY IF EXISTS "Super admins can delete schedules" ON public.bus_schedules;
CREATE POLICY "Super admins can delete schedules"
  ON public.bus_schedules FOR DELETE
  USING (public.has_admin_role(ARRAY['super_admin']));

-- ---------------------------------------------------------------------
-- 6.5 passenger_tickets
-- Client-side INSERT was intentionally removed: tickets are now created
-- only by the authenticated reservation Edge Function (service role),
-- which validates seat availability and computes pricing.
-- ---------------------------------------------------------------------
ALTER TABLE public.passenger_tickets ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own tickets" ON public.passenger_tickets;
CREATE POLICY "Users can view own tickets"
  ON public.passenger_tickets FOR SELECT USING (auth.uid() = user_id);

DROP POLICY IF EXISTS "Staff can view passenger tickets" ON public.passenger_tickets;
CREATE POLICY "Staff can view passenger tickets"
  ON public.passenger_tickets FOR SELECT
  USING (public.has_admin_role(ARRAY['agent', 'manager', 'super_admin']));

DROP POLICY IF EXISTS "Staff can update passenger tickets" ON public.passenger_tickets;
CREATE POLICY "Staff can update passenger tickets"
  ON public.passenger_tickets FOR UPDATE
  USING (public.has_admin_role(ARRAY['agent', 'manager', 'super_admin']))
  WITH CHECK (public.has_admin_role(ARRAY['agent', 'manager', 'super_admin']));

DROP POLICY IF EXISTS "Super admins can delete passenger tickets" ON public.passenger_tickets;
CREATE POLICY "Super admins can delete passenger tickets"
  ON public.passenger_tickets FOR DELETE
  USING (public.has_admin_role(ARRAY['super_admin']));

-- ---------------------------------------------------------------------
-- 6.6 cargo_bookings
-- ---------------------------------------------------------------------
ALTER TABLE public.cargo_bookings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own cargo bookings" ON public.cargo_bookings;
CREATE POLICY "Users can view own cargo bookings"
  ON public.cargo_bookings FOR SELECT USING (auth.uid() = user_id);

DROP POLICY IF EXISTS "Users can insert own cargo bookings" ON public.cargo_bookings;
CREATE POLICY "Users can insert own cargo bookings"
  ON public.cargo_bookings FOR INSERT WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS "Staff can view cargo bookings" ON public.cargo_bookings;
CREATE POLICY "Staff can view cargo bookings"
  ON public.cargo_bookings FOR SELECT
  USING (public.has_admin_role(ARRAY['agent', 'manager', 'super_admin']));

DROP POLICY IF EXISTS "Staff can update cargo bookings" ON public.cargo_bookings;
CREATE POLICY "Staff can update cargo bookings"
  ON public.cargo_bookings FOR UPDATE
  USING (public.has_admin_role(ARRAY['agent', 'manager', 'super_admin']))
  WITH CHECK (public.has_admin_role(ARRAY['agent', 'manager', 'super_admin']));

DROP POLICY IF EXISTS "Super admins can delete cargo bookings" ON public.cargo_bookings;
CREATE POLICY "Super admins can delete cargo bookings"
  ON public.cargo_bookings FOR DELETE
  USING (public.has_admin_role(ARRAY['super_admin']));

-- ---------------------------------------------------------------------
-- 6.7 cargo_status_log
-- Policies exist, but RLS was never explicitly enabled on this table
-- anywhere in the migration history — carried forward faithfully. See the
-- table comment in section 2.8.
-- ---------------------------------------------------------------------
DROP POLICY IF EXISTS "Staff can insert cargo status logs" ON public.cargo_status_log;
CREATE POLICY "Staff can insert cargo status logs"
  ON public.cargo_status_log FOR INSERT
  WITH CHECK (public.has_admin_role(ARRAY['agent', 'manager', 'super_admin']));

DROP POLICY IF EXISTS "Staff can view cargo status logs" ON public.cargo_status_log;
CREATE POLICY "Staff can view cargo status logs"
  ON public.cargo_status_log FOR SELECT
  USING (public.has_admin_role(ARRAY['agent', 'manager', 'super_admin']));

-- ---------------------------------------------------------------------
-- 6.8 telegram_users
-- All client-facing policies were dropped in 20260715_security_hardening
-- and intentionally never replaced: RLS is enabled with zero policies, so
-- only the service role (which bypasses RLS) can read/write this table.
-- ---------------------------------------------------------------------
ALTER TABLE public.telegram_users ENABLE ROW LEVEL SECURITY;

-- ---------------------------------------------------------------------
-- 6.9 admin_users
-- ---------------------------------------------------------------------
ALTER TABLE public.admin_users ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Super admins can view staff accounts" ON public.admin_users;
CREATE POLICY "Super admins can view staff accounts"
  ON public.admin_users FOR SELECT
  USING (public.has_admin_role(ARRAY['super_admin']));

DROP POLICY IF EXISTS "Super admins can add staff accounts" ON public.admin_users;
CREATE POLICY "Super admins can add staff accounts"
  ON public.admin_users FOR INSERT
  WITH CHECK (public.has_admin_role(ARRAY['super_admin']));

DROP POLICY IF EXISTS "Super admins can update staff accounts" ON public.admin_users;
CREATE POLICY "Super admins can update staff accounts"
  ON public.admin_users FOR UPDATE
  USING (public.has_admin_role(ARRAY['super_admin']))
  WITH CHECK (public.has_admin_role(ARRAY['super_admin']));

-- ---------------------------------------------------------------------
-- 6.10 payments
-- ---------------------------------------------------------------------
ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own payments" ON public.payments;
CREATE POLICY "Users can view own payments"
  ON public.payments FOR SELECT USING (auth.uid() = user_id);

DROP POLICY IF EXISTS "Staff can view payments" ON public.payments;
CREATE POLICY "Staff can view payments"
  ON public.payments FOR SELECT
  USING (public.has_admin_role(ARRAY['agent', 'manager', 'super_admin']));
-- Records are created/updated only by service-role Edge Functions; there is
-- deliberately no client INSERT or UPDATE policy.

-- ---------------------------------------------------------------------
-- 6.11 ai_rate_limits
-- RLS enabled, no policies: only the SECURITY DEFINER
-- consume_ai_rate_limit() function (and the service role) can touch it.
-- ---------------------------------------------------------------------
ALTER TABLE public.ai_rate_limits ENABLE ROW LEVEL SECURITY;

-- ---------------------------------------------------------------------
-- 6.12 ticket_scan_logs
-- ---------------------------------------------------------------------
ALTER TABLE public.ticket_scan_logs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Staff can view ticket scan logs" ON public.ticket_scan_logs;
CREATE POLICY "Staff can view ticket scan logs"
  ON public.ticket_scan_logs FOR SELECT
  USING (public.has_admin_role(ARRAY['agent', 'manager', 'super_admin']));

DROP POLICY IF EXISTS "Staff can insert ticket scan logs" ON public.ticket_scan_logs;
CREATE POLICY "Staff can insert ticket scan logs"
  ON public.ticket_scan_logs FOR INSERT
  WITH CHECK (public.has_admin_role(ARRAY['agent', 'manager', 'super_admin']));

REVOKE ALL ON TABLE public.ticket_scan_logs FROM anon;
GRANT SELECT, INSERT ON TABLE public.ticket_scan_logs TO authenticated;

-- ---------------------------------------------------------------------
-- 6.13 buses / seat_inventory / telegram_logs
-- RLS was never enabled on these tables anywhere in the migration
-- history. Carried forward as-is to match the actual current database
-- state; flagged here for future review rather than silently "fixed".
-- ---------------------------------------------------------------------


-- =====================================================================
-- 7. SCHEDULED JOBS (pg_cron)
-- =====================================================================

-- Keep a rolling six-month passenger schedule window automatically.
-- Runs at 02:00 UTC on the first day of every other month.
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


-- =====================================================================
-- 8. REFERENCE / SEED DATA
-- Essential lookup data that is part of the application's configuration,
-- not transactional records. Routes and buses are intentionally NOT
-- seeded here — their rows were repeatedly reseeded/edited ad hoc across
-- several archived scripts (add_missing_routes.sql, update_all_routes.sql,
-- nigeria_cameroon_schedules.sql, seed_data.sql) with no single
-- authoritative final version, so they are left for the live database's
-- actual current rows rather than guessed here.
-- =====================================================================

INSERT INTO public.agencies (country, city, name, address, phone, email) VALUES
  ('Cameroon', 'Limbe/Buea', 'Registered Address', 'Middle Farms Limbe, P.B 144 Buea, Cameroon', '+237 653237030', 'afriquecon@afriquecon.com'),
  ('Cameroon', 'Yaounde', 'Yaounde Branch', 'Opposite Mansel Hotel, Quartier Fouda, Rte de Ngousso', '+237 678197361', NULL),
  ('Cameroon', 'Buea', 'Buea Branch', 'Before WDC mile 17', '+678197346', NULL),
  ('Cameroon', 'Douala', 'Douala Branch (Bessengue)', 'Carrefour Bessengue beside Tontana Hotel', '+678197346', NULL),
  ('Cameroon', 'Douala', 'Douala Branch (Camp Yabasi)', 'Opposite small Total, Camp Yabasi, Beside Unity Hall (seamans office)', '+237 678197360', NULL),
  ('Cameroon', 'Mamfe', 'Mamfe Branch', '?', '?', NULL),
  ('Nigeria', 'Abuja', 'Abuja Branch', 'EBOTRANS JABI UPSTAIRS OPPOSITE FCMB', '+2348104292492', NULL),
  ('Nigeria', 'Lagos', 'Lagos Branch', '118 TOTAL FILLING STATION MAZA MAZA BY OLD OJO ROAD', '+2349029072330', NULL),
  ('Nigeria', 'Ikom', 'Ikom Branch', 'Peace Mass Transit', '+234 7061187679', 'support@afriquecon.com'),
  ('Nigeria', 'Abakaliki', 'Abakaliki Branch', 'GUO Transport', '07075604636', NULL),
  ('Nigeria', 'Enugu', 'Enugu Branch', '?', '?', NULL),
  ('Nigeria', 'Onitsha', 'Onitsha Branch', 'Lagos park obgaru terminal-old Chisco park beside relivee market', '+2347045337032 / +2348063644723', NULL)
ON CONFLICT DO NOTHING;

-- =====================================================================
-- END OF CONSOLIDATED SNAPSHOT
-- =====================================================================
