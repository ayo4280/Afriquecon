-- Send a separate Telegram alert to management whenever a cargo or passenger
-- payment changes to paid. This deliberately does not depend on the older
-- mixed customer-notification trigger.

create or replace function public.notify_admin_payment_telegram()
returns trigger
language plpgsql
security definer
set search_path = public, vault
as $$
declare
  payload jsonb := to_jsonb(new);
  bot_token text;
  reference text;
  customer text;
  amount text;
  message text;
begin
  reference := coalesce(payload->>'booking_id', payload->>'ticket_id', payload->>'id', 'Unknown');
  customer := coalesce(payload->>'sender_name', payload->>'passenger_name', payload->>'customer_name', payload->>'customer_email', 'Customer');
  amount := coalesce(payload->>'total_fcfa', payload->>'total_amount', payload->>'amount_fcfa', payload->>'fare_fcfa', payload->>'total_price', payload->>'price', payload->>'amount', '0');

  select decrypted_secret into bot_token
  from vault.decrypted_secrets
  where name = 'telegram_bot_token'
  limit 1;

  if bot_token is null or btrim(bot_token) = '' then
    return new;
  end if;

  message := format(E'💳 Payment received\nReference: %s\nCustomer: %s\nAmount: %s FCFA', reference, customer, amount);

  perform public.notify_telegram_admins(
    'https://api.telegram.org/bot' || btrim(bot_token) || '/sendMessage',
    message,
    null,
    15000
  );

  return new;
exception when others then
  raise warning 'Admin payment Telegram notification failed: %', sqlerrm;
  return new;
end;
$$;

drop trigger if exists trg_notify_admin_payment_telegram_cargo on public.cargo_bookings;
create trigger trg_notify_admin_payment_telegram_cargo
after update of payment_status on public.cargo_bookings
for each row
when (new.payment_status = 'paid' and old.payment_status is distinct from 'paid')
execute function public.notify_admin_payment_telegram();

drop trigger if exists trg_notify_admin_payment_telegram_ticket on public.passenger_tickets;
create trigger trg_notify_admin_payment_telegram_ticket
after update of payment_status on public.passenger_tickets
for each row
when (new.payment_status = 'paid' and old.payment_status is distinct from 'paid')
execute function public.notify_admin_payment_telegram();

comment on function public.notify_admin_payment_telegram() is
  'Fan out management Telegram payment alerts for cargo and passenger payments.';
