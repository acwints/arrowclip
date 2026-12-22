import assert from 'node:assert/strict'
import { generateKeyPairSync, randomBytes, randomUUID, sign } from 'node:crypto'
import { setTimeout as delay } from 'node:timers/promises'
import pg from 'pg'

const origin = 'http://127.0.0.1:55440'
const database = 'postgresql://arrowclip:arrowclip-local@127.0.0.1:55432/arrowclip'
const clientId = 'arrowclip-local.apps.googleusercontent.com'
const run = randomUUID()
const pilot = `pilot-${run}@gmail.com`
const creator = `creator-${run}@gmail.com`
const workspace = `workspace-${run}@studio.example.test`
const unverified = `unverified-${run}@gmail.com`
const outsideGoogle = `outside-${run}@example.test`
assert.equal(process.env.DATABASE_URL, database, 'Auth smoke test requires the local database.')
Object.assign(process.env, {
  PORT: new URL(origin).port,
  BETTER_AUTH_URL: origin,
  GOOGLE_CLIENT_ID: clientId,
  GOOGLE_CLIENT_SECRET: 'arrowclip-local-auth-smoke',
  ARROWCLIP_ALLOWED_EMAILS: pilot,
  MAILPIT_URL: '',
  RESEND_API_KEY: '',
  ARROWCLIP_FROM_EMAIL: '',
})

const { privateKey, publicKey } = generateKeyPairSync('rsa', { modulusLength: 2048 })
const jwk = { ...publicKey.export({ format: 'jwk' }), kid: 'arrowclip-test', alg: 'RS256', use: 'sig' }
const profiles = new Map([
  ['pilot', { email: pilot, email_verified: true }],
  ['creator', { email: creator, email_verified: true }],
  ['workspace', { email: workspace, email_verified: true, hd: 'studio.example.test' }],
  ['unverified', { email: unverified, email_verified: false }],
  ['outsideGoogle', { email: outsideGoogle, email_verified: true }],
])
const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url')
const request = globalThis.fetch
globalThis.fetch = async (input, options) => {
  const url = new URL(input instanceof Request ? input.url : input)
  if (url.href === 'https://oauth2.googleapis.com/token') {
    const code = new URLSearchParams(options?.body ?? await input.text()).get('code')
    const profile = profiles.get(code)
    assert.ok(profile)
    const now = Math.floor(Date.now() / 1000)
    const claims = { ...profile, sub: `${code}-${run}`, name: 'Arrowclip Tester', aud: clientId, iss: 'https://accounts.google.com', iat: now, exp: now + 300 }
    const payload = `${encode({ alg: 'RS256', kid: jwk.kid })}.${encode(claims)}`
    const signature = sign('rsa-sha256', Buffer.from(payload), privateKey).toString('base64url')
    return Response.json({ id_token: `${payload}.${signature}`, access_token: 'local-test-only', token_type: 'Bearer' })
  }
  if (url.href === 'https://www.googleapis.com/oauth2/v3/certs') return Response.json({ keys: [jwk] })
  assert.equal(url.origin, origin, 'Auth smoke test requests must stay local.')
  return request(input, options)
}

const devices = []
function client() {
  const [ipHigh, ipLow] = randomBytes(2)
  const jar = new Map()
  return async (path, { json, token, appOrigin = origin } = {}) => {
    const headers = new Headers({ Origin: appOrigin, 'x-real-ip': `198.18.${ipHigh}.${ipLow}` })
    if (jar.size) headers.set('Cookie', [...jar].map(([name, value]) => `${name}=${value}`).join('; '))
    if (json) headers.set('Content-Type', 'application/json')
    if (token) headers.set('Authorization', `Bearer ${token}`)
    const response = await fetch(`${origin}${path}`, { headers, method: json ? 'POST' : 'GET', body: JSON.stringify(json), redirect: 'manual' })
    for (const cookie of response.headers.getSetCookie()) {
      const [entry] = cookie.split(';', 1)
      const equals = entry.indexOf('=')
      jar.set(entry.slice(0, equals), entry.slice(equals + 1))
    }
    return response
  }
}

async function login(browser, code) {
  const callbackURL = `${origin}/app/?user_code=EXAMPLE#join=smoke`
  const errorCallbackURL = `${origin}/app/?authError=1#join=smoke`
  const result = await browser('/api/auth/sign-in/social', {
    json: { provider: 'google', disableRedirect: true, callbackURL, errorCallbackURL },
  })
  assert.equal(result.status, 200)
  const authorization = new URL((await result.json()).url)
  assert.equal(authorization.origin, 'https://accounts.google.com')
  assert.equal(authorization.searchParams.get('redirect_uri'), `${origin}/api/auth/callback/google`)
  assert.equal(authorization.searchParams.get('code_challenge_method'), 'S256')
  const state = authorization.searchParams.get('state')
  assert.ok(state)
  const callback = await browser(`/api/auth/callback/google?${new URLSearchParams({ state, code })}`)
  assert.equal(callback.status, 302)
  return new URL(callback.headers.get('Location'))
}

