# Arrowclip Hosted

Vercel serves the public site at `/` and the workspace at `/app/` on `arrowclip.com`. Requests under `/api/` go to the Arrowclip Node service on Railway. Better Auth handles Google sign-in, email codes, and desktop authorization in Railway Postgres. Browsers upload and play videos directly from the private Railway bucket using short-lived signed URLs.

## Run locally

Use Node.js 24, npm, and Docker. From this directory:

```sh
npm ci
docker compose -f railway/compose.yaml up -d --wait
node scripts/local-bucket.mjs
cp .env.example .env.local
```

Replace the example `BETTER_AUTH_SECRET` with a random secret of at least 32 characters before sharing this configuration. Run `npm run api` and `npm run dev` in separate terminals. Open [the workspace](http://127.0.0.1:5173/app/) and retrieve the sign-in code in [Mailpit](http://127.0.0.1:55434). Use `127.0.0.1` consistently so session origin and bucket CORS match.

Workspaces accept MP4 and WebM recordings up to 1 GiB. A workspace has 5 GiB of storage during its trial and 25 GiB per paid seat after it subscribes. Interrupted uploads can retry the missing parts. Owners can invite members by email. Revoking a link, removing a member, or deleting a recording blocks new playback authorizations. Media URLs already issued expire within 10 minutes.

## Verify

```sh
npm run build
node scripts/posters-check.mjs
node scripts/smoke.mjs
node scripts/windows-smoke.mjs
ARROWCLIP_SMOKE_API_URL=http://127.0.0.1:5173 node scripts/smoke.mjs
node --env-file=.env.local scripts/auth-smoke.mjs
node --env-file=.env.local scripts/team-smoke.mjs
node --env-file=.env.local scripts/retention-smoke.mjs
```

The smoke test uses FFmpeg and the local services to check real email-code sign-in, tenant permissions, interrupted multipart uploads, signed range playback, pilot activity, link revocation, and quota accounting. The auth smoke test starts its own local API on port 55440 and uses a signed fixture to verify Google and Apple sign-in in the browser and on iPhone, account linking, account deletion, and one-time Mac and Windows authorization.

## Trial and billing

Hosted access stays free on HTTPS until the configured launch timestamp. `GET /api/plan` reports whether billing is active. An owner gets one seven-day trial across their workspaces without providing a card. An unpaid pilot workspace keeps at least seven days from launch. Polar accepts whole trial days, so checkout rounds any remaining fraction up. The buyer should confirm the first charge date on Polar.

Each workspace has its own subscription at US$7.95 per seat per month. Checkout reserves seats for the owner, members and active invitations, up to 99 total. Billing management opens the organization's Polar portal, where the payer signs in with their billing email. The checkout email is editable. Arrowclip does not issue a portal login token.

If membership exceeds paid capacity, uploads and guest sharing pause until the owner adds seats or removes members. Failed renewals have a 72-hour grace period from Polar's `past_due_at`. An expired trial or ended subscription pauses uploads, new links and guest playback. Members can watch and download during the 30-day recovery window. Reconcile the subscription before removing recordings. Over-capacity, past-due, paused or stale active subscriptions alone never start the deletion clock.

### Configure and verify Polar

1. Start with a separate sandbox organization, test database and HTTPS staging origin. Use a [unit-based product](https://polar.sh/docs/features/unit-based-pricing) labeled seat/seats, monthly USD 795 cents per unit, minimum 1 and maximum 99. The API also recognizes matching per-seat pricing. Use one active USD price. Set [portal quantity changes](https://polar.sh/docs/features/customer-portal/settings) on for the chosen model. Disable plan switching and pausing. Enable [multiple subscriptions per customer](https://polar.sh/docs/features/subscriptions/introduction) so the same owner can pay for separate workspaces.
2. Set server-side `POLAR_SERVER=sandbox`, `POLAR_PRODUCT_ID`, `POLAR_ACCESS_TOKEN` and `POLAR_WEBHOOK_SECRET`. Grant `products:read`, `subscriptions:read`, `subscriptions:write`, `checkouts:read` and `checkouts:write`. Grant `organizations:read` for automatic portal discovery or set `POLAR_ORGANIZATION_SLUG`. The read-only checker also needs `organizations:read` and `webhooks:read`. Use API version `2026-10`.
3. Register one enabled raw JSON webhook at `BETTER_AUTH_URL` plus `/api/polar/webhook`. Subscribe to `checkout.updated`, `order.paid` and all `subscription.*` events. Use that endpoint's signing secret. The API verifies each signature, reads the current subscription from Polar, and periodically refreshes subscription and checkout state to recover missed events.
4. Run the [configuration check](scripts/check-polar.mjs) with the target environment injected. It only makes GET requests and does not print credentials. It checks the catalog, portal, webhook configuration and read permissions. In production it also requires Polar to allow checkout payments and subscription renewals. Polar can create checkout sessions before it permits payments. Verify payment and webhook delivery separately.

```sh
node scripts/check-polar.mjs
```

5. On staging, set `POLAR_LAUNCH_AT` to an ISO timestamp with a time zone. Complete one- and five-seat sandbox checkouts. Verify the return path, delivery logs, trial date, portal login, quantity change, failed renewal, cancellation and reactivation. Test a second workspace under the same payer. The [local smoke test](scripts/billing-smoke.mjs) uses a stubbed Polar service on the local stack and covers retries, concurrent checkout, grace periods, signed events, seat limits and reactivation.

```sh
node --env-file=.env.local scripts/billing-smoke.mjs
node --env-file=.env.local scripts/billing-smoke.mjs --units
```

### Launch and rollback

Repeat setup and the read-only check with the approved production organization, its own credentials, `POLAR_SERVER=production` and `BETTER_AUTH_URL=https://arrowclip.com`. Keep `POLAR_LAUNCH_AT` unset until the public pilot, retention notice and export flow have been reviewed. Set a future ISO timestamp on the API and cleanup workers together. Verify `/api/plan` reports false before cutover and true afterward. Preserve the original launch time on subsequent deployments. Local HTTP development enables billing with all three credentials even without a timestamp.

Before cutover, unset the scheduled timestamp to stay in the pilot. After any payments, keep the billing configuration and webhook live when rolling back application code. Use a release compatible with the billing schema and launch gate. Removing the timestamp restores open access on HTTPS and disables checkout, billing management and retention processing, but existing Polar subscriptions can still renew. Check pending checkouts, payments and webhook deliveries before restoring service. Never use the sandbox with production data.

## Pilot activity

Run [the read-only pilot query](railway/pilot-report.sql) in PostgreSQL to see when a workspace first had playback start through an unlisted link and whether it shared another recording within the following seven days. Loading the page or authorizing a video URL does not count as playback. The signal excludes a signed-in uploader previewing their own link. It cannot distinguish an anonymous uploader preview from another viewer. Only first timestamps are stored, with no visitor identifiers. Deleting the recording removes its metrics, and shares from before this pilot have no historical share timestamp.

## Deploy on Railway and Vercel

1. Create a Railway project with PostgreSQL and a private Railway Bucket. Add an API service from this directory, set `RAILWAY_DOCKERFILE_PATH=railway/Dockerfile`, and configure `/healthz` as its health check. Set `DATABASE_URL` from Railway Postgres's private connection string. Reference the bucket variables in the service using `S3_ENDPOINT`, `S3_REGION`, `S3_BUCKET`, `S3_ACCESS_KEY_ID`, and `S3_SECRET_ACCESS_KEY`. Postgres migrations apply at API startup.
2. In the API service, set a random `BETTER_AUTH_SECRET` and set `BETTER_AUTH_URL=https://arrowclip.com`. Create an OAuth web client for Arrowclip in Google Cloud with `https://arrowclip.com/api/auth/callback/google` as the authorized redirect URI. Set `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` on Railway. Publish the Google consent screen before opening signup to the public. Google sign-in accepts verified Gmail and Google Workspace accounts and links matching verified Arrowclip accounts. To allow email-code sign-in, set `RESEND_API_KEY` and `ARROWCLIP_FROM_EMAIL` with a verified sender. `ARROWCLIP_ALLOWED_EMAILS` restricts email codes to the comma-separated pilot list when configured. Remove the pilot allowlist for public email sign-in after verifying delivery. Owners can send invitations by email when the sender is configured. Otherwise they can copy an email-bound link. [Google provider setup](https://better-auth.com/docs/authentication/google)
   For Sign in with Apple, set `APPLE_KEY_ID` and `APPLE_PRIVATE_KEY` from a Sign in with Apple key for `com.winteradvisory.arrowclip`. That covers the iPhone app and lets account deletion revoke Apple's grant. To show Apple in browsers too, enable Sign in with Apple on the Services ID `com.winteradvisory.arrowclip.web`, with the iPhone app as its primary App ID, `arrowclip.com` as its domain and `https://arrowclip.com/api/auth/callback/apple` as its return URL, then set `APPLE_SERVICE_ID`. The Polar token needs `subscriptions:write` so that deleting an account can end its subscription.
3. Configure the Vercel project with the `hosted` root, the Vite preset, and `ARROWCLIP_API_ORIGIN` set to the public HTTPS origin of the Railway API. The build serves the site, workspace, and `/privacy/`, which is the privacy policy URL for the Google consent screen. Allow `https://arrowclip.com` in the bucket's Browser access (CORS) rule for `PUT`, `GET`, and `HEAD`. Keep the `chalk-rose.vercel.app` redirect for existing workspace invitations and viewing links. Viewing links are `/v/<token>`. Vercel sends link-preview crawlers on that path to the API's `/api/share/<token>/card`, which returns the recording's title and thumbnail, and sends everyone else to the workspace app. Links in the older `/app/#watch=<token>` form still work. [Vercel rewrites](https://vercel.com/docs/routing/rewrites) · [Railway browser uploads](https://docs.railway.com/storage-buckets/uploading-serving)
4. The production API checks for expired Mac authorization requests, abandoned uploads, and deleted recordings every 15 minutes. It retains the storage reservation until bucket cleanup succeeds. Run the same image with `ARROWCLIP_SERVICE_MODE=cleanup` for a one-shot cleanup.

See the [product plan](../HOSTED_PLAN.md) for paid seats, data export and retention, and timed subtitle exports.
