import { useEffect, useRef, useState, type DragEvent } from 'react'
import {
  api, ApiError, linkFor, loadRecording, maxTranscriptLength, maxVideoBytes, post, uploadPoster, uploadVideo, videoPreview,
  type Recording, type ViewerData, type Workspace,
} from './api'
import { dropStalePosters, type LoadedPosters } from './posters'
import {
  CopyLink, ErrorMessage, formatClock, formatDay, formatViews, Icon, icons, Player, PlayerLoading, useAction,
} from './ui'

const mimeTypes = new Map([['mp4', 'video/mp4'], ['webm', 'video/webm']])
const storageNumber = new Intl.NumberFormat(undefined, { maximumFractionDigits: 1 })
const gb = 1024 ** 3

type StorageUsage = { used_bytes: number; limit_bytes: number }
type Opened = Pick<Recording, 'id' | 'title' | 'created_by' | 'has_share_link'>
type Draft = { file: File; title: string; contentType: string; id?: string; sent?: boolean }

const formatStorage = (bytes: number) => bytes >= gb
  ? `${storageNumber.format(bytes / gb)} GB`
  : `${storageNumber.format(bytes / 1024 ** 2)} MB`

const deleteRecording = (id: string) => api<void>(`/recordings/${id}`, { method: 'DELETE' })
const patchRecording = (id: string, changes: { title?: string; transcript?: string }) =>
  api<void>(`/recordings/${id}`, { method: 'PATCH', body: JSON.stringify(changes) })

function RecordingDetail({ recording, canManage, paused, close }: {
  recording: Opened
  paused: boolean
  canManage: boolean
  close: () => void
}) {
  const [media, setMedia] = useState<ViewerData>()
  const [loadError, setLoadError] = useState('')
  const [attempt, setAttempt] = useState(0)
  const [title, setTitle] = useState(recording.title)
  const [titleDraft, setTitleDraft] = useState(recording.title)
  const [shareUrl, setShareUrl] = useState('')
  const [shared, setShared] = useState(recording.has_share_link)
  const [needsReplace, setNeedsReplace] = useState(false)
  const transcriptFile = useRef<HTMLInputElement>(null)
  const action = useAction()

  useEffect(() => {
    const request = new AbortController()
    setLoadError('')
    loadRecording({ recordingId: recording.id }, request.signal).then(data => {
      if (!request.signal.aborted) setMedia(data)
    }).catch(failure => {
      if (request.signal.aborted) return
      setMedia(undefined)
      setLoadError(failure.message)
    })
    return () => request.abort()
  }, [recording.id, attempt])

  const reload = () => setAttempt(current => current + 1)
  const share = (replace: boolean) => void action.run(async () => {
    try {
      const token = await post<string>(`/recordings/${recording.id}/share`, { replace })
      setShareUrl(linkFor('watch', token))
      setShared(true)
      setNeedsReplace(false)
    } catch (failure) {
      // A link made before links could be copied again has to be replaced to be read.
      if (failure instanceof ApiError && failure.status === 409) setNeedsReplace(true)
      throw failure
    }
  })

  return <section className="recording-detail stack">
    <button type="button" className="button quiet back" onClick={close}><Icon path={icons.back} size={16} />Recordings</button>
    <div className="detail-head">
      {canManage ? <input className="title-input" aria-label="Title" maxLength={200} value={titleDraft}
        onChange={event => setTitleDraft(event.currentTarget.value)}
        onKeyDown={event => { if (event.key === 'Enter') event.currentTarget.blur() }}
        onBlur={() => {
          const next = titleDraft.trim()
          if (!next || next === title) return setTitleDraft(title)
          void action.run(async () => {
            await patchRecording(recording.id, { title: next })
            setTitle(next)
            setTitleDraft(next)
          })
        }} /> : <h1>{title}</h1>}
      <div className="row">
        {canManage && !paused && <button className="button primary" type="button" disabled={action.busy} onClick={() => share(false)}>
          <Icon path={icons.link} />Copy Link
        </button>}
        {media?.downloadUrl && <a className="button" href={media.downloadUrl}><Icon path={icons.download} />Download</a>}
        {canManage && <button className="button quiet danger" type="button" disabled={action.busy} onClick={() => {
          if (!window.confirm(`Delete “${title}” from this workspace?`)) return
          void action.run(async () => {
            await deleteRecording(recording.id)
            close()
          })
        }}>Delete</button>}
      </div>
    </div>
    <ErrorMessage>{action.error}</ErrorMessage>
    {canManage && (shared || needsReplace) && <div className="panel link-panel">
      {shareUrl && <CopyLink key={shareUrl} url={shareUrl} fresh />}
      <div className="row">
        {shareUrl && <span className="muted small">Anyone with this link can watch{media?.transcript ? ' and read the transcript' : ''}.</span>}
        {!paused && <button className="button quiet" type="button" disabled={action.busy} onClick={() => {
          if (!window.confirm('Replace this link? The current link will stop working.')) return
          share(true)
        }}>Replace Link</button>}
        {shared && <button className="button quiet danger" type="button" disabled={action.busy} onClick={() => {
          if (!window.confirm('Revoke this link? It will stop working.')) return
          void action.run(async () => {
            await api<void>(`/recordings/${recording.id}/share`, { method: 'DELETE' })
            setShareUrl('')
            setShared(false)
            setNeedsReplace(false)
          })
        }}>Revoke Link</button>}
      </div>
    </div>}
    {loadError ? <div className="row">
      <ErrorMessage>{loadError}</ErrorMessage>
      <button className="button" type="button" onClick={reload}>Try Again</button>
    </div> : media ? <Player videoUrl={media.videoUrl} posterUrl={media.posterUrl} transcript={media.transcript} refresh={reload}>
      <span>{formatDay(media.createdAt)}</span>
      {media.durationSeconds && <span>{formatClock(media.durationSeconds)}</span>}
      {media.viewCount !== undefined && <span>{formatViews(media.viewCount)}</span>}
      {shared && <span className="tag">Link On</span>}
    </Player> : <PlayerLoading />}
    {canManage && media && !media.transcript && <div>
      <input ref={transcriptFile} className="sr-only" type="file" accept=".txt,text/plain" tabIndex={-1} aria-hidden="true"
        onChange={event => {
          const file = event.currentTarget.files?.[0]
          event.currentTarget.value = ''
          if (file) void action.run(async () => {
            const text = file.size <= maxTranscriptLength * 4 ? (await file.text()).trim() : ''
            if (!text || [...text].length > maxTranscriptLength || text.includes('\u0000')) {
              throw new Error('Choose a text file with at most 200,000 characters.')
            }
            await patchRecording(recording.id, { transcript: text })
            reload()
          })
        }} />
      <button className="button quiet" type="button" disabled={action.busy} onClick={() => transcriptFile.current?.click()}>
        Add Transcript
      </button>
    </div>}
  </section>
}

