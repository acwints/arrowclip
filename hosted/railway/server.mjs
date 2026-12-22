import { readdir, readFile } from 'node:fs/promises'
import { S3Client } from '@aws-sdk/client-s3'
import { serve } from '@hono/node-server'
import { Hono } from 'hono'
import { bodyLimit } from 'hono/body-limit'
import { HTTPException } from 'hono/http-exception'
import pg from 'pg'
import { accountRoutes, clearPhoneSignIns } from './accounts.mjs'
import { createAuth } from './auth.mjs'
import { createBilling } from './billing.mjs'
import { cleanupRecordings, expireRecordings, recordingRoutes } from './recordings.mjs'
import { workspaceRoutes } from './workspaces.mjs'

function required(name) {
  const value = process.env[name]
  if (!value) throw new Error(`${name} is required.`)
  return value
}

async function migrate(pool) {
  const directory = new URL('./db/', import.meta.url)
  const files = (await readdir(directory)).filter(file => file.endsWith('.sql')).sort()
  const connection = await pool.connect()
  try {
    await connection.query('begin')
    await connection.query("select pg_advisory_xact_lock(hashtext('arrowclip-schema-migrations'))")
    await connection.query('create table if not exists arrowclip_migrations (name text primary key)')
    const { rows } = await connection.query('select name from arrowclip_migrations')
    const applied = new Set(rows.map(row => row.name))
    for (const file of files) {
      if (applied.has(file)) continue
      await connection.query(await readFile(new URL(file, directory), 'utf8'))
      await connection.query('insert into arrowclip_migrations (name) values ($1)', [file])
    }
    await connection.query('commit')
  } catch (error) {
    await connection.query('rollback')
    throw error
  } finally {
    connection.release()
  }
}

function appOrigin() {
  const url = new URL(required('BETTER_AUTH_URL'))
  const loopback = ['127.0.0.1', 'localhost', '[::1]'].includes(url.hostname)
  if (url.protocol !== 'https:' && !(loopback && url.protocol === 'http:')) {
    throw new Error('BETTER_AUTH_URL must use HTTPS outside localhost.')
  }
  if (url.username || url.password || url.pathname !== '/' || url.search || url.hash) {
    throw new Error('BETTER_AUTH_URL must be the public origin of Arrowclip.')
  }
  return url
}

function createApp({ pool, storage, origin, billing }) {
  const app = new Hono()
  const { auth, providers, secret, apple, appleGrants, signToken } = createAuth(pool, origin)
  const requireUser = async (c, next) => {
    const session = await auth.api.getSession({ headers: c.req.raw.headers })
    if (!session?.user?.emailVerified) return c.json({ error: 'Sign in to continue.' }, 401)
    c.set('user', session.user)
    await next()
  }

  app.get('/healthz', async c => {
    await pool.query('select 1')
    return c.json({ status: 'ok' })
  })
  app.use('/api/*', async (c, next) => {
    // Polar signs its webhook instead of sending an Origin. Apple posts its callback, which is checked against sign-in state.
    const checked = !['/api/polar/webhook', '/api/auth/callback/apple'].includes(c.req.path)
    if (checked && !['GET', 'HEAD'].includes(c.req.method) && c.req.header('Origin') !== origin.origin) {
      c.res = c.json({ error: 'Invalid request origin.' }, 403)
    } else {
      await next()
    }
    c.header('Cache-Control', 'no-store')
  })
  app.use('/api/*', bodyLimit({
    maxSize: 2 * 1024 * 1024,
    onError: c => c.json({ error: 'Request is too large.' }, 413),
  }))

  const handleAuth = c => auth.handler(c.req.raw)
  app.get('/api/plan', c => c.json({ billing: billing.enabled }))
  app.get('/api/oauth/providers', c => c.json(providers))
  app.get('/api/auth/get-session', handleAuth)
  app.post('/api/auth/email-otp/send-verification-otp', handleAuth)
  app.post('/api/auth/sign-in/email-otp', handleAuth)
  app.post('/api/auth/sign-out', handleAuth)
  if (providers.google || providers.apple) app.post('/api/auth/sign-in/social', handleAuth)
  if (providers.google) app.get('/api/auth/callback/google', handleAuth)
  if (providers.apple) app.on(['GET', 'POST'], '/api/auth/callback/apple', handleAuth)
  if (providers.google || providers.apple || providers.emailCode) {
    app.post('/api/auth/device/code', handleAuth)
    app.post('/api/auth/device/approve', handleAuth)
  }
  app.post('/api/auth/device/token', handleAuth)
  accountRoutes(app, { pool, auth, requireUser, providers, billing, origin, secret, apple, appleGrants, signToken })
  billing.routes(app, { requireUser })
  workspaceRoutes(app, { pool, requireUser, billing, origin })
  recordingRoutes(app, { pool, requireUser, auth, storage, billing, origin, secret })

  app.notFound(c => c.json({ error: 'Not found.' }, 404))
  app.onError((error, c) => {
    if (error instanceof HTTPException) return c.json({ error: error.message }, error.status)
    if (error instanceof SyntaxError) return c.json({ error: 'Invalid request data.' }, 400)
    console.error('Arrowclip request failed', error.name)
    return c.json({ error: 'Something went wrong. Try again.' }, 500)
  })
  return app
}

