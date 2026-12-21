export const maxVideoBytes = 1024 ** 3
export const maxTranscriptLength = 200_000
export const seatPrice = 7.95

export type User = { id: string; email: string }
export type Workspace = {
  id: string
  name: string
  role: 'owner' | 'member'
  member_count: number
  /** 'open' means billing is off for this deployment. */
  access: 'open' | 'trial' | 'active' | 'paused'
  trial_ends_at: string
  seats: number
  paid_through: string | null
  billing_status: string | null
  reserved_invites: number
  over_capacity: boolean
  grace_ends_at: string | null
  cancel_at_period_end: boolean
  retention_ends_at: string | null
  can_subscribe: boolean
}
export type Recording = {
  id: string
  workspace_id: string
  created_by: string | null
  title: string
  status: 'pending' | 'ready'
  created_at: string
  content_type: 'video/mp4' | 'video/webm'
  byte_size: number
  has_share_link: boolean
  view_count: number
  duration_seconds: number | null
  poster_url: string | null
}
/** What a viewing link returns while its video is still uploading. */
export type UploadingData = { title: string; createdAt: string; uploading: true }
export type ViewerData = {
  uploading?: undefined
  title: string
  transcript: string | null
  createdAt: string
  durationSeconds: number | null
  videoUrl: string
  posterUrl: string | null
  viewCount?: number
  downloadUrl?: string
}

export class ApiError extends Error {
  constructor(message: string, readonly status: number) { super(message) }
}

export async function api<T>(path: string, options: RequestInit = {}): Promise<T> {
  const response = await fetch(`/api${path}`, {
    ...options,
    headers: options.body === undefined ? undefined : { 'Content-Type': 'application/json' },
    cache: 'no-store',
  })
  if (response.status === 204) return undefined as T
  const data = await response.json().catch(() => null)
  if (!response.ok) {
    throw new ApiError(
      data?.message || data?.error_description || data?.error || 'Could not connect to Arrowclip. Try again.',
      response.status,
    )
  }
  if (data === null && path !== '/auth/get-session') {
    throw new ApiError('Arrowclip returned an empty response. Try again.', response.status)
  }
  return data as T
}

export function post<T>(path: string, payload: unknown = {}) {
  return api<T>(path, { method: 'POST', body: JSON.stringify(payload) })
}

export function linkFor(kind: 'join' | 'watch', token: string) {
  if (kind === 'watch') return new URL(`/v/${token}`, window.location.origin).href
  const url = new URL('/app/', window.location.origin)
  url.hash = `join=${token}`
  return url.href
}

/** The viewing-link token in the address: `/v/<token>`, or the `#watch=` form older links use. */
export function watchToken() {
  return window.location.pathname.match(/^\/v\/([0-9a-f]{64})$/)?.[1]
    ?? new URLSearchParams(window.location.hash.slice(1)).get('watch')
}

export function loadRecording(target: { recordingId: string }, signal: AbortSignal) {
  return api<ViewerData>('/view-recording', { method: 'POST', body: JSON.stringify(target), signal })
}

export function loadShared(token: string, signal: AbortSignal) {
  return api<ViewerData | UploadingData>('/view-recording', { method: 'POST', body: JSON.stringify({ token }), signal })
}

export function daysLeft(until: string) {
  return Math.max(0, Math.ceil((new Date(until).getTime() - Date.now()) / 86_400_000))
}

type UploadPlan = { complete: boolean; partSize: number; parts: { number: number; url: string }[] }

function sendPart(url: string, chunk: Blob, onProgress: (bytes: number) => void) {
  return new Promise<void>((resolve, reject) => {
    const request = new XMLHttpRequest()
    request.open('PUT', url)
    request.upload.onprogress = event => onProgress(event.loaded)
    request.onload = () => {
      if (request.status >= 200 && request.status < 300) resolve()
      else reject(new Error('Could not upload video part.'))
    }
    request.onerror = () => reject(new Error('Could not upload video part.'))
    request.send(chunk)
  })
}

export async function uploadVideo(id: string, file: File, progress: (percentage: number) => void) {
  const plan = await post<UploadPlan>(`/recordings/${id}/upload`)
  if (plan.complete) {
    progress(100)
    return
  }
  const chunks = plan.parts.map(({ number, url }) => ({
    url, blob: file.slice((number - 1) * plan.partSize, number * plan.partSize),
  }))
  let sent = file.size - chunks.reduce((total, part) => total + part.blob.size, 0)
  progress(Math.round(100 * sent / file.size))
  for (const { url, blob } of chunks) {
    await sendPart(url, blob, bytes => progress(Math.round(100 * (sent + bytes) / file.size)))
    sent += blob.size
  }
  progress(100)
}

const maxPosterBytes = 512 * 1024

function mediaEvent(video: HTMLVideoElement, name: string) {
  return new Promise<void>((resolve, reject) => {
    const timer = window.setTimeout(() => reject(new Error('timeout')), 8_000)
    video.addEventListener(name, () => { window.clearTimeout(timer); resolve() }, { once: true })
    video.addEventListener('error', () => { window.clearTimeout(timer); reject(new Error('unplayable')) }, { once: true })
  })
}

/** A thumbnail frame and the length of a local video. Both are optional: some browsers cannot decode every file. */
export async function videoPreview(file: File): Promise<{ poster: Blob | null; duration: number | null }> {
  const source = URL.createObjectURL(file)
  try {
    const video = document.createElement('video')
    video.muted = true
    video.playsInline = true
    video.preload = 'auto'
    video.src = source
    await mediaEvent(video, 'loadedmetadata')
    const duration = Number.isFinite(video.duration) && video.duration > 0 ? video.duration : null
    video.currentTime = Math.min(1, (duration ?? 2) / 2)
    await mediaEvent(video, 'seeked')
    const scale = Math.min(1, 1280 / video.videoWidth)
    const canvas = document.createElement('canvas')
    canvas.width = Math.round(video.videoWidth * scale)
    canvas.height = Math.round(video.videoHeight * scale)
    canvas.getContext('2d')?.drawImage(video, 0, 0, canvas.width, canvas.height)
    for (const quality of [0.8, 0.5]) {
      const jpeg = await new Promise<Blob | null>(resolve => canvas.toBlob(resolve, 'image/jpeg', quality))
      // Storage signs only the length, so the thumbnail goes up without a content type.
      if (jpeg && jpeg.size <= maxPosterBytes) return { poster: new Blob([await jpeg.arrayBuffer()]), duration }
    }
    return { poster: null, duration }
  } catch {
    return { poster: null, duration: null }
  } finally {
    URL.revokeObjectURL(source)
  }
}

export async function uploadPoster(id: string, poster: Blob) {
  const { url } = await post<{ url: string }>(`/recordings/${id}/poster`, { byteSize: poster.size })
  const response = await fetch(url, { method: 'PUT', body: poster })
  if (!response.ok) throw new Error('Could not upload the thumbnail.')
}