function Setup({ steps, onHide }: {
  steps: { label: string; done: boolean; action?: { label: string; run: () => void } }[]
  onHide: () => void
}) {
  return <section className="setup panel" aria-labelledby="setup-title">
    <div className="section-title">
      <h2 id="setup-title">Get Set Up</h2>
      <button className="button quiet" type="button" onClick={onHide}>Hide</button>
    </div>
    <ol>
      {steps.map(step => <li key={step.label} className={step.done ? 'done' : undefined}>
        <span className="step-state">{step.done && <Icon path={icons.check} size={14} />}</span>
        <span>{step.label}{step.done && <span className="sr-only"> (Done)</span>}</span>
        {!step.done && step.action && <button className="button" type="button" onClick={step.action.run}>{step.action.label}</button>}
      </li>)}
    </ol>
  </section>
}

function Thumbnail({ id, url, signedAt, loaded }: { id: string; url: string; signedAt: number; loaded: LoadedPosters }) {
  const [, setFailed] = useState('')
  const src = loaded.get(id)?.url ?? url
  return <img src={src} alt="" loading="lazy" onLoad={() => {
    if (src === url) loaded.set(id, { url, signedAt })
  }} onError={() => {
    // Falls back to the newest address.
    loaded.delete(id)
    setFailed(src)
  }} />
}

