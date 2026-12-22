import { useEffect, useState } from 'react'
import { api, post, type User, type Workspace } from './api'
import googleMark from './google-g.png'
import { ErrorMessage, useAction } from './ui'

const desktop = new URLSearchParams(window.location.search).get('platform') === 'windows' ? 'PC' : 'Mac'

type Provider = 'apple' | 'google'
type SignInMethods = { apple?: boolean; google: boolean; emailCode: boolean }

function callbackErrorMessage() {
  const query = new URLSearchParams(window.location.search)
  if (!query.has('authError')) return ''
  return query.get('error') === 'google_email_verification_required'
    ? 'Use a verified Gmail or Google Workspace account.'
    : 'Sign-in did not finish. Try again.'
}

export function SignIn({ joining, deviceCode, onSignedIn }: {
  joining: boolean
  deviceCode: string | null
  onSignedIn: (user: User) => void
}) {
  const social = useAction()
  const [billing, setBilling] = useState(false)
  const [methods, setMethods] = useState<SignInMethods>()
  const [loadError, setLoadError] = useState('')
  const [attempt, setAttempt] = useState(0)
  const [showEmail, setShowEmail] = useState(false)
  const [redirecting, setRedirecting] = useState<Provider>()
  const [callbackError, setCallbackError] = useState(callbackErrorMessage)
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
      if (event.persisted) setRedirecting(undefined)
    }
    window.addEventListener('pageshow', onShow)
    return () => window.removeEventListener('pageshow', onShow)
  }, [])

  function continueWith(provider: Provider) {
    setCallbackError('')
    setRedirecting(provider)
    void social.run(async () => {
      const callback = new URL(window.location.href)
      callback.searchParams.delete('authError')
      callback.searchParams.delete('error')
      callback.searchParams.delete('error_description')
      const errorCallback = new URL(callback)
      errorCallback.searchParams.set('authError', '1')

      const { url } = await post<{ url?: string }>('/auth/sign-in/social', {
        provider,
        callbackURL: callback.href,
        errorCallbackURL: errorCallback.href,
        disableRedirect: true,
      })
      if (!url) throw new Error('Could not open sign-in. Try again.')
      window.location.assign(url)
    }, () => setRedirecting(undefined))
  }
  const hasSocial = methods && (methods.apple || methods.google)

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
      !hasSocial && !methods.emailCode ? <>
        <ErrorMessage>Sign-in is unavailable right now. Try again later.</ErrorMessage>
        <a className="button" href="/">Back To Arrowclip</a>
      </> : <>
        {hasSocial && !showEmail && <>
          {methods.apple && <button className="button apple-button" type="button" disabled={!!redirecting} onClick={() => continueWith('apple')}>
            <svg width="15" height="18" viewBox="0 0 814 1000" fill="currentColor" aria-hidden="true"><path d="M788 341c-6 4-108 62-108 190 0 148 130 200 134 202-1 3-21 72-69 142-43 62-88 124-156 124s-86-40-165-40c-77 0-104 41-167 41s-106-57-156-127C43 790 0 663 0 542c0-194 126-297 250-297 66 0 121 43 163 43 39 0 101-46 176-46 29 0 131 3 199 99zM554 159c31-37 53-88 53-139 0-7-1-14-2-20-50 2-110 34-146 76-28 32-55 83-55 135 0 8 1 16 2 18 3 1 8 1 13 1 45 0 102-30 135-71z" /></svg>
            {redirecting === 'apple' ? 'Opening Apple…' : 'Continue With Apple'}
          </button>}
          {methods.google && <button className="button google-button" type="button" disabled={!!redirecting} onClick={() => continueWith('google')}>
            <img src={googleMark} width="18" height="18" alt="" />
            {redirecting === 'google' ? 'Opening Google…' : 'Continue With Google'}
          </button>}
          <ErrorMessage>{social.error || callbackError}</ErrorMessage>
        </>}
        {methods.emailCode && (showEmail || !hasSocial ? <>
          <EmailSignIn onSignedIn={onSignedIn} autoFocus={showEmail} />
          {hasSocial && <button className="button quiet" type="button" onClick={() => setShowEmail(false)}>Other Sign-In Options</button>}
        </> : <button className="button quiet" type="button" disabled={!!redirecting}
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
