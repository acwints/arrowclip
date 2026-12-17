const { open, readFile, writeFile, rm } = require('node:fs/promises');
const { join } = require('node:path');
const { setTimeout: delay } = require('node:timers/promises');

const site = 'https://arrowclip.com';
const client = 'arrowclip-windows';

function approvalUrl(device) {
  const url = new URL(device.verification_uri_complete);
  if (url.origin !== site || url.pathname !== '/app/' || url.username || url.password || url.hash ||
      !device.user_code || url.searchParams.get('user_code') !== device.user_code ||
      url.searchParams.get('platform') !== 'windows' || url.searchParams.size !== 2) {
    throw new Error('Invalid sign-in link. Try again.');
  }
  return url.href;
}

// Send only the selected video bytes to storage. Never forward API credentials to signed URLs.
async function upload(file, plan, put = fetch) {
  if (plan.complete) return;
  if (!Number.isInteger(plan.partSize) || plan.partSize < 1 || plan.partSize > 16 * 1024 ** 2) {
    throw new Error('Invalid upload size.');
  }
  const { size } = await file.stat();
  for (const { number, url } of plan.parts) {
    const offset = (number - 1) * plan.partSize;
    if (!Number.isInteger(number) || number < 1 || offset >= size || new URL(url).protocol !== 'https:') {
      throw new Error('Invalid upload part.');
    }
    const bytes = Buffer.alloc(Math.min(size - offset, plan.partSize));
    let read = 0;
    while (read < bytes.length) {
      const { bytesRead } = await file.read(bytes, read, bytes.length - read, offset + read);
      if (!bytesRead) throw new Error('Recording changed during upload.');
      read += bytesRead;
    }
    const result = await put(url, { method: 'PUT', body: bytes, redirect: 'error', signal: AbortSignal.timeout(120000) });
    await result.body?.cancel();
    if (!result.ok) throw new Error('Upload interrupted. Choose Copy Share Link again to resume.');
  }
}

function hosted({ app, dialog, shell, clipboard, safeStorage }) {
  const sessionPath = join(app.getPath('userData'), 'arrowclip-session');
  let token;
  let draft;
  async function forget() {
    token = null;
    draft = null;
    await rm(sessionPath, { force: true });
  }
  async function api(path, body) {
    const response = await fetch(site + '/api/' + path, {
      method: body ? 'POST' : 'GET', body: JSON.stringify(body), redirect: 'error',
      headers: { Origin: site, 'Content-Type': 'application/json', ...(token ? { Authorization: 'Bearer ' + token } : {}) },
      signal: AbortSignal.timeout(30000),
    });
    const result = await response.json().catch(() => null);
    if (!response.ok) {
      if (response.status === 401 && token) await forget();
      throw Object.assign(new Error(result?.message || result?.error_description || result?.error || 'Arrowclip request failed.'),
        { code: result?.error, status: response.status });
    }
    return result;
  }
  async function signIn() {
    if (!token && safeStorage.isEncryptionAvailable()) {
      try { token = safeStorage.decryptString(await readFile(sessionPath)); } catch { /* First sign-in. */ }
    }
    if (token) {
      const session = await api('auth/get-session');
      if (session?.user) return session.user;
      await forget();
    }
    const device = await api('auth/device/code', { client_id: client });
    const url = approvalUrl(device);
    const end = Date.now() + Math.min(600, device.expires_in) * 1000;
    await shell.openExternal(url);
    const { response } = await dialog.showMessageBox({
      message: 'Connect Arrowclip', detail: 'Match this code in your browser and approve sign-in, then continue.\n\n' + device.user_code,
      buttons: ['Continue', 'Cancel'], cancelId: 1,
    });
    if (response !== 0) return;
    let interval = Math.max(5, device.interval);
    while (Date.now() < end) {
      try {
        const auth = await api('auth/device/token', { grant_type: 'urn:ietf:params:oauth:grant-type:device_code',
          device_code: device.device_code, client_id: client });
        token = auth.access_token;
        if (!token) break;
        if (safeStorage.isEncryptionAvailable()) await writeFile(sessionPath, safeStorage.encryptString(token));
        return (await api('auth/get-session')).user;
      } catch (error) {
        if (error.code === 'slow_down') interval += 5;
        else if (error.code !== 'authorization_pending') throw error;
        await delay(interval * 1000);
      }
    }
    throw new Error('Sign-in expired. Try again.');
  }

  async function share(path) {
    const file = await open(path, 'r');
    try {
      const { size, mtimeMs } = await file.stat();
      if (!size || size > 1024 ** 3) throw new Error('Choose a recording up to 1 GB.');
      const user = await signIn();
      if (!user) return;
      const workspaces = await api('workspaces');
      const options = workspaces.filter(w => w.access !== 'paused');
      if (!options.length) {
        await shell.openExternal(site + '/app/');
        throw new Error('No available workspace. Check billing or contact your workspace owner.');
      }
      let workspace;
      let start = 0;
      while (!workspace) {
        const group = options.slice(start, start + 4);
        const labels = group.map(w => w.name.replaceAll('&', '&&'));
        if (options.length > 4) labels.push('More Workspaces…');
        const choice = await dialog.showMessageBox({
          message: 'Upload the last recording and copy a viewing link?',
          detail: user.email + '\n' + path + '\nAnyone with the link can watch.',
          buttons: [...labels, 'Cancel'], cancelId: labels.length,
        });
        if (choice.response < 0 || choice.response >= labels.length) return;
        workspace = group[choice.response];
        start = start + 4 >= options.length ? 0 : start + 4;
      }
      const key = JSON.stringify([user.id, workspace.id, path, size, mtimeMs]);
      if (draft?.key !== key) {
        const { id } = await api('workspaces/' + workspace.id + '/recordings', {
          title: 'Recording ' + new Date(mtimeMs).toLocaleString(), byteSize: size,
          contentType: path.endsWith('.webm') ? 'video/webm' : 'video/mp4',
        });
        draft = { key, id };
      }
      const base = 'recordings/' + draft.id;
      if (!draft.ready) {
        try {
          await upload(file, await api(base + '/upload', {}));
          if ((await file.stat()).mtimeMs !== mtimeMs) throw new Error('Recording changed during upload.');
          await api(base + '/finish', {});
          draft.ready = true;
        } catch (error) {
          if ([404, 409].includes(error.status)) draft = null;
          throw error;
        }
      }
      let link;
      try {
        link = await api(base + '/share', { existingOnly: Boolean(draft.shared) });
      } catch (error) {
        if (error.status === 404) draft = null;
        if (error.status !== 409 || !draft?.shared) throw error;
        const choice = await dialog.showMessageBox({
          message: 'The previous link is unavailable. Create a new viewing link?',
          buttons: ['Create Link', 'Cancel'], cancelId: 1, defaultId: 1,
        });
        if (choice.response !== 0) return;
        link = await api(base + '/share', {});
      }
      if (!/^[a-f0-9]{64}$/.test(link)) throw new Error('Could not copy the viewing link.');
      draft.shared = true;
      clipboard.writeText(site + '/v/' + link);
      return true;
    } finally {
      await file.close();
    }
  }
  async function signOut() {
    try {
      if (!token && safeStorage.isEncryptionAvailable()) {
        try { token = safeStorage.decryptString(await readFile(sessionPath)); } catch { return; }
      }
      if (token) await api('auth/sign-out', {});
    } finally { await forget(); }
  }
  return { share, signOut };
}

module.exports = { hosted, approvalUrl, upload };
