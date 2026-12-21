import { useEffect, useRef, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { api, ApiError, loadShared, post, watchToken, type UploadingData, type User, type ViewerData } from './api'
import { ConnectDesktop, SignIn } from './auth'
import { Brand, ErrorMessage, formatClock, formatDay, Player, PlayerLoading, useAction } from './ui'
import { Workspaces } from './workspaces'
import './styles.css'

function GuestRecording({ token }: { token: string }) {
  const [recording, setRecording] = useState<ViewerData | UploadingData>()
  const [failure, setFailure] = useState<Error>()
  const [attempt, setAttempt] = useState(0)
  const playReported = useRef(false)

  useEffect(() => {
    const request = new AbortController()
    let timer: number | undefined
    let waiting = false
    const load = () => loadShared(token, request.signal).then(data => {
      if (request.signal.aborted) return
      setRecording(data)
      waiting = data.uploading === true
      if (waiting) timer = window.setTimeout(load, 3_000)
    }).catch(error => {
      if (request.signal.aborted) return
      // A dropped connection while waiting is not a missing recording.
      if (waiting && !(error instanceof ApiError && error.status < 500)) {
        timer = window.setTimeout(load, 3_000)
        return
      }
      setRecording(undefined)
      setFailure(error)
    })
    void load()
    return () => {
      request.abort()
      window.clearTimeout(timer)
    }
  }, [token, attempt])

  useEffect(() => {
    if (recording) document.title = `${recording.title} · Arrowclip`
  }, [recording])

  const reload = () => {
    setFailure(undefined)
    setAttempt(current => current + 1)
  }
  const paused = failure instanceof ApiError && failure.status === 402

  return <main className="viewer">
    {failure ? <section className="panel stack">
      <h1>{paused ? 'Recording Paused' : 'Recording Unavailable'}</h1>
      <ErrorMessage>{failure.message}</ErrorMessage>
      {!paused && <button className="button start" type="button" onClick={reload}>Try Again</button>}
    </section> : recording ? <>
      <h1>{recording.title}</h1>
      {recording.uploading ? <PlayerLoading>Still uploading. It will appear here when it’s ready.</PlayerLoading> :
      <Player videoUrl={recording.videoUrl} posterUrl={recording.posterUrl} transcript={recording.transcript} refresh={reload}
        onPlaying={() => {
          if (playReported.current) return
          playReported.current = true
          void post('/view-recording/played', { token }).catch(() => { playReported.current = false })
        }}>
        <span>{formatDay(recording.createdAt)}</span>
        {recording.durationSeconds && <span>{formatClock(recording.durationSeconds)}</span>}
      </Player>}
      <aside className="made-with">
        <p>Recorded With Arrowclip</p>
        <a className="button" href="/#download">Get The Free Recorder</a>
      </aside>
    </> : <PlayerLoading />}
  </main>
}

function Account({ invite, deviceCode }: { invite: string | null; deviceCode: string | null }) {
  const [user, setUser] = useState<User | null | undefined>()
  const [loadError, setLoadError] = useState('')
  const [attempt, setAttempt] = useState(0)
  const signOut = useAction()

  useEffect(() => {
    const request = new AbortController()
    api<{ user: User } | null>('/auth/get-session', { signal: request.signal }).then(session => {
      if (!request.signal.aborted) setUser(session?.user ?? null)
    }).catch(failure => {
      if (!request.signal.aborted) setLoadError(failure.message)
    })
    return () => request.abort()
  }, [attempt])

  const account = user && <div className="account">
    {deviceCode === null && <span>{user.email}</span>}
    <button className="button quiet" type="button" disabled={signOut.busy} onClick={() =>
      void signOut.run(async () => {
        await post('/auth/sign-out')
        setUser(null)
      })
    }>Sign Out</button>
  </div>

  if (user && deviceCode === null && !loadError) {
    return <Workspaces key={user.id} user={user} invite={invite} account={account} signOutError={signOut.error} />
  }
  return <>
    <header className="topbar"><Brand />{account}</header>
    {signOut.error && <div className="centered"><ErrorMessage>{signOut.error}</ErrorMessage></div>}
    {loadError ? <main className="centered stack">
      <ErrorMessage>{loadError}</ErrorMessage>
      <button className="button start" type="button" onClick={() => {
        setLoadError('')
        setAttempt(current => current + 1)
      }}>Try Again</button>
    </main> : user === undefined ? <main className="centered"><p className="muted" role="status">Loading Arrowclip…</p></main> :
      !user ? <SignIn joining={invite !== null} deviceCode={deviceCode} onSignedIn={setUser} /> :
        <ConnectDesktop key={deviceCode} code={deviceCode!} user={user} />}
  </>
}

function App() {
  const [hash, setHash] = useState(window.location.hash)
  useEffect(() => {
    const change = () => setHash(window.location.hash)
    window.addEventListener('hashchange', change)
    return () => window.removeEventListener('hashchange', change)
  }, [])
  const watch = watchToken()
  if (watch !== null) return <>
    <header className="topbar">
      <Brand />
      <a className="button" href="/">Try Arrowclip Free</a>
    </header>
    <GuestRecording key={watch} token={watch} />
  </>
  return <Account invite={new URLSearchParams(hash.slice(1)).get('join')}
    deviceCode={new URLSearchParams(window.location.search).get('user_code')} />
}

createRoot(document.getElementById('root')!).render(<App />)
