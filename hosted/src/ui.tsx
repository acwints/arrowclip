import { useEffect, useRef, useState, type ReactNode } from 'react'

export function useAction() {
  const inFlight = useRef(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')

  async function run(action: () => Promise<void>, onError?: () => void) {
    if (inFlight.current) return
    inFlight.current = true
    setBusy(true)
    setError('')
    try {
      await action()
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : 'Something went wrong. Try again.')
      onError?.()
    } finally {
      inFlight.current = false
      setBusy(false)
    }
  }

  return { busy, error, run, clear: () => setError('') }
}

const day = new Intl.DateTimeFormat(undefined, { dateStyle: 'medium' })
export const formatDay = (value: string) => day.format(new Date(value))

export function formatClock(seconds: number) {
  const total = Math.max(1, Math.round(seconds))
  const minutes = Math.floor(total / 60)
  return `${minutes}:${String(total % 60).padStart(2, '0')}`
}

export const formatViews = (count: number) => `${count} ${count === 1 ? 'View' : 'Views'}`

export function Mark() {
  return <svg viewBox="0 0 100 100" aria-hidden="true">
    <rect className="mark-tile" width="100" height="100" rx="23" />
    <circle className="mark-dot" cx="30.5" cy="69.5" r="9" />
    <path className="mark-stroke" d="M47 53 70 30M44.5 30H70v25.5" />
  </svg>
}

export function Brand() {
  return <a className="wordmark" href="/" aria-label="Arrowclip Home"><Mark />Arrowclip</a>
}

export function Icon({ path, size = 18 }: { path: string; size?: number }) {
  return <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8"
    strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d={path} /></svg>
}

export const icons = {
  back: 'm12 5-7 7 7 7M5 12h14',
  link: 'M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1M14 10a4 4 0 0 0-5.7 0l-3 3A4 4 0 0 0 11 18.7l1-1',
  upload: 'M12 16V4m-5 5 5-5 5 5M5 20h14',
  download: 'M12 4v12m-5-5 5 5 5-5M5 20h14',
  check: 'm5 12.5 4.5 4.5L19 7.5',
  play: 'M8 5.5v13l11-6.5-11-6.5Z',
}

export function ErrorMessage({ children }: { children: ReactNode }) {
  return children ? <p className="error" role="alert">{children}</p> : null
}

/** A link field with a copy button. `fresh` copies as soon as it appears, for a link the person just asked for. */
export function CopyLink({ url, label = 'Viewing Link', fresh = false }: { url: string; label?: string; fresh?: boolean }) {
  const field = useRef<HTMLInputElement>(null)
  const [copied, setCopied] = useState(false)

  async function copy() {
    try {
      await navigator.clipboard.writeText(url)
      setCopied(true)
    } catch {
      // Browsers that refuse a delayed clipboard write still let the person copy the selected field.
      field.current?.focus()
      field.current?.select()
    }
  }

  useEffect(() => {
    if (fresh) void copy()
  }, [url])

  return <div className="copy-link">
    <input className="input" ref={field} aria-label={label} readOnly value={url} onFocus={event => event.currentTarget.select()} />
    <button className="button primary" type="button" onClick={() => void copy()}>{copied ? 'Copied' : 'Copy Link'}</button>
    {copied && <span className="sr-only" role="status">Link copied.</span>}
  </div>
}

export function PlayerLoading({ children = 'Loading Recording…' }: { children?: ReactNode }) {
  return <div className="player-loading" role="status">{children}</div>
}

const speeds = [0.5, 0.75, 1, 1.25, 1.5, 2]

export function Player({ videoUrl, posterUrl, transcript, refresh, onPlaying, children }: {
  videoUrl: string
  posterUrl?: string | null
  transcript: string | null
  refresh: () => void
  onPlaying?: () => void
  children?: ReactNode
}) {
  const video = useRef<HTMLVideoElement>(null)
  const position = useRef(0)
  const [playbackError, setPlaybackError] = useState(false)
  const [speed, setSpeed] = useState(1)

  return <>
    <video
      ref={video}
      src={videoUrl}
      poster={posterUrl ?? undefined}
      controls
      playsInline
      preload="metadata"
      onError={() => setPlaybackError(true)}
      onPlaying={onPlaying}
      onTimeUpdate={event => { position.current = event.currentTarget.currentTime }}
      onLoadedMetadata={event => {
        const { videoWidth, videoHeight, style } = event.currentTarget
        if (videoWidth && videoHeight) style.setProperty('--recording-ratio', String(videoWidth / videoHeight))
        if (position.current) event.currentTarget.currentTime = position.current
        event.currentTarget.playbackRate = speed
        setPlaybackError(false)
      }}
      aria-label="Recording Playback"
    />
    {playbackError && <div className="row">
      <ErrorMessage>Could not play this video.</ErrorMessage>
      <button className="button" type="button" onClick={refresh}>Reload Video</button>
    </div>}
    <div className="player-bar">
      <div className="facts">{children}</div>
      <label className="speed">Speed
        <span className="select"><select value={speed} onChange={event => {
          const next = Number(event.currentTarget.value)
          setSpeed(next)
          if (video.current) video.current.playbackRate = next
        }}>
          {speeds.map(value => <option key={value} value={value}>{value}×</option>)}
        </select></span>
      </label>
    </div>
    {transcript && <section className="transcript" aria-label="Transcript">
      <h2>Transcript</h2>
      <p>{transcript}</p>
    </section>}
  </>
}
