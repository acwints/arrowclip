import { useEffect, useState } from 'react'
import { api, post, type User, type Workspace } from './api'
import googleMark from './google-g.png'
import { ErrorMessage, useAction } from './ui'

const desktop = new URLSearchParams(window.location.search).get('platform') === 'windows' ? 'PC' : 'Mac'

type SignInMethods = { google: boolean; emailCode: boolean }

function googleCallbackError() {
  const query = new URLSearchParams(window.location.search)
  if (!query.has('authError')) return ''
  return query.get('error') === 'google_email_verification_required'
    ? 'Use a verified Gmail or Google Workspace account.'
    : 'Google sign-in did not finish. Try again.'
}

export function SignIn({ joining, deviceCode, onSignedIn }: {
  joining: boolean
  deviceCode: string | null
  onSignedIn: (user: User) => void
}) {
  const google = useAction()
  const [billing, setBilling] = useState(false)
  const [methods, setMethods] = useState<SignInMethods>()
  const [loadError, setLoadError] = useState('')
  const [attempt, setAttempt] = useState(0)
  const [showEmail, setShowEmail] = useState(false)
  const [redirecting, setRedirecting] = useState(false)
  const [callbackError, setCallbackError] = useState(googleCallbackError)
  const title = deviceCode !== null ? 'Sign In To Connect Your ' + desktop : joining ? 'Sign In To Join A Workspace' : 'Sign In To Arrowclip'

  useEffect(() => {
    const request = new AbortController()
    api<{ billing: boolean }>('/plan', { signal: request.signal }).then(plan => setBilling(plan.billing)).catch(() => {})
    api<SignInMethods>('/oauth/providers', { signal: request.signal }).then(data => {
      if (!request.signal.aborted) setMethods(data)
    }).catch(() => {
      if (!request.signal.aborted) setLoadError('Could not load sign-in options. Try again.')
    })
    return () => request.abort()
  }, [attempt])

  useEffect(() => {
    const onShow = (event: PageTransitionEvent) => {
      if (event.persisted) setRedirecting(false)
    }
    window.addEventListener('pageshow', onShow)
    return () => window.removeEventListener('pageshow', onShow)
  }, [])

  function continueWithGoogle() {
    setCallbackError('')
    void google.run(async () => {
      const callback = new URL(window.location.href)
      callback.searchParams.delete('authError')
      callback.searchParams.delete('error')
      callback.searchParams.delete('error_description')
      const errorCallback = new URL(callback)
      errorCallback.searchParams.set('authError', '1')

      const { url } = await post<{ url?: string }>('/auth/sign-in/social', {
        provider: 'google',
        callbackURL: callback.href,
        errorCallbackURL: errorCallback.href,
        disableRedirect: true,
      })
      if (!url) throw new Error('Could not open Google Sign In. Try again.')
      window.location.assign(url)
      setRedirecting(true)
    })
  }

  return <main className="auth-panel stack" aria-labelledby="sign-in-title">
    <h1 id="sign-in-title">{title}</h1>
    {!joining && billing && <p className="muted">New accounts start a 7-day free trial. No card needed.</p>}
    {loadError ? <>
      <ErrorMessage>{loadError}</ErrorMessage>
      <button className="button" type="button" onClick={() => {
        setLoadError('')
        setAttempt(current => current + 1)
      }}>Try Again</button>
    </> : !methods ? <p className="muted" role="status">Loading sign-in options…</p> :
      !methods.google && !methods.emailCode ? <>
        <ErrorMessage>Sign-in is unavailable right now. Try again later.</ErrorMessage>
        <a className="button" href="/">Back To Arrowclip</a>
      </> : <>
        {methods.google && !showEmail && <>
          <button className="button google-button" type="button" disabled={google.busy || redirecting} onClick={continueWithGoogle}>
            <img src={googleMark} width="18" height="18" alt="" />
            {google.busy || redirecting ? 'Opening Google…' : 'Continue With Google'}
          </button>
          <ErrorMessage>{google.error || callbackError}</ErrorMessage>
        </>}
        {methods.emailCode && (showEmail || !methods.google ? <>
          <EmailSignIn onSignedIn={onSignedIn} autoFocus={showEmail} />
          {methods.google && <button className="button quiet" type="button" onClick={() => setShowEmail(false)}>Other Sign-In Options</button>}
        </> : <button className="button quiet" type="button" disabled={google.busy || redirecting}
          onClick={() => setShowEmail(true)}>Use An Email Code</button>)}
      </>}
    <footer className="auth-legal"><a href="/privacy/">Privacy</a></footer>
  </main>
}

