alter table public.workspaces
    add column polar_checkout_id text unique,
    add column checkout_pending_until timestamptz,
    add column billing_attempted_at timestamptz,
    add column billing_checked_at timestamptz,
    add column billing_paused_at timestamptz,
    add column polar_modified_at timestamptz,
    add column past_due_at timestamptz,
    add column cancel_at_period_end boolean not null default false;

create index workspaces_billing_refresh on public.workspaces (billing_attempted_at nulls first)
    where closed_at is null and (polar_subscription_id is not null or polar_checkout_id is not null);
