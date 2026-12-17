import { useEffect, useState } from 'react'
import { api, linkFor, post, type Workspace } from './api'
import { CopyLink, ErrorMessage, formatDay, useAction } from './ui'

type Member = { user_id: string; email: string; role: Workspace['role'] }
type Invite = { id: string; email: string; expires_at: string }
type Invitations = { invites: Invite[]; emailEnabled: boolean; canTransfer: boolean; canClose: boolean }
type Delivery = { email: string; url: string; sent: boolean }

export function Team({ workspace, onChanged }: { workspace: Workspace; onChanged: () => void }) {
  const [team, setTeam] = useState<(Invitations & { members: Member[] })>()
  const [delivery, setDelivery] = useState<Delivery>()
  const action = useAction()
  const scope = `/workspaces/${workspace.id}`
  const owner = workspace.role === 'owner'
  const paused = workspace.access === 'paused'

  async function refresh() {
    const [members, invitations] = await Promise.all([
      api<Member[]>(`${scope}/members`), api<Invitations>(`${scope}/invites`),
    ])
    setTeam({ members, ...invitations })
  }
  useEffect(() => {
    if (owner) void action.run(refresh)
  }, [workspace.id, owner])

  function change(work: () => Promise<void>, stay = true) {
    void action.run(async () => {
      setDelivery(undefined)
      await work()
      onChanged()
      if (stay) await refresh()
    })
  }

  function invite(email: string, form?: HTMLFormElement) {
    change(async () => {
      const result = await post<{ token: string; sent: boolean }>(`${scope}/invites`, { email, deliver: true })
      setDelivery({ email, url: linkFor('join', result.token), sent: result.sent })
      form?.reset()
    })
  }

  if (!owner) return <section className="stack narrow">
    <h1>Team</h1>
    <button className="button danger start" type="button" disabled={action.busy} onClick={() => {
      if (!window.confirm(`Leave “${workspace.name}”? Your recordings will stay with the team. You’ll need an invitation to return.`)) return
      change(() => post(`${scope}/leave`), false)
    }}>Leave Workspace</button>
    <ErrorMessage>{action.error}</ErrorMessage>
  </section>

  if (!team) return <section className="stack narrow">
    {action.error ? <>
      <ErrorMessage>{action.error}</ErrorMessage>
      <button className="button start" type="button" onClick={() => void action.run(refresh)}>Try Again</button>
    </> : <p className="muted" role="status">Loading Team…</p>}
  </section>

  const occupied = team.members.length + team.invites.length
  return <section className="stack narrow">
    <div className="section-title">
      <h1>Team</h1>
      {workspace.access === 'active' && <span className="tag">
        {occupied} of {workspace.seats} seats in use{team.invites.length > 0 && ` · ${team.invites.length} pending`}
      </span>}
    </div>
    <ErrorMessage>{action.error}</ErrorMessage>
    {!paused && <form className="panel stack" onSubmit={event => {
      event.preventDefault()
      const form = event.currentTarget
      invite(String(new FormData(form).get('email')).trim(), form)
    }}>
      <div className="inline-form">
        <label className="field">Teammate Email<input className="input" name="email" type="email" required maxLength={254} /></label>
        <button className="button primary" type="submit" disabled={action.busy}>
          {team.emailEnabled ? 'Send Invite' : 'Create Invite Link'}
        </button>
      </div>
      {delivery && <>
        <p className="small" role="status" style={{ overflowWrap: 'anywhere' }}>
          {delivery.sent ? `Invitation sent to ${delivery.email}.`
            : `${team.emailEnabled ? 'Email delivery failed. ' : ''}Share this link with ${delivery.email}.`}
        </p>
        <CopyLink key={delivery.url} url={delivery.url} label="Invite Link" fresh={!delivery.sent} />
      </>}
    </form>}
    {team.invites.length > 0 && <section className="stack">
      <h2>Pending Invitations</h2>
      <ul className="member-list">
        {team.invites.map(item => <li key={item.id} style={{ flexWrap: 'wrap' }}>
          <div style={{ flex: '1 1 15rem', overflowWrap: 'anywhere' }}>
            {item.email}
            <div className="small muted">Expires {formatDay(item.expires_at)}</div>
          </div>
          <div className="row">
            {!paused && <button className="button" type="button" disabled={action.busy} onClick={() => {
              if (window.confirm(`Replace the invitation for ${item.email}? The old link will stop working.`)) invite(item.email)
            }}>{team.emailEnabled ? 'Resend' : 'New Link'}</button>}
            <button className="button quiet danger" type="button" disabled={action.busy} onClick={() => {
              if (window.confirm(`Cancel the invitation for ${item.email}?`)) {
                change(() => api(`${scope}/invites/${item.id}`, { method: 'DELETE' }))
              }
            }}>Cancel</button>
          </div>
        </li>)}
      </ul>
    </section>}
    <section className="stack">
      <h2>Members</h2>
      <ul className="member-list">
        {team.members.map(member => <li key={member.user_id} style={{ flexWrap: 'wrap' }}>
          <span style={{ flex: '1 1 14rem', overflowWrap: 'anywhere' }}>{member.email}</span>
          <div className="row">
            <span className="tag">{member.role === 'owner' ? 'Owner' : 'Member'}</span>
            {member.role === 'member' && <button className="button quiet danger" type="button" disabled={action.busy}
              aria-label={`Remove ${member.email}`}
              onClick={() => {
                if (!window.confirm(`Remove ${member.email}? Their recordings and shared links will stay with the team.`)) return
                change(() => api(`${scope}/members/${encodeURIComponent(member.user_id)}`, { method: 'DELETE' }))
              }}>Remove</button>}
          </div>
        </li>)}
      </ul>
    </section>
    {team.members.length > 1 && (team.canTransfer
      ? <form className="inline-form" onSubmit={event => {
        event.preventDefault()
        const userId = new FormData(event.currentTarget).get('owner')
        const next = team.members.find(member => member.user_id === userId)
        if (!next || !window.confirm(`Make ${next.email} the owner of “${workspace.name}”? You’ll lose access to team and billing controls.`)) return
        change(() => post(`${scope}/transfer`, { userId }), false)
      }}>
        <label className="field">New Owner<span className="select">
          <select required name="owner" defaultValue="">
            <option value="" disabled>Choose a member</option>
            {team.members.filter(member => member.role === 'member').map(member =>
              <option value={member.user_id} key={member.user_id}>{member.email}</option>)}
          </select>
        </span></label>
        <button className="button" disabled={action.busy}>Transfer Ownership</button>
      </form>
      : <a className="small start" href="mailto:andrew@winteradvisory.llc?subject=Arrowclip%20workspace%20transfer">Contact Support To Transfer Ownership</a>)}
    {team.canClose && <button className="button danger start" disabled={action.busy} type="button" onClick={() => {
      const name = window.prompt(`Closing “${workspace.name}” deletes all recordings, links, and invitations for everyone. Enter the workspace name to confirm.`)
      if (name === null) return
      change(() => post(`${scope}/close`, { name }), false)
    }}>Close Workspace</button>}
  </section>
}