const mode = process.env.ARROWCLIP_SERVICE_MODE || 'api'
if (mode !== 'api' && mode !== 'cleanup') throw new Error('Invalid ARROWCLIP_SERVICE_MODE.')
const pool = new pg.Pool({ connectionString: required('DATABASE_URL'), connectionTimeoutMillis: 5_000 })
pool.on('error', () => console.error('Arrowclip database connection closed unexpectedly'))
const storage = {
  client: new S3Client({
    endpoint: required('S3_ENDPOINT'),
    region: process.env.S3_REGION || 'auto',
    forcePathStyle: process.env.S3_FORCE_PATH_STYLE === 'true',
    requestChecksumCalculation: 'WHEN_REQUIRED',
    responseChecksumValidation: 'WHEN_REQUIRED',
    credentials: {
      accessKeyId: required('S3_ACCESS_KEY_ID'),
      secretAccessKey: required('S3_SECRET_ACCESS_KEY'),
    },
  }),
  bucket: required('S3_BUCKET'),
}

await migrate(pool)
const origin = appOrigin()
const billing = createBilling({ pool, origin })

async function cleanup() {
  await pool.query('delete from "deviceCode" where "expiresAt" < now()')
  await clearPhoneSignIns(pool)
  if (billing.enabled) {
    try {
      await billing.refreshDue()
      await expireRecordings(pool, billing)
    } catch (failure) {
      console.error('Billing refresh or retention failed', failure.name)
    }
  }
  return cleanupRecordings({ pool, storage })
}

if (mode === 'cleanup') {
  try {
    const removed = await cleanup()
    console.log('Arrowclip recording cleanup complete:', removed)
  } finally {
    storage.client.destroy()
    await pool.end()
  }
} else {
  const port = Number(process.env.PORT || 8080)
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('PORT must be a valid port number.')
  const app = createApp({ pool, storage, origin, billing })
  const server = serve({ fetch: app.fetch, hostname: '0.0.0.0', port })
  let cleanupTimer
  let stopping = false
  let cleanupJob
  if (origin.protocol === 'https:') {
    const scheduleCleanup = () => {
      cleanupTimer = setTimeout(() => {
        cleanupJob = cleanup().then(({ failed }) => {
          if (failed) console.error('Arrowclip recording cleanup will retry:', failed)
        }).catch(() => console.error('Arrowclip recording cleanup failed')).finally(() => {
          if (!stopping) scheduleCleanup()
        })
      }, 15 * 60_000)
      cleanupTimer.unref()
    }
    scheduleCleanup()
  }
  const stop = () => {
    stopping = true
    clearTimeout(cleanupTimer)
    server.close(async () => {
      await cleanupJob
      storage.client.destroy()
      await pool.end()
    })
  }
  process.once('SIGINT', stop)
  process.once('SIGTERM', stop)
}
