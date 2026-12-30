import { useEffect, useRef, useState, type ReactNode } from 'react'
import { api, ApiError, daysLeft, post, seatPrice, type User, type Workspace } from './api'
import { Brand, ErrorMessage, formatDay, useAction } from './ui'
import type { LoadedPosters } from './posters'
import { Library } from './recordings'
import { Team } from './team'
import { ExportLibrary } from './export'

type View = 'recordings' | 'team' | 'billing'

const dollars = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' })
const plural = (count: number, word: string) => `${count} ${word}${count === 1 ? '' : 's'}`

function Billing({ workspace, reload }: { workspace: Workspace; reload: () => void }) {
  const action = useAction()
  const pilot = workspace.access === 'open'
  const subscribe = workspace.can_subscribe
  const seats = subscribe ? workspace.member_count + workspace.reserved_invites : workspace.seats
  const plan = pilot ? 'Free Pilot' : workspace.over_capacity ? 'Over Seat Limit'
    : workspace.billing_status === 'past_due' ? 'Payment Overdue'
    : workspace.access === 'paused' ? 'Paused'
    : workspace.cancel_at_period_end ? 'Canceling'
    : workspace.access === 'trial' || workspace.billing_status === 'trialing' ? 'Free Trial' : 'Subscribed'

  return <section className="stack narrow">
    <div className="section-title">
      <h1>Billing</h1>
      <span className="tag">{plan}</span>
    </div>
    <div className="panel stack">
      {pilot ? <p>Hosted access is free during the pilot. No payment is due.</p> : <>
        <p className="plan-price"><strong>{dollars.format(seatPrice)}</strong> Per Seat, Per Month</p>
        <dl className="facts-list">
          <div><dt>Seats</dt><dd>{seats}</dd></div>
          <div><dt>Members</dt><dd>{workspace.member_count}</dd></div>
          {workspace.reserved_invites > 0 && <div><dt>Reserved For Invites</dt><dd>{workspace.reserved_invites}</dd></div>}
          <div><dt>Monthly Subtotal</dt><dd>{dollars.format(seats * seatPrice)}</dd></div>
          {workspace.access === 'trial' && <div><dt>Trial Ends</dt><dd>{formatDay(workspace.trial_ends_at)}</dd></div>}
          {!subscribe && workspace.paid_through && <div><dt>{workspace.billing_status === 'trialing' ? 'Trial Ends' : 'Period Ends'}</dt><dd>{formatDay(workspace.paid_through)}</dd></div>}
        </dl>
        {workspace.over_capacity && <p>Remove members in Team or increase seats in Billing to resume sharing.</p>}
        {workspace.grace_ends_at && <p>Update your payment method. {workspace.access === 'paused' ? 'Sharing is paused.' : 'Sharing pauses on ' + formatDay(workspace.grace_ends_at) + '.'}</p>}
        {workspace.retention_ends_at && <p>Export or subscribe before {new Date(workspace.retention_ends_at).toLocaleString()} to keep your recordings.</p>}
        {!subscribe && <p className="small muted">Use the email from checkout to manage your subscription in Polar.</p>}
        <div className="row">
          <button className="button primary" disabled={action.busy} onClick={() => void action.run(async () => {
            const path = subscribe ? 'checkout' : 'portal'
            const { url } = await post<{ url: string }>(`/workspaces/${workspace.id}/billing/${path}`)
            window.location.assign(url)
          })}>{subscribe ? 'Subscribe' : 'Manage Billing'}</button>
          <button className="button quiet" onClick={reload}>Refresh</button>
        </div>
        <ErrorMessage>{action.error}</ErrorMessage>
      </>}
    </div>
    <ExportLibrary id={workspace.id} />
  </section>
}

