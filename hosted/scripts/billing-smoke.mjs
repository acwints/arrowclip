import assert from 'node:assert/strict'
import { createHmac, randomUUID } from 'node:crypto'
import pg from 'pg'
import { createBilling } from '../railway/billing.mjs'
import { bucket, localHarness } from './harness.mjs'

const origin = 'http://127.0.0.1:55441'
const database = 'postgresql://arrowclip:arrowclip-local@127.0.0.1:55432/arrowclip'
const productId = '11111111-1111-4111-8111-111111111111'
const otherProductId = '99999999-9999-4999-8999-999999999999'
const customerId = '22222222-2222-4222-8222-222222222222'
const liveSubId = '33333333-3333-4333-8333-333333333333'
const oldSubId = '44444444-4444-4444-8444-444444444444'
const webhookSecret = `whsec_${Buffer.from('arrowclip-polar-local-secret').toString('base64url')}`
const model = process.argv.includes('--units') ? 'units' : 'seats'
const price = model === 'seats'
  ? { amount_type: 'seat_based', seat_tiers: { minimum_seats: 1, maximum_seats: 99, tiers: [{ price_per_seat: 795 }] } }
  : { amount_type: 'unit_based', tiers: { tiers: [{ unit_amount: '795', bound: null }] } }

assert.equal(process.env.DATABASE_URL, database, 'Billing smoke test requires the local database.')
Object.assign(process.env, {
  PORT: new URL(origin).port,
  BETTER_AUTH_URL: origin,
  POLAR_SERVER: 'sandbox',
  POLAR_LAUNCH_AT: '',
  POLAR_ORGANIZATION_SLUG: '',
  POLAR_ACCESS_TOKEN: 'polar_oat_arrowclip_local',
  POLAR_PRODUCT_ID: productId,
  POLAR_WEBHOOK_SECRET: webhookSecret,
})

