const assert = require('node:assert/strict');
const { mkdtemp, readFile, rm } = require('node:fs/promises');
const { tmpdir } = require('node:os');
const { join } = require('node:path');
const { fileURLToPath, pathToFileURL } = require('node:url');
const { app, BrowserWindow, clipboard, ClipboardItem, ipcMain } = require('electron');
const { createRecording } = require('./recording-files.cjs');

async function smoke() {
  const root = await mkdtemp(join(tmpdir(), 'arrowclip-smoke-'));
  const overlay = new BrowserWindow({
    show: false,
    webPreferences: { preload: join(__dirname, 'preload.cjs'), backgroundThrottling: false },
  });
  let files;
  const saved = new Promise((resolve, reject) => {
    ipcMain.handle('arrowclip:begin', async (_, formats) => { files = await createRecording(root, formats); });
    ipcMain.handle('arrowclip:append', (_, kind, data) => files.append(kind, data));
    ipcMain.handle('arrowclip:finish', async () => {
      try { resolve(await files.close(true)); } catch (error) { reject(error); }
    });
    ipcMain.once('arrowclip:fail', (_, message) => reject(new Error(message)));
    ipcMain.once('arrowclip:stop', () => overlay.webContents.send('arrowclip:stop'));
  });
  saved.catch(() => {});
  try {
    await overlay.loadFile(join(__dirname, 'overlay.html'));
    const result = await overlay.webContents.executeJavaScript(`
      (() => {
        function bars(width, height) {
          const canvas = document.createElement('canvas');
          canvas.width = width;
          canvas.height = height;
          const context = canvas.getContext('2d');
          let x = 0;
          function paint() {
            context.fillStyle = '#243652';
            context.fillRect(0, 0, width, height);
            context.fillStyle = '#ff604d';
            context.fillRect(x++ % width, 0, width / 3, height);
            requestAnimationFrame(paint);
          }
          paint();
          return canvas.captureStream(30);
        }
        navigator.mediaDevices.getDisplayMedia = async () => bars(640, 360);
        navigator.mediaDevices.getUserMedia = async constraints => {
          if (constraints.video) return bars(320, 240);
          const audio = new AudioContext();
          const stream = audio.createMediaStreamDestination();
          const oscillator = audio.createOscillator();
          oscillator.connect(stream);
          oscillator.start();
          await audio.resume();
          return stream.stream;
        };
        return window.startArrowclip({ microphone: true, webcam: true });
      })()
    `, true);
    assert.deepEqual(result.missing, []);
    await new Promise(resolve => setTimeout(resolve, 1600));
    overlay.webContents.send('arrowclip:stop');
    const output = await saved;
    const [video, audio] = await Promise.all([readFile(output.video), readFile(output.audio)]);
    for (const [name, bytes] of [[output.video, video], [output.audio, audio]]) {
      assert.ok(bytes.length > 2000, 'The encoder writes media data');
      if (name.endsWith('.webm')) {
        assert.equal(bytes.subarray(0, 4).toString('hex'), '1a45dfa3');
      } else {
        assert.equal(bytes.subarray(4, 8).toString(), 'ftyp');
      }
    }
    if (process.platform === 'win32' && process.env.GITHUB_ACTIONS === 'true') {
      const mimeType = 'text/uri-list';
      await clipboard.write([new ClipboardItem({ [mimeType]: pathToFileURL(output.audio).href })]);
      const [item] = await clipboard.read();
      const clip = await item.getType(mimeType);
      assert.equal(fileURLToPath((await clip.text()).trim()), output.audio);
    }
    console.log('Synthetic screen, webcam, and microphone saved in', output.video.split('.').pop(),
      'with separate', output.audio.split('.').pop(), 'audio.');
  } finally {
    overlay.destroy();
    await files?.close(false).catch(() => {});
    await rm(root, { recursive: true, force: true });
  }
}

const deadline = setTimeout(() => {
  console.error('Arrowclip smoke test timed out.');
  app.exit(1);
}, 25_000);

app.whenReady().then(smoke).then(() => {
  clearTimeout(deadline);
  app.exit(0);
}, error => {
  clearTimeout(deadline);
  console.error(error);
  app.exit(1);
});
