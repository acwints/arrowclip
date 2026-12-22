-- A finished browser sign-in waiting for the iPhone app that started it.
create table public.phone_sign_ins (
    code_hash bytea primary key check (octet_length(code_hash) = 32),
    challenge text not null,
    session_id text not null references public."session" ("id") on delete cascade,
    expires_at timestamptz not null
);

create unique index "account_apple_identity_idx" on "account" ("accountId")
    where "providerId" = 'apple';