// Polar stays local: this fixture answers the endpoints the API calls.
const subscriptions = new Map()
const checkouts = new Map()
const checkoutLog = []
let refuseCancel = true
const realFetch = globalThis.fetch
globalThis.fetch = async (input, options = {}) => {
  const url = new URL(input instanceof Request ? input.url : input)
  assert.notEqual(url.origin, 'https://api.polar.sh', 'Never call live Polar')
  if (url.origin !== 'https://sandbox-api.polar.sh') return realFetch(input, options)
  assert.equal(options.headers.Authorization, 'Bearer polar_oat_arrowclip_local')
  assert.equal(options.headers['Polar-Version'], '2026-10')
  const path = url.pathname.replace(/^\/v1\//, '')
  const body = options.body ? JSON.parse(options.body) : null
  if (options.method === 'GET' && path === `products/${productId}`) {
    return Response.json({
      id: productId, organization_id: 'arrowclip', recurring_interval: 'month', recurring_interval_count: 1,
      prices: [{ ...price, is_archived: false, price_currency: 'usd' }],
    })
  }
  if (options.method === 'GET' && path === 'organizations/arrowclip') {
    return Response.json({ slug: 'arrowclip' })
  }
  if (options.method === 'POST' && path === 'checkouts/') {
    const id = randomUUID()
    checkoutLog.push(body)
    checkouts.set(id, { id, metadata: body.metadata, product_id: productId, customer_id: customerId,
      status: 'open', url: `https://sandbox.polar.sh/polar_cl_${id}` })
    return Response.json(checkouts.get(id))
  }
  if (options.method === 'GET' && path.startsWith('checkouts/')) {
    const checkout = checkouts.get(path.split('/')[1])
    return checkout ? Response.json(checkout) : Response.json({ detail: 'Not found' }, { status: 404 })
  }
  if (options.method === 'GET' && path.startsWith('subscriptions/')) {
    const subscription = subscriptions.get(path.split('/')[1])
    return subscription ? Response.json(subscription) : Response.json({ detail: 'Not found' }, { status: 404 })
  }
  if (options.method === 'DELETE' && path.startsWith('subscriptions/')) {
    if (refuseCancel) return Response.json({ detail: 'Unavailable' }, { status: 500 })
    const subscription = subscriptions.get(path.split('/')[1])
    Object.assign(subscription, { status: 'canceled', ended_at: new Date().toISOString() })
    return Response.json(subscription)
  }
  throw new Error(`Unexpected Polar request: ${options.method} ${path}`)
}

const { runId, request, client, post, expect, signIn } = localHarness({ app: origin, fetch: realFetch })
const db = new pg.Pool({ connectionString: database })
const video = Buffer.alloc(4096, 1)

function subscription(id, workspace, status, quantity, { product = productId, endedAt = null } = {}) {
  subscriptions.set(id, {
    id,
    status,
    product_id: product,
    customer_id: customerId,
    customer: { email: 'different-payer@example.com' },
    checkout_id: [...checkouts.keys()].at(-1),
    modified_at: new Date().toISOString(),
    metadata: { workspace_id: workspace },
    units: model === 'units' ? quantity : null,
    seats: model === 'seats' ? quantity : null,
    current_period_end: new Date(Date.now() + 30 * 86_400_000).toISOString(),
    ended_at: endedAt,
  })
}

async function webhook(event, { secret = webhookSecret, legacy = false } = {}) {
  const payload = JSON.stringify(event)
  const id = `msg_${randomUUID()}`
  const timestamp = String(Math.floor(Date.now() / 1000))
  const key = legacy
    ? Buffer.from(secret, 'utf8')
    : Buffer.from(secret.replace(/^whsec_/, ''), 'base64')
  const signature = createHmac('sha256', key).update(`${id}.${timestamp}.${payload}`).digest('base64')
  const response = await request(`${origin}/api/polar/webhook`, {
    method: 'POST',
    body: payload,
    headers: {
      'webhook-id': id,
      'webhook-timestamp': timestamp,
      'webhook-signature': `v1,${signature}`,
    },
  })
  await response.body?.cancel()
  return response.status
}

try {
  const localBilling = () => createBilling({ pool: db, origin: new URL(origin) })
  const oldTrial = { trial_ends_at: new Date(Date.now() - 80 * 86_400_000), subscription_status: null }
  const launch = Date.now()
  process.env.POLAR_LAUNCH_AT = new Date(launch + 86_400_000).toISOString()
  assert.equal(localBilling().enabled, false, 'Scheduled launch stays open')
  process.env.POLAR_LAUNCH_AT = new Date(launch).toISOString()
  assert.equal(localBilling().trialEndsAt(oldTrial).getTime(), launch + 7 * 86_400_000, 'Pilot gets a full trial')
  assert.equal(localBilling().access(oldTrial), 'trial')
  assert.equal(localBilling().retentionEndsAt(oldTrial), null)
  process.env.POLAR_LAUNCH_AT = ''
  assert.equal(localBilling().access(oldTrial), 'paused')
  assert.ok(localBilling().retentionEndsAt(oldTrial) < new Date())
  assert.equal(createBilling({ pool: db, origin: new URL('https://staging.example.com') }).enabled, false)
  assert.throws(() => createBilling({ pool: db, origin: new URL('https://arrowclip.com') }), /sandbox/)
  await import('../railway/server.mjs')
  // Earlier runs leave their workspaces behind; the Polar subscription ids this test reuses must be free.
  await db.query('UPDATE workspaces SET polar_customer_id = NULL, polar_subscription_id = NULL WHERE polar_customer_id = $1', [customerId])

  const owner = await signIn('billing-owner')
  const member = await signIn('billing-member')
  const extra = await signIn('billing-extra')
  const guest = client()
  const workspace = await expect(post(owner.call, '/api/workspaces'), 201, 'Create a workspace')
  const base = `/api/workspaces/${workspace}`
  const state = async () => (await expect(owner.call('/api/workspaces'), 200, 'Read workspaces')).find(entry => entry.id === workspace)
  const trial = await state()
  assert.equal(trial.access, 'trial')
  const days = (new Date(trial.trial_ends_at) - Date.now()) / 86_400_000
  assert.ok(days > 6.99 && days <= 7, 'A new workspace gets seven days')
  const second = await expect(post(owner.call, '/api/workspaces', { name: 'Second' }), 201, 'Create another workspace')
  const all = await expect(owner.call('/api/workspaces'), 200, 'Read both workspaces')
  assert.equal(all.find(entry => entry.id === second).trial_ends_at, trial.trial_ends_at, 'A second workspace shares the first trial')

  const { id } = await expect(post(owner.call, `${base}/recordings`, {
    title: 'Billing smoke', contentType: 'video/mp4', byteSize: video.length,
  }), 201, 'Upload during the trial')
  const plan = await expect(post(owner.call, `/api/recordings/${id}/upload`), 200, 'Sign the upload')
  assert.equal(new URL(plan.parts[0].url).origin, bucket)
  const stored = await request(plan.parts[0].url, { method: 'PUT', headers: { Origin: origin }, body: video })
  assert.ok(stored.ok)
  await stored.body?.cancel()
  await expect(post(owner.call, `/api/recordings/${id}/finish`), 204, 'Finish the upload')
  const link = await expect(post(owner.call, `/api/recordings/${id}/share`), 200, 'Share during the trial')
  await expect(post(guest, '/api/view-recording', { token: link }), 200, 'Guests watch during the trial')

  const inviteMember = await expect(post(owner.call, `${base}/invites`, { email: member.email }), 201, 'Invite freely during the trial')
  await expect(post(member.call, '/api/workspace-invites/accept', { token: inviteMember }), 200, 'Join during the trial')
  await expect(post(member.call, `${base}/billing/checkout`), 403, 'Only the owner can subscribe')
  const attempts = await Promise.all([1, 2].map(() => post(owner.call, `${base}/billing/checkout`)))
  assert.ok(attempts.every(r => [200,409].includes(r.status)))
  const { url } = await expect(attempts.find(r => r.ok), 200, 'Start checkout')
  assert.equal(checkoutLog.length, 1, 'Concurrent requests create only one checkout')
  let checkoutId = [...checkouts.keys()][0]
  assert.equal(url, `https://sandbox.polar.sh/polar_cl_${checkoutId}`)
  const [checkout] = checkoutLog
  assert.deepEqual(checkout.products, [productId])
  assert.equal(checkout[model], 2, 'Checkout starts at one seat per member')
  assert.equal(checkout[model === 'seats' ? 'units' : 'seats'], undefined)
  assert.equal(checkout[`min_${model}`], 2)
  assert.equal(checkout[`max_${model}`], 99)
  assert.equal(checkout.metadata.workspace_id, workspace)
  assert.equal(checkout.customer_email, owner.email)
  assert.equal(checkout.success_url, `${origin}/app/?checkout={CHECKOUT_ID}&workspace=${workspace}`)
  assert.equal(checkout.allow_trial, true)
  assert.equal(checkout.trial_interval, 'day')
  assert.equal(checkout.trial_interval_count, 7, 'Do not bill before the trial ends')
  assert.equal(checkout.return_url, `${origin}/app/?workspace=${workspace}&view=billing`)
  assert.equal((await expect(post(owner.call, `${base}/billing/checkout`), 200, 'Resume checkout')).url, url)
  assert.equal(checkoutLog.length, 1)
  await expect(post(owner.call, `/api/workspaces/${second}/billing/confirm`, { sessionId: checkoutId }), 404, 'Reject wrong workspace')
  await expect(post(owner.call, `${base}/billing/confirm`, { sessionId: checkoutId }), 409, 'Do not falsely confirm payment')
  checkouts.get(checkoutId).status = 'expired'
  await db.query("UPDATE workspaces SET trial_ends_at = now() + interval '2 hours' WHERE id = $1", [workspace])
  await expect(post(owner.call, `${base}/billing/checkout`), 200, 'Retry expired checkout')
  assert.equal(checkoutLog.at(-1).trial_interval_count, 1)
  checkouts.get([...checkouts.keys()].at(-1)).status = 'failed'

  await db.query("UPDATE workspaces SET trial_ends_at = now() - interval '1 minute' WHERE id = $1", [workspace])
  assert.equal((await state()).access, 'paused')
  await expect(post(owner.call, `${base}/recordings`, {
    title: 'After the trial', contentType: 'video/mp4', byteSize: video.length,
  }), 402, 'Uploads pause after the trial')
  await expect(post(owner.call, `/api/recordings/${id}/share`), 402, 'Sharing pauses after the trial')
  await expect(post(guest, '/api/view-recording', { token: link }), 402, 'Viewing links pause after the trial')
  assert.equal((await request(`${origin}/api/share/${link}/card`)).status, 404, 'Paused links have no preview')
  await expect(post(member.call, '/api/view-recording', { recordingId: id }), 200, 'Members can still watch')
  await expect(post(owner.call, `${base}/billing/checkout`), 200, 'Retry failed checkout')
  checkoutId = [...checkouts.keys()].at(-1)
  Object.assign(checkouts.get(checkoutId), { status: 'succeeded', subscription_id: liveSubId })
  assert.equal(checkoutLog.at(-1).allow_trial, false, 'An ended trial is charged at checkout')

  subscription(liveSubId, workspace, 'active', 2)
  await expect(post(owner.call, `${base}/billing/confirm`, { sessionId: checkoutId }), 204, 'Confirm checkout')
  await expect(post(member.call, `${base}/billing/confirm`, { sessionId: checkoutId }), 403, 'Only the owner confirms checkout')
  const paid = await state()
  assert.deepEqual([paid.access, paid.seats, paid.member_count], ['active', 2, 2])
  assert.ok(new Date(paid.paid_through) > new Date())
  assert.equal((await expect(owner.call(`${base}/storage`), 200, 'Read paid storage')).limit_bytes, 2 * 25 * 1024 ** 3)
  await expect(post(guest, '/api/view-recording', { token: link }), 200, 'Viewing links resume once paid')
  assert.equal(await expect(post(owner.call, `/api/recordings/${id}/share`), 200, 'Copy the link once paid'), link)
  await expect(post(owner.call, `${base}/billing/checkout`), 409, 'A paid workspace cannot check out twice')
  assert.equal(
    (await expect(post(owner.call, `${base}/billing/portal`), 200, 'Open the billing portal')).url,
    'https://sandbox.polar.sh/arrowclip/portal',
    'An editable checkout email must never grant a signed-in portal session',
  )

  await expect(post(owner.call, `${base}/invites`, { email: extra.email }), 409, 'Invites need a free seat')
  assert.equal(await webhook({ type: 'subscription.updated', data: { id: liveSubId, product_id: productId } }, { secret: 'whsec_wrong' }), 400, 'Reject an unsigned webhook')

  // Ignore events belonging to other apps in the same Polar organization.
  subscription(liveSubId, workspace, 'canceled', 1, { product: otherProductId })
  assert.equal(await webhook({ type: 'subscription.revoked', data: { id: liveSubId, product_id: otherProductId } }), 200)
  assert.equal((await state()).access, 'active', 'Events for other Polar products never touch Arrowclip')

  subscription(liveSubId, workspace, 'active', 3)
  assert.equal(await webhook({ type: 'subscription.updated', data: { id: liveSubId, product_id: productId } }), 200)
  assert.equal((await state()).seats, 3, 'A webhook syncs added seats')

  // Verify legacy UTF-8 Polar webhook signatures are also accepted.
  const inviteExtra = await expect(post(owner.call, `${base}/invites`, { email: extra.email }), 201, 'Invite into the new seat')
  subscription(liveSubId, workspace, 'active', 2)
  assert.equal(await webhook({ type: 'order.paid', data: { subscription_id: liveSubId, product_id: productId } }, { legacy: true }), 200)
  await expect(post(extra.call, '/api/workspace-invites/accept', { token: inviteExtra }), 409, 'Joining needs a free seat')

  const signal = { type: 'subscription.updated', data: { id: liveSubId, product_id: productId } }
  subscription(liveSubId, workspace, 'active', 1)
  assert.equal(await webhook(signal), 200)
  assert.equal((await state()).over_capacity, true)
  assert.equal((await state()).access, 'paused')
  assert.equal((await state()).can_subscribe, false)
  assert.equal((await state()).retention_ends_at, null)
  await expect(post(guest, '/api/view-recording', { token: link }), 402, 'Downgrades enforce capacity')
  subscription(liveSubId, workspace, 'active', 2)
  await db.query("UPDATE workspaces SET billing_attempted_at = NULL WHERE id = $1", [workspace])
  await localBilling().refreshDue()
  assert.equal((await state()).access, 'active', 'Repair missed webhook')
  subscription(liveSubId, workspace, 'active', 1)
  subscriptions.get(liveSubId).modified_at = new Date(Date.now() - 86_400_000).toISOString()
  assert.equal(await webhook(signal), 200)
  assert.equal((await state()).seats, 2, 'Stale response does not overwrite recent state')
  subscription(liveSubId, workspace, 'past_due', 2)
  const due = subscriptions.get(liveSubId)
  due.past_due_at = new Date().toISOString()
  assert.equal(await webhook(signal), 200)
  assert.equal((await state()).access, 'active', 'Grace period on failed payment')
  due.past_due_at = new Date(Date.now() - 4 * 86_400_000).toISOString()
  assert.equal(await webhook(signal), 200)
  assert.equal((await state()).access, 'paused')
  assert.equal((await state()).retention_ends_at, null)
  await expect(post(owner.call, `${base}/billing/checkout`), 409, 'Payment recovery avoids a second subscription')
  subscription(liveSubId, workspace, 'active', 2)
  subscriptions.get(liveSubId).cancel_at_period_end = true
  assert.equal(await webhook(signal), 200)
  assert.equal((await state()).cancel_at_period_end, true)

  subscription(oldSubId, workspace, 'canceled', 1)
  assert.equal(await webhook({ type: 'subscription.revoked', data: { id: oldSubId, product_id: productId } }), 200)
  assert.equal((await state()).access, 'active', 'A late signal about an old subscription changes nothing')

  subscription(liveSubId, workspace, 'canceled', 2, { endedAt: new Date(Date.now() - 1000).toISOString() })
  assert.equal(await webhook({ type: 'subscription.revoked', data: { id: liveSubId, product_id: productId } }), 200)
  assert.equal((await state()).access, 'paused', 'Revoking pauses the workspace')
  assert.equal((await state()).can_subscribe, true)
  assert.ok(new Date((await state()).retention_ends_at) > new Date(Date.now() + 29 * 86_400_000))
  await expect(post(owner.call, `${base}/billing/checkout`), 200, 'Reactivate canceled workspace')
  assert.equal(checkoutLog.at(-1)[`min_${model}`], 3, 'An outstanding invitation reserves a seat at checkout')
  checkoutId = [...checkouts.keys()].at(-1)
  const replacement = randomUUID()
  Object.assign(checkouts.get(checkoutId), { status: 'succeeded', subscription_id: replacement })
  subscription(replacement, workspace, 'active', 5)
  const activation = { type: 'subscription.active', data: { id: replacement, product_id: productId } }
  assert.equal(await webhook(activation), 200)
  assert.equal(await webhook(activation), 200, 'Repeated activation is harmless')
  await expect(post(owner.call, `${base}/billing/confirm`, { sessionId: checkoutId }), 204, 'Confirm after webhook')
  assert.equal((await state()).seats, 5)
  assert.equal((await state()).retention_ends_at, null)
  assert.equal(await webhook(signal), 200)
  assert.equal((await state()).access, 'active', 'Old cancellation cannot revoke a replacement')
  subscriptions.get(replacement).current_period_end = new Date(Date.now() - 1000).toISOString()
  assert.equal(await webhook(activation), 200)
  assert.equal((await state()).access, 'paused', 'Stale paid period cannot keep authorizing access')
  assert.equal((await state()).retention_ends_at, null, 'A stale period alone never starts deletion')
  const soloPath = `/api/workspaces/${second}/billing/checkout`
  await expect(post(owner.call, soloPath), 200, 'Solo workspace checkout')
  assert.equal(checkoutLog.at(-1)[`min_${model}`], 1)
  checkouts.get([...checkouts.keys()].at(-1)).status = 'expired'
  await db.query('UPDATE workspaces SET billing_attempted_at = NULL WHERE id = $1', [second])
  await localBilling().refreshDue()
  assert.equal((await db.query('SELECT polar_checkout_id FROM workspaces WHERE id = $1', [second])).rows[0].polar_checkout_id, null)

  // Deleting the owner's account must not leave a subscription renewing.
  await expect(owner.call('/api/account', { method: 'DELETE' }), 409, 'Keep the account when the subscription cannot end')
  assert.equal((await state()).seats, 5)
  refuseCancel = false
  await expect(owner.call('/api/account', { method: 'DELETE' }), 204, 'Delete a paying account')
  assert.equal(subscriptions.get(replacement).status, 'canceled')
  await expect(owner.call('/api/workspaces'), 401, 'Deletion ends the session')
  assert.ok((await db.query('SELECT closed_at FROM workspaces WHERE id = $1', [workspace])).rows[0].closed_at)
  console.log(`PASS: Polar (${model}) trial, concurrent checkout, retry, seat limits, portal, grace period, reconciliation and reactivation.`)
} finally {
  await db.query('delete from "user" where email like $1', [`arrowclip-billing-%-${runId}@example.com`])
  await db.end()
  process.kill(process.pid, 'SIGTERM')
}
