// XynxPixGo preload bridge: exposes a narrow native surface to the
// web UI when running inside the Electron shell.
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('xynxPixNative', {
  platform: process.platform,
  isHybrid: true,
  lookupModel: (hashId) => ipcRenderer.invoke('model:lookup', hashId),
  pickModelsDir: () => ipcRenderer.invoke('dialog:pick-models-dir'),
  listOpenModels: () => ipcRenderer.invoke('model:list-open'),
  readOpenModel: (fileName) => ipcRenderer.invoke('model:read-open', fileName),
  onnxStatus: () => ipcRenderer.invoke('onnx:status'),
  detectFaces: (payload) => ipcRenderer.invoke('onnx:detect-faces', payload),
});
