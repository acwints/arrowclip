import assert from 'node:assert/strict'
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { localHarness, bucket } from './harness.mjs'
import windows from '../../windows/hosted.cjs'

const app = 'http://127.0.0.1:5173'
const api = 'http://127.0.0.1:55439'
const folder = await mkdtemp(join(tmpdir(), 'arrowclip-pc-'))
const { client, expect, signIn, post, request } = localHarness({ app, api })
const owner = await signIn('pc')
const id = await expect(post(owner.call, '/api/workspaces'), 201, 'Create workspace')
const nativeFetch = globalThis.fetch
let clipboard
let sessions = 0
// Use real device flow and local multipart storage. Only platform UI, DPAPI and DNS are simulated.
const desktop = {
  app: { getPath: () => folder },
  safeStorage: { isEncryptionAvailable: () => true, encryptString: s => Buffer.from(s), decryptString: b => b.toString() },
  clipboard: { writeText: value => { clipboard = value } },
  dialog: { showMessageBox: async () => ({ response: 0 }) },
  shell: { openExternal: async url => {
    sessions++
    const userCode = new URL(url).searchParams.get('user_code')
    await expect(post(owner.call, '/api/auth/device/approve', { userCode }), 200, 'Authorize PC')
  } },
}
globalThis.fetch = async (input, options) => {
  const url = new URL(input)
  if (url.origin === 'https://bucket.example') return request(bucket + url.pathname + url.search, options)
  assert.equal(url.origin, 'https://arrowclip.com')
  const response = await request(api + url.pathname, { ...options, headers: { ...options.headers, Origin: app } })
  if (url.pathname.endsWith('/upload') || url.pathname.endsWith('/device/code')) {
    const json = await response.text()
    return new Response(json.replaceAll(app, 'https://arrowclip.com').replaceAll(bucket, 'https://bucket.example'), { status: response.status })
  }
  return response
}
try {
  const path = join(folder, 'recording.webm')
  await writeFile(path, Buffer.alloc(8 * 1024 * 1024 + 23, 5))
  const pc = windows.hosted(desktop)
  assert.equal(await pc.share(path), true)
  const first = clipboard
  const media = await expect(post(client(), '/api/view-recording', { token: new URL(first).pathname.split('/').pop() }), 200, 'Play PC recording')
  assert.deepEqual(Buffer.from(await (await request(media.videoUrl)).arrayBuffer()), await readFile(path))
  const list = () => expect(owner.call('/api/workspaces/' + id + '/recordings'), 200, 'List recordings')
  const [clip] = await list()
  await expect(post(owner.call, '/api/recordings/' + clip.id + '/share', { replace: true }), 200, 'Rotate link')
  assert.equal(await pc.share(path), true)
  assert.notEqual(first, clipboard)
  assert.equal((await list()).length, 1)
  await windows.hosted(desktop).signOut()
  assert.equal(sessions, 1)
  await expect(owner.call('/api/recordings/' + clip.id, { method: 'DELETE' }), 204, 'Delete test recording')
  console.log('PASS: Windows pairing, multipart upload, playback, rotated link, deduplication and sign-out.')
} finally {
  globalThis.fetch = nativeFetch
  await rm(folder, { recursive: true, force: true })
}