function EmailSignIn({ onSignedIn, autoFocus }: { onSignedIn: (user: User) => void; autoFocus: boolean }) {
  const action = useAction()
  const [email, setEmail] = useState('')
  const [sentCount, setSentCount] = useState(0)
  const codeSent = sentCount > 0

  async function sendCode() {
    await post('/auth/email-otp/send-verification-otp', { email: email.trim(), type: 'sign-in' })
    setEmail(email.trim())
    setSentCount(count => count + 1)
  }

  return <form className="stack" onSubmit={event => {
    event.preventDefault()
    const code = new FormData(event.currentTarget).get('code')
    void action.run(async () => {
      if (!codeSent) return sendCode()
      const session = await post<{ user: User }>('/auth/sign-in/email-otp', { email, otp: String(code).trim() })
      onSignedIn(session.user)
    })
  }}>
    {codeSent ? <>
      <p className="muted" role="status">Enter the {sentCount > 1 && 'new '}code sent to <strong>{email}</strong>.</p>
      <label className="field">Sign-In Code
        <input className="input" name="code" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]{6}" maxLength={6} required autoFocus />
      </label>
    </> : <label className="field">Email
      <input className="input" type="email" autoComplete="email" maxLength={254} value={email} onChange={event => setEmail(event.currentTarget.value)}
        required autoFocus={autoFocus} />
    </label>}
    <ErrorMessage>{action.error}</ErrorMessage>
    <button type="submit" className="button primary" disabled={action.busy}>{codeSent ? 'Sign In' : 'Send Sign-In Code'}</button>
    {codeSent && <div className="form-actions">
      <button className="button quiet" type="button" disabled={action.busy} onClick={() => {
        action.clear()
        setSentCount(0)
      }}>Change Email</button>
      <button className="button quiet" type="button" disabled={action.busy} onClick={() => void action.run(sendCode)}>Resend Code</button>
    </div>}
  </form>
}

export function ConnectDesktop({ code, user }: { code: string; user: User }) {
  const action = useAction()
  const [connected, setConnected] = useState(false)

  return <main className="auth-panel stack" aria-labelledby="connect-title">
    <h1 id="connect-title">{connected ? desktop + ' Connected' : 'Connect Your ' + desktop}</h1>
    {connected ? <>
      <p role="status">Return to the Arrowclip app on your {desktop}.</p>
      <a className="button" href="/app/">Open Workspace</a>
    </> : <>
      <p>Confirm this code matches the one in Arrowclip on your {desktop}.</p>
      <p className="device-code">{code}</p>
      <p className="muted">Connecting as <strong>{user.email}</strong></p>
      <ErrorMessage>{action.error}</ErrorMessage>
      <div className="row">
        <button className="button primary" type="button" disabled={action.busy} onClick={() => void action.run(async () => {
          // A new account gets its workspace here, so the desktop app has somewhere to upload without a naming step.
          if (!(await api<Workspace[]>('/workspaces')).length) await post('/workspaces')
          const result = await post<{ success?: boolean }>('/auth/device/approve', { userCode: code })
          if (!result.success) throw new Error('Could not connect. Start again from the Arrowclip app.')
          setConnected(true)
        })}>{action.busy ? 'Connecting…' : 'Connect ' + desktop}</button>
        <a className="button" href="/app/">Cancel</a>
      </div>
    </>}
  </main>
}