function CreateWorkspace({ onCreated, onCancel }: { onCreated: (id: string) => void; onCancel: () => void }) {
  const action = useAction()
  return <form className="panel stack narrow" onSubmit={event => {
    event.preventDefault()
    const name = String(new FormData(event.currentTarget).get('name')).trim()
    void action.run(async () => {
      if (!name) throw new Error('Enter a workspace name.')
      onCreated(await post<string>('/workspaces', { name }))
    })
  }}>
    <h1>New Workspace</h1>
    <label className="field">Workspace Name<input className="input" name="name" required maxLength={100} autoFocus /></label>
    <div className="row">
      <button className="button primary" disabled={action.busy}>Create Workspace</button>
      <button className="button" type="button" disabled={action.busy} onClick={onCancel}>Cancel</button>
    </div>
    <ErrorMessage>{action.error}</ErrorMessage>
  </form>
}

export function Workspaces({ user, invite, account, signOutError }: {
  user: User
  invite: string | null
  account: ReactNode
  signOutError: string
}) {
  const [workspaces, setWorkspaces] = useState<Workspace[]>()
  const key = 'arrowclip.workspace.' + user.id
  const [selected, setSelected] = useState(() => {
    try { return localStorage.getItem(key) ?? '' } catch { return '' }
  })
  const [preview, setPreview] = useState<{ name: string; expires_at: string }>()
  const [view, setView] = useState<View>('recordings')
  const [creating, setCreating] = useState(false)
  // Choosing a section again returns to its first screen, such as the library from an open recording.
  const [visit, setVisit] = useState(0)
  // Held here so it outlasts a visit to another section and ends with the sign-in.
  const posters = useRef<LoadedPosters>(new Map())
  const [loadError, setLoadError] = useState('')
  const [loadAttempt, setLoadAttempt] = useState(0)
  const join = useAction()
  const reload = () => setLoadAttempt(current => current + 1)

  useEffect(() => {
    const request = new AbortController()
    void (async () => {
      setLoadError('')
      if (invite !== null) {
        setPreview(undefined)
        const data = await post<{ name: string; expires_at: string }>('/workspace-invites/preview', { token: invite })
        if (!request.signal.aborted) setPreview(data)
        return
      }
      const query = new URLSearchParams(window.location.search)
      const checkout = query.get('checkout')
      const destination = query.get('workspace')
      if (destination && /^[0-9a-f-]{36}$/i.test(destination)) {
        setSelected(destination)
        if (checkout || query.get('view') === 'billing') setView('billing')
        if (checkout) {
          // Keep the return URL for retries. Never offer another checkout while confirmation is pending.
          try {
            await post(`/workspaces/${destination}/billing/confirm`, { sessionId: checkout })
          } catch (failure) {
            if (!(failure instanceof ApiError && [400, 403, 404, 410].includes(failure.status))) throw failure
            setLoadError(failure.message)
          }
        }
        window.history.replaceState(null, '', window.location.pathname + window.location.hash)
      }
      let rows = await api<Workspace[]>('/workspaces', { signal: request.signal })
      // A new account starts in its own workspace. An invited person joins the team's instead.
      if (!rows.length && invite === null) {
        await post('/workspaces')
        rows = await api<Workspace[]>('/workspaces', { signal: request.signal })
      }
      if (!request.signal.aborted) {
        if (workspace && !rows.some(row => row.id === workspace.id)) {
          setView('recordings')
          setSelected('')
        }
        setWorkspaces(rows)
      }
    })().catch(failure => {
      if (!request.signal.aborted) setLoadError(failure.message)
    })
    return () => request.abort()
  }, [user.id, loadAttempt, invite])

  const workspace = workspaces?.find(item => item.id === selected) ?? workspaces?.find(w => w.access === 'active') ?? workspaces?.find(w => w.access !== 'paused') ?? workspaces?.[0]
  useEffect(() => {
    if (!workspace) return
    try { localStorage.setItem(key, workspace.id) } catch { /* Private browsing */ }
  }, [key, workspace?.id])
  const owner = workspace?.role === 'owner'
  const showsLibrary = !creating && view !== 'team' && !(view === 'billing' && owner)
  const shell = (content: ReactNode, chrome?: ReactNode) => <>
    <header className="topbar">
      <Brand />
      {chrome}
      {account}
    </header>
    {signOutError && <div className="centered"><ErrorMessage>{signOutError}</ErrorMessage></div>}
    {content}
  </>

  if (invite !== null) return shell(<main className="auth-panel stack">
    <h1>{preview ? 'Join ' + preview.name : 'Join A Workspace'}</h1>
    {preview && <p>Invite expires {formatDay(preview.expires_at)}</p>}
    <ErrorMessage>{loadError}</ErrorMessage>
    <p>Accepting as <strong>{user.email}</strong></p>
    <div className="row">
      <button className="button primary" disabled={!preview || join.busy} onClick={() => void join.run(async () => {
        const id = await post<string>('/workspace-invites/accept', { token: invite })
        window.history.replaceState(null, '', window.location.pathname)
        window.dispatchEvent(new HashChangeEvent('hashchange'))
        setSelected(id)
        setView('recordings')
        setWorkspaces(undefined)
        setLoadError('')
        reload()
      })}>Accept Invite</button>
      <a className="button" href="/app/">Cancel</a>
    </div>
    <ErrorMessage>{join.error}</ErrorMessage>
  </main>)
  if (loadError && !workspaces) return shell(<main className="centered stack">
    <ErrorMessage>{loadError}</ErrorMessage>
    <button className="button start" type="button" onClick={() => {
      setLoadError('')
      reload()
    }}>Try Again</button>
    <a href="/app/">Open Workspace</a>
  </main>)
  if (!workspace) return shell(<main className="centered"><p className="muted" role="status">Loading Workspace…</p></main>)

  const remaining = daysLeft(workspace.trial_ends_at)
  return shell(<>
    <ErrorMessage>{loadError}</ErrorMessage>
    {workspace.access === 'paused' ? <div className="notice" role="status">
      <p>{owner ? 'Uploads and viewing links are paused. Review Billing to restore access.'
        : 'This workspace is paused. Contact its owner.'}</p>
      {owner && view !== 'billing' && <button className="button signal" type="button" onClick={() => setView('billing')}>Review Billing</button>}
    </div> : workspace.access === 'trial' && owner && view !== 'billing' && <div className="notice quiet" role="status">
      <p>Free Trial: {plural(remaining, 'Day')} Left</p>
      <button className="button" type="button" onClick={() => setView('billing')}>Subscribe</button>
    </div>}
    <main className="workspace">
      {creating ? <CreateWorkspace onCancel={() => setCreating(false)} onCreated={id => {
        setCreating(false)
        setSelected(id)
        setView('recordings')
        reload()
      }} /> : view === 'team' ? <Team key={workspace.id} workspace={workspace} email={user.email} onChanged={reload} /> :
        view === 'billing' && owner && <Billing key={workspace.id} workspace={workspace} reload={reload} />}
      <Library key={workspace.id} workspace={workspace} hidden={!showsLibrary} visit={visit} userId={user.id} posters={posters.current} onInvite={() => setView('team')} />
    </main>
  </>, <div className="workspace-nav">
    <span className="select workspace-switch"><select aria-label="Workspace" value={workspace.id} onChange={event => {
      if (event.currentTarget.value === 'new') return setCreating(true)
      setSelected(event.currentTarget.value)
      setCreating(false)
      setView('recordings')
    }}>
      {workspaces!.map(item => <option key={item.id} value={item.id}>{item.name}</option>)}
      <option value="new">New Workspace…</option>
    </select></span>
    <nav className="tabs" aria-label="Workspace Sections">
      {(['recordings', 'team', 'billing'] as const).filter(name => owner || name !== 'billing').map(name =>
        <button key={name} type="button" aria-current={!creating && view === name ? 'page' : undefined} onClick={() => {
          setCreating(false)
          setView(name)
          if (name === 'recordings') setVisit(current => current + 1)
        }}>{name[0].toUpperCase() + name.slice(1)}</button>)}
    </nav>
  </div>)
}
