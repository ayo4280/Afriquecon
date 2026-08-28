# Afrique-con PLC

A cross-border logistics platform connecting **Cameroon and Nigeria** — customers get instant cargo quotes and book bus travel online; the company gets a Telegram-notified, role-based admin back office to run it all.

For the original product vision, personas, and full feature spec, see [`Afrique-con_PRD_v2.4.md`](Afrique-con_PRD_v2.4.md). This README documents the platform as it's actually built today, which has evolved since that document was written.

Live stack: **React 19 + Vite + TypeScript** on the frontend, **Supabase** (Postgres, Auth, Edge Functions, Vault, Cron) on the backend, styled with **Tailwind CSS 4**.

---

## What the site does

Two customer-facing products, one shared account system:

- **Ship Cargo** — get an instant quote between supported cities, book it, and track the shipment.
- **Book Travel** — search scheduled bus departures between the two countries, pick a seat, and check out.

Both flows share login/registration, a customer **Profile** page (booking history, e-tickets), and get real-time updates pushed to the customer's **Telegram** and **email**.

### Supported routes

Cargo and passenger routes run between:

- **Cameroon:** Yaoundé, Douala, Buea, Kumba, Mamfe
- **Nigeria:** Lagos, Abuja, Enugu, Onitsha, Abakaliki, Ikom

Only Cameroon ↔ Nigeria pairs are valid; same-country routes are rejected.

---

## How cargo quoting & booking works

Quoting logic lives client-side in [`cargoService.ts`](src/services/cargoService.ts):

- **Under 100kg, standard:** priced instantly at **1,000 FCFA/kg**, plus a **15% surcharge** for heavy equipment.
- **100kg and over, or Express (within 48h of departure):** price is **not** calculated automatically — the quote status becomes `PENDING_REVIEW` and the request is submitted for management approval instead of checkout.
- Every quote expires **24 hours** after it's generated.

When a booking that requires approval is submitted, the [`notify-large-cargo-approval`](supabase/functions/notify-large-cargo-approval) edge function alerts management. Once approved, the customer receives a link to [`/cargo/pay/:bookingId`](src/pages/cargo/ApprovedQuotePayment.tsx) to complete payment on the now-finalized price.

## How passenger booking works

Pricing logic lives in [`passengerService.ts`](src/services/passengerService.ts):

- **Discounts:** children under 5 get 30% off, children under 2 travel free (luggage fees still apply); adults, students, and seniors pay full base fare.
- **Luggage:** the first 20kg is free; every kg above that is **1,000 FCFA/kg**.
- **Non-Nigerian fare:** routes can carry a separate base fare for non-Nigerian passengers.
- **Seats:** assigned automatically from the schedule's 48-seat bus.

