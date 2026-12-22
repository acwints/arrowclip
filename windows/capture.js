const camera = document.querySelector('#camera');
const ink = document.querySelector('#ink');
const inkContext = ink.getContext('2d');
const strokes = [];
let stroke;

function paintInk() {
  inkContext.clearRect(0, 0, ink.width, ink.height);
  inkContext.strokeStyle = '#ff604d';
  inkContext.lineCap = 'round';
  inkContext.lineJoin = 'round';
  inkContext.lineWidth = Math.max(3, ink.width * 0.003);
  for (const points of strokes) {
    inkContext.beginPath();
    inkContext.moveTo(points[0][0] * ink.width, points[0][1] * ink.height);
    for (const [x, y] of points) inkContext.lineTo(x * ink.width, y * ink.height);
    inkContext.stroke();
  }
}

function resizeInk() {
  ink.width = Math.round(innerWidth * devicePixelRatio);
  ink.height = Math.round(innerHeight * devicePixelRatio);
  paintInk();
}
window.addEventListener('resize', resizeInk);
resizeInk();

function extendStroke(event) {
  const point = [event.offsetX / ink.clientWidth, event.offsetY / ink.clientHeight];
  const [x, y] = stroke.at(-1) ?? point;
  stroke.push(point);
  inkContext.beginPath();
  inkContext.moveTo(x * ink.width, y * ink.height);
  inkContext.lineTo(point[0] * ink.width, point[1] * ink.height);
  inkContext.stroke();
}

ink.addEventListener('pointerdown', event => {
  if (event.button !== 0 || !document.body.classList.contains('drawing')) return;
  ink.setPointerCapture(event.pointerId);
  stroke = [];
  strokes.push(stroke);
  extendStroke(event);
});
ink.addEventListener('pointermove', event => {
  if (stroke && ink.hasPointerCapture(event.pointerId)) extendStroke(event);
});
ink.addEventListener('lostpointercapture', () => { stroke = null; });
window.arrowclip.onDrawing(enabled => {
  stroke = null;
  document.body.classList.toggle('drawing', enabled);
});
window.arrowclip.onUndo(() => {
  stroke = null;
  strokes.pop();
  paintInk();
});
window.arrowclip.onClear(() => {
  stroke = null;
  strokes.length = 0;
  paintInk();
});

function supportedFormat(formats) {
  const format = formats.find(([mimeType]) => MediaRecorder.isTypeSupported(mimeType));
  if (!format) throw new Error('No compatible recording encoder is available.');
  return format;
}

function writeTrack(stream, kind, mimeType, options = {}) {
  const recorder = new MediaRecorder(stream, { mimeType, ...options });
  let writes = Promise.resolve();
  const finished = new Promise((resolve, reject) => {
    recorder.addEventListener('dataavailable', ({ data }) => {
      if (data.size) {
        writes = writes.then(async () => {
          await window.arrowclip.append(kind, new Uint8Array(await data.arrayBuffer()));
        });
        writes.catch(() => window.arrowclip.stop());
      }
    });
    recorder.addEventListener('error', event => {
      window.arrowclip.stop();
      writes.then(() => reject(event.error), reject);
    }, { once: true });
    recorder.addEventListener('stop', () => writes.then(resolve, reject), { once: true });
  });
  finished.catch(() => {});
  return { recorder, finished };
}

function drawCamera(context, width, height) {
  if (camera.readyState < HTMLMediaElement.HAVE_CURRENT_DATA) return;
  const size = width * 0.16;
  const x = width * 0.98 - size;
  const y = height * 0.97 - size;
  const side = Math.min(camera.videoWidth, camera.videoHeight);
  context.save();
  context.beginPath();
  context.arc(x + size / 2, y + size / 2, size / 2, 0, 2 * Math.PI);
  context.clip();
  context.translate(2 * x + size, 0);
  context.scale(-1, 1);
  context.drawImage(camera, (camera.videoWidth - side) / 2, (camera.videoHeight - side) / 2,
    side, side, x, y, size, size);
  context.restore();
}

