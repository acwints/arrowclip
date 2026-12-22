import assert from 'node:assert/strict'
import { createHash, createPublicKey, generateKeyPairSync, randomBytes, randomUUID, sign, verify } from 'node:crypto'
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
const relay = `relay-${run}@privaterelay.appleid.com`
const bundleId = 'com.winteradvisory.arrowclip'
const serviceId = `${bundleId}.web`
const appleKey = generateKeyPairSync('ec', { namedCurve: 'P-256' })
assert.equal(process.env.DATABASE_URL, database, 'Auth smoke test requires the local database.')
Object.assign(process.env, {
  PORT: new URL(origin).port,
  BETTER_AUTH_URL: origin,
  GOOGLE_CLIENT_ID: clientId,
  GOOGLE_CLIENT_SECRET: 'arrowclip-local-auth-smoke',
  APPLE_KEY_ID: 'LOCALKEY',
  APPLE_PRIVATE_KEY: appleKey.privateKey.export({ type: 'pkcs8', format: 'pem' }).replaceAll('\n', '\\n'),
  APPLE_SERVICE_ID: serviceId,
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
const revoked = []
const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url')
const hash = value => createHash('sha256').update(value)
function idToken(claims) {
  const now = Math.floor(Date.now() / 1000)
  const payload = `${encode({ alg: 'RS256', kid: jwk.kid })}.${encode({ iat: now, exp: now + 300, ...claims })}`
  return `${payload}.${sign('rsa-sha256', Buffer.from(payload), privateKey).toString('base64url')}`
}
function appleToken(claims) {
  return idToken({ iss: 'https://appleid.apple.com', aud: bundleId, email_verified: 'true', ...claims })
}
/** Apple's side: checks the signed client secret, then answers like its token and revoke endpoints. */
function appleService(path, form) {
  const [header, claims, signature] = form.get('client_secret').split('.')
  assert.ok(verify('sha256', Buffer.from(`${header}.${claims}`),
    { key: createPublicKey(appleKey.publicKey.export({ type: 'spki', format: 'pem' })), dsaEncoding: 'ieee-p1363' }, Buffer.from(signature, 'base64url')))
  assert.equal(JSON.parse(Buffer.from(claims, 'base64url')).sub, form.get('client_id'))
  if (path === '/auth/revoke') {
    revoked.push([form.get('client_id'), form.get('token')])
    return new Response(null, { status: 200 })
  }
  const code = form.get('code')
  if (code === 'broken') return new Response('{}', { status: 400 })
  return Response.json({
    refresh_token: `grant-${code}`, access_token: 'local-test-only', token_type: 'Bearer', expires_in: 3600,
    id_token: appleToken({ aud: form.get('client_id'), sub: `apple-${run}`, email: relay }),
  })
}
const request = globalThis.fetch
globalThis.fetch = async (input, options) => {
  const url = new URL(input instanceof Request ? input.url : input)
  if (url.href === 'https://oauth2.googleapis.com/token') {
    const code = new URLSearchParams(options?.body ?? await input.text()).get('code')
    const profile = profiles.get(code)
    assert.ok(profile)
    const token = idToken({ ...profile, sub: `${code}-${run}`, name: 'Arrowclip Tester', aud: clientId, iss: 'https://accounts.google.com' })
    return Response.json({ id_token: token, access_token: 'local-test-only', token_type: 'Bearer' })
  }
  if (url.href === 'https://www.googleapis.com/oauth2/v3/certs') return Response.json({ keys: [jwk] })
  if (url.href === 'https://appleid.apple.com/auth/keys') return Response.json({ keys: [jwk] })
  if (url.origin === 'https://appleid.apple.com') return appleService(url.pathname, new URLSearchParams(options?.body ?? await input.text()))
  assert.equal(url.origin, origin, 'Auth smoke test requests must stay local.')
  return request(input, options)
}

const devices = []
function client() {
  const [ipHigh, ipLow] = randomBytes(2)
  const jar = new Map()
  return async (path, { json, form, token, appOrigin = origin, method = json || form ? 'POST' : 'GET' } = {}) => {
    const headers = new Headers({ Origin: appOrigin, 'x-real-ip': `198.18.${ipHigh}.${ipLow}` })
    if (jar.size) headers.set('Cookie', [...jar].map(([name, value]) => `${name}=${value}`).join('; '))
    if (json) headers.set('Content-Type', 'application/json')
    if (token) headers.set('Authorization', `Bearer ${token}`)
    const response = await fetch(`${origin}${path}`, { headers, method, body: form ? new URLSearchParams(form) : JSON.stringify(json), redirect: 'manual' })
    for (const cookie of response.headers.getSetCookie()) {
      const [entry] = cookie.split(';', 1)
      const equals = entry.indexOf('=')
      if (equals + 1 < entry.length) jar.set(entry.slice(0, equals), entry.slice(equals + 1))
      else jar.delete(entry.slice(0, equals))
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
  assert.deepEqual(await (await anonymous('/api/oauth/providers')).json(), { apple: true, google: true, emailCode: false })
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

  // iPhone, Google: the system browser finishes the sign-in and hands the app a code only it can use.
  const verifier = randomBytes(32).toString('base64url')
  const state = randomBytes(32).toString('base64url')
  const challenge = hash(verifier).digest('base64url')
  async function phoneGoogle(call, code) {
    const start = await call(`/api/phone/google?${new URLSearchParams({ challenge, state })}`)
    assert.equal(start.status, 302)
    const authorization = new URL(start.headers.get('Location'))
    assert.equal(authorization.origin, 'https://accounts.google.com')
    const callback = await call(`/api/auth/callback/google?${new URLSearchParams({ state: authorization.searchParams.get('state'), code })}`)
    const back = new URL(callback.headers.get('Location'))
    assert.equal(back.pathname, '/api/phone/return')
    const done = await call(back.pathname + back.search)
    assert.equal(done.status, 302)
    const result = new URL(done.headers.get('Location'))
    assert.equal(result.protocol + result.host, 'arrowclip:auth')
    assert.equal(result.searchParams.get('state'), state)
    return result.searchParams
  }
  const phone = client()
  const safari = client()
  assert.equal((await safari('/api/phone/google?challenge=short&state=short')).status, 400)
  const first = (await phoneGoogle(safari, 'creator')).get('code')
  assert.equal(await (await safari('/api/auth/get-session')).json(), null, 'The browser keeps no session')
  assert.equal((await phone('/api/phone/session', { json: { code: first, verifier: state } })).status, 400)
  assert.equal((await phone('/api/phone/session', { json: { code: first, verifier } })).status, 400, 'A wrong verifier uses up the code')
  const second = (await phoneGoogle(client(), 'creator')).get('code')
  const phoneSession = await phone('/api/phone/session', { json: { code: second, verifier } })
  assert.equal(phoneSession.status, 200)
  const phoneToken = (await phoneSession.json()).token
  assert.equal((await phone('/api/phone/session', { json: { code: second, verifier } })).status, 400, 'A code works once')
  assert.equal((await (await client()('/api/auth/get-session', { token: phoneToken })).json()).user.email, creator)
  assert.equal((await phoneGoogle(client(), 'unverified')).get('error'), 'google_email_verification_required')
  // A browser that is already signed in gives nothing to an app that skipped Google.
  assert.equal((await browser('/api/phone/return')).status, 400)
  assert.equal((await browser('/api/auth/get-session')).status, 200)

  // iPhone, Apple.
  const nonce = randomBytes(32).toString('base64url')
  const hashed = hash(nonce).digest('hex')
  const apple = (claims, more = {}) => client()('/api/phone/apple', { json: {
    identityToken: appleToken({ sub: `apple-${run}`, email: relay, nonce: hashed, ...claims }), authorizationCode: 'native', nonce, ...more,
  } })
  assert.equal((await apple({ aud: 'com.example.other' })).status, 401, 'Another app’s token')
  assert.equal((await apple({}, { nonce: hashed })).status, 401, 'The hashed nonce is not proof')
  assert.equal((await apple({ exp: 1 })).status, 401)
  assert.equal((await apple({ email_verified: 'false' })).status, 401)
  assert.equal((await client()('/api/auth/sign-in/social', { json: { provider: 'apple', idToken: { token: appleToken({ sub: 'x', email: relay }) } } })).status, 400)
  const signedIn = await apple({}, { givenName: 'Relay', familyName: 'Tester' })
  assert.equal(signedIn.status, 200)
  const { token: appleSession } = await signedIn.json()
  const appleUser = (await (await phone('/api/auth/get-session', { token: appleSession })).json()).user
  assert.deepEqual([appleUser.email, appleUser.name], [relay, 'Relay Tester'])
  const again = await (await apple({}, { authorizationCode: 'broken' })).json()
  assert.equal((await (await phone('/api/auth/get-session', { token: again.token })).json()).user.id, appleUser.id)
  const { rows: [grant] } = await db.query('select "refreshToken" from "account" where "userId" = $1', [appleUser.id])
  assert.ok(grant.refreshToken && !grant.refreshToken.includes('grant-native'), 'The Apple grant is stored encrypted')
  // The same Apple email joins the account that Google made.
  const linked = await (await apple({ sub: `apple-creator-${run}`, email: creator })).json()
  const creatorId = (await (await phone('/api/auth/get-session', { token: linked.token })).json()).user.id
  assert.equal(creatorId, publicSession.user.id)

  // Browser, Apple: a form post from Apple's origin reaches the same account.
  const web = client()
  const started = await (await web('/api/auth/sign-in/social', { json: { provider: 'apple', disableRedirect: true, callbackURL: `${origin}/app/` } })).json()
  const appleURL = new URL(started.url)
  assert.equal(appleURL.searchParams.get('client_id'), serviceId)
  assert.equal(appleURL.searchParams.get('redirect_uri'), `${origin}/api/auth/callback/apple`)
  const posted = await web('/api/auth/callback/apple', { form: { state: appleURL.searchParams.get('state'), code: 'web' }, appOrigin: 'https://appleid.apple.com' })
  assert.equal(posted.status, 302)
  const landing = new URL(posted.headers.get('Location'))
  assert.equal(new URL((await web(landing.pathname + landing.search)).headers.get('Location')).pathname, '/app/')
  assert.equal((await (await web('/api/auth/get-session')).json()).user.id, appleUser.id)

  // Deleting an account closes its workspaces, ends every session and revokes Apple's grant.
  const auth = { token: appleSession }
  const workspaceId = await (await phone('/api/workspaces', { ...auth, json: {} })).json()
  const { id: recordingId } = await (await phone(`/api/workspaces/${workspaceId}/recordings`, { ...auth, json: { title: 'Clip', contentType: 'video/mp4', byteSize: 10 } })).json()
  await phone(`/api/recordings/${recordingId}/share`, { ...auth, json: {} })
  assert.equal((await client()('/api/account', { method: 'DELETE' })).status, 401)
  assert.equal((await phone('/api/account', { ...auth, method: 'DELETE', appOrigin: 'https://example.test' })).status, 403)
  await db.query("update workspaces set checkout_pending_until = now() + interval '1 minute' where id = $1", [workspaceId])
  assert.equal((await phone('/api/account', { ...auth, method: 'DELETE' })).status, 409)
  await db.query('update workspaces set checkout_pending_until = null where id = $1', [workspaceId])
  assert.equal((await phone('/api/account', { ...auth, method: 'DELETE' })).status, 204)
  assert.deepEqual(revoked, [[bundleId, 'grant-native']])
  assert.equal((await phone('/api/workspaces', auth)).status, 401)
  assert.equal(await (await web('/api/auth/get-session')).json(), null)
  assert.equal((await db.query('select 1 from "user" where id = $1', [appleUser.id])).rowCount, 0)
  const { rows: [closed] } = await db.query(`select w.name, w.closed_at is not null as closed, r.discarded_at is not null as discarded, r.share_token_hash
    from workspaces w join recordings r on r.workspace_id = w.id where w.id = $1`, [workspaceId])
  assert.deepEqual(closed, { name: 'Deleted', closed: true, discarded: true, share_token_hash: null })
  await db.query('delete from workspaces where id = $1', [workspaceId])

  console.log('iPhone Google and Apple sign-in, Apple in the browser, and account deletion passed.')
  console.log('Google signup, account linking, and Mac and Windows authorization passed.')
} finally {
  await db.query('delete from "deviceCode" where "deviceCode" = any($1)', [devices])
  await db.query('delete from "user" where email = any($1)', [[pilot, creator, workspace, unverified, outsideGoogle, relay]])
  await db.end()
  process.kill(process.pid, 'SIGTERM')
}
