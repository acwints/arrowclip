import { createHash, createHmac, randomBytes, timingSafeEqual } from 'node:crypto'
import { deleteCookie, getCookie, setCookie } from 'hono/cookie'
import { terminalStatuses } from './billing.mjs'
import { digest, error, transaction } from './http.mjs'
import { closeWorkspace } from './workspaces.mjs'

const appCallback = 'arrowclip://auth'
const signInMinutes = 15
const codeSeconds = 120
const opaque = /^[A-Za-z0-9_-]{43}$/

export async function clearPhoneSignIns(pool) {
  await pool.query('delete from phone_sign_ins where expires_at < now()')
}

/** Sign-in for the iPhone app, and account deletion for every client. */
export function accountRoutes(app, { pool, auth, requireUser, providers, billing, origin, secret, apple, appleGrants, signToken }) {
  const secure = origin.protocol === 'https:'
  const prefix = secure ? '__Secure-' : ''
  const flowCookie = `${prefix}arrowclip.phone`
  const flowOptions = { path: '/api/phone', httpOnly: true, sameSite: 'Lax', secure }
  const flowMac = value => createHmac('sha256', secret).update(`phone-sign-in:${value}`).digest()

  // Goes through Better Auth's own route so its rate limits, state and account linking apply.
  function socialSignIn(c, body) {
    const headers = new Headers({ 'Content-Type': 'application/json', Origin: origin.origin })
    for (const name of ['x-real-ip', 'user-agent']) if (c.req.header(name)) headers.set(name, c.req.header(name))
    return auth.handler(new Request(new URL('/api/auth/sign-in/social', origin), {
      method: 'POST', headers, body: JSON.stringify(body),
    }))
  }

  if (apple) app.post('/api/phone/apple', async c => {
    const { identityToken, authorizationCode, nonce, givenName, familyName } = await c.req.json().catch(() => null) ?? {}
    const text = [identityToken, authorizationCode, nonce].every(value => typeof value === 'string' && value.length < 10_000)
    if (!text || nonce.length < 32) throw error(400, 'Apple did not return your sign-in details. Try again.')
    let claims
    try { claims = JSON.parse(Buffer.from(identityToken.split('.')[1], 'base64url')) } catch { /* Refused below */ }
    // Better Auth also accepts the hashed nonce that anyone holding the token can read. The app must know the original.
    if (claims?.nonce !== createHash('sha256').update(nonce).digest('hex')) {
      throw error(401, 'Apple sign-in could not be verified. Try again.')
    }
    const name = value => typeof value === 'string' ? value.trim().slice(0, 100) : ''
    const response = await socialSignIn(c, {
      provider: 'apple',
      idToken: { token: identityToken, nonce, user: { name: { firstName: name(givenName), lastName: name(familyName) } } },
    })
    const result = await response.json().catch(() => null)
    if (response.status === 429) throw error(429, 'Too many sign-in attempts. Wait a moment and try again.')
    if (!response.ok || typeof result?.token !== 'string') {
      throw error(401, result?.code === 'USER_EMAIL_NOT_FOUND'
        ? 'Your Apple Account did not share an email address. Use Google instead.'
        : 'Apple sign-in could not be verified. Try again.')
    }
    try {
      const grant = await apple.grant(authorizationCode)
      if (grant) {
        await pool.query(`update "account" set "refreshToken" = $1, "updatedAt" = now() where "providerId" = 'apple' and "accountId" = $2`,
          [await appleGrants.seal(apple.bundleId, grant), claims.sub])
      }
    } catch (failure) {
      // Signing in does not depend on this. Deleting the account later just cannot revoke Apple's side.
      console.error('Apple grant exchange failed', failure.message)
    }
    return c.json({ token: signToken(result.token) })
  })

  if (providers.google) {
    // Google sign-in runs in the phone's system browser. The app proves it started the flow with a PKCE verifier.
    app.get('/api/phone/google', async c => {
      const { challenge, state } = c.req.query()
      if (!opaque.test(challenge) || !opaque.test(state)) throw error(400, 'Start sign-in from the Arrowclip app.')
      const response = await socialSignIn(c, {
        provider: 'google', disableRedirect: true,
        callbackURL: new URL('/api/phone/return', origin).href,
        errorCallbackURL: new URL('/api/phone/return?failed=1', origin).href,
      })
      const { url } = await response.json().catch(() => ({}))
      if (!response.ok || !url) throw error(response.status === 429 ? 429 : 503, 'Google sign-in is unavailable. Try again.')
      const flow = `${challenge}.${state}.${Date.now()}`
      for (const cookie of response.headers.getSetCookie()) c.header('Set-Cookie', cookie, { append: true })
      setCookie(c, flowCookie, `${flow}.${flowMac(flow).toString('base64url')}`, { ...flowOptions, maxAge: signInMinutes * 60 })
      return c.redirect(url)
    })

    app.get('/api/phone/return', async c => {
      const [challenge, state, startedAt, mac] = (getCookie(c, flowCookie) ?? '').split('.')
      const expected = flowMac(`${challenge}.${state}.${startedAt}`)
      const received = Buffer.from(mac ?? '', 'base64url')
      // Without this cookie, any app could collect a session the browser already had.
      if (received.length !== expected.length || !timingSafeEqual(received, expected)
        || Date.now() - Number(startedAt) > signInMinutes * 60_000) {
        throw error(400, 'This sign-in expired. Start again from the Arrowclip app.')
      }
      deleteCookie(c, flowCookie, flowOptions)
      const finish = values => c.redirect(`${appCallback}?${new URLSearchParams({ state, ...values })}`)
      const failure = c.req.query('error')
      if (failure || c.req.query('failed')) return finish({ error: failure || 'failed' })
      const current = await auth.api.getSession({ headers: c.req.raw.headers })
      if (!current?.user?.emailVerified || new Date(current.session.createdAt).getTime() < Number(startedAt) - 1000) {
        return finish({ error: 'failed' })
      }
      const code = randomBytes(32).toString('base64url')
      await pool.query(
        `insert into phone_sign_ins (code_hash, challenge, session_id, expires_at)
         values ($1, $2, $3, now() + make_interval(secs => $4))`, [digest(code), challenge, current.session.id, codeSeconds],
      )
      // The session now belongs to the app, so signing out there leaves nothing behind in the browser.
      deleteCookie(c, `${prefix}arrowclip.session_token`, { path: '/', secure })
      return finish({ code })
    })

    app.post('/api/phone/session', async c => {
      const { code, verifier } = await c.req.json().catch(() => null) ?? {}
      const expired = () => error(400, 'This sign-in expired. Try again.')
      if (!opaque.test(code) || typeof verifier !== 'string' || !opaque.test(verifier)) throw expired()
      const { rows: [signIn] } = await pool.query(
        `delete from phone_sign_ins p using "session" s where p.code_hash = $1 and s.id = p.session_id
         returning p.challenge, p.expires_at > now() as fresh, s.token`, [digest(code)],
      )
      if (!signIn?.fresh || signIn.challenge !== createHash('sha256').update(verifier).digest('base64url')) throw expired()
      return c.json({ token: signToken(signIn.token) })
    })
  }

  // Closes every workspace the person owns. What they uploaded to someone else's workspace stays with it.
  app.delete('/api/account', requireUser, async c => {
    const user = c.get('user')
    const owned = `select w.id, w.polar_subscription_id as subscription, w.subscription_status as status,
        w.polar_checkout_id is not null or coalesce(w.checkout_pending_until > now(), false) as checkout
      from workspaces w join workspace_members m on m.workspace_id = w.id
      where m.user_id = $1 and m.role = 'owner' and w.closed_at is null`
    const live = workspace => workspace.subscription && !terminalStatuses.includes(workspace.status)
    const checkoutOpen = () => error(409, 'A checkout is still open for one of your workspaces. Finish it or try again later.')

    const { rows: before } = await pool.query(owned, [user.id])
    if (before.some(workspace => workspace.checkout)) throw checkoutOpen()
    const ended = new Set()
    for (const { subscription } of before.filter(live)) {
      try { await billing.end(subscription) } catch {
        throw error(409, 'Your subscription could not be canceled, so nothing was deleted. Try again, or contact support.')
      }
      ended.add(subscription)
    }

    const grants = await transaction(pool, async db => {
      await db.query('select id from "user" where id = $1 for update', [user.id])
      const { rows } = await db.query(`${owned} order by w.id for no key update of w`, [user.id])
      if (rows.some(workspace => workspace.checkout)) throw checkoutOpen()
      if (rows.some(workspace => live(workspace) && !ended.has(workspace.subscription))) {
        throw error(409, 'A subscription just started. Try again.')
      }
      for (const { id } of rows) {
        await closeWorkspace(db, id)
        await db.query("update workspaces set name = 'Deleted' where id = $1", [id])
      }
      await db.query('delete from workspace_invites where email = lower($1)', [user.email])
      const { rows: accounts } = await db.query(
        `select "refreshToken" from "account" where "userId" = $1 and "providerId" = 'apple' and "refreshToken" is not null`, [user.id],
      )
      await db.query('delete from "user" where id = $1', [user.id])
      return accounts.map(account => account.refreshToken)
    })
    if (apple) for (const sealed of grants) {
      try { await apple.revoke(await appleGrants.open(sealed)) } catch (failure) {
        console.error('Apple grant revocation failed', failure.message)
      }
    }
    return c.body(null, 204)
  })
}
