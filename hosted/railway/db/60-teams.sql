alter table public.workspaces add column closed_at timestamptz;

-- Closing or transferring a workspace must not restart the original owner's trial.
alter table public."user" add column workspace_trial_ends_at timestamptz;
update public."user" u set workspace_trial_ends_at = trials.ends_at
from (
    select m.user_id, min(w.trial_ends_at) as ends_at
    from public.workspace_members m join public.workspaces w on w.id = m.workspace_id
    where m.role = 'owner' group by m.user_id
) trials where trials.user_id = u.id;

-- Remove old duplicate invitations before counting or displaying reservations.
delete from public.workspace_invites i
where i.expires_at <= now() or exists (
    select 1 from public.workspace_members m join public."user" u on u.id = m.user_id
    where m.workspace_id = i.workspace_id and lower(u.email) = i.email
);
alter table public.workspace_invites add column id uuid not null default gen_random_uuid() unique;

-- Bound outbound invite email per owner across workspaces, including canceled invitations.
create table public.invite_email_limits (
    user_id text primary key references public."user" on delete cascade,
    started_at timestamptz not null,
    sent integer not null
);
