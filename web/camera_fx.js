// Edits this browser's camera picture before it is sent: brightness, black and
// white, covering faces, and face filters (a drawn head over the face, or the
// face bent out of shape). The web twin of CameraFx.kt; the filters look the same.
//
// Draws on a 2D canvas with blend modes because Safari has no canvas filters.
// Faces are found by MediaPipe tasks-vision 1.0.0 (Apache-2.0) in fx/, which only
// downloads the first time someone needs it. Nothing leaves the browser.
window.dardashaFx = (() => {
  const FRAME_MS = 33;
  const DETECT_EVERY_MS = 150;
  // Filters follow the face, so they look for it more often than covering does.
  const FOLLOW_EVERY_MS = 50;
  // Faces move and a detection can miss one, so a lost face stays covered this long.
  const KEEP_FACE_MS = 1000;
  const MOSAIC_BLOCKS = 7;
  const COVER_BLOCKS = 12;
  const HEADS = new Set(['cartoon', 'pixel', 'alien']);
  const BENDS = new Set(['squash', 'long', 'bulge', 'tiny']);

  const settings = { brightness: 0, gray: 0, blur: false, filter: 'none' };
  let run = null;
  let detector = null;
  let loading = null;

  function loadDetector() {
    return (loading ??= (async () => {
      const fx = new URL('fx/', document.baseURI).href;
      const { FaceDetector } = await import(`${fx}vision_bundle.mjs`);
      detector = await FaceDetector.createFromOptions(
        { wasmLoaderPath: `${fx}vision_wasm_internal.js`, wasmBinaryPath: `${fx}vision_wasm_internal.wasm` },
        {
          baseOptions: { modelAssetPath: `${fx}blaze_face_short_range.tflite`, delegate: 'CPU' },
          runningMode: 'VIDEO',
          minDetectionConfidence: 0.4,
        },
      );
    })().catch((e) => console.error('face detector', e)));
  }

  // One face: its box, the eye on the picture's left (a) and right (b), and the mouth.
  function seenFrom(f, w, h) {
    const k = f.keypoints ?? [];
    const box = f.boundingBox;
    const at = (i, fx, fy) => (k[i] ? { x: k[i].x * w, y: k[i].y * h } : { x: box.originX + box.width * fx, y: box.originY + box.height * fy });
    let a = at(0, 0.3, 0.4);
    let b = at(1, 0.7, 0.4);
    if (a.x > b.x) [a, b] = [b, a];
    return { box, a, b, mouth: at(3, 0.5, 0.78) };
  }

  // Eases from where the face was, so a filter doesn't jitter between detections.
  function after(s, old) {
    if (!old) return s;
    const p = (n, o) => ({ x: o.x + (n.x - o.x) * 0.6, y: o.y + (n.y - o.y) * 0.6 });
    return { box: s.box, a: p(s.a, old.a), b: p(s.b, old.b), mouth: p(s.mouth, old.mouth) };
  }

  // Filters are drawn in units of the distance between the eyes, from the point
  // between them, turned as the head leans.
  function frame(s) {
    const d = Math.max(Math.hypot(s.b.x - s.a.x, s.b.y - s.a.y), 4);
    const roll = Math.atan2(s.b.y - s.a.y, s.b.x - s.a.x);
    const mx = (s.a.x + s.b.x) / 2;
    const my = (s.a.y + s.b.y) / 2;
    const mouth = ((s.mouth.x - mx) * -Math.sin(roll) + (s.mouth.y - my) * Math.cos(roll)) / d;
    return { d, roll, mx, my, mouth };
  }

  function detect(r, now) {
    const every = settings.filter !== 'none' ? FOLLOW_EVERY_MS : DETECT_EVERY_MS;
    if (now - r.detectedAt < every) return;
    r.detectedAt = now;
    try {
      const found = detector.detectForVideo(r.video, now).detections;
      if (found.length > 0) {
        r.faces = found.map((f, i) => after(seenFrom(f, r.canvas.width, r.canvas.height), r.faces[i]));
        r.facesAt = now;
      } else if (now - r.facesAt > KEEP_FACE_MS) {
        r.faces = [];
      }
    } catch (e) {
      console.error('face detection', e);
      detector = null; // without it the whole picture stays covered
    }
  }

  function mosaic(r, x, y, w, h, blocks) {
    const left = Math.max(0, x);
    const top = Math.max(0, y);
    const width = Math.min(r.canvas.width, x + w) - left;
    const height = Math.min(r.canvas.height, y + h) - top;
    if (width <= 0 || height <= 0) return;
    const scale = blocks / Math.max(width, height);
    const tinyW = Math.max(1, Math.round(width * scale));
    const tinyH = Math.max(1, Math.round(height * scale));
    r.tiny.width = tinyW;
    r.tiny.height = tinyH;
    r.tiny.getContext('2d').drawImage(r.canvas, left, top, width, height, 0, 0, tinyW, tinyH);
    r.ctx.imageSmoothingEnabled = false;
    r.ctx.drawImage(r.tiny, 0, 0, tinyW, tinyH, left, top, width, height);
    r.ctx.imageSmoothingEnabled = true;
  }

  function fill(ctx, w, h, mode, color, alpha = 1) {
    ctx.globalCompositeOperation = mode;
    ctx.globalAlpha = alpha;
    ctx.fillStyle = color;
    ctx.fillRect(0, 0, w, h);
    ctx.globalCompositeOperation = 'source-over';
    ctx.globalAlpha = 1;
  }

  // ───── Bending the face ─────

  // Each pixel inside an oval around the face takes its color from another spot,
  // strongest in the middle and fading to nothing at the oval's edge.
  function bend(r, s, kind) {
    const { d, roll } = frame(s);
    const cx = ((s.a.x + s.b.x) / 2 + s.mouth.x) / 2;
    const cy = ((s.a.y + s.b.y) / 2 + s.mouth.y) / 2;
    const ax = d * (kind === 'long' ? 1.5 : 1.7);
    const ay = d * (kind === 'long' ? 2.6 : 2.2);
    const reach = Math.max(ax, ay);
    const w = r.canvas.width;
    const h = r.canvas.height;
    const left = Math.max(0, Math.floor(cx - reach));
    const top = Math.max(0, Math.floor(cy - reach));
    const right = Math.min(w, Math.ceil(cx + reach));
    const bottom = Math.min(h, Math.ceil(cy + reach));
    const bw = right - left;
    const bh = bottom - top;
    if (bw <= 1 || bh <= 1) return;
    const img = r.ctx.getImageData(left, top, bw, bh);
    const src = img.data.slice();
    const out = img.data;
    const cos = Math.cos(roll);
    const sin = Math.sin(roll);
    for (let py = 0; py < bh; py++) {
      for (let px = 0; px < bw; px++) {
        const dx = left + px + 0.5 - cx;
        const dy = top + py + 0.5 - cy;
        const lx = dx * cos + dy * sin;
        const ly = -dx * sin + dy * cos;
        const n = (lx / ax) ** 2 + (ly / ay) ** 2;
        if (n >= 1) continue;
        const t = (1 - n) * (1 - n);
        // Taking color from nearer the middle stretches the face; from further out, shrinks it.
        let kx;
        let ky;
        if (kind === 'squash') [kx, ky] = [1 - 0.3 * t, 1 + 0.75 * t];
        else if (kind === 'long') [kx, ky] = [1 + 0.35 * t, 1 - 0.42 * t];
        else if (kind === 'bulge') [kx, ky] = [1 - 0.45 * t, 1 - 0.45 * t];
        else [kx, ky] = [1 + 0.55 * t, 1 + 0.55 * t]; // tiny
        const sx = lx * kx;
        const sy = ly * ky;
        const qx = Math.min(Math.max(cx + sx * cos - sy * sin - left - 0.5, 0), bw - 1.001);
        const qy = Math.min(Math.max(cy + sx * sin + sy * cos - top - 0.5, 0), bh - 1.001);
        const x0 = Math.floor(qx);
        const y0 = Math.floor(qy);
        const fx = qx - x0;
        const fy = qy - y0;
        const i = (y0 * bw + x0) * 4;
        const j = i + bw * 4;
        const o = (py * bw + px) * 4;
        for (let c = 0; c < 3; c++) {
          const above = src[i + c] + (src[i + 4 + c] - src[i + c]) * fx;
          const below = src[j + c] + (src[j + 4 + c] - src[j + c]) * fx;
          out[o + c] = above + (below - above) * fy;
        }
      }
    }
    r.ctx.putImageData(img, left, top);
  }

  // ───── Drawn heads ─────
  // In units of the distance between the eyes, from the point between them,
  // with y going down. They match CameraFx.kt.

  // An egg: top and chin below the eyes (negative is above), widest at `wide`.
  function egg(ctx, top, chin, half, wide) {
    ctx.beginPath();
    ctx.moveTo(0, top);
    ctx.bezierCurveTo(half * 0.55, top, half, (top + wide) / 2, half, wide);
    ctx.bezierCurveTo(half, wide + (chin - wide) * 0.55, half * 0.55, chin, 0, chin);
    ctx.bezierCurveTo(-half * 0.55, chin, -half, wide + (chin - wide) * 0.55, -half, wide);
    ctx.bezierCurveTo(-half, (top + wide) / 2, -half * 0.55, top, 0, top);
    ctx.closePath();
  }

  function radial(ctx, x, y, radius, inner, outer) {
    const g = ctx.createRadialGradient(x, y, 0, x, y, radius);
    g.addColorStop(0, inner);
    g.addColorStop(1, outer);
    return g;
  }

  function stroke(ctx, color, width) {
    ctx.strokeStyle = color;
    ctx.lineWidth = width;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    ctx.stroke();
  }

  function oval(ctx, x, y, rx, ry, color, angle = 0) {
    ctx.beginPath();
    ctx.ellipse(x, y, rx, ry, angle, 0, Math.PI * 2);
    ctx.fillStyle = color;
    ctx.fill();
  }

  const DARK = 'rgb(58,30,22)';

  // A big bald head with big eyes and a gap-toothed grin.
  function cartoon(ctx, mouth) {
    ctx.fillStyle = 'rgb(226,166,128)';
    ctx.fillRect(-0.55, 1.4, 1.1, 4.8);
    for (const side of [-1, 1]) {
      oval(ctx, side * 2.0, 0.25, 0.24, 0.4, 'rgb(234,176,140)');
      oval(ctx, side * 2.0, 0.25, 0.12, 0.25, 'rgb(214,148,112)');
    }
    egg(ctx, -2.3, 2.2, 2.05, -0.2);
    ctx.fillStyle = radial(ctx, -0.5, -0.9, 3.2, 'rgb(250,216,186)', 'rgb(232,172,136)');
    ctx.fill();
    for (const side of [-1, 1]) {
      ctx.beginPath();
      ctx.arc(side * 1.15, 0.85, 0.45, 0, Math.PI * 2);
      ctx.fillStyle = radial(ctx, side * 1.15, 0.85, 0.45, 'rgba(255,120,120,0.47)', 'rgba(255,120,120,0)');
      ctx.fill();
      ctx.beginPath();
      ctx.moveTo(side * 0.22, -0.5);
      ctx.quadraticCurveTo(side * 0.55, -0.72, side * 0.88, -0.52);
      stroke(ctx, 'rgb(92,58,38)', 0.11);
      const ex = side * 0.52;
      oval(ctx, ex, 0.05, 0.38, 0.38, '#fff');
      ctx.beginPath();
      ctx.arc(ex, 0.05, 0.38, 0, Math.PI * 2);
      stroke(ctx, DARK, 0.045);
      oval(ctx, ex, 0.08, 0.26, 0.26, 'rgb(110,68,40)');
      oval(ctx, ex, 0.08, 0.13, 0.13, 'rgb(20,14,10)');
      oval(ctx, ex - 0.09, -0.02, 0.065, 0.065, '#fff');
      ctx.beginPath();
      ctx.arc(ex, 0.05, 0.38, (200 * Math.PI) / 180, (340 * Math.PI) / 180);
      stroke(ctx, DARK, 0.08);
    }
    // The grin: white teeth with a gap, a dark mouth under them.
    ctx.save();
    ctx.translate(0, mouth);
    const grin = new Path2D();
    grin.moveTo(-1.05, 0);
    grin.quadraticCurveTo(0, 0.3, 1.05, 0);
    grin.quadraticCurveTo(0, 0.9, -1.05, 0);
    grin.closePath();
    ctx.fillStyle = 'rgb(74,30,30)';
    ctx.fill(grin);
    ctx.save();
    ctx.clip(grin);
    ctx.fillStyle = '#fff';
    ctx.fillRect(-1.2, -0.2, 2.4, 0.54);
    ctx.restore();
    ctx.beginPath();
    ctx.moveTo(0, 0.16);
    ctx.lineTo(0, 0.34);
    stroke(ctx, DARK, 0.05);
    ctx.strokeStyle = DARK;
    ctx.lineWidth = 0.06;
    ctx.stroke(grin);
    ctx.restore();
  }

  // A face made of squares.
  const PIXEL_ROWS = [
    'HHHHHHHHHH',
    'HHHHHHHHHH',
    'HHHHHHHHHH',
    'HhHHHHHHhH',
    'HSSSSSSSSH',
    'SSHHSSHHSS',
    'SSWESSEWSS',
    'SSSSSSSSSs',
    'SSSSNNSSSs',
    'SCSSSSSSCs',
    'SSMSSSSMSs',
    'SSSMTTMSSs',
    'SSSSSSSSss',
  ];
  const PIXEL_COLORS = {
    H: 'rgb(74,47,27)', h: 'rgb(107,69,41)', S: 'rgb(233,185,143)', s: 'rgb(217,163,122)', W: '#fff',
    E: 'rgb(46,125,50)', N: 'rgb(201,142,102)', C: 'rgb(242,154,154)', M: 'rgb(110,42,42)', T: '#fff',
  };
  const CELL = 0.32;

  function pixel(ctx) {
    ctx.fillStyle = PIXEL_COLORS.s;
    ctx.fillRect(-2 * CELL, 6.5 * CELL, 4 * CELL, 6.2 - 6.5 * CELL);
    PIXEL_ROWS.forEach((row, r) => {
      [...row].forEach((ch, col) => {
        ctx.fillStyle = PIXEL_COLORS[ch];
        ctx.fillRect((col - 5) * CELL, (r - 6.5) * CELL, CELL + 0.01, CELL + 0.01); // the eyes are row 6
      });
    });
  }

  // A green head, big black slanted eyes and two feelers.
  function alien(ctx, mouth) {
    const dark = 'rgb(46,107,30)';
    ctx.fillStyle = 'rgb(88,182,60)';
    ctx.fillRect(-0.5, 1.3, 1, 4.9);
    for (const side of [-1, 1]) {
      ctx.beginPath();
      ctx.moveTo(side * 0.55, -2.1);
      ctx.quadraticCurveTo(side * 0.75, -2.9, side * 1.25, -3.2);
      stroke(ctx, 'rgb(78,158,51)', 0.1);
      oval(ctx, side * 1.25, -3.2, 0.2, 0.2, 'rgb(244,224,77)');
    }
    egg(ctx, -2.4, 2.1, 2.0, -0.4);
    ctx.fillStyle = radial(ctx, -0.4, -1.2, 3.4, 'rgb(170,240,125)', 'rgb(88,182,60)');
    ctx.fill();
    for (const side of [-1, 1]) {
      ctx.save();
      ctx.translate(side * 0.62, 0.05);
      ctx.rotate((-side * 25 * Math.PI) / 180);
      oval(ctx, 0, 0, 0.6, 0.32, 'rgb(17,17,17)');
      oval(ctx, -0.22, -0.14, 0.14, 0.08, 'rgba(255,255,255,0.78)');
      ctx.restore();
      oval(ctx, side * 0.1, 0.75, 0.045, 0.045, dark);
    }
    ctx.beginPath();
    ctx.moveTo(-0.35, mouth);
    ctx.quadraticCurveTo(0, mouth + 0.2, 0.35, mouth);
    stroke(ctx, dark, 0.07);
  }

  function head(ctx, s, kind) {
    const f = frame(s);
    const mouth = Math.min(Math.max(f.mouth, 0.8), 1.6);
    ctx.save();
    ctx.translate(f.mx, f.my);
    ctx.rotate(f.roll);
    ctx.scale(f.d, f.d);
    if (kind === 'cartoon') cartoon(ctx, mouth);
    else if (kind === 'pixel') pixel(ctx);
    else alien(ctx, mouth);
    ctx.restore();
  }

  function draw(r) {
    const { video, canvas, ctx } = r;
    if (video.readyState < 2 || video.videoWidth === 0) return;
    if (canvas.width !== video.videoWidth || canvas.height !== video.videoHeight) {
      canvas.width = video.videoWidth;
      canvas.height = video.videoHeight;
    }
    const w = canvas.width;
    const h = canvas.height;
    ctx.drawImage(video, 0, 0, w, h);

    const filter = settings.filter;
    if ((settings.blur || filter !== 'none') && detector) detect(r, performance.now());
    if (BENDS.has(filter)) for (const s of r.faces) bend(r, s, filter);
    if (settings.blur) {
      // Until the detector is ready (or if it can't load) nothing shows, rather than a face.
      if (!detector) {
        mosaic(r, 0, 0, w, h, COVER_BLOCKS);
      } else {
        for (const { box: f } of r.faces) {
          const padX = f.width * 0.3;
          const padY = f.height * 0.3;
          mosaic(r, f.originX - padX, f.originY - padY, f.width + padX * 2, f.height + padY * 2, MOSAIC_BLOCKS);
        }
      }
    }
    if (HEADS.has(filter)) for (const s of r.faces) head(ctx, s, filter);
    if (settings.gray > 0) fill(ctx, w, h, 'saturation', '#000', settings.gray);
    if (settings.brightness > 0) {
      const v = Math.round(settings.brightness * 110);
      fill(ctx, w, h, 'lighter', `rgb(${v},${v},${v})`);
    } else if (settings.brightness < 0) {
      const v = Math.round(255 * (1 + settings.brightness * 0.75));
      fill(ctx, w, h, 'multiply', `rgb(${v},${v},${v})`);
    }
  }

  return {
    available: typeof HTMLCanvasElement.prototype.captureStream === 'function',

    set(brightness, gray, blur, filter) {
      settings.brightness = brightness;
      settings.gray = gray;
      settings.blur = blur;
      settings.filter = filter;
      if (blur || filter !== 'none') loadDetector();
      else if (run) run.faces = [];
    },

    /// The edited picture of [camera], as a new stream.
    start(camera) {
      this.stop();
      const video = document.createElement('video');
      video.muted = true;
      video.playsInline = true;
      // iOS pauses a video that isn't on the page.
      video.style.cssText = 'position:fixed;width:1px;height:1px;opacity:0;pointer-events:none';
      document.body.appendChild(video);
      video.srcObject = camera;
      video.play().catch((e) => console.error('camera fx', e));

      const canvas = document.createElement('canvas');
      const size = camera.getVideoTracks()[0]?.getSettings() ?? {};
      canvas.width = size.width || 640;
      canvas.height = size.height || 480;
      const ctx = canvas.getContext('2d', { alpha: false, willReadFrequently: true });
      const output = canvas.captureStream(30);
      const r = { video, canvas, ctx, output, tiny: document.createElement('canvas'), faces: [], facesAt: 0, detectedAt: 0 };
      // A timer, since animation frames stop while the tab is in the background.
      r.timer = setInterval(() => draw(r), FRAME_MS);
      draw(r);
      run = r;
      return output;
    },

    stop() {
      if (!run) return;
      clearInterval(run.timer);
      for (const t of run.output.getTracks()) t.stop();
      run.video.srcObject = null;
      run.video.remove();
      run = null;
    },
  };
})();
