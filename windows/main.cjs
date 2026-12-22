const {
  app, BrowserWindow, clipboard, ClipboardItem, desktopCapturer, dialog, globalShortcut,
  ipcMain, Menu, nativeImage, screen, session, shell, Tray,
} = require('electron');
const { access, mkdir, rename } = require('node:fs/promises');
const { join } = require('node:path');
const { pathToFileURL } = require('node:url');
const { createRecording, savedRecording } = require('./recording-files.cjs');

const settings = { microphone: true, webcam: true };
const shortcuts = { recording: 'Alt+Shift+A', drawing: 'Alt+Shift+D' };
const workspace = require('./hosted.cjs').hosted(require('electron'));
let sharing = false;
async function shareLast() {
  if (sharing || !latest?.video) return;
  sharing = true;
  updateTray();
  try {
    if (await workspace.share(latest.video)) notify('Viewing link copied.');
  } finally {
    sharing = false;
    updateTray();
  }
}
let tray;
let root;
let active;
let latest;
let quitting = false;
let recordingShortcut = false;
let drawingShortcut = false;

function notify(body) {
  if (process.platform === 'win32' && tray) {
    tray.displayBalloon({ title: 'Arrowclip', content: body });
  } else {
    dialog.showErrorBox('Arrowclip', body);
  }
}

function errorMessage(error) {
  return error instanceof Error ? error.message : String(error);
}

function report(error) {
  notify(errorMessage(error));
}

const exists = path => access(path).then(() => true, () => false);

async function copyFile(path) {
  await access(path);
  await clipboard.write([new ClipboardItem({ 'text/uri-list': pathToFileURL(path).href })]);
}

function updateTray() {
  const recording = active?.phase === 'recording';
  const label = {
    starting: 'Starting Recording…',
    recording: 'Stop Recording',
    stopping: 'Saving Recording…',
  }[active?.phase] ?? 'Start Recording';
  tray.setToolTip(active ? 'Arrowclip · ' + label : 'Arrowclip');
  tray.setContextMenu(Menu.buildFromTemplate([
    {
      label,
      accelerator: recordingShortcut ? shortcuts.recording : undefined,
      enabled: !active || recording,
      click: toggleRecording,
    },
    {
      label: active?.drawing ? 'Stop Drawing' : 'Draw on Screen',
      accelerator: drawingShortcut ? shortcuts.drawing : undefined,
      enabled: recording,
      click: toggleDrawing,
    },
    {
      label: 'Undo Last Stroke',
      enabled: recording,
      click: () => active?.window.webContents.send('arrowclip:undo'),
    },
    {
      label: 'Clear Drawing',
      enabled: recording,
      click: () => active?.window.webContents.send('arrowclip:clear'),
    },
    { type: 'separator' },
    { label: 'Microphone', type: 'checkbox', checked: settings.microphone, enabled: !active,
      click: item => { settings.microphone = item.checked; } },
    { label: 'Webcam', type: 'checkbox', checked: settings.webcam, enabled: !active,
      click: item => { settings.webcam = item.checked; } },
    { type: 'separator' },
    { label: 'Copy Last Video', enabled: Boolean(latest?.video),
      click: () => copyFile(latest.video).catch(report) },
    { label: sharing ? 'Sharing…' : 'Copy Share Link…', enabled: Boolean(latest?.video) && !sharing,
      click: () => shareLast().catch(report) },
    { label: 'Open Workspace', click: () => shell.openExternal('https://arrowclip.com/app/').catch(report) },
    { label: 'Sign Out of Workspace', enabled: !sharing, click: () => workspace.signOut().catch(report) },
    { label: 'Copy Last Audio', enabled: Boolean(latest?.audio),
      click: () => copyFile(latest.audio).catch(report) },
    { label: 'Open Recordings Folder', click: () => openRecordings().catch(report) },
    { type: 'separator' },
    { label: 'Check for Updates…', click: () => shell.openExternal('https://github.com/acwints/arrowclip/releases/latest').catch(report) },
    { label: 'Quit Arrowclip', click: () => app.quit() },
  ]));
}

async function openRecordings() {
  await mkdir(root, { recursive: true });
  const error = await shell.openPath(root);
  if (error) throw new Error(error);
}

function toggleDrawing() {
  if (active?.phase !== 'recording') return;
  active.drawing = !active.drawing;
  active.window.setIgnoreMouseEvents(!active.drawing);
  active.window.webContents.send('arrowclip:drawing', active.drawing);
  updateTray();
}

function stopRecording(recording) {
  if (recording.phase === 'starting') {
    recording.stopRequested = true;
  } else if (recording.phase === 'recording') {
    recording.phase = 'stopping';
    recording.window.setIgnoreMouseEvents(true);
    recording.window.webContents.send('arrowclip:drawing', false);
    recording.window.webContents.send('arrowclip:stop');
    updateTray();
  }
}

async function finish(recording, error) {
  if (recording.finishing) return;
  recording.finishing = true;
  recording.phase = 'stopping';
  updateTray();
  let output;
  let failure = error;
  try {
    output = await (await recording.files)?.close(!error);
  } catch (closeError) {
    failure ??= closeError;
  } finally {
    active = null;
    if (!recording.window.isDestroyed()) recording.window.destroy();
    if (output?.video) latest = output;
    updateTray();
  }
  try {
    if (failure) {
      const folder = await Promise.resolve(recording.files).then(files => files?.folder, () => null);
      notify('Recording stopped. ' + errorMessage(failure) + (folder ? '\nPartial files: ' + folder : ''));
    } else {
      await copyFile(output.video);
      if (recording.missing.length) {
        notify('Video saved. Couldn’t use the ' + recording.missing.join(' or ') + '.');
      }
    }
  } catch (copyError) {
    notify('Video saved. Couldn’t copy it to the clipboard. ' + errorMessage(copyError));
  } finally {
    if (quitting) app.quit();
  }
}