window.startArrowclip = async ({ microphone, webcam }) => {
  const streams = [];
  const tracks = [];
  let paintFrame;
  const stopStreams = () => {
    cancelAnimationFrame(paintFrame);
    for (const stream of streams) {
      for (const track of stream.getTracks()) track.stop();
    }
  };

  try {
    const desktop = await navigator.mediaDevices.getDisplayMedia({
      video: { frameRate: { ideal: 30, max: 30 } },
      audio: false,
    });
    streams.push(desktop);
    const sourceTrack = desktop.getVideoTracks()[0];
    sourceTrack.addEventListener('ended', () => window.arrowclip.stop(), { once: true });

    const video = document.createElement('video');
    video.muted = true;
    video.srcObject = desktop;
    await video.play();

    const missing = [];
    async function tryDevice(enabled, constraints, label) {
      if (!enabled) return null;
      try {
        const stream = await navigator.mediaDevices.getUserMedia(constraints);
        streams.push(stream);
        return stream;
      } catch {
        missing.push(label);
        return null;
      }
    }
    const mic = await tryDevice(microphone, { audio: true }, 'microphone');
    if (microphone && !mic) {
      throw new Error('Arrowclip couldn’t access the microphone. Check Windows microphone access or turn off Microphone in the tray.');
    }
    const cam = await tryDevice(webcam, { video: { width: 640, height: 480 } }, 'webcam');
    if (cam) {
      camera.srcObject = cam;
      await camera.play();
      camera.hidden = false;
    }

    const output = document.createElement('canvas');
    const scale = Math.min(1, 1920 / Math.max(video.videoWidth, video.videoHeight));
    output.width = Math.max(2, Math.floor(video.videoWidth * scale / 2) * 2);
    output.height = Math.max(2, Math.floor(video.videoHeight * scale / 2) * 2);
    const context = output.getContext('2d', { alpha: false });
    function paint() {
      if (video.readyState >= HTMLMediaElement.HAVE_CURRENT_DATA) {
        context.drawImage(video, 0, 0, output.width, output.height);
        drawCamera(context, output.width, output.height);
        context.drawImage(ink, 0, 0, output.width, output.height);
      }
      paintFrame = requestAnimationFrame(paint);
    }
    paint();
    const composited = output.captureStream(30);
    streams.push(composited);
    for (const track of mic?.getAudioTracks() ?? []) composited.addTrack(track);

    const [videoMime, videoName] = supportedFormat([
      [mic ? 'video/mp4;codecs="avc1.420028,mp4a.40.2"' : 'video/mp4;codecs="avc1.420028"', 'recording.mp4'],
      [mic ? 'video/webm;codecs="vp8,opus"' : 'video/webm;codecs="vp8"', 'recording.webm'],
    ]);
    const [audioMime, audioName] = mic ? supportedFormat([
      ['audio/mp4;codecs="mp4a.40.2"', 'microphone.m4a'],
      ['audio/webm;codecs="opus"', 'microphone.webm'],
    ]) : [null, null];

    tracks.push(writeTrack(composited, 'video', videoMime, { videoBitsPerSecond: 6_000_000 }));
    if (mic) tracks.push(writeTrack(mic, 'audio', audioMime));
    await window.arrowclip.begin({ video: videoName, audio: audioName });
    window.arrowclip.onStop(async () => {
      try {
        for (const { recorder } of tracks) {
          if (recorder.state !== 'inactive') recorder.stop();
        }
        await Promise.all(tracks.map(track => track.finished));
        await window.arrowclip.finish();
      } catch (error) {
        window.arrowclip.fail(error.message);
      } finally {
        stopStreams();
      }
    });
    for (const { recorder } of tracks) recorder.start(1000);
    if (sourceTrack.readyState === 'ended') window.arrowclip.stop();
    return { missing };
  } catch (error) {
    stopStreams();
    throw error;
  }
};
