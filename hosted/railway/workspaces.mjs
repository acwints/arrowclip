import { randomBytes } from 'node:crypto'
import { createMailer } from './mail.mjs'
import { billingColumns, terminalStatuses } from './billing.mjs'
import { digest, error, linkToken, transaction, uuid } from './http.mjs'

function workspaceId(c) {
  const id = c.req.param('workspaceId')
  if (!uuid.test(id)) throw error(400, 'Invalid workspace.')
  return id
}

async function body(c) {
  try {
    const value = await c.req.json()
    if (value && typeof value === 'object' && !Array.isArray(value)) return value
  } catch {
    // Malformed JSON and other body shapes receive the same response.
  }
  throw error(400, 'Invalid request body.')
}

const workspaceColumns = `w.id, w.name, ${billingColumns},
  w.polar_customer_id is null and w.polar_subscription_id is null as unbilled,
  w.polar_checkout_id is not null or coalesce(w.checkout_pending_until > now(), false) as checkout_pending`

// A count in the locking SELECT would still see the snapshot from before the lock wait.
// All membership changes take this lock first, then read permissions and capacity afresh.
async function lockWorkspace(db, id) {
  const { rowCount } = await db.query(
    'select id from workspaces where id = $1 and closed_at is null for no key update', [id],
  )
  if (!rowCount) throw error(404, 'Workspace unavailable.')
}

async function ownedWorkspace(db, id, userId) {
  const { rows: [workspace] } = await db.query(`
    select ${workspaceColumns} from workspaces w join workspace_members m on m.workspace_id = w.id
    where w.id = $1 and m.user_id = $2 and m.role = 'owner' and w.closed_at is null
  `, [id, userId])
  if (!workspace) throw error(403, 'Only workspace owners can manage the team.')
  workspace.can_close = !workspace.checkout_pending &&
    (!workspace.subscription_status || terminalStatuses.includes(workspace.subscription_status))
  return workspace
}

async function maySendEmail(db, userId) {
  const { rowCount } = await db.query(`
    insert into invite_email_limits as l (user_id, started_at, sent) values ($1, now(), 1)
    on conflict (user_id) do update set
      started_at = case when l.started_at < now() - interval '1 hour' then now() else l.started_at end,
      sent = case when l.started_at < now() - interval '1 hour' then 1 else l.sent + 1 end
    where l.sent < 100 or l.started_at < now() - interval '1 hour'
  `, [userId])
  return Boolean(rowCount)
}

/** Revokes every link and schedules the recordings for deletion. */
export async function closeWorkspace(db, id) {
  await db.query(`update recordings set discarded_at = coalesce(discarded_at, now()),
    share_token_hash = null, share_token_sealed = null where workspace_id = $1`, [id])
  await db.query('delete from workspace_invites where workspace_id = $1', [id])
  await db.query('delete from workspace_members where workspace_id = $1', [id])
  await db.query('update workspaces set closed_at = now() where id = $1', [id])
}

const unavailable = () => error(400, 'This invitation has expired, was canceled, or belongs to another email address.')

async function lookupInvitation(db, token, userId) {
  if (typeof token !== 'string' || !linkToken.test(token)) throw unavailable()
  const { rows: [invite] } = await db.query(`
    select i.workspace_id, i.expires_at, w.name from workspace_invites i
    join workspaces w on w.id = i.workspace_id
    join "user" u on lower(u.email) = i.email
    where i.token_hash = $1 and u.id = $2 and u."emailVerified" and i.expires_at > now() and w.closed_at is null
  `, [digest(token), userId])
  if (!invite) throw unavailable()
  return invite
}

