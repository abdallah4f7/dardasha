// Edits this browser's camera picture before it is sent: brightness, black and
// white, covering faces, and face filters (a drawn head over the face, or the
// face bent out of shape). The web twin of CameraFx.kt; the filters look the same.
//
// Draws on a 2D canvas with blend modes because Safari has no canvas filters.
// Faces are found by MediaPipe tasks-vision 1.0.0 and its face models (Apache-2.0)
// in fx/, which only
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
  // Finds faces: enough for covering them.
  let detector = null;
  // Also sees where the eyes, mouth and head point, and how open they are: for filters.
  let marker = null;
  let vision = null;
  let loadingDetector = null;
  let loadingMarker = null;
  // MediaPipe's chin sits a little behind its forehead on a face looking straight on.
  const PITCH_REST = 0;

  function files() {
    return (vision ??= (async () => {
      const fx = new URL('fx/', document.baseURI).href;
      const tasks = await import(`${fx}vision_bundle.mjs`);
      return { fx, tasks, wasm: { wasmLoaderPath: `${fx}vision_wasm_internal.js`, wasmBinaryPath: `${fx}vision_wasm_internal.wasm` } };
    })());
  }

  function loadDetector() {
    return (loadingDetector ??= (async () => {
      const { fx, tasks, wasm } = await files();
      detector = await tasks.FaceDetector.createFromOptions(wasm, {
        baseOptions: { modelAssetPath: `${fx}blaze_face_short_range.tflite`, delegate: 'CPU' },
        runningMode: 'VIDEO',
        minDetectionConfidence: 0.4,
      });
    })().catch((e) => console.error('face detector', e)));
  }

  function loadMarker() {
    return (loadingMarker ??= (async () => {
      const { fx, tasks, wasm } = await files();
      marker = await tasks.FaceLandmarker.createFromOptions(wasm, {
        baseOptions: { modelAssetPath: `${fx}face_landmarker.task`, delegate: 'CPU' },
        runningMode: 'VIDEO',
        numFaces: 4,
        outputFaceBlendshapes: true,
        minFaceDetectionConfidence: 0.4,
        minFacePresenceConfidence: 0.4,
        minTrackingConfidence: 0.4,
      });
    })().catch((e) => console.error('face landmarker', e)));
  }

  // What finds faces for the settings now, once it has loaded.
  function finder() {
    return settings.filter !== 'none' ? marker : detector;
  }

  const clamp = (v, lo, hi) => Math.min(Math.max(v, lo), hi);

  // One face: its box, the eye on the picture's left (a) and right (b), and the mouth.
  function seenFrom(f, w, h) {
    const k = f.keypoints ?? [];
    const box = f.boundingBox;
    const at = (i, fx, fy) => (k[i] ? { x: k[i].x * w, y: k[i].y * h } : { x: box.originX + box.width * fx, y: box.originY + box.height * fy });
    let a = at(0, 0.3, 0.4);
    let b = at(1, 0.7, 0.4);
    if (a.x > b.x) [a, b] = [b, a];
    return { box, a, b, mouth: at(3, 0.5, 0.78), openA: 1, openB: 1, yaw: 0, pitch: 0, jaw: 0 };
  }

  // The same from the face's landmarks, with how it is turned and moving.
  function seenFromMarks(l, shapes, w, h) {
    const at = (i) => ({ x: l[i].x * w, y: l[i].y * h, z: l[i].z * w });
    const score = (name) => shapes?.categories?.find((c) => c.categoryName === name)?.score ?? 0;
    const open = (blink) => clamp((0.6 - blink) / 0.35, 0, 1);
    // 468 is the iris of the person's right eye, which is on the picture's left.
    let a = at(468);
    let b = at(473);
    let openA = open(score('eyeBlinkRight'));
    let openB = open(score('eyeBlinkLeft'));
    if (a.x > b.x) {
      [a, b] = [b, a];
      [openA, openB] = [openB, openA];
    }
    const c1 = at(61);
    const c2 = at(291);
    // The side of the face turning away goes deeper; the chin comes forward looking up.
    const r = at(234);
    const s = at(454);
    const yaw = Math.atan2(s.z - r.z, Math.hypot(s.x - r.x, s.y - r.y));
    const top = at(10);
    const chin = at(152);
    const pitch = Math.atan2(top.z - chin.z, Math.hypot(chin.x - top.x, chin.y - top.y)) - PITCH_REST;
    let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
    for (const p of l) {
      minX = Math.min(minX, p.x); maxX = Math.max(maxX, p.x);
      minY = Math.min(minY, p.y); maxY = Math.max(maxY, p.y);
    }
    return {
      box: { originX: minX * w, originY: minY * h, width: (maxX - minX) * w, height: (maxY - minY) * h },
      a, b,
      mouth: { x: (c1.x + c2.x) / 2, y: (c1.y + c2.y) / 2 },
      openA, openB,
      yaw: clamp(yaw, -0.8, 0.8),
      pitch: clamp(pitch, -0.5, 0.5),
      jaw: clamp((score('jawOpen') - 0.05) / 0.45, 0, 1),
    };
  }

  // Eases from where the face was, so a filter doesn't jitter between detections.
  function after(s, old) {
    if (!old) return s;
    const p = (n, o) => ({ x: o.x + (n.x - o.x) * 0.6, y: o.y + (n.y - o.y) * 0.6 });
    const e = (n, o, k) => o + (n - o) * k;
    return {
      box: s.box, a: p(s.a, old.a), b: p(s.b, old.b), mouth: p(s.mouth, old.mouth),
      openA: e(s.openA, old.openA, 0.75), openB: e(s.openB, old.openB, 0.75),
      yaw: e(s.yaw, old.yaw, 0.6), pitch: e(s.pitch, old.pitch, 0.6), jaw: e(s.jaw, old.jaw, 0.75),
    };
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
    const marks = settings.filter !== 'none';
    if (now - r.detectedAt < (marks ? FOLLOW_EVERY_MS : DETECT_EVERY_MS)) return;
    r.detectedAt = now;
    const w = r.canvas.width;
    const h = r.canvas.height;
    try {
      let found;
      if (marks) {
        const res = marker.detectForVideo(r.video, now);
        found = res.faceLandmarks.map((l, i) => seenFromMarks(l, res.faceBlendshapes?.[i], w, h));
      } else {
        found = detector.detectForVideo(r.video, now).detections.map((f) => seenFrom(f, w, h));
      }
      if (found.length > 0) {
        r.faces = found.map((s, i) => after(s, r.faces[i]));
        r.facesAt = now;
      } else if (now - r.facesAt > KEEP_FACE_MS) {
        r.faces = [];
      }
    } catch (e) {
      console.error('face detection', e);
      // Without it the whole picture stays covered.
      if (marks) marker = null;
      else detector = null;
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
  // with y going down. They turn with the head, blink with the eyes and open
  // their mouths with the mouth. They match CameraFx.kt.

  // Takes points on a head (x right, y down, z toward the camera) to the picture,
  // for a head turned by yaw and tilted by pitch.
  function view3(yaw, pitch) {
    const ca = Math.cos(yaw);
    const sa = Math.sin(yaw);
    const cb = Math.cos(pitch);
    const sb = Math.sin(pitch);
    const v = {
      x: (x, y, z) => x * ca + z * sa,
      y: (x, y, z) => x * sa * sb + y * cb - z * ca * sb,
      // Toward the camera: more is nearer.
      z: (x, y, z) => y * sb + (-x * sa + z * ca) * cb,
      // From here on the canvas is the flat surface through o along u and w.
      plane(ctx, o, u, w) {
        ctx.transform(v.x(...u), v.y(...u), v.x(...w), v.y(...w), v.x(...o), v.y(...o));
      },
    };
    return v;
  }

  // A round head: its middle cy below and cz behind the eyes, and its half-sizes.
  function ball(cy, cz, rx, ry, rz) {
    const front = (x, y) => cz + rz * Math.sqrt(Math.max(1 - (x / rx) ** 2 - ((y - cy) / ry) ** 2, 0.02));
    return {
      cy, cz, front,
      // Lays the canvas on the head's skin at (x, y), lift off it, so whatever is
      // drawn there turns with the head. Returns how much that spot faces the camera.
      on(ctx, v, x, y, lift = 0) {
        const z = front(x, y);
        let nx = x / (rx * rx);
        let ny = (y - cy) / (ry * ry);
        let nz = (z - cz) / (rz * rz);
        const n = Math.hypot(nx, ny, nz);
        nx /= n; ny /= n; nz /= n;
        const l = Math.max(Math.hypot(nx, nz), 0.01);
        v.plane(ctx, [x + nx * lift, y + ny * lift, z + nz * lift], [nz / l, 0, -nx / l], [(-ny * nx) / l, (nz * nz + nx * nx) / l, (-ny * nz) / l]);
        return v.z(nx, ny, nz);
      },
    };
  }

  // An egg: top and chin below the eyes (negative is above), widest at `wide`.
  function egg(top, chin, half, wide) {
    const p = new Path2D();
    p.moveTo(0, top);
    p.bezierCurveTo(half * 0.55, top, half, (top + wide) / 2, half, wide);
    p.bezierCurveTo(half, wide + (chin - wide) * 0.55, half * 0.55, chin, 0, chin);
    p.bezierCurveTo(-half * 0.55, chin, -half, wide + (chin - wide) * 0.55, -half, wide);
    p.bezierCurveTo(-half, (top + wide) / 2, -half * 0.55, top, 0, top);
    p.closePath();
    return p;
  }

  function radial(ctx, x, y, radius, stops) {
    const g = ctx.createRadialGradient(x, y, 0, x, y, radius);
    for (const [at, color] of stops) g.addColorStop(at, color);
    return g;
  }

  function stroke(ctx, color, width, path) {
    ctx.strokeStyle = color;
    ctx.lineWidth = width;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    path ? ctx.stroke(path) : ctx.stroke();
  }

  function oval(ctx, x, y, rx, ry, color) {
    ctx.beginPath();
    ctx.ellipse(x, y, rx, ry, 0, 0, Math.PI * 2);
    ctx.fillStyle = color;
    ctx.fill();
  }

  // Covers the top of an eye with a lid as it closes; h is the eye's half-height.
  function lid(ctx, shape, h, open, skin, edge) {
    if (open > 0.95) return;
    const y = -h + 2 * h * (1 - open);
    ctx.save();
    ctx.clip(shape);
    ctx.fillStyle = skin;
    ctx.fillRect(-2, -2, 4, y + 2);
    ctx.beginPath();
    ctx.moveTo(-2, y);
    ctx.lineTo(2, y);
    stroke(ctx, edge, 0.07);
    ctx.restore();
  }

  const DARK = 'rgb(58,30,22)';
  const CARTOON = ball(-0.05, -1.98, 2.05, 2.3, 2.05);
  const CARTOON_HEAD = egg(-2.3, 2.2, 2.05, -0.2);
  const EYE_ROUND = new Path2D();
  EYE_ROUND.arc(0, 0, 0.38, 0, Math.PI * 2);

  function ear(ctx, v, side) {
    const x = v.x(side * 2.0, 0.3, -1.9);
    const y = v.y(side * 2.0, 0.3, -1.9);
    oval(ctx, x, y, 0.24, 0.4, 'rgb(234,176,140)');
    oval(ctx, x, y, 0.12, 0.25, 'rgb(214,148,112)');
  }

  // A big bald head with big eyes and a gap-toothed grin.
  function cartoon(ctx, p) {
    const v = view3(p.yaw, p.pitch);
    const b = CARTOON;
    // The egg is drawn around the eyes; the head's middle is behind them.
    const hx = v.x(0, b.cy, b.cz);
    const hy = v.y(0, b.cy, b.cz) - b.cy;
    ctx.fillStyle = 'rgb(226,166,128)';
    ctx.fillRect(hx * 0.7 - 0.55, 1.4 + hy, 1.1, 4.8 - hy);
    // An ear turned toward the camera shows in front of the head, the other hides behind it.
    const middle = v.z(0, b.cy, b.cz);
    const front = [-1, 1].filter((s) => v.z(s * 2.0, 0.3, -1.9) > middle + 0.7);
    for (const s of [-1, 1]) if (!front.includes(s)) ear(ctx, v, s);
    ctx.save();
    ctx.translate(hx, hy);
    ctx.fillStyle = radial(ctx, -0.5, -0.9, 3.2, [[0, 'rgb(250,216,186)'], [1, 'rgb(232,172,136)']]);
    ctx.fill(CARTOON_HEAD);
    ctx.fillStyle = radial(ctx, -0.3, -0.5, 2.7, [[0, 'rgba(150,80,50,0)'], [0.55, 'rgba(150,80,50,0)'], [1, 'rgba(150,80,50,0.37)']]);
    ctx.fill(CARTOON_HEAD);
    ctx.restore();
    for (const s of front) ear(ctx, v, s);

    // The eyes keep looking at the camera as the head turns.
    const lookX = -Math.sin(p.yaw) * 0.12;
    const lookY = Math.sin(p.pitch) * 0.1;
    for (const side of [-1, 1]) {
      ctx.save();
      if (b.on(ctx, v, side * 1.15, 0.85) > 0) {
        ctx.beginPath();
        ctx.arc(0, 0, 0.45, 0, Math.PI * 2);
        ctx.fillStyle = radial(ctx, 0, 0, 0.45, [[0, 'rgba(255,120,120,0.47)'], [1, 'rgba(255,120,120,0)']]);
        ctx.fill();
      }
      ctx.restore();

      ctx.save();
      if (b.on(ctx, v, side * 0.55, -0.6 - 0.14 * p.jaw) > 0) {
        ctx.beginPath();
        ctx.moveTo(-side * 0.33, 0.1);
        ctx.quadraticCurveTo(0, -0.12, side * 0.33, 0.08);
        stroke(ctx, 'rgb(92,58,38)', 0.11);
      }
      ctx.restore();

      ctx.save();
      const open = side < 0 ? p.openA : p.openB;
      if (b.on(ctx, v, side * 0.52, 0.05) > 0) {
        if (open < 0.15) {
          ctx.beginPath();
          ctx.ellipse(0, -0.025, 0.34, 0.275, 0, (20 * Math.PI) / 180, (160 * Math.PI) / 180);
          stroke(ctx, DARK, 0.08);
        } else {
          oval(ctx, 0, 0, 0.38, 0.38, '#fff');
          oval(ctx, lookX, 0.03 + lookY, 0.26, 0.26, 'rgb(110,68,40)');
          oval(ctx, lookX, 0.03 + lookY, 0.13, 0.13, 'rgb(20,14,10)');
          oval(ctx, lookX - 0.09, -0.07 + lookY, 0.065, 0.065, '#fff');
          lid(ctx, EYE_ROUND, 0.38, open, 'rgb(240,196,162)', DARK);
          stroke(ctx, DARK, 0.045, EYE_ROUND);
          if (open > 0.95) {
            ctx.beginPath();
            ctx.arc(0, 0, 0.38, (200 * Math.PI) / 180, (340 * Math.PI) / 180);
            stroke(ctx, DARK, 0.08);
          }
        }
      }
      ctx.restore();
    }

    ctx.save();
    b.on(ctx, v, 0, 0.62, 0.2);
    oval(ctx, 0, 0.14, 0.2, 0.12, 'rgba(120,50,30,0.24)');
    ctx.beginPath();
    ctx.arc(0, 0, 0.21, 0, Math.PI * 2);
    ctx.fillStyle = radial(ctx, -0.07, -0.08, 0.26, [[0, 'rgb(252,208,178)'], [1, 'rgb(222,150,116)']]);
    ctx.fill();
    ctx.restore();

    // The grin opens with the mouth: teeth on top, a tongue at the bottom.
    ctx.save();
    b.on(ctx, v, 0, p.mouthY);
    const j = p.jaw;
    const half = 1.05 - 0.2 * j;
    const top = 0.3 - 0.4 * j;
    const bottom = 0.85 + 1.2 * j;
    const grin = new Path2D();
    grin.moveTo(-half, 0);
    grin.quadraticCurveTo(0, top, half, 0);
    grin.quadraticCurveTo(0, bottom, -half, 0);
    grin.closePath();
    ctx.fillStyle = 'rgb(74,30,30)';
    ctx.fill(grin);
    ctx.save();
    ctx.clip(grin);
    if (j > 0.15) {
      const t = bottom / 2 - 0.12 - 0.3 * j;
      const u = bottom / 2 + 0.3;
      oval(ctx, 0, (t + u) / 2, 0.55, (u - t) / 2, 'rgb(214,96,104)');
    }
    ctx.fillStyle = '#fff';
    ctx.fillRect(-1.2, -0.3, 2.4, top / 2 + 0.5);
    ctx.beginPath();
    ctx.moveTo(0, top / 2 + 0.03);
    ctx.lineTo(0, top / 2 + 0.2);
    stroke(ctx, DARK, 0.05);
    ctx.restore();
    stroke(ctx, DARK, 0.06, grin);
    ctx.restore();
  }

  // A cube with a face made of squares.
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
  const SIDE_ROWS = [
    'HHHHHHHHHH',
    'HHHHHHHHHH',
    'HHHHHHHHHH',
    'HHHHHHHHHH',
    'SHHHHHHHHH',
    'SSSSHHHHHH',
    'SSSSssHHHH',
    'SSSSssHHHH',
    'SSSSSSSHHH',
    'SSSSSSSHHH',
    'SSSSSSSSHH',
    'SSSSSSSSSH',
    'SSSSSSSSss',
  ];
  const TOP_ROWS = Array(10).fill('HHHHhHHHHH');
  const BOTTOM_ROWS = Array(10).fill('ssssssssss');
  const PIXEL_COLORS = {
    H: 'rgb(74,47,27)', h: 'rgb(107,69,41)', S: 'rgb(233,185,143)', s: 'rgb(217,163,122)', W: '#fff',
    E: 'rgb(46,125,50)', N: 'rgb(201,142,102)', C: 'rgb(242,154,154)', M: 'rgb(110,42,42)', T: '#fff',
    K: 'rgb(40,12,12)',
  };
  const CELL = 0.32;

  // The front, with the eyes shut and the mouth open as the person's are.
  function pixelFace(p) {
    const rows = [...PIXEL_ROWS];
    const eyes = [...rows[6]];
    if (p.openA < 0.3) eyes[2] = eyes[3] = 'H';
    if (p.openB < 0.3) eyes[6] = eyes[7] = 'H';
    rows[6] = eyes.join('');
    if (p.jaw > 0.65) {
      rows[10] = 'SSMTTTTMSs';
      rows[11] = 'SSMKKKKMSs';
      rows[12] = 'SSSMMMMSss';
    } else if (p.jaw > 0.25) {
      rows[10] = 'SSMTTTTMSs';
      rows[11] = 'SSSMKKMSSs';
    }
    return rows;
  }

  function pixel(ctx, p) {
    const v = view3(p.yaw, p.pitch);
    const w = 5 * CELL;
    const top = -6.5 * CELL; // the eyes are row 6
    const bottom = 6.5 * CELL;
    const depth = 10 * CELL;
    const nx = v.x(0, bottom, -depth / 2);
    const ny = v.y(0, bottom, -depth / 2);
    ctx.fillStyle = PIXEL_COLORS.s;
    ctx.fillRect(nx - 2 * CELL, ny - 0.4, 4 * CELL, 6.6 - ny);
    // A cube shows at most three sides: each one facing the camera, by its normal.
    const sides = [
      [[-w, top, 0], [0, 0, -1], [-1, 0, 0], SIDE_ROWS],
      [[w, top, 0], [0, 0, -1], [1, 0, 0], SIDE_ROWS],
      [[-w, top, 0], [1, 0, 0], [0, -1, 0], TOP_ROWS],
      [[-w, bottom, 0], [1, 0, 0], [0, 1, 0], BOTTOM_ROWS],
      [[-w, top, 0], [1, 0, 0], [0, 0, 1], pixelFace(p)],
    ];
    for (const [o, u, n, rows] of sides) {
      const facing = v.z(...n);
      if (facing <= 0.02) continue;
      // The top and bottom run back from the front; the others run down.
      const down = n[1] !== 0 ? [0, 0, -1] : [0, 1, 0];
      ctx.save();
      v.plane(ctx, o, u, down);
      rows.forEach((row, r) => {
        [...row].forEach((ch, col) => {
          ctx.fillStyle = PIXEL_COLORS[ch];
          ctx.fillRect(col * CELL, r * CELL, CELL + 0.01, CELL + 0.01);
        });
      });
      // Light from above and a little to the left.
      const lit = Math.max(v.x(...n) * -0.35 + v.y(...n) * -0.55 + facing * 0.75, 0);
      ctx.fillStyle = `rgba(0,0,0,${(1 - (0.55 + 0.45 * lit)).toFixed(3)})`;
      ctx.fillRect(0, 0, rows[0].length * CELL + 0.01, rows.length * CELL + 0.01);
      ctx.restore();
    }
  }

  // A green head, big black slanted eyes and two feelers.
  const ALIEN = ball(-0.15, -1.89, 2.0, 2.25, 2.0);
  const ALIEN_HEAD = egg(-2.4, 2.1, 2.0, -0.4);
  const ALIEN_EYE = new Path2D();
  ALIEN_EYE.ellipse(0, 0, 0.6, 0.32, 0, 0, Math.PI * 2);

  function alien(ctx, p) {
    const v = view3(p.yaw, p.pitch);
    const b = ALIEN;
    const dark = 'rgb(46,107,30)';
    const hx = v.x(0, b.cy, b.cz);
    const hy = v.y(0, b.cy, b.cz) - b.cy;
    ctx.fillStyle = 'rgb(88,182,60)';
    ctx.fillRect(hx * 0.7 - 0.5, 1.3 + hy, 1, 4.9 - hy);
    for (const side of [-1, 1]) {
      const z = b.front(side * 0.55, -2.0) - 0.2;
      const at = (x, y, zz) => [v.x(x, y, zz), v.y(x, y, zz)];
      const tip = at(side * 1.25, -3.2, z - 0.3);
      ctx.beginPath();
      ctx.moveTo(...at(side * 0.55, -2.0, z));
      ctx.quadraticCurveTo(...at(side * 0.75, -2.9, z - 0.1), ...tip);
      stroke(ctx, 'rgb(78,158,51)', 0.1);
      oval(ctx, tip[0], tip[1], 0.2, 0.2, 'rgb(244,224,77)');
    }
    ctx.save();
    ctx.translate(hx, hy);
    ctx.fillStyle = radial(ctx, -0.4, -1.2, 3.4, [[0, 'rgb(170,240,125)'], [1, 'rgb(88,182,60)']]);
    ctx.fill(ALIEN_HEAD);
    ctx.fillStyle = radial(ctx, -0.3, -0.7, 2.7, [[0, 'rgba(30,80,20,0)'], [0.55, 'rgba(30,80,20,0)'], [1, 'rgba(30,80,20,0.39)']]);
    ctx.fill(ALIEN_HEAD);
    ctx.restore();
    for (const side of [-1, 1]) {
      ctx.save();
      if (b.on(ctx, v, side * 0.62, 0.05) > 0) {
        ctx.rotate((-side * 25 * Math.PI) / 180);
        ctx.fillStyle = 'rgb(17,17,17)';
        ctx.fill(ALIEN_EYE);
        oval(ctx, -0.22, -0.14, 0.14, 0.08, 'rgba(255,255,255,0.78)');
        lid(ctx, ALIEN_EYE, 0.32, side < 0 ? p.openA : p.openB, 'rgb(120,205,85)', dark);
      }
      ctx.restore();
      ctx.save();
      if (b.on(ctx, v, side * 0.1, 0.75) > 0) oval(ctx, 0, 0, 0.045, 0.045, dark);
      ctx.restore();
    }
    ctx.save();
    b.on(ctx, v, 0, p.mouthY);
    if (p.jaw < 0.12) {
      ctx.beginPath();
      ctx.moveTo(-0.35, 0);
      ctx.quadraticCurveTo(0, 0.2, 0.35, 0);
      stroke(ctx, dark, 0.07);
    } else {
      const h = 0.06 + 0.35 * p.jaw;
      oval(ctx, 0, 0.05, 0.3, h, 'rgb(30,40,20)');
      stroke(ctx, dark, 0.06);
    }
    ctx.restore();
  }

  function drawHead(ctx, kind, p) {
    if (kind === 'cartoon') cartoon(ctx, p);
    else if (kind === 'pixel') pixel(ctx, p);
    else alien(ctx, p);
  }

  function head(ctx, s, kind) {
    const f = frame(s);
    // A turned face shows its eyes closer together than they are.
    const unit = f.d / Math.max(Math.cos(s.yaw), 0.6);
    const mouthY = Math.min(Math.max((f.mouth * f.d) / unit / Math.max(Math.cos(s.pitch), 0.7), 0.9), 1.5);
    ctx.save();
    ctx.translate(f.mx, f.my);
    ctx.rotate(f.roll);
    ctx.scale(unit, unit);
    drawHead(ctx, kind, { yaw: s.yaw, pitch: s.pitch, openA: s.openA, openB: s.openB, jaw: s.jaw, mouthY });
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
    if ((settings.blur || filter !== 'none') && finder()) detect(r, performance.now());
    if (BENDS.has(filter)) for (const s of r.faces) bend(r, s, filter);
    if (settings.blur) {
      // Until the detector is ready (or if it can't load) nothing shows, rather than a face.
      if (!finder()) {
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

    // For checking the heads: one drawn in a pose, and the faces seen now.
    drawHead,
    seen: () => run?.faces ?? [],

    set(brightness, gray, blur, filter) {
      settings.brightness = brightness;
      settings.gray = gray;
      settings.blur = blur;
      settings.filter = filter;
      if (filter !== 'none') loadMarker();
      else if (blur) loadDetector();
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
