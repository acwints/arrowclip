import { createHmac, timingSafeEqual } from 'node:crypto'
import { error, transaction, uuid } from './http.mjs'

const paidStatuses = ['active', 'trialing', 'past_due']
const seatStorageBytes = 25 * 1024 ** 3
const maxSeats = 99
const day = 86_400_000
export const terminalStatuses = ['canceled', 'revoked', 'incomplete_expired', 'unpaid', 'trial_ended']
export const polarApiVersion = '2026-10'
const webhookToleranceSeconds = 300

// The workspace columns every access decision reads.
export const billingColumns = `w.trial_ends_at, w.subscription_status, w.seats, w.paid_through, w.storage_limit_bytes,
  w.billing_paused_at, w.past_due_at, w.cancel_at_period_end,
  (SELECT count(*)::int FROM workspace_members x WHERE x.workspace_id = w.id) AS billing_members,
  (SELECT count(*)::int FROM workspace_invites x WHERE x.workspace_id = w.id AND x.expires_at > now()) AS billing_invites`

function webhookKeys(secret) {
  const utf8 = Buffer.from(secret, 'utf8')
  const keys = [utf8]
  const raw = secret.startsWith('whsec_') ? secret.slice(6) : secret
  if (/^[A-Za-z0-9+/_-]+={0,2}$/.test(raw) && raw.length % 4 !== 1) {
    const decoded = Buffer.from(raw, 'base64')
    if (decoded.length > 0 && !decoded.equals(utf8)) keys.push(decoded)
  }
  return keys
}

export function pricingModelForProduct(product) {
  const prices = product.prices.filter(p => !p.is_archived && p.price_currency === 'usd')
  const [price] = prices
  const units = price?.amount_type === 'unit_based'
  const tiers = units ? price.tiers?.tiers : price?.seat_tiers?.tiers
  const min = units ? price.minimum_units : price?.seat_tiers?.minimum_seats
  const max = units ? price.maximum_units : price?.seat_tiers?.maximum_seats
  if (product.is_archived || product.visibility === 'draft' || product.recurring_interval !== 'month' || product.recurring_interval_count !== 1
      || prices.length !== 1 || (!units && price?.amount_type !== 'seat_based')
      || (min ?? 1) !== 1 || (max ?? maxSeats) < maxSeats || !tiers?.length
      || !tiers.every(t => Number(units ? t.unit_amount : t.price_per_seat) === 795)) {
    throw error(503, 'Checkout is unavailable because the plan price or seat limits changed.')
  }
  return units ? 'units' : 'seats'
}

