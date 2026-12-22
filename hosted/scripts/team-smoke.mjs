import assert from 'node:assert/strict'
import pg from 'pg'
import { localHarness } from './harness.mjs'

const origin = 'http://127.0.0.1:55442'
const database = 'postgresql://arrowclip:arrowclip-local@127.0.0.1:55432/arrowclip'
const mailpit = 'http://127.0.0.1:55434'
assert.equal(process.env.DATABASE_URL, database, 'Team smoke test requires the local database.')
Object.assign(process.env, {
  PORT: new URL(origin).port, BETTER_AUTH_URL: origin, MAILPIT_URL: mailpit, ARROWCLIP_ALLOWED_EMAILS: '',
  POLAR_ACCESS_TOKEN: 'local', POLAR_PRODUCT_ID: 'local', POLAR_WEBHOOK_SECRET: 'local', POLAR_LAUNCH_AT: '',
})
const { runId, request, post, expect, signIn } = localHarness({ app: origin })
const db = new pg.Pool({ connectionString: database })
const workspaces = []
try {
  await import('../railway/server.mjs')
  const owner = await signIn('team-owner')
  const member = await signIn('team-member')
  const other = await signIn('team-other')
  const name = `Smoke ${runId}`
  const id = await expect(post(owner.call, '/api/workspaces', { name }), 201, 'Create a trial workspace')
  workspaces.push(id)
  const base = `/api/workspaces/${id}`
  const invites = `${base}/invites`
  const list = async () => (await expect(owner.call(invites), 200, 'List invitations')).invites
  const state = async () => (await expect(owner.call('/api/workspaces'), 200, 'Read workspace'))[0]
  const send = (who, deliver = false) => post(owner.call, invites, { email: who.email, deliver })
  const accept = (who, token) => post(who.call, '/api/workspace-invites/accept', { token })
  const clock = (await state()).trial_ends_at
  const delivery = await expect(send(member, true), 201, 'Send invitation')
  assert.equal(delivery.sent, true)
  const { messages } = await (await request(`${mailpit}/api/v1/messages`)).json()
  const message = messages.find(m => m.Subject === 'Arrowclip workspace invitation' && m.To[0].Address === member.email)
  const { Text } = await (await request(`${mailpit}/api/v1/message/${message.ID}`)).json()
  assert.ok(Text.includes(`${origin}/app/#join=${delivery.token}`))
  const preview = '/api/workspace-invites/preview'
  assert.equal((await expect(post(member.call, preview, { token: delivery.token }), 200, 'Preview invitation')).name, name)
  await expect(post(other.call, preview, { token: delivery.token }), 400, 'Reject another email')
  const [invite] = await list()
  assert.equal(invite.email, member.email)
  await expect(other.call(invites), 403, 'Only owners list invitations')
  await expect(other.call(`${invites}/${invite.id}`, { method: 'DELETE' }), 403, 'Only owners cancel invitations')
  await expect(owner.call(`${invites}/${invite.id}`, { method: 'DELETE' }), 204, 'Cancel an invitation')
  await expect(accept(member, delivery.token), 400, 'Canceled invitation is invalid')
  assert.equal((await state()).reserved_invites, 0)

  // Force overlapping requests to wait behind the same lock, as in a busy workspace.
  async function race(start) {
    const lock = await db.connect()
    try {
      await lock.query('begin')
      await lock.query('select id from workspaces where id = $1 for no key update', [id])
      const responses = Promise.all(start())
      await lock.query('select pg_sleep(0.15)')
      return responses
    } finally {
      await lock.query('rollback')
      lock.release()
    }
  }

  await db.query("update workspaces set subscription_status = 'active', paid_through = now() + interval '1 month', seats = 2 where id = $1", [id])
  const attempts = await race(() => [send(member), send(other)])
  assert.deepEqual(attempts.map(r => r.status).sort(), [201, 409], 'Only one reservation gets the last seat')
  const winner = attempts[0].ok ? member : other
  const loser = winner === member ? other : member
  const oldToken = await attempts.find(r => r.ok).json()
  const token = await expect(send(winner), 201, 'Reissue an invitation even when all seats are reserved')
  await expect(accept(winner, oldToken), 400, 'Reissue invalidates old link')
  assert.equal((await state()).reserved_invites, 1)
  await db.query('update workspaces set seats = 3 where id = $1', [id])
  const second = await expect(send(loser), 201, 'Reserve a third seat')
  await db.query('update workspaces set seats = 2 where id = $1', [id])
  const accepted = await race(() => [accept(winner, token), accept(loser, second)])
  assert.deepEqual(accepted.map(r => r.status).sort(), [200, 409], 'Only one acceptance gets the last paid seat')
  assert.equal((await state()).member_count, 2)
  const joined = accepted[0].ok ? winner : loser
  const waiting = accepted[0].ok ? loser : winner
  const waitingToken = accepted[0].ok ? second : token
  await expect(send(joined), 409, 'Reject an invitation to a current member')
  await expect(post(owner.call, `${base}/close`, { name }), 409, 'Cannot close with an active subscription')
  const transfer = () => post(owner.call, `${base}/transfer`, { userId: joined.id })
  await expect(transfer(), 409, 'Cannot transfer with an active subscription')
  await db.query("update workspaces set subscription_status = null, trial_ends_at = now() - interval '1 day' where id = $1", [id])
  await expect(send(waiting), 402, 'Paused workspace cannot invite')
  await expect(accept(waiting, waitingToken), 402, 'Paused workspace cannot accept')
  await db.query('update workspaces set trial_ends_at = $2 where id = $1', [id, clock])
  await expect(accept(waiting, waitingToken), 200, 'Resuming preserves the unexpired reservation')
  await expect(post(waiting.call, `${base}/leave`), 204, 'Member can leave')
  // A pre-migration duplicate invite must also be revoked by offboarding.
  const duplicate = await expect(send(waiting), 201, 'Invite the departed member again')
  await db.query("insert into workspace_members (workspace_id, user_id, role) values ($1, $2, 'member')", [id, waiting.id])
  await expect(owner.call(`${base}/members/${waiting.id}`, { method: 'DELETE' }), 204, 'Owner can remove a member')
  await expect(accept(waiting, duplicate), 400, 'Removal invalidates outstanding invitations')
  await expect(post(owner.call, `${base}/leave`), 400, 'Owner cannot leave')
  await db.query('update workspaces set polar_checkout_id = $2 where id = $1', [id, runId])
  await expect(transfer(), 409, 'Cannot transfer with checkout in progress')
  await expect(send(waiting), 409, 'Checkout freezes new reservations')
  await db.query('update workspaces set polar_checkout_id = null where id = $1', [id])
  await expect(transfer(), 204, 'Transfer to an existing member')
  await expect(owner.call(invites), 403, 'Former owner no longer administers invites')
  await expect(post(joined.call, `${base}/close`, { name: 'wrong' }), 400, 'Reject incorrect confirmation')
  await expect(post(joined.call, invites, { email: waiting.email }), 201, 'New owner can invite')
  await db.query(`insert into recordings (workspace_id, created_by, title, content_type, byte_size, status, share_token_hash)
    values ($1, $2, 'fixture', 'video/mp4', 100, 'ready', $3)`,
    [id, owner.id, Buffer.from(runId)])
  await expect(post(joined.call, `${base}/close`, { name }), 204, 'New owner can close')
  assert.equal(await state(), undefined)
  const { rows: [closed] } = await db.query(`select closed_at is not null and
    not exists (select from workspace_members where workspace_id = $1) and
    not exists (select from workspace_invites where workspace_id = $1) and
    exists (select from recordings where workspace_id = $1 and discarded_at is not null and share_token_hash is null)
    as ok from workspaces where id = $1`, [id])
  assert.equal(closed.ok, true, 'Closure disconnects members, clears invitations and schedules media deletion')
  workspaces.push(await expect(post(owner.call, '/api/workspaces'), 201, 'Recreate workspace'))
  assert.equal((await state()).trial_ends_at, clock, 'Closing or transferring cannot restart the trial')
  console.log('PASS: invitations, email, seat races, paused access, leave, transfer, closure and trial history.')
} finally {
  await db.query('delete from workspaces where id = any($1)', [workspaces])
  await db.query('delete from "user" where email like $1', [`arrowclip-team-%-${runId}@example.com`])
  await db.end()
  process.kill(process.pid, 'SIGTERM')
}
