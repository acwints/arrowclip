// Read-only preflight. Deliberately keep remote bodies, URLs and identifiers out of logs.
import { createBilling, polarApiVersion, pricingModelForProduct } from '../railway/billing.mjs'
import { uuid } from '../railway/http.mjs'

const events = [
  'checkout.updated', 'order.paid',
  'subscription.created', 'subscription.updated', 'subscription.active', 'subscription.canceled',
  'subscription.uncanceled', 'subscription.cycled', 'subscription.revoked', 'subscription.past_due',
  'subscription.paused', 'subscription.resumed',
]

async function check() {
  const server = process.env.POLAR_SERVER?.trim()
  const token = process.env.POLAR_ACCESS_TOKEN?.trim()
  const productId = process.env.POLAR_PRODUCT_ID?.trim()
  const secret = process.env.POLAR_WEBHOOK_SECRET?.trim()
  const slug = process.env.POLAR_ORGANIZATION_SLUG?.trim()
  const result = (ok, label) => {
    console.log(ok ? 'PASS' : 'FAIL', label)
    if (!ok) process.exitCode = 1
    return ok
  }
  if (!result(['production', 'sandbox'].includes(server), 'Explicit POLAR_SERVER value of production or sandbox')
      || !result(token && secret && uuid.test(productId), 'Token, webhook secret and product UUID present')) return
  console.log('Checking Polar', server)
  const base = server === 'sandbox' ? 'https://sandbox-api.polar.sh/v1' : 'https://api.polar.sh/v1'
  let origin
  try {
    origin = new URL(process.env.BETTER_AUTH_URL)
    if (origin.protocol !== 'https:' || origin.username || origin.password || origin.pathname !== '/' || origin.search || origin.hash) {
      throw new Error()
    }
    const billing = createBilling({ origin })
    console.log('Billing rollout', billing.enabled ? 'active' : process.env.POLAR_LAUNCH_AT ? 'scheduled' : 'pilot')
  } catch {
    result(false, 'Use a public HTTPS BETTER_AUTH_URL, matching Polar environment and valid launch timestamp')
    return
  }

  async function get(path, label) {
    try {
      const response = await fetch(`${base}/${path}`, {
        method: 'GET',
        headers: { Authorization: `Bearer ${token}`, 'Polar-Version': polarApiVersion },
        redirect: 'error',
        signal: AbortSignal.timeout(15_000),
      })
      if (!result(response.ok, `${label} (HTTP ${response.status})`)) return null
      return await response.json()
    } catch {
      result(false, `${label} (network or response error)`)
      return null
    }
  }

  const product = await get(`products/${productId}`, 'Product readable')
  if (!product) return
  let model
  try {
    model = pricingModelForProduct(product)
    result(product.id === productId, `Monthly USD 7.95 per seat, quantity 1–99 via ${model}`)
  } catch {
    result(false, 'Sellable monthly USD 7.95 plan with supported pricing and quantity 1–99')
  }
  const id = product.organization_id
  if (!result(uuid.test(id), 'Product organization present')) return
  const org = await get(`organizations/${id}`, 'Organization readable')
  if (org) {
    result(org.status === 'active', 'Organization active')
    if (server === 'production') {
      // Polar can issue checkout URLs before it allows a customer to pay.
      result(org.capabilities?.checkout_payments === true, 'Live checkout payments enabled')
      result(org.capabilities?.subscription_renewals === true, 'Subscription renewals enabled')
      if (org.status === 'created') {
        if (!org.payout_account_id) console.log('ACTION Connect a payout account in Polar under Finance → Account.')
        if (!org.details_submitted_at) console.log('ACTION Complete the account checklist and submit for review.')
      }
    }
    result(Boolean(org.slug) && (!slug || slug === org.slug), 'Portal slug matches')
    const portal = org.customer_portal_settings?.subscription
    if (model) result(portal?.[`update_${model}`] === true, 'Customer portal supports quantity changes')
    result(portal?.update_plan === false && !portal.pause, 'Plan switching and pausing disabled')
    result(org.subscription_settings?.allow_multiple_subscriptions === true, 'One customer can pay for multiple workspaces')
    if (org.subscription_settings?.prevent_trial_abuse) {
      console.log('REVIEW Polar may decline repeat trials. Verify first charge dates for existing customers.')
    }
  }

  const webhookUrl = new URL('/api/polar/webhook', origin).href
  const matching = []
  let page = 1
  for (;;) {
    const hooks = await get(`webhooks/endpoints?organization_id=${id}&limit=100&page=${page}`, 'Webhooks readable')
    if (!hooks) break
    matching.push(...hooks.items.filter(h => h.enabled && h.url === webhookUrl && h.organization_id === id))
    if (++page > (hooks.pagination?.max_page ?? 1)) break
  }
  if (result(matching.length === 1, 'Exactly one enabled webhook at the configured origin')) {
    const [hook] = matching
    result(hook.format === 'raw' && hook.api_version === polarApiVersion, 'Raw payloads on matching API version')
    result(hook.secret === secret, 'Signing secret matches')
    const missing = events.filter(name => !hook.events.includes(name))
    result(!missing.length, missing.length ? `Missing events: ${missing.join(', ')}` : 'All required events subscribed')
  }
  await get(`subscriptions/?product_id=${productId}&limit=1`, 'Subscription read permission')
  await get(`checkouts/?product_id=${productId}&limit=1`, 'Checkout read permission')
  console.log('Checkout write permission, delivery and payment flow still require a sandbox transaction.')
}

check().catch(() => {
  console.error('Polar preflight could not complete. Check the API version and environment settings.')
  process.exitCode = 1
})
