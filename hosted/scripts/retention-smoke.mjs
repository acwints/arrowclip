import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import pg from 'pg'
import { createBilling } from '../railway/billing.mjs'
import { expireRecordings } from '../railway/recordings.mjs'

const database = 'postgresql://arrowclip:arrowclip-local@127.0.0.1:55432/arrowclip'
assert.equal(process.env.DATABASE_URL, database)
const pool = new pg.Pool({ connectionString: database, max: 1 })
const origin = new URL('https://test.example')
Object.assign(process.env, {
  POLAR_ACCESS_TOKEN: 'local', POLAR_PRODUCT_ID: randomUUID(), POLAR_WEBHOOK_SECRET: 'local',
  POLAR_SERVER: 'sandbox', POLAR_LAUNCH_AT: new Date(Date.now() - 70 * 86400000).toISOString(),
})
const billing = createBilling({ pool, origin })
try {
  // Temp tables shadow the local schema on the pool's sole connection.
  for (const name of ['workspaces', 'recordings', 'workspace_members', 'workspace_invites']) {
    await pool.query(`create temporary table ${name} (like public.${name} including defaults)`)
  }
  for (const [name, days, state, checked, checkout] of [
    ['expired', 31], ['grace', 29], ['paid', 40, 'active'], ['canceled', 31, 'canceled', true],
    ['pending', 31, null, false, true], ['stale', 32, 'canceled'], ['reactivated', 31, 'trialing'],
  ]) {
    const id = randomUUID()
    await pool.query(`insert into workspaces (id,name,trial_ends_at,subscription_status,polar_subscription_id,
        paid_through,billing_paused_at,billing_checked_at,polar_checkout_id)
      values ($1,$2,now()-$3*interval '1 day',$4,$5,now()+interval '3 days',
        case when $4='canceled' then now()-interval '31 days' end,case when $6 then now() end,$7)`,
      [id, name, days, state, state ? randomUUID() : null, Boolean(checked), checkout ? randomUUID() : null])
    await pool.query(`insert into recordings (workspace_id,title,byte_size,content_type,status,share_token_hash,share_token_sealed)
      values ($1,$2,5,'video/mp4','ready','hash','sealed')`, [id, name])
  }
  delete process.env.POLAR_LAUNCH_AT
  assert.equal(await expireRecordings(pool, createBilling({ pool, origin })), 0)
  assert.equal(await expireRecordings(pool, billing), 2)
  const { rows } = await pool.query('select title, share_token_hash, share_token_sealed from recordings where discarded_at is not null order by title')
  assert.deepEqual(rows, ['canceled', 'expired'].map(title => ({ title, share_token_hash: null, share_token_sealed: null })))
  assert.equal(await expireRecordings(pool, billing), 0)
  console.log('PASS: retention, trial grace, checkout protection, stale status, reactivation, and pilot safety.')
} finally {
  await pool.end()
}
