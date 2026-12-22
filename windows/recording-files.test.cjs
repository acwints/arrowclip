const assert = require('node:assert/strict');
const { mkdtemp, readFile, readdir, rm } = require('node:fs/promises');
const { tmpdir } = require('node:os');
const { join } = require('node:path');
const { test } = require('node:test');
const { createRecording, savedRecording } = require('./recording-files.cjs');

async function temporaryRoot(t) {
  const root = await mkdtemp(join(tmpdir(), 'arrowclip-recording-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  return root;
}

test('appends chunks and associates the audio with the saved video', async t => {
  const root = await temporaryRoot(t);
  const recording = await createRecording(root, { video: 'recording.mp4', audio: 'microphone.m4a' });
  await recording.append('video', Buffer.from('video'));
  await recording.append('video', Buffer.from(' tail'));
  await recording.append('audio', Buffer.from('audio'));
  assert.equal(await savedRecording(root), null);

  const result = await recording.close(true);
  assert.equal(await readFile(result.video, 'utf8'), 'video tail');
  assert.equal(await readFile(result.audio, 'utf8'), 'audio');
  assert.deepEqual(await savedRecording(root), result);
});

test('keeps partial files recoverable and rejects escaping the recording folder', async t => {
  const root = await temporaryRoot(t);
  await assert.rejects(createRecording(root, { video: '../outside.mp4', audio: null }), /Unsupported/);
  const recording = await createRecording(root, { video: 'recording.webm', audio: null });
  await recording.append('video', Buffer.from('interrupted'));
  assert.equal(await recording.close(false), null);
  assert.equal(await savedRecording(root), null);
  assert.deepEqual(await readdir(recording.folder), ['recording.webm.partial']);
});

test('screen-only recordings keep the audio copy action unavailable', async t => {
  const root = await temporaryRoot(t);
  const recording = await createRecording(root, { video: 'recording.webm', audio: null });
  await recording.append('video', Buffer.from('screen'));
  assert.equal((await recording.close(true)).audio, null);
  assert.equal((await savedRecording(root)).audio, null);
});