function toggleRecording() {
  if (active) {
    stopRecording(active);
  } else {
    startRecording().catch(report);
  }
}

async function startRecording() {
  const display = screen.getDisplayNearestPoint(screen.getCursorScreenPoint());
  const overlay = new BrowserWindow({
    ...display.bounds,
    show: false,
    frame: false,
    transparent: true,
    resizable: false,
    skipTaskbar: true,
    alwaysOnTop: true,
    webPreferences: {
      preload: join(__dirname, 'preload.cjs'),
      backgroundThrottling: false,
      contextIsolation: true,
      sandbox: true,
      nodeIntegration: false,
    },
  });
  const recording = { window: overlay, phase: 'starting', display, missing: [] };
  active = recording;
  updateTray();
  overlay.setContentProtection(true);
  overlay.setIgnoreMouseEvents(true);
  overlay.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  overlay.webContents.on('will-navigate', event => event.preventDefault());
  overlay.webContents.on('render-process-gone', () => {
    void finish(recording, new Error('The capture window closed.'));
  });
  overlay.on('closed', () => {
    if (active === recording) void finish(recording, new Error('The capture window closed.'));
  });
  try {
    await overlay.loadFile(join(__dirname, 'overlay.html'));
    overlay.showInactive();
    const { missing } = await overlay.webContents.executeJavaScript(
      'window.startArrowclip(' + JSON.stringify(settings) + ')', true,
    );
    if (recording.finishing) return;
    recording.missing = missing;
    recording.phase = 'recording';
    updateTray();
    if (recording.stopRequested) stopRecording(recording);
  } catch (error) {
    await finish(recording, error);
  }
}

function recordingFor(event) {
  if (!active || event.senderFrame !== active.window.webContents.mainFrame || active.finishing) {
    throw new Error('Recording request came from outside the capture window.');
  }
  return active;
}

ipcMain.handle('arrowclip:begin', async (event, formats) => {
  const recording = recordingFor(event);
  if (recording.files || recording.phase !== 'starting') throw new Error('A recording already exists.');
  recording.files = createRecording(root, formats);
  await recording.files;
});
ipcMain.handle('arrowclip:append', async (event, kind, bytes) => {
  const files = await recordingFor(event).files;
  if (!files) throw new Error('Recording files were not opened.');
  await files.append(kind, bytes);
});
ipcMain.handle('arrowclip:finish', event => {
  const recording = recordingFor(event);
  if (recording.phase !== 'stopping') throw new Error('Recording has not stopped.');
  return finish(recording);
});
ipcMain.on('arrowclip:stop', event => {
  if (event.sender === active?.window.webContents && !active.finishing) stopRecording(active);
});
ipcMain.on('arrowclip:fail', (event, message) => {
  if (event.sender === active?.window.webContents && typeof message === 'string') {
    void finish(active, new Error(message.slice(0, 500)));
  }
});

async function setup() {
  root = join(app.getPath('videos'), 'Arrowclip');
  // Versions up to 0.3.7 saved recordings in this folder.
  const earlier = join(app.getPath('videos'), 'Chalk');
  if (!await exists(root) && await exists(earlier)) {
    await rename(earlier, root).catch(() => { root = earlier; });
  }
  latest = await savedRecording(root).catch(error => { report(error); return null; });
  const ownsWindow = contents => Boolean(active && contents === active.window.webContents);
  const capturePermissions = new Set(['media', 'display-capture']);
  const permissions = (contents, permission) => ownsWindow(contents) && capturePermissions.has(permission);
  session.defaultSession.setPermissionRequestHandler((contents, permission, reply) => {
    reply(permissions(contents, permission));
  });
  session.defaultSession.setPermissionCheckHandler(permissions);
  session.defaultSession.setDisplayMediaRequestHandler(async (request, reply) => {
    const recording = active;
    if (recording?.phase !== 'starting' || request.frame !== recording.window.webContents.mainFrame
        || !request.userGesture || !request.videoRequested || request.audioRequested) {
      reply(null);
      return;
    }
    try {
      const sources = await desktopCapturer.getSources({ types: ['screen'], thumbnailSize: { width: 0, height: 0 } });
      const selected = sources.find(source => source.display_id === String(recording.display.id));
      const source = selected ?? (sources.length === 1 && screen.getAllDisplays().length === 1 ? sources[0] : null);
      reply(active === recording && source ? { video: source } : null);
    } catch {
      reply(null);
    }
  });

  const iconPath = app.isPackaged ? join(process.resourcesPath, 'arrowclip-icon.png')
    : join(__dirname, '..', 'design', 'arrowclip-icon.png');
  tray = new Tray(nativeImage.createFromPath(iconPath).resize({ width: 32, height: 32 }));
  recordingShortcut = globalShortcut.register(shortcuts.recording, toggleRecording);
  drawingShortcut = globalShortcut.register(shortcuts.drawing, toggleDrawing);
  updateTray();
  screen.on('display-removed', (_, display) => {
    if (active?.display.id === display.id) stopRecording(active);
  });
}

if (app.requestSingleInstanceLock()) {
  app.setName('Arrowclip');
  app.setAppUserModelId('com.winteradvisory.arrowclip.windows');
  app.on('window-all-closed', () => {});
  app.on('before-quit', event => {
    if (!active) return;
    event.preventDefault();
    quitting = true;
    if (!active.finishing) stopRecording(active);
  });
  app.whenReady().then(setup).catch(error => { report(error); app.quit(); });
} else {
  app.quit();
}
