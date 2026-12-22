import { createHmac } from 'node:crypto'
import { betterAuth } from 'better-auth'
import { APIError, createAuthMiddleware, getSessionFromCtx } from 'better-auth/api'
import { bearer, deviceAuthorization, emailOTP } from 'better-auth/plugins'
import { symmetricDecrypt, symmetricEncrypt } from 'better-auth/crypto'
import { verifyGoogleIdToken } from 'better-auth/social-providers'
import { appleOrigin, createApple } from './apple.mjs'
import { createMailer } from './mail.mjs'

export function createAuth(pool, origin) {
  const secret = process.env.BETTER_AUTH_SECRET
  if (!secret || secret.length < 32) throw new Error('BETTER_AUTH_SECRET must be at least 32 characters.')

  const allowed = new Set((process.env.ARROWCLIP_ALLOWED_EMAILS ?? '').split(',')
    .map(email => email.trim().toLowerCase()).filter(Boolean))
  const allowedEmail = email => typeof email === 'string' && (allowed.size === 0 || allowed.has(email.toLowerCase()))
  const sendEmail = createMailer(origin)
  const clientId = process.env.GOOGLE_CLIENT_ID?.trim()
  const clientSecret = process.env.GOOGLE_CLIENT_SECRET?.trim()
  const apple = createApple()
  const providers = {
    apple: Boolean(apple?.serviceId),
    google: Boolean(clientId && clientSecret),
    emailCode: Boolean(sendEmail),
  }
  const deviceBearer = bearer({ requireSignature: true })
  // Match Better Auth's signed session-cookie format for app sessions sent as bearer tokens.
  const signToken = token => `${token}.${createHmac('sha256', secret).update(token).digest('base64')}`
  const appleGrants = {
    seal: (clientId, token) => symmetricEncrypt({ key: secret, data: JSON.stringify({ clientId, token }) }),
    open: async sealed => JSON.parse(await symmetricDecrypt({ key: secret, data: sealed })),
  }

  const auth = betterAuth({
    appName: 'Arrowclip',
    baseURL: origin.origin,
    // Apple posts its browser callback from its own origin.
    trustedOrigins: providers.apple ? [appleOrigin] : [],
    secret,
    database: pool,
    advanced: {
      cookiePrefix: 'arrowclip',
      useSecureCookies: origin.protocol === 'https:',
      ipAddress: { ipAddressHeaders: ['x-real-ip'] },
    },
    rateLimit: {
      enabled: true,
      storage: 'database',
      window: 60,
      max: 100,
      customRules: {
        '/device/code': { window: 60, max: 12 },
        '/device/approve': { window: 60, max: 12 },
      },
    },
    socialProviders: {
      ...(apple && { apple: {
        clientId: apple.serviceId || apple.bundleId,
        get clientSecret() { return apple.clientSecret(apple.serviceId) },
        audience: [apple.bundleId, apple.serviceId].filter(Boolean),
      } }),
      ...(providers.google && { google: {
        clientId,
        clientSecret,
        prompt: 'select_account',
        includeGrantedScopes: false,
        async getUserInfo({ idToken }) {
          const profile = idToken && await verifyGoogleIdToken({ token: idToken, audience: clientId })
          if (!profile || typeof profile.email !== 'string') return null
          return {
            user: {
              email: profile.email,
              name: typeof profile.name === 'string' ? profile.name : '',
              image: typeof profile.picture === 'string' ? profile.picture : undefined,
              emailVerified: profile.email_verified === true,
            },
            data: profile,
          }
        },
      } }),
    },
    account: {
      updateAccountOnSignIn: false,
      accountLinking: { requireLocalEmailVerified: true },
    },
    user: {
      validateUserInfo({ user, source }) {
        if (source.method === 'email-otp') {
          if (!allowedEmail(user.email)) return { error: 'INVALID_OTP' }
          return
        }
        const profile = source.oauth?.profile
        // Apple verifies an Apple Account's email, and owns the private relay addresses it hands out.
        if (source.oauth?.providerId === 'apple') {
          return [true, 'true'].includes(profile?.email_verified) ? undefined : { error: 'apple_email_verification_required' }
        }
        // Google is authoritative for Gmail and Workspace addresses. Workspace invites use verified email identity.
        const googleOwnsMailbox = profile?.email?.toLowerCase().endsWith('@gmail.com') ||
          (typeof profile?.hd === 'string' && profile.hd.length > 0)
        if (source.oauth?.providerId !== 'google' || profile?.email_verified !== true || !googleOwnsMailbox) {
          return { error: 'google_email_verification_required' }
        }
      },
    },
    databaseHooks: {
      account: {
        create: {
          before: async account => {
            if (account.providerId !== 'google' && account.providerId !== 'apple') return
            const grant = account.providerId === 'apple' && account.refreshToken
            return { data: {
              accessToken: null, idToken: null, accessTokenExpiresAt: null, refreshTokenExpiresAt: null,
              refreshToken: grant ? await appleGrants.seal(apple.serviceId, grant) : null,
            } }
          },
        },
      },
    },
    onAPIError: { errorURL: new URL('/app/?authError=1', origin).href },
    hooks: {
      before: createAuthMiddleware(async ctx => {
        if (ctx.path === '/sign-in/social') {
          const { provider, idToken, scopes } = ctx.body ?? {}
          // Only the iPhone app's Apple sheet returns an identity token directly. Browsers use the redirect.
          const direct = provider === 'apple' && typeof idToken?.nonce === 'string' && idToken.nonce.length >= 32
          if (scopes?.length || (idToken && !direct) || (provider === 'apple' && !idToken && !providers.apple)) {
            throw new APIError('BAD_REQUEST', { message: 'Start sign-in in the browser.' })
          }
        }
        if (ctx.path === '/sign-in/email-otp' && !allowedEmail(ctx.body?.email)) {
          throw new APIError('BAD_REQUEST', { code: 'INVALID_OTP', message: 'Invalid sign-in code.' })
        }
        if (ctx.path === '/device/code' && (ctx.body.user_id !== undefined || ctx.body.scope !== undefined)) {
          throw new APIError('BAD_REQUEST', { error: 'invalid_request', error_description: 'Invalid device request.' })
        }
        if (ctx.path === '/device/approve') {
          if (ctx.headers?.has('authorization') || !(await getSessionFromCtx(ctx))?.user.emailVerified) {
            throw new APIError('UNAUTHORIZED', { error: 'unauthorized', error_description: 'Sign in to connect your desktop app.' })
          }
          // Pair the pending code only when the browser user explicitly approves it.
          await auth.api.deviceVerify({ headers: ctx.headers, query: { user_code: ctx.body.userCode } })
        }
      }),
      after: createAuthMiddleware(async ctx => {
        const result = ctx.context.returned
        if (ctx.path === '/device/code' && ctx.body.client_id === 'arrowclip-windows' && result?.verification_uri_complete) {
          const url = new URL(result.verification_uri_complete)
          url.searchParams.set('platform', 'windows')
          ctx.context.returned = { ...result, verification_uri_complete: url.href }
        }
        if (ctx.path !== '/device/token') return
        if (typeof result?.access_token !== 'string') return
        ctx.context.returned = { ...result, access_token: signToken(result.access_token) }
      }),
    },
    plugins: [
      deviceAuthorization({
        expiresIn: '10m',
        interval: '5s',
        verificationUri: new URL('/app/', origin).href,
        validateClient: clientId => clientId === 'arrowclip-mac' || clientId === 'arrowclip-windows',
      }),
      // Accept desktop session tokens without exposing browser cookies as response headers.
      { ...deviceBearer, hooks: { before: deviceBearer.hooks.before } },
      emailOTP({
        expiresIn: 600,
        storeOTP: 'encrypted',
        rateLimit: { window: 60, max: 15 },
        async sendVerificationOTP({ email, otp, type }) {
          if (type !== 'sign-in') throw new APIError('BAD_REQUEST', { message: 'Use a sign-in code.' })
          if (!providers.emailCode) {
            throw new APIError('SERVICE_UNAVAILABLE', { message: 'Email sign-in is temporarily unavailable.' })
          }
          if (!allowedEmail(email)) return
          try {
            await sendEmail(email, 'Your Arrowclip sign-in code', `Your Arrowclip sign-in code is ${otp}. It expires in 10 minutes.`)
          } catch {
            throw new APIError('SERVICE_UNAVAILABLE', { message: 'Could not email a sign-in code. Try again.' })
          }
        },
      }),
    ],
  })
  return { auth, providers, secret, apple, appleGrants, signToken }
}
