import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { setTimeout as delay } from 'node:timers/promises'

const mailpit = 'http://127.0.0.1:55434'
export const bucket = 'http://127.0.0.1:55436'

/** Signed-in clients for the local services: `app` is the browser origin, `api` is where requests go. */
export function localHarness({ app, api = app, fetch = globalThis.fetch }) {
  const runId = randomUUID()

  function request(input, options) {
    const url = new URL(input)
    assert.ok([api, mailpit, bucket].includes(url.origin), 'Smoke test requests must stay on local services.')
    return fetch(url, { ...options, redirect: 'error', signal: AbortSignal.timeout(30_000) })
  }

  function client() {
    const cookies = new Map()
    // Emulate a different trusted proxy client for each local browser.
    const ip = '192.0.2.' + (parseInt(randomUUID().slice(0, 6), 16) % 254 + 1)
    return async (path, { method = 'GET', json, origin = app } = {}) => {
      const headers = new Headers({ Origin: origin, 'X-Real-IP': ip })
      if (json !== undefined) headers.set('Content-Type', 'application/json')
      if (cookies.size) {
        headers.set('Cookie', [...cookies].map(([name, value]) => `${name}=${value}`).join('; '))
      }
      const response = await request(`${api}${path}`, { method, headers, body: JSON.stringify(json) })
      for (const cookie of response.headers.getSetCookie()) {
        const [nameValue] = cookie.split(';', 1)
        const separator = nameValue.indexOf('=')
        const name = nameValue.slice(0, separator)
        const value = nameValue.slice(separator + 1)
        if (value) cookies.set(name, value)
        else cookies.delete(name)
      }
      return response
    }
  }

  function post(call, path, json = {}) {
    return call(path, { method: 'POST', json })
  }

  async function expect(response, status, label) {
    const result = await response
    assert.equal(result.status, status, label)
    if (status === 204) return
    if (!result.ok) {
      await result.body?.cancel()
      return
    }
    return result.json()
  }

  async function mail(path) {
    return expect(request(`${mailpit}/api/v1/${path}`), 200, 'Read local Mailpit')
  }

  async function signIn(role) {
    const call = client()
    const email = `arrowclip-${role}-${runId}@example.com`
    await expect(post(call, '/api/auth/email-otp/send-verification-otp', { email, type: 'sign-in' }), 200, `Send ${role} code`)
    for (let attempt = 0; attempt < 60; attempt++) {
      const { messages } = await mail('messages')
      const message = messages.find(({ To }) => To?.some(({ Address }) => Address === email))
      if (message) {
        const { Text } = await mail(`message/${encodeURIComponent(message.ID)}`)
        const otp = Text?.match(/Your Arrowclip sign-in code is (\d{6})\b/)?.[1]
        assert.ok(otp, `Mailpit delivered an unexpected ${role} code template.`)
        const { user } = await expect(post(call, '/api/auth/sign-in/email-otp', { email, otp }), 200, `Sign in ${role}`)
        assert.ok(user.emailVerified, `Verify ${role} email during sign-in`)
        const session = await expect(call('/api/auth/get-session'), 200, `Load ${role} session cookie`)
        assert.equal(session.user.id, user.id)
        return { call, email, id: user.id }
      }
      await delay(250)
    }
    throw new Error(`Mailpit did not receive the ${role} code.`)
  }

  return { runId, request, client, post, expect, signIn }
}