export function Library({ workspace, hidden, visit, userId, posters, onInvite }: {
  workspace: Workspace
  // Stays mounted behind other sections so a running upload keeps its progress.
  hidden: boolean
  visit: number
  userId: string
  posters: LoadedPosters
  onInvite: () => void
}) {
  const [recordings, setRecordings] = useState<Recording[]>()
  const [listedAt, setListedAt] = useState(0)
  const [usage, setUsage] = useState<StorageUsage>()
  const [open, setOpen] = useState<Opened>()
  const [error, setError] = useState('')
  const [attempt, setAttempt] = useState(0)
  const [uploading, setUploading] = useState('')
  const [progress, setProgress] = useState(0)
  const [dragging, setDragging] = useState(false)
  const setupKey = `arrowclip:setup-hidden:${workspace.id}`
  const [setupHidden, setSetupHidden] = useState(() => localStorage.getItem(setupKey) !== null)
  const draft = useRef<Draft>(null)
  const picker = useRef<HTMLInputElement>(null)
  const upload = useAction()
  const action = useAction()

  const reload = () => setAttempt(current => current + 1)
  useEffect(() => setOpen(undefined), [visit])
  useEffect(() => {
    const request = new AbortController()
    setError('')
    const scope = `/workspaces/${workspace.id}`
    // Taken before the API signs, on this browser's clock, so the server's clock never matters.
    const requestedAt = Date.now()
    api<Recording[]>(`${scope}/recordings`, { signal: request.signal }).then(rows => {
      if (request.signal.aborted) return
      dropStalePosters(posters, rows, Date.now())
      setRecordings(rows)
      setListedAt(requestedAt)
    }).catch(failure => {
      if (!request.signal.aborted) setError(failure.message)
    })
    api<StorageUsage>(`${scope}/storage`, { signal: request.signal }).then(data => {
      if (!request.signal.aborted) setUsage(data)
    }).catch(() => {
      if (!request.signal.aborted) setUsage(undefined)
    })
    return () => request.abort()
  }, [workspace.id, attempt, visit])

  // The draft survives a failed attempt so Retry continues the same upload instead of starting over.
  const send = () => void upload.run(async () => {
    const current = draft.current!
    if (!current.id) {
      const { poster, duration } = await videoPreview(current.file)
      const { id } = await post<{ id: string }>(`/workspaces/${workspace.id}/recordings`, {
        title: current.title, contentType: current.contentType, byteSize: current.file.size, durationSeconds: duration ?? undefined,
      })
      current.id = id
      // The thumbnail is optional; the recording is complete without it.
      if (poster) await uploadPoster(id, poster).catch(() => {})
    }
    if (!current.sent) {
      await uploadVideo(current.id, current.file, setProgress)
      current.sent = true
    }
    await post<void>(`/recordings/${current.id}/finish`)
    draft.current = null
    setUploading('')
    setOpen({ id: current.id, title: current.title, created_by: userId, has_share_link: false })
  })

  function start(file: File | undefined) {
    if (workspace.access === 'paused' || !file || draft.current) return
    const contentType = mimeTypes.get(file.name.toLowerCase().split('.').pop() ?? '')
    if (!contentType || !file.size || file.size > maxVideoBytes) {
      return void upload.run(async () => { throw new Error('Choose an MP4 or WebM video up to 1 GB.') })
    }
    const title = file.name.replace(/\.(mp4|webm)$/i, '').trim().slice(0, 200) || 'Recording'
    draft.current = { file, title, contentType }
    setProgress(0)
    setUploading(title)
    send()
  }

  const canManage = (recording: Opened) => workspace.role === 'owner' || recording.created_by === userId
  const paused = workspace.access === 'paused'
  if (open && hidden) return null
  if (open) return <RecordingDetail key={open.id} recording={open} paused={paused} canManage={canManage(open)} close={() => {
    setOpen(undefined)
    reload()
  }} />

  const owner = workspace.role === 'owner'
  const empty = recordings?.length === 0 && !uploading
  // The upload shown above is not an incomplete one.
  const listed = recordings?.filter(recording => !uploading || recording.id !== draft.current?.id)
  const steps = [
    { label: 'Record Or Upload A Video', done: !!recordings?.some(recording => recording.status === 'ready') },
    { label: 'Copy A Viewing Link', done: !!recordings?.some(recording => recording.has_share_link) },
    { label: 'Invite A Teammate', done: workspace.member_count > 1, action: { label: 'Invite', run: onInvite } },
  ]
  const choose = () => picker.current?.click()
  const drop = {
    onDragOver: (event: DragEvent) => {
      if (!event.dataTransfer.types.includes('Files')) return
      event.preventDefault()
      setDragging(true)
    },
    onDragLeave: (event: DragEvent) => {
      if (!event.currentTarget.contains(event.relatedTarget as Node | null)) setDragging(false)
    },
    onDrop: (event: DragEvent) => {
      event.preventDefault()
      setDragging(false)
      start(event.dataTransfer.files[0])
    },
  }

  return <section hidden={hidden} className={dragging ? 'library stack dragging' : 'library stack'} {...drop}>
    <input ref={picker} className="sr-only" type="file" accept=".mp4,.webm" tabIndex={-1} aria-hidden="true" onChange={event => {
      start(event.currentTarget.files?.[0])
      event.currentTarget.value = ''
    }} />
    <div className="section-title">
      <h1>Recordings</h1>
      {!paused && !empty && <button className="button primary" type="button" disabled={!!uploading} onClick={choose}>
        <Icon path={icons.upload} />Upload Recording
      </button>}
    </div>
    {owner && !paused && recordings && !setupHidden && !steps.every(step => step.done) && <Setup steps={steps} onHide={() => {
      localStorage.setItem(setupKey, '1')
      setSetupHidden(true)
    }} />}
    {uploading && <div className="panel upload-status">
      <div className="row">
        <strong>{uploading}</strong>
        <span className="muted">{upload.busy ? `Uploading ${progress}%` : 'Upload Interrupted'}</span>
      </div>
      <progress value={progress} max={100} aria-label="Upload Progress" />
      {!upload.busy && <div className="row">
        <button className="button primary" type="button" onClick={send}>Retry Upload</button>
        <button className="button" type="button" disabled={action.busy} onClick={() => void action.run(async () => {
          if (draft.current?.id) await deleteRecording(draft.current.id)
          draft.current = null
          setUploading('')
          upload.clear()
          reload()
        })}>Discard</button>
      </div>}
    </div>}
    <ErrorMessage>{upload.error || action.error}</ErrorMessage>
    {error ? <div className="row">
      <ErrorMessage>{error}</ErrorMessage>
      <button className="button" type="button" onClick={reload}>Try Again</button>
    </div> : !listed ? <p className="muted" role="status">Loading Recordings…</p> : empty && paused ? <p>No recordings</p> : empty ? <div className="dropzone">
      <Icon path={icons.upload} size={28} />
      <h2>Drop A Recording Here</h2>
      <p className="muted">MP4 or WebM, up to 1 GB</p>
      <div className="row">
        <button className="button primary" type="button" onClick={choose}>Choose Video</button>
        <a className="button" href="/#download">Get The Free Recorder</a>
      </div>
    </div> : <ul className="recording-grid">
      {listed.map(recording => <li key={recording.id}>
        {recording.status === 'ready' ? <button type="button" className="recording-card" onClick={() => setOpen(recording)}>
          <span className="thumb">
            {recording.poster_url ? <Thumbnail id={recording.id} url={recording.poster_url} signedAt={listedAt} loaded={posters} /> : <Icon path={icons.play} size={28} />}
            {recording.duration_seconds && <span className="duration">{formatClock(recording.duration_seconds)}</span>}
          </span>
          <span className="recording-title">{recording.title}</span>
          <span className="recording-meta">
            <span>{formatDay(recording.created_at)}</span>
            {recording.has_share_link && <span>{formatViews(recording.view_count)}</span>}
          </span>
        </button> : <div className="recording-card pending">
          <span className="thumb"><span className="tag">Upload Incomplete</span></span>
          <span className="recording-title">{recording.title}</span>
          <span className="row">
            {!paused && recording.created_by === userId && <button className="button" type="button" disabled={action.busy}
              onClick={() => void action.run(async () => {
                await post<void>(`/recordings/${recording.id}/finish`)
                reload()
              })}>Finish Upload</button>}
            {canManage(recording) && <button className="button quiet danger" type="button" disabled={action.busy} onClick={() => {
              if (!window.confirm(`Discard the upload for “${recording.title}”?`)) return
              void action.run(async () => {
                await deleteRecording(recording.id)
                reload()
              })
            }}>Discard</button>}
          </span>
        </div>}
      </li>)}
    </ul>}
    {usage && <div className="workspace-storage">
      <div className="row">
        <span>Storage</span>
        <span>{formatStorage(usage.used_bytes)} Of {formatStorage(usage.limit_bytes)}</span>
      </div>
      <progress value={usage.used_bytes} max={usage.limit_bytes} aria-label="Workspace Storage Used" />
    </div>}
  </section>
}