export function createBilling({ pool, origin }) {
  const token = process.env.POLAR_ACCESS_TOKEN?.trim()
  const productId = process.env.POLAR_PRODUCT_ID?.trim()
  const webhookSecret = process.env.POLAR_WEBHOOK_SECRET?.trim()
  const server = process.env.POLAR_SERVER?.trim() === 'sandbox' ? 'sandbox' : 'production'
  const baseUrl = server === 'sandbox' ? 'https://sandbox-api.polar.sh/v1' : 'https://api.polar.sh/v1'
  const launch = process.env.POLAR_LAUNCH_AT?.trim()
  const launchAt = launch ? Date.parse(launch) : null
  if (launch && (!Number.isFinite(launchAt) || !/^\d{4}-\d\d-\d\dT.*(?:Z|[+-]\d\d:\d\d)$/.test(launch))) {
    throw new Error('POLAR_LAUNCH_AT must be a timestamp with a time zone.')
  }
  const production = origin.protocol === 'https:'
  if (process.env.POLAR_SERVER && !['sandbox', 'production'].includes(process.env.POLAR_SERVER.trim())) {
    throw new Error('Invalid POLAR_SERVER.')
  }
  if (origin.hostname === 'arrowclip.com' && server !== 'production') {
    throw new Error('The public Arrowclip app cannot use sandbox billing.')
  }
  const configured = Boolean(token && productId && webhookSecret)
  if (launch && !configured) throw new Error('Scheduled billing requires a complete Polar configuration.')
  const enabled = () => configured && (launchAt === null ? !production : Date.now() >= launchAt)
  let slug = process.env.POLAR_ORGANIZATION_SLUG?.trim()

  async function polar(method, path, body) {
    let response
    try {
      response = await fetch(`${baseUrl}/${path}`, {
        method,
        headers: {
          Authorization: `Bearer ${token}`,
          'Polar-Version': polarApiVersion,
          ...(body ? { 'Content-Type': 'application/json' } : {}),
        },
        body: body ? JSON.stringify(body) : undefined,
        signal: AbortSignal.timeout(15_000),
      })
    } catch {
      throw error(503, 'Billing is temporarily unavailable. Try again.')
    }
    const data = await response.json().catch(() => null)
    if (!response.ok || !data) {
      console.error('Polar request failed', method, path.split('/')[0], response.status)
      throw error(503, 'Billing is temporarily unavailable. Try again.')
    }
    return data
  }

  // A public portal asks the payer for an email code. A checkout email is editable,
  // so workspace ownership alone must never mint a signed-in Polar customer session.
  async function portalUrl(product) {
    if (!slug) {
      product ??= await polar('GET', `products/${encodeURIComponent(productId)}`)
      const organization = await polar('GET', `organizations/${encodeURIComponent(product.organization_id)}`)
      slug = organization.slug
    }
    if (!slug || !/^[\w-]+$/.test(slug)) throw error(503, 'Billing portal unavailable.')
    return `https://${server === 'sandbox' ? 'sandbox.' : ''}polar.sh/${slug}/portal`
  }

  async function pricingModel() {
    const product = await polar('GET', `products/${encodeURIComponent(productId)}`)
    const model = pricingModelForProduct(product)
    await portalUrl(product)
    return model
  }

  function trialEndsAt(workspace) {
    const end = new Date(workspace.trial_ends_at)
    return launchAt !== null && !workspace.subscription_status
      ? new Date(Math.max(end.getTime(), launchAt + 7 * day)) : end
  }

  function graceEndsAt(workspace) {
    if (workspace.subscription_status !== 'past_due' || !workspace.past_due_at) return null
    return new Date(new Date(workspace.past_due_at).getTime() + 3 * day)
  }

  function overCapacity(workspace) {
    return paidStatuses.includes(workspace.subscription_status) && workspace.billing_members > workspace.seats
  }

  function access(workspace) {
    if (!enabled()) return 'open'
    if (overCapacity(workspace)) return 'paused'
    if (workspace.subscription_status === 'past_due') return graceEndsAt(workspace) > new Date() ? 'active' : 'paused'
    if (paidStatuses.includes(workspace.subscription_status)) {
      return new Date(workspace.paid_through) > new Date() ? 'active' : 'paused'
    }
    return trialEndsAt(workspace) > new Date() ? 'trial' : 'paused'
  }

  function retentionEndsAt(workspace) {
    if (!enabled() || access(workspace) !== 'paused') return null
    const trial = trialEndsAt(workspace)
    if (!workspace.subscription_status) return new Date(trial.getTime() + 30 * day)
    if (!terminalStatuses.includes(workspace.subscription_status) || !workspace.billing_paused_at) return null
    return new Date(Math.max(trial.getTime(), new Date(workspace.billing_paused_at).getTime()) + 30 * day)
  }

  function requireUsable(workspace) {
    if (access(workspace) === 'paused') {
      throw error(402, 'This workspace is paused. Ask its owner to review Billing.')
    }
  }

  function storageLimit(workspace) {
    const base = Number(workspace.storage_limit_bytes)
    return access(workspace) === 'active' ? Math.max(base, workspace.seats * seatStorageBytes) : base
  }

  function requireFreeSeat(workspace, occupied, message) {
    requireUsable(workspace)
    if (access(workspace) === 'active' && occupied >= workspace.seats) throw error(409, message)
    if (occupied >= maxSeats) throw error(409, `A workspace can have up to ${maxSeats} seats.`)
  }

  function summary(workspace) {
    return {
      access: access(workspace),
      trial_ends_at: trialEndsAt(workspace),
      seats: workspace.seats,
      paid_through: workspace.paid_through,
      billing_status: workspace.subscription_status,
      can_subscribe: enabled() && (!workspace.subscription_status || terminalStatuses.includes(workspace.subscription_status)),
      reserved_invites: workspace.billing_invites,
      over_capacity: overCapacity(workspace),
      grace_ends_at: graceEndsAt(workspace),
      cancel_at_period_end: workspace.cancel_at_period_end,
      retention_ends_at: retentionEndsAt(workspace),
    }
  }

  // Re-read the subscription. A delayed response must not overwrite a newer
  // snapshot, nor can another live subscription replace the workspace's current one.
  async function reconcile(subscriptionId, expectedWorkspace) {
    if (typeof subscriptionId !== 'string' || !uuid.test(subscriptionId)) return false
    const sub = await polar('GET', `subscriptions/${subscriptionId}`)
    const id = sub.metadata?.workspace_id
    if (sub.id !== subscriptionId || sub.product_id !== productId || !uuid.test(id)
        || (expectedWorkspace && id !== expectedWorkspace)) return false
    const status = sub.ended_at && new Date(sub.ended_at) <= new Date() ? 'canceled' : sub.status
    const end = status === 'trialing' ? sub.trial_end ?? sub.current_period_end : sub.current_period_end
    const seats = sub.seats ?? sub.units
    if (!Number.isInteger(seats) || seats < 1 || seats > 1000) throw error(503, 'Invalid subscription quantity.')
    const result = await pool.query(
      `UPDATE workspaces SET polar_customer_id = $2, polar_subscription_id = $3, subscription_status = $4,
              seats = $5, paid_through = $6, polar_modified_at = $7, billing_checked_at = now(), billing_attempted_at = now(),
              past_due_at = CASE WHEN $4 = 'past_due' THEN coalesce($8, past_due_at, now()) END,
              cancel_at_period_end = $9,
              billing_paused_at = CASE WHEN $4 = ANY($10::text[]) THEN coalesce(billing_paused_at, now()) END,
              polar_checkout_id = CASE WHEN polar_checkout_id = $11 THEN NULL ELSE polar_checkout_id END
       WHERE id = $1 AND closed_at IS NULL AND (
         (polar_subscription_id = $3 AND (polar_modified_at IS NULL OR polar_modified_at <= $7))
         OR (polar_subscription_id IS NULL AND (polar_checkout_id IS NULL OR polar_checkout_id = $11))
         OR (subscription_status = ANY($10::text[]) AND polar_checkout_id = $11)
       )`,
      [id, sub.customer_id, sub.id, status, seats, end, sub.modified_at ?? sub.created_at,
        sub.past_due_at, Boolean(sub.cancel_at_period_end), terminalStatuses, sub.checkout_id],
    )
    return result.rowCount === 1 && paidStatuses.includes(status)
  }

  // Ends the subscription now, for an account that is being deleted.
  async function end(subscriptionId) {
    if (!configured) return
    await polar('DELETE', `subscriptions/${encodeURIComponent(subscriptionId)}`)
  }

  async function checkSession(workspaceId, sessionId) {
    const session = await polar('GET', `checkouts/${sessionId}`)
    if (session.metadata?.workspace_id !== workspaceId || session.product_id !== productId) {
      throw error(404, 'Checkout session unavailable.')
    }
    if (session.status === 'succeeded') {
      let subscriptionId = session.subscription_id
      if (!subscriptionId && uuid.test(session.customer_id)) {
        const listed = await polar('GET', `subscriptions/?product_id=${encodeURIComponent(productId)}&customer_id=${session.customer_id}&limit=100`)
        subscriptionId = listed.items.find(item => item.checkout_id === session.id)?.id
      }
      session.active = await reconcile(subscriptionId, workspaceId)
    } else if (['failed', 'expired'].includes(session.status)) {
      await pool.query('UPDATE workspaces SET polar_checkout_id = NULL WHERE id = $1 AND polar_checkout_id = $2', [workspaceId, sessionId])
    }
    return session
  }

  // Batched periodic repair for lost webhooks and abandoned checkouts.
  async function refreshDue() {
    if (!enabled()) return
    const { rows } = await pool.query(
      `WITH due AS (
         SELECT id FROM workspaces WHERE closed_at IS NULL AND (
           polar_checkout_id IS NOT NULL OR
           (polar_subscription_id IS NOT NULL AND (
             NOT (subscription_status = ANY($1::text[])) OR billing_paused_at IS NULL
             OR (billing_paused_at <= now() - interval '30 days' AND EXISTS (
               SELECT FROM recordings r WHERE r.workspace_id = workspaces.id AND r.discarded_at IS NULL
             ))
           ))
         ) AND (billing_attempted_at IS NULL OR billing_attempted_at < now() - interval '15 minutes')
         ORDER BY billing_attempted_at NULLS FIRST LIMIT 50 FOR UPDATE SKIP LOCKED
       )
       UPDATE workspaces w SET billing_attempted_at = now() FROM due WHERE w.id = due.id
       RETURNING w.id, w.polar_checkout_id, w.polar_subscription_id`, [terminalStatuses])
    for (const row of rows) {
      try {
        if (row.polar_checkout_id) await checkSession(row.id, row.polar_checkout_id)
        else await reconcile(row.polar_subscription_id, row.id)
      } catch {
        console.error('Arrowclip subscription refresh will retry', row.id)
      }
    }
  }

  // Standard Webhooks verification, accepting both base64-decoded (post-Sep 2026) and raw UTF-8 secrets.
  function verifiedEvent(payload, headers) {
    const id = headers.get('webhook-id') ?? ''
    const rawTimestamp = headers.get('webhook-timestamp') ?? ''
    const signatureHeader = headers.get('webhook-signature') ?? ''
    const timestamp = Number(rawTimestamp)
    if (!id || !rawTimestamp || !signatureHeader || !Number.isFinite(timestamp)
      || Math.abs(Date.now() / 1000 - timestamp) > webhookToleranceSeconds) {
      throw error(400, 'Invalid signature.')
    }
    const signedContent = `${id}.${Math.floor(timestamp)}.${payload}`
    const keys = webhookKeys(webhookSecret)
    const candidates = signatureHeader.split(' ')
      .filter(entry => entry.startsWith('v1,'))
      .map(entry => Buffer.from(entry.slice(3), 'base64'))
    const signed = keys.some(key => {
      const expected = createHmac('sha256', key).update(signedContent).digest()
      return candidates.some(candidate => candidate.length === expected.length && timingSafeEqual(candidate, expected))
    })
    if (!signed) throw error(400, 'Invalid signature.')
    return JSON.parse(payload)
  }

  async function ownedWorkspace(c, db = pool) {
    const id = c.req.param('workspaceId')
    if (!uuid.test(id)) throw error(400, 'Invalid workspace.')
    const { rows: [workspace] } = await db.query(
      `SELECT w.id, w.polar_customer_id, w.polar_checkout_id, w.checkout_pending_until, ${billingColumns}
       FROM workspaces w JOIN workspace_members m ON m.workspace_id = w.id
       WHERE w.id = $1 AND m.user_id = $2 AND m.role = 'owner' AND w.closed_at IS NULL`, [id, c.get('user').id],
    )
    if (!workspace) throw error(403, 'Only workspace owners can manage billing.')
    if (!enabled()) throw error(409, 'Billing is not available yet.')
    return workspace
  }

  const pending = () => error(409, 'Checkout is still processing. Check Billing again shortly.')
  const subscribed = () => error(409, 'This workspace already has a subscription. Refresh Billing.')

  async function startCheckout(c) {
    // Reserve one attempt without holding a row lock during external requests.
    const workspace = await transaction(pool, async db => {
      const { id } = await ownedWorkspace(c, db)
      await db.query('SELECT id FROM workspaces WHERE id = $1 FOR NO KEY UPDATE', [id])
      const current = await ownedWorkspace(c, db)
      if (current.subscription_status && !terminalStatuses.includes(current.subscription_status)) throw subscribed()
      if (new Date(current.checkout_pending_until) > new Date()) throw pending()
      const { rows: [claim] } = await db.query(
        "UPDATE workspaces SET checkout_pending_until = date_trunc('milliseconds', now()) + interval '2 minutes' WHERE id = $1 RETURNING checkout_pending_until", [id])
      return { ...current, ...claim }
    })
    const claim = [workspace.id, workspace.checkout_pending_until]
    try {
      if (workspace.polar_checkout_id) {
        const session = await checkSession(workspace.id, workspace.polar_checkout_id)
        if (session.active) throw subscribed()
        if (session.status === 'open' && session.url) return session.url
        if (!['expired', 'failed'].includes(session.status)) throw pending()
      }
      const model = await pricingModel()
      const minCount = Math.max(workspace.billing_members + workspace.billing_invites, 1)
      if (minCount > maxSeats) throw error(409, `Reduce the team to ${maxSeats} seats before subscribing.`)
      const quantityFields = model === 'units'
        ? { units: minCount, min_units: minCount, max_units: maxSeats }
        : { seats: minCount, min_seats: minCount, max_seats: maxSeats }
      // Polar accepts whole days only. Never start charging before the promised date.
      const remainingDays = Math.ceil((trialEndsAt(workspace).getTime() - Date.now()) / day)
      const session = await polar('POST', 'checkouts/', {
        products: [productId],
        ...quantityFields,
        allow_discount_codes: true,
        metadata: { workspace_id: workspace.id },
        success_url: `${origin.origin}/app/?checkout={CHECKOUT_ID}&workspace=${workspace.id}`,
        return_url: new URL(`/app/?workspace=${workspace.id}&view=billing`, origin).href,
        currency: 'usd',
        customer_email: c.get('user').email,
        ...(remainingDays >= 1
          ? { allow_trial: true, trial_interval: 'day', trial_interval_count: remainingDays }
          : { allow_trial: false }),
      })
      if (!session?.url || !uuid.test(session.id)) throw error(503, 'Billing is temporarily unavailable. Try again.')
      const saved = await pool.query(
        `UPDATE workspaces SET polar_checkout_id = $3, billing_attempted_at = now()
           WHERE id = $1 AND checkout_pending_until = $2 AND closed_at IS NULL
             AND (subscription_status IS NULL OR subscription_status = ANY($4::text[]))`,
        [...claim, session.id, terminalStatuses])
      if (!saved.rowCount) throw pending()
      return session.url
    } finally {
      await pool.query('UPDATE workspaces SET checkout_pending_until = NULL WHERE id = $1 AND checkout_pending_until = $2', claim)
    }
  }

  function routes(app, { requireUser }) {
    app.post('/api/workspaces/:workspaceId/billing/checkout', requireUser, async c => {
      return c.json({ url: await startCheckout(c) })
    })

    app.post('/api/workspaces/:workspaceId/billing/confirm', requireUser, async c => {
      const workspace = await ownedWorkspace(c)
      const { sessionId } = await c.req.json().catch(() => ({}))
      if (typeof sessionId !== 'string' || !uuid.test(sessionId)) throw error(400, 'Invalid checkout session.')
      const session = await checkSession(workspace.id, sessionId)
      if (!session.active) {
        if (['expired', 'failed'].includes(session.status)) throw error(410, 'Checkout ended without payment. Start a new checkout.')
        throw pending()
      }
      return c.body(null, 204)
    })

    app.post('/api/workspaces/:workspaceId/billing/portal', requireUser, async c => {
      const workspace = await ownedWorkspace(c)
      if (!workspace.polar_customer_id) throw error(409, 'Subscribe first to manage billing.')
      return c.json({ url: await portalUrl() })
    })

    app.post('/api/polar/webhook', async c => {
      if (!configured) throw error(404, 'Not found.')
      const event = verifiedEvent(await c.req.text(), c.req.raw.headers)
      const object = event?.data
      // Organization webhooks deliver events for every product in the Polar org; ignore other apps.
      if (object?.product_id && object.product_id !== productId) return c.json({ received: true })
      if (event?.type?.startsWith('subscription.')) await reconcile(object?.id)
      else if (event?.type === 'checkout.updated' || event?.type?.startsWith('order.')) {
        await reconcile(object?.subscription_id)
      }
      return c.json({ received: true })
    })
  }

  return { get enabled() { return enabled() }, reconcile, end, refreshDue, trialEndsAt, retentionEndsAt, access, requireUsable, requireFreeSeat, storageLimit, summary, routes }
}