export function workspaceRoutes(app, { pool, requireUser, billing, origin }) {
  const sendEmail = createMailer(origin)
  const scope = '/api/workspaces/:workspaceId'

  function ownerAction(c, work) {
    const id = workspaceId(c)
    return transaction(pool, async db => {
      await lockWorkspace(db, id)
      return work(db, await ownedWorkspace(db, id, c.get('user').id))
    })
  }

  app.get('/api/workspaces', requireUser, async c => {
    const { rows } = await pool.query(`
      select w.id, w.name, m.role, ${billingColumns}
      from public.workspace_members m
      join public.workspaces w on w.id = m.workspace_id
      where m.user_id = $1 and w.closed_at is null
      order by w.created_at, w.id
    `, [c.get('user').id])
    return c.json(rows.map(row => ({
      id: row.id, name: row.name, role: row.role, member_count: row.billing_members, ...billing.summary(row),
    })))
  })

  app.post('/api/workspaces', requireUser, async c => {
    const user = c.get('user')
    const { name } = await body(c)
    const hidden = user.email.endsWith('@privaterelay.appleid.com')
    const first = user.name?.trim().split(/\s+/)[0] || (hidden ? '' : user.email.split('@')[0]).split(/[^\p{L}]+/u).find(Boolean)
    const fallback = first ? `${first[0].toUpperCase()}${first.slice(1)}’s Workspace` : 'My Workspace'
    const label = name === undefined ? [...fallback].slice(0, 100).join('') : typeof name === 'string' ? name.trim() : ''
    if (!label || [...label].length > 100 || label.includes('\0')) {
      throw error(400, 'Enter a workspace name of 1 to 100 characters.')
    }
    const id = await transaction(pool, async db => {
      // Recheck on first sign-in under the user lock so two browser tabs only create one default.
      if (name === undefined) {
        await db.query('select id from "user" where id = $1 for no key update', [user.id])
        const { rows: [existing] } = await db.query(
          'select workspace_id from workspace_members where user_id = $1 limit 1', [user.id],
        )
        if (existing) return existing.workspace_id
      }
      const { rows: [workspace] } = await db.query(`
        with owner as (
          update "user" set workspace_trial_ends_at = coalesce(workspace_trial_ends_at, now() + interval '7 days')
          where id = $1 returning workspace_trial_ends_at
        )
        insert into workspaces (name, trial_ends_at) select $2, workspace_trial_ends_at from owner returning id
      `, [user.id, label])
      await db.query("insert into workspace_members (workspace_id, user_id, role) values ($1, $2, 'owner')", [workspace.id, user.id])
      return workspace.id
    })
    return c.json(id, 201)
  })

  app.get(`${scope}/members`, requireUser, async c => {
    const { rows } = await pool.query(`
      select member.user_id, u.email, member.role
      from public.workspace_members owner
      join public.workspace_members member on member.workspace_id = owner.workspace_id
      join public."user" u on u.id = member.user_id
      where owner.workspace_id = $1 and owner.user_id = $2 and owner.role = 'owner'
      order by member.role desc, u.email
    `, [workspaceId(c), c.get('user').id])
    if (!rows.length) throw error(403, 'Only workspace owners can view the member roster.')
    return c.json(rows)
  })

  app.get(`${scope}/invites`, requireUser, async c => {
    const result = await ownerAction(c, async (db, workspace) => {
      const { rows } = await db.query(`
        select id, email, expires_at from workspace_invites
        where workspace_id = $1 and expires_at > now() order by expires_at
      `, [workspace.id])
      return { invites: rows, emailEnabled: Boolean(sendEmail), canTransfer: workspace.unbilled && workspace.can_close,
        canClose: workspace.can_close }
    })
    return c.json(result)
  })

  app.post(`${scope}/invites`, requireUser, async c => {
    const user = c.get('user')
    const { email, deliver } = await body(c)
    const recipient = typeof email === 'string' ? email.trim().toLowerCase() : ''
    if (recipient.length > 254 || !/^[^\s@<>,;:\x00-\x1f]+@[a-z0-9-]+(?:\.[a-z0-9-]+)+$/u.test(recipient)) {
      throw error(400, 'Enter a valid email address.')
    }
    const token = randomBytes(32).toString('hex')
    const delivery = await ownerAction(c, async (db, workspace) => {
      if (billing.access(workspace) === 'paused') throw error(402, 'Resume the workspace before inviting teammates.')
      const { rows: [checks] } = await db.query(`
        select exists (select 1 from workspace_members m join "user" u on m.user_id = u.id
          where m.workspace_id = $1 and lower(u.email) = $2) as member,
          exists (select 1 from workspace_invites where workspace_id = $1 and email = $2 and expires_at > now()) as pending
      `, [workspace.id, recipient])
      if (checks.member) throw error(409, 'This person is already a workspace member.')
      if (workspace.checkout_pending && !checks.pending) throw error(409, 'Finish checkout before reserving another seat.')
      const occupied = workspace.billing_members + workspace.billing_invites - Number(checks.pending)
      billing.requireFreeSeat(workspace, occupied, 'All seats are in use. Cancel a pending invite or add a seat in Billing.')
      await db.query(`
        insert into public.workspace_invites (workspace_id, email, token_hash, expires_at)
        values ($1, $2, $3, now() + interval '7 days')
        on conflict (workspace_id, email) do update
        set id = gen_random_uuid(), token_hash = excluded.token_hash, expires_at = excluded.expires_at
      `, [workspace.id, recipient, digest(token)])
      return deliver === true && sendEmail && await maySendEmail(db, user.id)
    })
    // Old clients create a link only. A delivery error leaves the owner a usable link.
    if (deliver !== true) return c.json(token, 201)
    if (delivery) {
      try {
        const link = new URL(`/app/#join=${token}`, origin)
        await sendEmail(recipient, 'Arrowclip workspace invitation',
          `${user.email} invited you to join their Arrowclip workspace. Sign in as ${recipient} within 7 days to accept.\n\n${link}`)
        return c.json({ token, sent: true }, 201)
      } catch {
        console.error('Arrowclip invitation delivery failed')
      }
    }
    return c.json({ token, sent: false }, 201)
  })

  app.delete(`${scope}/invites/:inviteId`, requireUser, async c => {
    const inviteId = c.req.param('inviteId')
    if (!uuid.test(inviteId)) throw error(400, 'Invalid invitation.')
    await ownerAction(c, async (db, workspace) => {
      const { rowCount } = await db.query('delete from workspace_invites where workspace_id = $1 and id = $2', [workspace.id, inviteId])
      if (!rowCount) throw error(409, 'Invitation changed. Refresh the team and try again.')
    })
    return c.body(null, 204)
  })

  app.post('/api/workspace-invites/preview', requireUser, async c => {
    const { token } = await body(c)
    const { name, expires_at } = await lookupInvitation(pool, token, c.get('user').id)
    return c.json({ name, expires_at })
  })

  app.post('/api/workspace-invites/accept', requireUser, async c => {
    const user = c.get('user')
    const { token } = await body(c)
    const joined = await transaction(pool, async db => {
      const { workspace_id: id } = await lookupInvitation(db, token, user.id)
      await lockWorkspace(db, id)
      const { rowCount } = await db.query(`
        delete from workspace_invites i using "user" u
        where i.workspace_id = $1 and i.token_hash = $2 and u.id = $3 and u."emailVerified"
          and i.email = lower(u.email) and i.expires_at > now()
      `, [id, digest(token), user.id])
      if (!rowCount) throw unavailable()
      const { rows: [workspace] } = await db.query(`select ${billingColumns} from workspaces w where w.id = $1`, [id])
      if (billing.access(workspace) === 'paused') throw error(402, 'Ask the owner to resume this workspace before joining.')
      billing.requireFreeSeat(workspace, workspace.billing_members, 'This workspace has no free seats. Ask its owner to add one.')
      await db.query("insert into workspace_members (workspace_id, user_id, role) values ($1, $2, 'member')", [id, user.id])
      return id
    })
    return c.json(joined)
  })

  async function removeMember(db, id, userId) {
    const { rowCount } = await db.query(
      "delete from workspace_members where workspace_id = $1 and user_id = $2 and role = 'member'", [id, userId],
    )
    if (!rowCount) throw error(400, 'Only a current member can be removed.')
    await db.query(`delete from workspace_invites i using "user" u
      where i.workspace_id = $1 and u.id = $2 and i.email = lower(u.email)`, [id, userId])
  }

  app.delete(`${scope}/members/:userId`, requireUser, async c => {
    const userId = c.req.param('userId')
    if (!userId || userId.length > 255 || userId.includes('\0')) throw error(400, 'Invalid member.')
    await ownerAction(c, (db, workspace) => removeMember(db, workspace.id, userId))
    return c.body(null, 204)
  })

  app.post(`${scope}/leave`, requireUser, async c => {
    const id = workspaceId(c)
    await transaction(pool, async db => {
      await lockWorkspace(db, id)
      await removeMember(db, id, c.get('user').id)
    })
    return c.body(null, 204)
  })

  app.post(`${scope}/transfer`, requireUser, async c => {
    const { userId } = await body(c)
    if (typeof userId !== 'string' || userId.includes('\0')) throw error(400, 'Choose a teammate.')
    await ownerAction(c, async (db, workspace) => {
      if (!workspace.unbilled || !workspace.can_close) {
        throw error(409, 'Contact support to transfer a workspace with billing history or a pending checkout.')
      }
      const { rowCount } = await db.query(
        "select 1 from workspace_members where workspace_id = $1 and user_id = $2 and role = 'member'", [workspace.id, userId],
      )
      if (!rowCount) throw error(400, 'Choose a current member.')
      await db.query("update workspace_members set role = 'member' where workspace_id = $1 and role = 'owner'", [workspace.id])
      await db.query("update workspace_members set role = 'owner' where workspace_id = $1 and user_id = $2", [workspace.id, userId])
      await db.query('update "user" set workspace_trial_ends_at = least(workspace_trial_ends_at, $1) where id = $2',
        [workspace.trial_ends_at, userId])
    })
    return c.body(null, 204)
  })

  app.post(`${scope}/close`, requireUser, async c => {
    const { name } = await body(c)
    await ownerAction(c, async (db, workspace) => {
      if (!workspace.can_close) throw error(409, 'End your subscription or finish the pending checkout before closing.')
      if (name !== workspace.name) throw error(400, 'Enter the workspace name exactly.')
      await closeWorkspace(db, workspace.id)
    })
    return c.body(null, 204)
  })
}
