import { createPrivateKey, sign } from 'node:crypto'

export const appleOrigin = 'https://appleid.apple.com'
const teamId = 'VRTT45LLND'
const bundleId = 'com.winteradvisory.arrowclip'
const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url')

/** Sign in with Apple for the iPhone app, and for browsers when a Services ID is configured. */
export function createApple() {
  const keyId = process.env.APPLE_KEY_ID?.trim()
  const pem = process.env.APPLE_PRIVATE_KEY?.replaceAll('\\n', '\n').trim()
  const serviceId = process.env.APPLE_SERVICE_ID?.trim()
  if (!keyId || !pem) return null
  const key = createPrivateKey(pem)

  // Apple accepts a signed token as the client secret for up to six months, so each request makes its own.
  function clientSecret(clientId) {
    const now = Math.floor(Date.now() / 1000)
    const payload = `${encode({ alg: 'ES256', kid: keyId })}.${encode({
      iss: teamId, iat: now, exp: now + 300, aud: appleOrigin, sub: clientId,
    })}`
    return `${payload}.${sign('sha256', Buffer.from(payload), { key, dsaEncoding: 'ieee-p1363' }).toString('base64url')}`
  }

  async function request(path, clientId, fields) {
    const response = await fetch(`${appleOrigin}/auth/${path}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ client_id: clientId, client_secret: clientSecret(clientId), ...fields }).toString(),
      signal: AbortSignal.timeout(10_000),
    })
    if (!response.ok) throw new Error(`Apple ${path} returned ${response.status}`)
    return response
  }

  return {
    bundleId,
    serviceId,
    clientSecret,
    /** The long-lived grant for a one-time code, kept only so that deleting an account can revoke it. */
    async grant(code) {
      const response = await request('token', bundleId, { grant_type: 'authorization_code', code })
      return (await response.json()).refresh_token ?? null
    },
    async revoke({ clientId, token }) {
      await request('revoke', clientId, { token, token_type_hint: 'refresh_token' })
    },
  }
}