Booking calls the [`create-passenger-reservation`](supabase/functions/create-passenger-reservation) edge function, which atomically inserts all ticket rows for the party (so a partial failure can't leave some passengers booked and others silently missing) and **holds each seat for 15 minutes**. Expired unpaid holds are released automatically before a new hold is granted, and a unique schedule/seat constraint prevents two active bookings from ever claiming the same seat.

## How payment currently works (important — read this)

**Bank transfer is the only live payment method right now.** Paystack and Flutterwave integrations are fully built (checkout, webhook HMAC signature verification, server-side transaction re-verification against the provider's API, atomic completion) but are **hidden in the UI** because live API keys for both providers have not yet been approved. That code path is intentionally left in place — re-enabling it later is just restoring the payment-method radio options in the three checkout pages, no logic changes needed. See [`supabase/PAYMENT_DEPLOYMENT.md`](supabase/PAYMENT_DEPLOYMENT.md) for the exact webhook-URL registration and secrets checklist to run through once that happens.

The flow customers see today:

1. Customer completes checkout → the booking/ticket is saved with `payment_status = 'pending'` and a unique payment reference (`AC-…`).
2. The checkout success screen ([`BankTransferDetails.tsx`](src/components/BankTransferDetails.tsx)) shows the company's bank account(s) — configured in [`src/config/bankAccount.ts`](src/config/bankAccount.ts) — and tells the customer to include their reference in the transfer.
3. **An admin (`manager` or `super_admin` role) manually confirms the transfer landed**, then clicks **"Mark as Paid"** in the [Admin Dashboard](src/pages/admin/Dashboard.tsx). This flips `payment_status` to `paid`, which fires the same confirmation triggers (Telegram + email) a gateway payment would have.

This is a deliberate, narrow exception to the platform's normal rule that **customer-facing browser code can never mark a booking paid** — only privileged, role-gated admin actions (backed by RLS policies checking `admin_users`) can. Regular customers have no path to flip that flag themselves.

There is currently **no field distinguishing "awaiting bank transfer" from "old gateway payment stuck pending"** in the database — admins should treat any `pending` booking as awaiting a bank transfer going forward.

## Notifications

Two channels fire automatically on the `payment_status` → `paid` transition (Postgres triggers, not application code):

- **Email** (via Brevo) — branded HTML confirmation to the customer, including a link to the e-ticket + QR code for passenger tickets.
- **Telegram** — the customer gets a confirmation message (if they've linked a Telegram username/chat ID), and **every configured admin** gets a management alert, fanned out by [`notify_telegram_admins()`](supabase/migrations/20260807_notify_all_telegram_admins_on_payment.sql) reading a comma-separated list of admin chat IDs from Supabase Vault.

The [`telegram-webhook`](supabase/functions/telegram-webhook) edge function handles the bot side — linking a customer's Telegram account, `/start`, support commands. It validates Telegram's `X-Telegram-Bot-Api-Secret-Token` header, is service-role only, and the underlying `telegram_users` table is not publicly readable or writable — see [`supabase/SECURITY_DEPLOYMENT.md`](supabase/SECURITY_DEPLOYMENT.md) for the full hardening checklist that locked this down.

## Scheduling

Bus schedules aren't hand-entered — a Postgres cron job (`afriquecon-refresh-bus-schedules`, `pg_cron`) runs on the 1st of every other month at 02:00 UTC and calls [`private.generate_bus_schedules_for_maintenance(180)`](supabase/migrations/20260731_schedule_bus_generation_cron.sql), which reads the active `routes` table and generates the next 180 days of departures for every route/day-of-week combination, skipping any that already exist.

## Boarding & e-tickets

Every paid passenger ticket gets a QR code. Staff use [`/admin/scan`](src/pages/admin/ScanTicket.tsx) (camera-based QR scanner, `@zxing`) to validate a ticket at boarding — the [`verify-ticket`](supabase/functions/verify-ticket) edge function checks it's paid, matches the right schedule, and hasn't already been scanned, then logs the scan.

## Shipment tracking

Customers can look up a cargo booking's status at [`/track`](src/pages/cargo/TrackShipment.tsx) using their booking reference, without needing to log in.

## AI Chat Widget

A floating chat widget ([`AIChatWidget.tsx`](src/components/AIChatWidget.tsx)) calls the [`generate-ai-text`](supabase/functions/generate-ai-text) edge function, which has automatic fallback across AI providers server-side. Usage is rate-limited to **10 requests per client per 10-minute window** (`consume_ai_rate_limit`, service-role only) — a 429 response is expected once a client hits that limit.

---

## Admin Dashboard & roles

[`/admin`](src/pages/admin/Dashboard.tsx) (redirects to Login if unauthenticated) is gated by a three-tier role resolved from the `admin_users` table: **agent < manager < super_admin**. Higher-privilege actions (schedule management, price negotiation, the Settings tab, deleting tickets) require `manager` or `super_admin`.

| Tab | Purpose |
|---|---|
| **Overview** | Key metrics at a glance |
| **Users** | Manage customer/staff accounts (via [`admin-create-user`](supabase/functions/admin-create-user)) |
| **Tickets** | View passenger tickets, mark bank-transfer payments as paid, cancel/delete tickets (super-admin) |
| **Cargo** | View shipments, approve pending large/express quotes, mark payments as paid |
| **Schedules** | Manage bus schedules, cancel departures (manager+) |
| **Reports** | Revenue/activity reporting with daily/weekly/monthly filters |
| **Settings** | Platform configuration (super-admin only) |

---

## Project structure

```
src/
  pages/
    Home.tsx                 # Landing page: cargo quote form + trip search
    auth/                     # Login, Register, password reset
    cargo/                    # Booking, approved-quote payment, tracking
    passenger/                # Trip results, booking/checkout, e-ticket
    admin/                     # Dashboard, ticket scanner
    info/, legal/               # About, FAQ, Contact, Terms, Privacy
    Profile.tsx               # Customer booking history
  components/                 # Shared UI (Navbar, Footer, BankTransferDetails, AIChatWidget, ...)
  services/                    # Client-side pricing/quote logic + Supabase queries
  context/                     # Auth context
  config/                      # Non-secret app config (e.g. bank account details)
  locales/                     # en.json / fr.json (react-i18next)

supabase/
  functions/                  # Deno edge functions (see table below)
  migrations/                 # Chronological SQL migrations — source of truth for schema
  SECURITY_DEPLOYMENT.md      # Checklist for the security-hardening migration
  PAYMENT_DEPLOYMENT.md       # Checklist for (re-)enabling Paystack/Flutterwave
  archive/                    # Superseded one-off setup/test scripts — reference only,
                               # do not run against production without review
```

`database.sql` at the repo root is a **consolidated schema snapshot** for standing up a fresh database in one shot — it's a reference export, not itself a migration. `supabase/migrations/` remains the source of truth.

### Edge functions

| Function | Purpose |
|---|---|
| `create-passenger-reservation` | Validates fare/seat availability, atomically creates a 15-minute seat hold |
| `create-payment-intent` | Creates a server-side pending payment record and starts gateway checkout (currently dormant — see [Payment](#how-payment-currently-works-important--read-this)) |
| `payment-webhook` | Verifies and completes Paystack/Flutterwave payments after signature + provider re-verification |
| `notify-large-cargo-approval` | Alerts management when a heavy/express cargo quote needs manual approval |
| `verify-ticket` | Validates a scanned ticket QR code at boarding |
| `admin-create-user` | Privileged staff account creation |
| `telegram-webhook` | Telegram bot commands and account linking |
| `generate-ai-text` | Powers the AI chat widget, with provider fallback and rate limiting |

Never commit or expose `SUPABASE_ACCESS_TOKEN`, service-role, payment-secret, Telegram-bot, or AI-provider keys — they're Supabase Edge Function secrets / Vault entries, not repo files.

---

## Local setup

```bash
npm install
cp .env.example .env   # fill in your own Supabase project values
npm run dev
```

Requires Node.js 20 or newer.

### Environment variables

Only browser-safe (`VITE_*`) values belong in the frontend `.env` — see [`.env.example`](.env.example):

| Variable | Purpose |
|---|---|
| `VITE_SUPABASE_URL` | Your Supabase project URL |
| `VITE_SUPABASE_ANON_KEY` | Supabase anon/public key |
| `VITE_PAYSTACK_PUBLIC_KEY` | Paystack publishable key (currently unused in the UI — see [Payment](#how-payment-currently-works-important--read-this)) |

Provider **secret** keys (Paystack, Flutterwave, Brevo, Telegram bot token, Supabase service role key, etc.) are never in the frontend — they live in Supabase Edge Function secrets and Supabase Vault, configured via the Supabase Dashboard.

### Scripts

| Command | Does |
|---|---|
| `npm run dev` | Start the Vite dev server |
| `npm run build` | Type-check (`tsc -b`) then production build |
| `npm run lint` | Run oxlint |
| `npm test` | Run the Vitest suite once |
| `npm run test:watch` | Run Vitest in watch mode |
| `npm run preview` | Preview a production build locally |

Run `npm run lint`, `npm run build`, and `npm test` before publishing. Provider webhooks and Edge Functions must additionally be tested against a Supabase staging project with sandbox payment credentials before touching production.

---

## Internationalization

The site supports **English and French** via `react-i18next`, with all copy in [`src/locales/en.json`](src/locales/en.json) / [`fr.json`](src/locales/fr.json). Language preference is saved to `localStorage` and defaults to English. When adding a new page or string, add the key to **both** locale files — a key present in code but missing from a locale file renders as the raw key path on screen instead of text (this previously happened to the About/FAQ/Contact pages; keep an eye out for it in review).

## Security notes

- Row-Level Security (RLS) is enabled on every customer-data table (`cargo_bookings`, `passenger_tickets`, `payments`, `profiles`, `bus_schedules`, `routes`, `telegram_users`, `ticket_scan_logs`), each with explicit policies — `telegram_users` intentionally has none for authenticated/anon roles, locking it to service-role/trigger access only.
- Admin access is resolved from active `admin_users` rows (`agent` / `manager` / `super_admin`), not a hard-coded bootstrap account.
- Payment-sensitive Postgres functions run as `SECURITY DEFINER` with `search_path` explicitly pinned (hardened against search-path hijacking).
- Provider secrets are read from Supabase Vault at runtime by trigger functions — never stored in application tables or the frontend bundle.
- See [`supabase/SECURITY_DEPLOYMENT.md`](supabase/SECURITY_DEPLOYMENT.md) before applying security-related migrations to production.