const db = new pg.Pool({ connectionString: database })
try {
  await import('../railway/server.mjs')
  const anonymous = client()
  assert.deepEqual(await (await anonymous('/api/oauth/providers')).json(), { google: true, emailCode: false })
  await db.query(`insert into "user" (id, name, email, "emailVerified") values ($1, 'Pilot Member', $2, true)`, [run, pilot])

  const browser = client()
  assert.equal((await login(browser, 'pilot')).hash, '#join=smoke')
  assert.equal((await (await browser('/api/auth/get-session')).json()).user.id, run)
  const { rows } = await db.query('select "idToken", "accessToken" from "account" where "userId" = $1', [run])
  assert.deepEqual(rows[0], { idToken: null, accessToken: null })

  const newcomer = client()
  assert.equal((await login(newcomer, 'creator')).searchParams.get('user_code'), 'EXAMPLE')
  const publicSession = await (await newcomer('/api/auth/get-session')).json()
  assert.equal(publicSession.user.email, creator)
  assert.equal(publicSession.user.emailVerified, true)
  const teamBrowser = client()
  assert.equal((await login(teamBrowser, 'workspace')).searchParams.get('user_code'), 'EXAMPLE')
  assert.equal((await (await teamBrowser('/api/auth/get-session')).json()).user.email, workspace)
  for (const code of ['unverified', 'outsideGoogle']) {
    const location = await login(client(), code)
    assert.equal(location.searchParams.get('error'), 'google_email_verification_required')
    assert.equal(location.hash, '#join=smoke')
  }

  for (const platform of ['mac', 'windows']) {
    const desktop = client()
    const start = await desktop('/api/auth/device/code', { json: { client_id: `arrowclip-${platform}` } })
    assert.equal(start.status, 200)
    assert.equal(start.headers.get('Cache-Control'), 'no-store')
    const device = await start.json()
    devices.push(device.device_code)
    assert.equal(device.expires_in, 600)
    assert.equal(new URL(device.verification_uri_complete).searchParams.get('user_code'), device.user_code)
    assert.equal(new URL(device.verification_uri_complete).searchParams.get('platform'), platform === 'windows' ? 'windows' : null)
    const approval = { json: { userCode: device.user_code } }
    const exchange = { json: {
      grant_type: 'urn:ietf:params:oauth:grant-type:device_code', device_code: device.device_code, client_id: `arrowclip-${platform}`,
    } }
    assert.equal((await anonymous('/api/auth/device/approve', approval)).status, 401)
    assert.equal((await browser('/api/auth/device/approve', { ...approval, appOrigin: 'https://example.test' })).status, 403)
    assert.equal((await (await desktop('/api/auth/device/token', exchange)).json()).error, 'authorization_pending')
    assert.deepEqual(await (await browser('/api/auth/device/approve', approval)).json(), { success: true })
    await delay(device.interval * 1000)
    const results = await Promise.all([desktop('/api/auth/device/token', exchange), desktop('/api/auth/device/token', exchange)])
    assert.deepEqual(results.map(result => result.status).sort(), [200, 400])
    const { access_token: token } = await results.find(result => result.ok).json()
    assert.equal((await desktop('/api/auth/device/token', exchange)).status, 400)
    assert.equal((await desktop('/api/workspaces', { token: token.split('.')[0] })).status, 401)
    assert.equal((await desktop('/api/workspaces', { token })).status, 200)
    assert.equal((await (await desktop('/api/auth/get-session', { token })).json()).user.id, run)
    assert.equal((await desktop('/api/auth/sign-out', { token, json: {} })).status, 200)
    assert.equal((await desktop('/api/workspaces', { token })).status, 401)
    assert.equal((await browser('/api/workspaces')).status, 200)
  }
  console.log('Google signup, account linking, and Mac and Windows authorization passed.')
} finally {
  await db.query('delete from "deviceCode" where "deviceCode" = any($1)', [devices])
  await db.query('delete from "user" where email = any($1)', [[pilot, creator, workspace, unverified, outsideGoogle]])
  await db.end()
  process.kill(process.pid, 'SIGTERM')
}
