// Local sign-in and invitation tests use Mailpit. Hosted delivery uses the verified Resend sender.
export function createMailer(origin) {
  const mailpit = origin.protocol === 'http:' && process.env.MAILPIT_URL
  const from = process.env.ARROWCLIP_FROM_EMAIL?.trim()
  const key = process.env.RESEND_API_KEY?.trim()
  if (!mailpit && !(from && key)) return null

  return async (email, subject, text) => {
    const headers = { 'Content-Type': 'application/json' }
    if (!mailpit) headers.Authorization = `Bearer ${key}`
    const body = mailpit
      ? { From: { Email: from || 'arrowclip@example.test' }, To: [{ Email: email }], Subject: subject, Text: text }
      : { from, to: [email], subject, text }
    const response = await fetch(mailpit ? new URL('/api/v1/send', mailpit) : 'https://api.resend.com/emails', {
      method: 'POST', signal: AbortSignal.timeout(10_000), headers, body: JSON.stringify(body),
    })
    await response.body?.cancel()
    if (!response.ok) throw new Error(`Email delivery failed (${response.status})`)
  }
}
