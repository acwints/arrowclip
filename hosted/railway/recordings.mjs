import { createCipheriv, createDecipheriv, hkdfSync, randomBytes } from 'node:crypto'
import {
  AbortMultipartUploadCommand, CompleteMultipartUploadCommand, CreateMultipartUploadCommand,
  DeleteObjectCommand, GetObjectCommand, HeadObjectCommand, ListMultipartUploadsCommand,
  ListPartsCommand, PutObjectCommand, UploadPartCommand,
} from '@aws-sdk/client-s3'
import { getSignedUrl } from '@aws-sdk/s3-request-presigner'
import { bodyLimit } from 'hono/body-limit'
import { billingColumns } from './billing.mjs'
import { digest, error, linkToken, transaction, uuid } from './http.mjs'

const maxVideoBytes = 1024 ** 3
const maxPosterBytes = 512 * 1024
const partSize = 8 * 1024 * 1024
const linkLifetime = 10 * 60
const videoTypes = ['video/mp4', 'video/webm']

// A viewing link can be shared while its video is still uploading, until that upload expires.
const watchable = "(r.status = 'ready' OR r.created_at > now() - interval '24 hours') AND r.discarded_at IS NULL"

const missingRecording = () => error(404, 'Recording unavailable.')
const partBytes = (byteSize, number) => Math.min(partSize, byteSize - (number - 1) * partSize)
const storedObject = (storage, recording, name) => ({
  Bucket: storage.bucket,
  Key: `${recording.workspace_id}/${recording.id}/${name}`,
})
const videoObject = (storage, recording) => storedObject(storage, recording, 'video')
const posterObject = (storage, recording) => storedObject(storage, recording, 'poster')
const escapeHtml = text => text.replace(/[&<>"']/g, character => `&#${character.charCodeAt(0)};`)

/** Lets a member copy an existing viewing link again while the database holds no usable token. */
function tokenSealer(secret) {
  const key = Buffer.from(hkdfSync('sha256', secret, '', 'arrowclip-share-token', 32))
  return {
    seal(token) {
      const iv = randomBytes(12)
      const cipher = createCipheriv('aes-256-gcm', key, iv)
      const sealed = Buffer.concat([cipher.update(token, 'hex'), cipher.final()])
      return Buffer.concat([iv, cipher.getAuthTag(), sealed])
    },
    open(sealed) {
      try {
        const decipher = createDecipheriv('aes-256-gcm', key, sealed.subarray(0, 12))
        decipher.setAuthTag(sealed.subarray(12, 28))
        return Buffer.concat([decipher.update(sealed.subarray(28)), decipher.final()]).toString('hex')
      } catch {
        return null
      }
    },
  }
}

async function readJson(c) {
  try { return await c.req.json() } catch { throw error(400, 'Enter valid recording details.') }
}

function paramId(c, name) {
  const value = c.req.param(name)
  if (!uuid.test(value)) throw error(404, 'Resource unavailable.')
  return value
}

function validTitle(value) {
  const title = typeof value === 'string' ? value.trim() : ''
  if (!title || [...title].length > 200 || title.includes('\u0000')) {
    throw error(400, 'Enter a recording title of 1 to 200 characters.')
  }
  return title
}

function validTranscript(value) {
  if (value == null) return null
  if (typeof value !== 'string' || [...value].length > 200_000 || value.includes('\u0000')) {
    throw error(400, 'Use a UTF-8 transcript with at most 200,000 characters.')
  }
  return value.trim() || null
}

async function memberWorkspace(db, id, userId, lock = '') {
  const { rows: [workspace] } = await db.query(
    `SELECT ${billingColumns}
     FROM workspaces w JOIN workspace_members m ON m.workspace_id = w.id
     WHERE w.id = $1 AND m.user_id = $2 ${lock}`, [id, userId],
  )
  if (!workspace) throw error(404, 'Workspace unavailable.')
  return workspace
}

async function bytesUsed(db, id) {
  const { rows: [usage] } = await db.query(
    'SELECT coalesce(sum(byte_size), 0) AS used FROM recordings WHERE workspace_id = $1', [id],
  )
  return Number(usage.used)
}

async function managedRecording(db, id, actor, uploaderOnly = false) {
  const { rows: [recording] } = await db.query(
    `SELECT r.*, ${billingColumns}, r.created_at <= now() - interval '24 hours' AS upload_expired
     FROM recordings r JOIN workspace_members m ON m.workspace_id = r.workspace_id
     JOIN workspaces w ON w.id = r.workspace_id
     WHERE r.id = $1 AND m.user_id = $2
       AND (r.created_by = $2 OR (NOT $3::boolean AND m.role = 'owner'))
     FOR UPDATE OF r FOR KEY SHARE OF m`, [id, actor, uploaderOnly],
  )
  if (!recording) throw missingRecording()
  return recording
}

function checkPending(recording) {
  if (recording.discarded_at) throw missingRecording()
  if (recording.status === 'pending' && recording.upload_expired) {
    throw error(409, 'This upload has expired. Start a new upload.')
  }
}

async function send(storage, command, ignored = []) {
  try {
    return await storage.client.send(command, { abortSignal: AbortSignal.timeout(25_000) })
  } catch (failure) {
    if (ignored.includes(failure.name)) return null
    if (failure.name === 'InvalidPart') {
      throw error(409, 'Upload parts changed. Retry to resume uploading.')
    }
    console.error('Recording storage:', command.constructor.name, failure.name)
    throw error(503, 'Video storage is temporarily unavailable. Try again.')
  }
}

async function verifiedObject(storage, recording) {
  const head = await send(storage, new HeadObjectCommand(videoObject(storage, recording)), ['NotFound', 'NoSuchKey'])
  if (!head) return false
  if (head.ContentLength !== recording.byte_size || head.ContentType !== recording.content_type) {
    throw error(409, 'The stored file does not match the upload. Discard it and start a new upload.')
  }
  return true
}

async function openUploads(storage, object) {
  const uploads = []
  let keyMarker
  let idMarker
  do {
    const response = await send(storage, new ListMultipartUploadsCommand({
      Bucket: object.Bucket, Prefix: object.Key, KeyMarker: keyMarker, UploadIdMarker: idMarker,
    }))
    uploads.push(...(response.Uploads ?? []).filter(upload => upload.Key === object.Key && upload.UploadId))
    if (!response.IsTruncated) return uploads
    keyMarker = response.NextKeyMarker
    idMarker = response.NextUploadIdMarker
    if (!keyMarker) throw error(503, 'Video storage is temporarily unavailable. Try again.')
  } while (true)
}

async function existingParts(storage, object, uploadId) {
  if (!uploadId) return null
  const parts = await send(storage, new ListPartsCommand({ ...object, UploadId: uploadId }), ['NoSuchUpload'])
  if (parts?.IsTruncated) throw error(409, 'This upload has too many parts. Start a new upload.')
  return parts ? parts.Parts ?? [] : null
}

async function uploadPlan(db, storage, recording) {
  if (recording.status === 'ready' || await verifiedObject(storage, recording)) {
    return { complete: true, partSize, parts: [] }
  }
  const object = videoObject(storage, recording)
  let uploadId = recording.upload_id
  let parts = await existingParts(storage, object, uploadId)
  if (!parts) {
    // Recover an upload created before a failed response or database commit.
    const [existing, ...orphaned] = await openUploads(storage, object)
    for (const orphan of orphaned) {
      await send(storage, new AbortMultipartUploadCommand({ ...object, UploadId: orphan.UploadId }), ['NoSuchUpload'])
    }
    if (existing) {
      uploadId = existing.UploadId
      parts = await existingParts(storage, object, uploadId)
    }
    if (!parts) {
      const created = await send(storage, new CreateMultipartUploadCommand({
        ...object, ContentType: recording.content_type, CacheControl: 'private, no-store',
      }))
      uploadId = created.UploadId
      if (!uploadId) throw error(503, 'Could not start the upload. Try again.')
      parts = []
    }
    await db.query('UPDATE recordings SET upload_id = $1 WHERE id = $2', [uploadId, recording.id])
  }
  const uploaded = new Map(parts.map(part => [part.PartNumber, part]))
  const missing = Array.from({ length: Math.ceil(recording.byte_size / partSize) }, (_, i) => i + 1)
    .filter(number => !uploaded.get(number)?.ETag || uploaded.get(number).Size !== partBytes(recording.byte_size, number))
  const plans = await Promise.all(missing.map(async number => ({
    number,
    url: await getSignedUrl(storage.client, new UploadPartCommand({
      ...object, UploadId: uploadId, PartNumber: number, ContentLength: partBytes(recording.byte_size, number),
    }), { expiresIn: linkLifetime, signableHeaders: new Set(['content-length']) }),
  })))
  return { complete: plans.length === 0, partSize, parts: plans }
}

async function finishRecording(db, storage, recording) {
  if (recording.status !== 'ready') {
    if (!await verifiedObject(storage, recording)) {
      const object = videoObject(storage, recording)
      const parts = await existingParts(storage, object, recording.upload_id)
      if (!parts || parts.length !== Math.ceil(recording.byte_size / partSize)
        || parts.some((part, i) => part.PartNumber !== i + 1 || !part.ETag
          || part.Size !== partBytes(recording.byte_size, i + 1))) {
        throw error(409, 'This upload is incomplete. Retry to continue uploading.')
      }
      await send(storage, new CompleteMultipartUploadCommand({
        ...object, UploadId: recording.upload_id,
        MultipartUpload: { Parts: parts.map(({ PartNumber, ETag }) => ({ PartNumber, ETag })) },
      }))
      if (!await verifiedObject(storage, recording)) throw error(503, 'Could not verify the uploaded video. Try again.')
    }
    await db.query("UPDATE recordings SET upload_id = NULL, status = 'ready' WHERE id = $1", [recording.id])
  }
  if (!recording.has_poster) {
    const poster = await send(storage, new HeadObjectCommand(posterObject(storage, recording)), ['NotFound', 'NoSuchKey'])
    if (poster && poster.ContentLength <= maxPosterBytes) {
      await db.query('UPDATE recordings SET has_poster = true WHERE id = $1', [recording.id])
    }
  }
}

function posterUrl(storage, recording) {
  if (!recording.has_poster) return null
  return getSignedUrl(storage.client, new GetObjectCommand({
    ...posterObject(storage, recording), ResponseContentType: 'image/jpeg',
  }), { expiresIn: linkLifetime })
}

export function recordingRoutes(app, { pool, requireUser, auth, storage, billing, origin, secret }) {
  const sealer = tokenSealer(secret)

  app.get('/api/workspaces/:workspaceId/recordings', requireUser, async c => {
    const id = paramId(c, 'workspaceId')
    const actor = c.get('user').id
    await memberWorkspace(pool, id, actor)
    const { rows } = await pool.query(
      `SELECT r.id, r.workspace_id, r.created_by, r.title, r.status, r.created_at, r.byte_size, r.content_type,
              r.share_token_hash IS NOT NULL AS has_share_link, r.view_count, r.duration_seconds, r.has_poster
       FROM recordings r JOIN workspace_members m ON m.workspace_id = r.workspace_id
       WHERE r.workspace_id = $1 AND m.user_id = $2 AND r.discarded_at IS NULL
         AND (r.status = 'ready' OR m.role = 'owner' OR r.created_by = $2)
       ORDER BY r.created_at DESC`, [id, actor],
    )
    return c.json(await Promise.all(rows.map(async ({ has_poster, ...recording }) => ({
      ...recording, poster_url: await posterUrl(storage, { ...recording, has_poster }),
    }))))
  })

  app.get('/api/workspaces/:workspaceId/storage', requireUser, async c => {
    const id = paramId(c, 'workspaceId')
    const workspace = await memberWorkspace(pool, id, c.get('user').id)
    return c.json({ used_bytes: await bytesUsed(pool, id), limit_bytes: billing.storageLimit(workspace) })
  })

  app.post('/api/workspaces/:workspaceId/recordings', requireUser, bodyLimit({ maxSize: 1_250_000 }), async c => {
    const id = paramId(c, 'workspaceId')
    const actor = c.get('user').id
    const data = await readJson(c)
    const title = validTitle(data?.title)
    const transcript = validTranscript(data?.transcript)
    const { contentType, byteSize, durationSeconds } = data ?? {}
    if (!videoTypes.includes(contentType) || !Number.isInteger(byteSize) || byteSize < 1 || byteSize > maxVideoBytes) {
      throw error(400, 'Choose an MP4 or WebM video up to 1 GiB.')
    }
    const duration = Number.isFinite(durationSeconds) && durationSeconds > 0 && durationSeconds < 86_400 ? durationSeconds : null
    const recordingId = await transaction(pool, async db => {
      const workspace = await memberWorkspace(db, id, actor, 'FOR NO KEY UPDATE OF w FOR KEY SHARE OF m')
      billing.requireUsable(workspace)
      if (await bytesUsed(db, id) + byteSize > billing.storageLimit(workspace)) {
        throw error(409, 'There is not enough free workspace storage for this upload.')
      }
      const { rows: [recording] } = await db.query(
        `INSERT INTO recordings (workspace_id, created_by, title, transcript, content_type, byte_size, duration_seconds)
         VALUES ($1, $2, $3, $4, $5, $6, $7) RETURNING id`,
        [id, actor, title, transcript, contentType, byteSize, duration],
      )
      return recording.id
    })
    return c.json({ id: recordingId }, 201)
  })

  app.post('/api/recordings/:id/upload', requireUser, async c => {
    const plan = await transaction(pool, async db => {
      const recording = await managedRecording(db, paramId(c, 'id'), c.get('user').id, true)
      billing.requireUsable(recording)
      checkPending(recording)
      return uploadPlan(db, storage, recording)
    })
    return c.json(plan)
  })

  app.post('/api/recordings/:id/poster', requireUser, async c => {
    const { byteSize } = await readJson(c) ?? {}
    if (!Number.isInteger(byteSize) || byteSize < 1 || byteSize > maxPosterBytes) {
      throw error(400, 'Use a JPEG thumbnail up to 512 KiB.')
    }
    const url = await transaction(pool, async db => {
      const recording = await managedRecording(db, paramId(c, 'id'), c.get('user').id, true)
      if (recording.discarded_at) throw missingRecording()
      billing.requireUsable(recording)
      return getSignedUrl(storage.client, new PutObjectCommand({
        ...posterObject(storage, recording), ContentLength: byteSize,
      }), { expiresIn: linkLifetime, signableHeaders: new Set(['content-length']) })
    })
    return c.json({ url })
  })

  app.post('/api/recordings/:id/finish', requireUser, async c => {
    await transaction(pool, async db => {
      const recording = await managedRecording(db, paramId(c, 'id'), c.get('user').id, true)
      billing.requireUsable(recording)
      checkPending(recording)
      await finishRecording(db, storage, recording)
    })
    return c.body(null, 204)
  })

  app.patch('/api/recordings/:id', requireUser, bodyLimit({ maxSize: 1_250_000 }), async c => {
    const data = await readJson(c)
    await transaction(pool, async db => {
      const recording = await managedRecording(db, paramId(c, 'id'), c.get('user').id)
      if (recording.discarded_at) throw missingRecording()
      await db.query('UPDATE recordings SET title = $1, transcript = $2 WHERE id = $3', [
        data?.title === undefined ? recording.title : validTitle(data.title),
        data?.transcript === undefined ? recording.transcript : validTranscript(data.transcript),
        recording.id,
      ])
    })
    return c.body(null, 204)
  })

  app.delete('/api/recordings/:id', requireUser, async c => {
    await transaction(pool, async db => {
      const recording = await managedRecording(db, paramId(c, 'id'), c.get('user').id)
      await db.query(
        `UPDATE recordings SET discarded_at = now(), share_token_hash = NULL, share_token_sealed = NULL
         WHERE id = $1 AND discarded_at IS NULL`,
        [recording.id],
      )
    })
    return c.body(null, 204)
  })

  // Returns the recording's viewing link token, creating one when there is none. `replace` issues a new one.
  app.post('/api/recordings/:id/share', requireUser, async c => {
    const options = await c.req.json().catch(() => null)
    const replace = options?.replace === true
    const token = await transaction(pool, async db => {
      const recording = await managedRecording(db, paramId(c, 'id'), c.get('user').id)
      checkPending(recording)
      billing.requireUsable(recording)
      if (recording.share_token_hash && !replace) {
        const current = recording.share_token_sealed && sealer.open(recording.share_token_sealed)
        if (current) return current
        throw error(409, 'This link predates copying links again. Replace it to get a new link.')
      }
      if (options?.existingOnly === true) throw error(409, 'This link was revoked. Create a new link to share again.')
      const created = randomBytes(32).toString('hex')
      await db.query(
        `UPDATE recordings SET share_token_hash = $1, share_token_sealed = $2,
                first_shared_at = coalesce(first_shared_at, now()) WHERE id = $3`,
        [digest(created), sealer.seal(created), recording.id],
      )
      return created
    })
    return c.json(token)
  })

  app.delete('/api/recordings/:id/share', requireUser, async c => {
    await transaction(pool, async db => {
      const recording = await managedRecording(db, paramId(c, 'id'), c.get('user').id)
      if (recording.discarded_at) throw missingRecording()
      await db.query('UPDATE recordings SET share_token_hash = NULL, share_token_sealed = NULL WHERE id = $1', [recording.id])
    })
    return c.body(null, 204)
  })

  app.post('/api/view-recording', bodyLimit({ maxSize: 512 }), async c => {
    const target = await readJson(c)
    const token = typeof target?.token === 'string' && linkToken.test(target.token) ? target.token : null
    const id = typeof target?.recordingId === 'string' && uuid.test(target.recordingId) ? target.recordingId : null
    const session = !token && id ? await auth.api.getSession({ headers: c.req.raw.headers }) : null
    if (!token && !session?.user?.emailVerified) throw missingRecording()
    const viewer = await transaction(pool, async db => {
      const filter = token ? 'r.share_token_hash = $1' : `r.id = $1 AND EXISTS (
        SELECT 1 FROM workspace_members m WHERE m.workspace_id = r.workspace_id AND m.user_id = $2 FOR KEY SHARE
      )`
      const { rows: [recording] } = await db.query(
        `SELECT r.id, r.workspace_id, r.title, r.transcript, r.content_type, r.created_at, r.duration_seconds,
                r.status, r.has_poster, r.view_count, ${billingColumns}
         FROM recordings r JOIN workspaces w ON w.id = r.workspace_id
         WHERE ${filter} AND ${token ? watchable : "r.status = 'ready' AND r.discarded_at IS NULL"} FOR SHARE OF r`,
        token ? [digest(token)] : [id, session.user.id],
      )
      if (!recording) throw missingRecording()
      // Members keep access to a paused workspace so they can watch and download what they made.
      if (token && billing.access(recording) === 'paused') {
        throw error(402, 'This recording is paused. Its workspace needs an active Arrowclip subscription.')
      }
      if (recording.status !== 'ready') {
        return { title: recording.title, createdAt: recording.created_at, uploading: true }
      }
      const video = videoObject(storage, recording)
      const shared = {
        title: recording.title,
        transcript: recording.transcript,
        createdAt: recording.created_at,
        durationSeconds: recording.duration_seconds,
        videoUrl: await getSignedUrl(storage.client, new GetObjectCommand(video), { expiresIn: linkLifetime }),
        posterUrl: await posterUrl(storage, recording),
      }
      if (token) return shared
      const filename = `${recording.title.replace(/[^\w .-]+/g, ' ').trim().slice(0, 80) || 'recording'}.${recording.content_type.slice(6)}`
      return {
        ...shared,
        viewCount: recording.view_count,
        downloadUrl: await getSignedUrl(storage.client, new GetObjectCommand({
          ...video, ResponseContentDisposition: `attachment; filename="${filename}"`,
        }), { expiresIn: linkLifetime }),
      }
    })
    c.header('Cache-Control', 'no-store')
    return c.json(viewer)
  })

  app.post('/api/view-recording/played', bodyLimit({ maxSize: 512 }), async c => {
    const target = await readJson(c)
    if (typeof target?.token !== 'string' || !linkToken.test(target.token)) throw missingRecording()
    const session = await auth.api.getSession({ headers: c.req.raw.headers })
    await pool.query(
      `UPDATE recordings SET view_count = view_count + 1, last_viewed_at = now(),
              first_guest_played_at = coalesce(first_guest_played_at, now())
       WHERE share_token_hash = $1 AND status = 'ready' AND discarded_at IS NULL
         AND ($2::text IS NULL OR created_by IS DISTINCT FROM $2)`,
      [digest(target.token), session?.user?.id ?? null],
    )
    return c.body(null, 204)
  })

  async function sharedRecording(token) {
    if (!linkToken.test(token)) return null
    const { rows: [recording] } = await pool.query(
      `SELECT r.id, r.workspace_id, r.title, r.status, r.has_poster, ${billingColumns}
       FROM recordings r JOIN workspaces w ON w.id = r.workspace_id
       WHERE r.share_token_hash = $1 AND ${watchable}`, [digest(token)],
    )
    if (!recording || billing.access(recording) === 'paused') return null
    // Chat apps read the preview once, often before the video finishes uploading.
    if (recording.status !== 'ready' && !recording.has_poster) {
      const poster = await send(storage, new HeadObjectCommand(posterObject(storage, recording)), ['NotFound', 'NoSuchKey'])
      recording.has_poster = Boolean(poster && poster.ContentLength <= maxPosterBytes)
    }
    return recording
  }

  // Link previews: chat and social apps read this page in place of the viewer, which needs scripts.
  app.get('/api/share/:token/card', async c => {
    const token = c.req.param('token')
    const recording = await sharedRecording(token)
    const title = escapeHtml(recording?.title ?? 'Arrowclip')
    const link = `${origin.origin}/v/${recording ? token : ''}`
    const image = recording?.has_poster ? `${origin.origin}/api/share/${token}/poster` : `${origin.origin}/og.png`
    return c.html(`<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="robots" content="noindex, nofollow">
<title>${title}</title>
<link rel="icon" href="${origin.origin}/favicon.ico" sizes="any">
<link rel="icon" href="${origin.origin}/arrowclip-mark.svg" type="image/svg+xml">
<link rel="apple-touch-icon" href="${origin.origin}/arrowclip-icon.png">
<meta property="og:site_name" content="Arrowclip">
<meta property="og:type" content="video.other">
<meta property="og:title" content="${title}">
<meta property="og:url" content="${link}">
<meta property="og:image" content="${image}">
<meta name="twitter:card" content="summary_large_image">
</head>
<body><a href="${link}">${title}</a></body>
</html>`, recording ? 200 : 404)
  })

  app.get('/api/share/:token/poster', async c => {
    const recording = await sharedRecording(c.req.param('token'))
    const poster = recording?.has_poster
      && await send(storage, new GetObjectCommand(posterObject(storage, recording)), ['NoSuchKey'])
    if (!poster?.Body) throw missingRecording()
    return c.body(poster.Body.transformToWebStream(), 200, {
      'Content-Type': 'image/jpeg', 'Content-Length': String(poster.ContentLength),
    })
  })
}

export async function cleanupRecordings({ pool, storage }) {
  const attempted = []
  let removed = 0
  let failed = 0
  for (let i = 0; i < 50; i++) {
    const result = await transaction(pool, async db => {
      const { rows: [recording] } = await db.query(
        `SELECT id, workspace_id FROM recordings
         WHERE (discarded_at <= now() - interval '1 hour'
               OR (status = 'pending' AND created_at <= now() - interval '72 hours'))
           AND id <> ALL($1::uuid[])
         ORDER BY coalesce(discarded_at, created_at), id LIMIT 1 FOR UPDATE SKIP LOCKED`, [attempted],
      )
      if (!recording) return null
      attempted.push(recording.id)
      try {
        const object = videoObject(storage, recording)
        for (const upload of await openUploads(storage, object)) {
          await send(storage, new AbortMultipartUploadCommand({ ...object, UploadId: upload.UploadId }), ['NoSuchUpload'])
        }
        await send(storage, new DeleteObjectCommand(object))
        await send(storage, new DeleteObjectCommand(posterObject(storage, recording)))
      } catch {
        return false
      }
      await db.query('DELETE FROM recordings WHERE id = $1', [recording.id])
      return true
    })
    if (result === null) break
    if (result) removed++
    else failed++
  }
  return { removed, failed }
}

// Never expire a pilot, a pending checkout or an unverified cancellation. Recheck the
// deadline with the workspace locked so reactivation and disposal cannot interleave.
export async function expireRecordings(pool, billing) {
  if (!billing.enabled) return 0
  return transaction(pool, async db => {
    const { rows } = await db.query(`
      SELECT w.id, ${billingColumns}
      FROM workspaces w
      WHERE w.closed_at IS NULL AND w.polar_checkout_id IS NULL
        AND (w.checkout_pending_until IS NULL OR w.checkout_pending_until < now())
        AND ((w.subscription_status IS NULL AND w.polar_subscription_id IS NULL)
          OR (w.billing_paused_at IS NOT NULL AND w.billing_checked_at > now() - interval '1 hour'))
        AND greatest(w.trial_ends_at, w.billing_paused_at) <= now() - interval '30 days'
        AND EXISTS (SELECT FROM recordings WHERE workspace_id=w.id AND discarded_at IS NULL)
      ORDER BY w.id FOR UPDATE OF w SKIP LOCKED`)
    const due = rows.filter(row => {
      const end = billing.retentionEndsAt(row)
      return end && end.getTime() <= Date.now() && billing.access(row) === 'paused'
    })
    if (!due.length) return 0
    const result = await db.query(`
      UPDATE recordings SET discarded_at=now(), share_token_hash=NULL, share_token_sealed=NULL
      WHERE workspace_id = ANY($1::uuid[]) AND discarded_at IS NULL`, [due.map(row => row.id)])
    return result.rowCount
  })
}
