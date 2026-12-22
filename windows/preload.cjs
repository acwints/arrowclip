const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('arrowclip', {
  begin: formats => ipcRenderer.invoke('arrowclip:begin', formats),
  append: (kind, bytes) => ipcRenderer.invoke('arrowclip:append', kind, bytes),
  finish: () => ipcRenderer.invoke('arrowclip:finish'),
  stop: () => ipcRenderer.send('arrowclip:stop'),
  fail: message => ipcRenderer.send('arrowclip:fail', message),
  onStop: handler => ipcRenderer.on('arrowclip:stop', () => handler()),
  onDrawing: handler => ipcRenderer.on('arrowclip:drawing', (_, enabled) => handler(enabled)),
  onUndo: handler => ipcRenderer.on('arrowclip:undo', () => handler()),
  onClear: handler => ipcRenderer.on('arrowclip:clear', () => handler()),
});
