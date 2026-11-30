package com.example.chat

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PointF
import android.graphics.RadialGradient
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import com.cloudwebrtc.webrtc.video.LocalVideoTrack
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.face.Face
import com.google.mlkit.vision.face.FaceDetection
import com.google.mlkit.vision.face.FaceDetectorOptions
import com.google.mlkit.vision.face.FaceLandmark
import org.webrtc.JavaI420Buffer
import org.webrtc.VideoFrame
import org.webrtc.YuvHelper
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.sin

/**
 * Edits each camera frame before it is sent: brightness, black and white,
 * covering faces, and face filters (a drawn head over the face, or the face bent
 * out of shape). Frames arrive as I420, where Y is the light and U/V the color,
 * so brightness only touches Y and draining color only touches U and V.
 * The web twin is web/camera_fx.js; the filters look the same in both.
 */
object CameraFx : LocalVideoTrack.ExternalVideoFrameProcessing {
    private const val DETECT_EVERY_MS = 150L

    /** Filters follow the face, so they look for it more often than covering does. */
    private const val FOLLOW_EVERY_MS = 50L

    /** Faces move and a detection can miss one, so a lost face stays covered this long. */
    private const val KEEP_FACE_MS = 1000L
    private const val MOSAIC_BLOCKS = 7

    private val HEADS = setOf("cartoon", "pixel", "alien")
    private val BENDS = setOf("squash", "long", "bulge", "tiny")

    @Volatile var brightness = 0f
    @Volatile var gray = 0f
    @Volatile var blurFaces = false
        set(value) {
            field = value
            if (!looking) faces = emptyList()
        }

    /** "none", one of [HEADS] or one of [BENDS]. */
    @Volatile var filter = "none"
        set(value) {
            field = value
            if (!looking) faces = emptyList()
        }

    private val looking get() = blurFaces || filter != "none"

    @Volatile private var faces: List<Seen> = emptyList()
    @Volatile private var facesAt = 0L
    private val detecting = AtomicBoolean(false)
    private var lastDetect = 0L
    private var lutFor = 0f
    private val lut = ByteArray(256) { it.toByte() }

    private val detector by lazy {
        FaceDetection.getClient(
            FaceDetectorOptions.Builder()
                .setPerformanceMode(FaceDetectorOptions.PERFORMANCE_MODE_FAST)
                .setLandmarkMode(FaceDetectorOptions.LANDMARK_MODE_ALL)
                .setClassificationMode(FaceDetectorOptions.CLASSIFICATION_MODE_ALL) // the cartoon blinks
                .setMinFaceSize(0.08f)
                .build(),
        )
    }

    /**
     * One face in the upright picture, in full-size pixels. [eyeA] is the eye on
     * the picture's left. Filters are drawn in units of the distance between the
     * eyes, from the point between them, turned as the head leans.
     */
    private class Seen(
        val box: RectF,
        val eyeA: PointF,
        val eyeB: PointF,
        val mouth: PointF,
        val openA: Float,
        val openB: Float,
    ) {
        val d get() = max(hypot(eyeB.x - eyeA.x, eyeB.y - eyeA.y), 4f)
        val roll get() = atan2(eyeB.y - eyeA.y, eyeB.x - eyeA.x)
        val midX get() = (eyeA.x + eyeB.x) / 2
        val midY get() = (eyeA.y + eyeB.y) / 2

        /** How far below the eyes the mouth is, in eye distances, along the face. */
        val mouthDown get() = ((mouth.x - midX) * -sin(roll) + (mouth.y - midY) * cos(roll)) / d

        /** Eases from where the face was, so a filter doesn't jitter between detections. */
        fun after(old: Seen?): Seen {
            if (old == null) return this
            fun p(a: PointF, b: PointF) = PointF(b.x + (a.x - b.x) * 0.6f, b.y + (a.y - b.y) * 0.6f)
            val eased = RectF(
                old.box.left + (box.left - old.box.left) * 0.6f,
                old.box.top + (box.top - old.box.top) * 0.6f,
                old.box.right + (box.right - old.box.right) * 0.6f,
                old.box.bottom + (box.bottom - old.box.bottom) * 0.6f,
            )
            return Seen(eased, p(eyeA, old.eyeA), p(eyeB, old.eyeB), p(mouth, old.mouth), openA, openB)
        }
    }

    override fun onFrame(frame: VideoFrame): VideoFrame {
        val b = brightness
        val g = gray
        val blur = blurFaces
        val f = filter
        if (b == 0f && g == 0f && !blur && f == "none") return frame
        return try {
            process(frame, b, g, blur, f)
        } catch (_: Throwable) {
            frame // a call with the plain picture beats a call that dies
        }
    }

    private fun process(frame: VideoFrame, b: Float, g: Float, blur: Boolean, f: String): VideoFrame {
        val src = frame.buffer.toI420() ?: return frame
        val w = src.width
        val h = src.height
        val out = JavaI420Buffer.allocate(w, h)
        YuvHelper.I420Copy(
            src.dataY, src.strideY, src.dataU, src.strideU, src.dataV, src.strideV,
            out.dataY, out.strideY, out.dataU, out.strideU, out.dataV, out.strideV,
            w, h,
        )
        src.release()

        val y = ByteArray(out.strideY * h)
        out.dataY.get(y)
        val chromaW = (w + 1) / 2
        val chromaH = (h + 1) / 2
        val u = ByteArray(out.strideU * chromaH)
        val v = ByteArray(out.strideV * chromaH)
        out.dataU.get(u)
        out.dataV.get(v)

        // Looks for faces in the untouched picture, whatever the other settings do to it.
        if (blur || f != "none") detect(y, w, h, out.strideY, frame.rotation, if (f != "none") FOLLOW_EVERY_MS else DETECT_EVERY_MS)
        val seen = faces
        val toFrame = uprightToFrame(frame.rotation, w, h)

        if (f in BENDS && seen.isNotEmpty()) {
            val toUpright = Matrix().also { toFrame.invert(it) }
            for (s in seen) {
                bend(y, out.strideY, w, h, 1, s, f, toFrame, toUpright)
                bend(u, out.strideU, chromaW, chromaH, 2, s, f, toFrame, toUpright)
                bend(v, out.strideV, chromaW, chromaH, 2, s, f, toFrame, toUpright)
            }
        }
        if (b != 0f) brighten(y, b)
        if (g != 0f) {
            drain(u, g)
            drain(v, g)
        }
        if (blur) {
            for (s in seen) {
                val r = cover(s, toFrame, w, h)
                mosaic(y, out.strideY, w, h, r.left, r.top, r.right, r.bottom)
                mosaic(u, out.strideU, chromaW, chromaH, r.left / 2, r.top / 2, r.right / 2, r.bottom / 2)
                mosaic(v, out.strideV, chromaW, chromaH, r.left / 2, r.top / 2, r.right / 2, r.bottom / 2)
            }
        }
        if (f in HEADS && seen.isNotEmpty()) heads(seen, f, toFrame, w, h, y, u, v, out.strideY, out.strideU, out.strideV)

        write(out.dataY, y)
        write(out.dataU, u)
        write(out.dataV, v)
        return VideoFrame(out, frame.rotation, frame.timestampNs)
    }

    private fun write(to: ByteBuffer, data: ByteArray) {
        to.position(0)
        to.put(data)
    }

    private fun brighten(y: ByteArray, b: Float) {
        if (b != lutFor) {
            val shift = (b * 110).toInt()
            for (i in 0..255) lut[i] = (i + shift).coerceIn(0, 255).toByte()
            lutFor = b
        }
        for (i in y.indices) y[i] = lut[y[i].toInt() and 0xFF]
    }

    private fun drain(plane: ByteArray, g: Float) {
        val keep = ((1 - g) * 256).toInt()
        for (i in plane.indices) {
            plane[i] = (128 + (((plane[i].toInt() and 0xFF) - 128) * keep shr 8)).toByte()
        }
    }

    private fun detect(y: ByteArray, w: Int, h: Int, stride: Int, rotation: Int, every: Long) {
        val now = System.currentTimeMillis()
        if (now - lastDetect < every || !detecting.compareAndSet(false, true)) return
        lastDetect = now
        // Half size is plenty to find a face. ML Kit wants NV21; it only needs the light.
        val dw = (w / 2) and 1.inv()
        val dh = (h / 2) and 1.inv()
        val nv21 = ByteArray(dw * dh * 3 / 2)
        for (row in 0 until dh) {
            for (col in 0 until dw) nv21[row * dw + col] = y[row * 2 * stride + col * 2]
        }
        nv21.fill(128.toByte(), dw * dh, nv21.size)
        detector.process(InputImage.fromByteArray(nv21, dw, dh, rotation, InputImage.IMAGE_FORMAT_NV21))
            .addOnSuccessListener { found ->
                val time = System.currentTimeMillis()
                if (found.isNotEmpty()) {
                    val before = faces
                    faces = found.mapIndexed { i, face -> seenFrom(face).after(before.getOrNull(i)) }
                    facesAt = time
                } else if (time - facesAt > KEEP_FACE_MS) {
                    faces = emptyList()
                }
            }
            .addOnCompleteListener { detecting.set(false) }
    }

    /** ML Kit looked at a half-size picture; everything here is full size. */
    private fun seenFrom(face: Face): Seen {
        val b = face.boundingBox
        val box = RectF(b.left * 2f, b.top * 2f, b.right * 2f, b.bottom * 2f)
        fun at(type: Int) = face.getLandmark(type)?.position?.let { PointF(it.x * 2, it.y * 2) }
        // The person's right eye is on the picture's left.
        var eyeA = at(FaceLandmark.RIGHT_EYE) ?: PointF(box.left + box.width() * 0.3f, box.top + box.height() * 0.4f)
        var eyeB = at(FaceLandmark.LEFT_EYE) ?: PointF(box.left + box.width() * 0.7f, box.top + box.height() * 0.4f)
        var openA = face.rightEyeOpenProbability ?: 1f
        var openB = face.leftEyeOpenProbability ?: 1f
        if (eyeA.x > eyeB.x) {
            eyeA = eyeB.also { eyeB = eyeA }
            openA = openB.also { openB = openA }
        }
        val left = at(FaceLandmark.MOUTH_LEFT)
        val right = at(FaceLandmark.MOUTH_RIGHT)
        val mouth = if (left != null && right != null) {
            PointF((left.x + right.x) / 2, (left.y + right.y) / 2)
        } else {
            PointF(box.centerX(), box.top + box.height() * 0.78f)
        }
        return Seen(box, eyeA, eyeB, mouth, openA, openB)
    }

    /**
     * Takes the upright picture (as the person sees themselves) to the frame as the
     * camera delivers it, which the other side turns by [rotation] before showing.
     */
    private fun uprightToFrame(rotation: Int, w: Int, h: Int) = Matrix().apply {
        val fw = w.toFloat()
        val fh = h.toFloat()
        when (rotation) {
            90 -> setValues(floatArrayOf(0f, 1f, 0f, -1f, 0f, fh, 0f, 0f, 1f))
            180 -> setValues(floatArrayOf(-1f, 0f, fw, 0f, -1f, fh, 0f, 0f, 1f))
            270 -> setValues(floatArrayOf(0f, -1f, fw, 1f, 0f, 0f, 0f, 0f, 1f))
        }
    }

    /** Where to cover a face in the frame: a bit bigger than the face. */
    private fun cover(s: Seen, toFrame: Matrix, w: Int, h: Int): Rect {
        val padX = s.box.width() * 0.3f
        val padY = s.box.height() * 0.3f
        val r = RectF(s.box.left - padX, s.box.top - padY, s.box.right + padX, s.box.bottom + padY)
        toFrame.mapRect(r)
        return Rect(
            r.left.toInt().coerceIn(0, w),
            r.top.toInt().coerceIn(0, h),
            r.right.toInt().coerceIn(0, w),
            r.bottom.toInt().coerceIn(0, h),
        )
    }

    private fun mosaic(p: ByteArray, stride: Int, w: Int, h: Int, left: Int, top: Int, right: Int, bottom: Int) {
        val r = right.coerceAtMost(w)
        val b = bottom.coerceAtMost(h)
        val block = max(max(r - left, b - top) / MOSAIC_BLOCKS, 4)
        var y0 = top
        while (y0 < b) {
            val y1 = (y0 + block).coerceAtMost(b)
            var x0 = left
            while (x0 < r) {
                val x1 = (x0 + block).coerceAtMost(r)
                var sum = 0
                for (yy in y0 until y1) for (xx in x0 until x1) sum += p[yy * stride + xx].toInt() and 0xFF
                val count = (y1 - y0) * (x1 - x0)
                if (count > 0) {
                    val avg = (sum / count).toByte()
                    for (yy in y0 until y1) for (xx in x0 until x1) p[yy * stride + xx] = avg
                }
                x0 = x1
            }
            y0 = y1
        }
    }

    // ───── Bending the face ─────

    /**
     * Each pixel inside an oval around the face takes its color from another spot,
     * strongest in the middle and fading to nothing at the oval's edge. Works on
     * one plane; [scale] is 2 for the half-size color planes.
     */
    private fun bend(
        p: ByteArray, stride: Int, pw: Int, ph: Int, scale: Int,
        s: Seen, kind: String, toFrame: Matrix, toUpright: Matrix,
    ) {
        val d = s.d
        val cx = (s.midX + s.mouth.x) / 2
        val cy = (s.midY + s.mouth.y) / 2
        val ax = d * (if (kind == "long") 1.5f else 1.7f)
        val ay = d * (if (kind == "long") 2.6f else 2.2f)
        val cosR = cos(s.roll)
        val sinR = sin(s.roll)

        val area = RectF(cx - max(ax, ay), cy - max(ax, ay), cx + max(ax, ay), cy + max(ax, ay))
        toFrame.mapRect(area)
        val left = (area.left / scale).toInt().coerceIn(0, pw)
        val top = (area.top / scale).toInt().coerceIn(0, ph)
        val right = (area.right / scale).toInt().coerceIn(0, pw)
        val bottom = (area.bottom / scale).toInt().coerceIn(0, ph)
        if (right <= left || bottom <= top) return

        val src = p.copyOf()
        val up = FloatArray(9).also { toUpright.getValues(it) }
        val fr = FloatArray(9).also { toFrame.getValues(it) }
        for (py in top until bottom) {
            for (px in left until right) {
                val fx = (px + 0.5f) * scale
                val fy = (py + 0.5f) * scale
                val dx = up[0] * fx + up[1] * fy + up[2] - cx
                val dy = up[3] * fx + up[4] * fy + up[5] - cy
                val lx = dx * cosR + dy * sinR
                val ly = -dx * sinR + dy * cosR
                val n = (lx / ax) * (lx / ax) + (ly / ay) * (ly / ay)
                if (n >= 1f) continue
                val t = (1 - n) * (1 - n)
                // Taking color from nearer the middle stretches the face; from further out, shrinks it.
                val kx = when (kind) {
                    "squash" -> 1 - 0.3f * t
                    "long" -> 1 + 0.35f * t
                    "bulge" -> 1 - 0.45f * t
                    else -> 1 + 0.55f * t // tiny
                }
                val ky = when (kind) {
                    "squash" -> 1 + 0.75f * t
                    "long" -> 1 - 0.42f * t
                    "bulge" -> 1 - 0.45f * t
                    else -> 1 + 0.55f * t
                }
                val sx = lx * kx
                val sy = ly * ky
                val ux = cx + sx * cosR - sy * sinR
                val uy = cy + sx * sinR + sy * cosR
                val qx = (fr[0] * ux + fr[1] * uy + fr[2]) / scale - 0.5f
                val qy = (fr[3] * ux + fr[4] * uy + fr[5]) / scale - 0.5f
                p[py * stride + px] = sample(src, stride, pw, ph, qx, qy)
            }
        }
    }

    private fun sample(p: ByteArray, stride: Int, w: Int, h: Int, x: Float, y: Float): Byte {
        val cx = x.coerceIn(0f, w - 1.001f)
        val cy = y.coerceIn(0f, h - 1.001f)
        val x0 = floor(cx).toInt()
        val y0 = floor(cy).toInt()
        val fx = cx - x0
        val fy = cy - y0
        val i = y0 * stride + x0
        val a = p[i].toInt() and 0xFF
        val b = p[i + 1].toInt() and 0xFF
        val c = p[i + stride].toInt() and 0xFF
        val e = p[i + stride + 1].toInt() and 0xFF
        val top = a + (b - a) * fx
        val bottom = c + (e - c) * fx
        return (top + (bottom - top) * fy + 0.5f).toInt().toByte()
    }

    // ───── Drawn heads ─────

    private var layer: Bitmap? = null
    private var pixels = IntArray(0)

    /** Draws a head over each face on a see-through layer, then lays it onto the frame. */
    private fun heads(
        seen: List<Seen>, kind: String, toFrame: Matrix, w: Int, h: Int,
        y: ByteArray, u: ByteArray, v: ByteArray, sy: Int, su: Int, sv: Int,
    ) {
        val bmp = layer?.takeIf { it.width == w && it.height == h }
            ?: Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888).also { layer?.recycle(); layer = it }
        bmp.eraseColor(Color.TRANSPARENT)
        val canvas = Canvas(bmp)
        val dirty = RectF()
        for (s in seen) {
            val place = Matrix(toFrame).apply {
                preTranslate(s.midX, s.midY)
                preRotate(Math.toDegrees(s.roll.toDouble()).toFloat())
                preScale(s.d, s.d)
            }
            canvas.save()
            canvas.concat(place)
            val mouth = s.mouthDown.coerceIn(0.8f, 1.6f)
            when (kind) {
                "cartoon" -> Heads.cartoon(canvas, mouth, s.openA > 0.3f, s.openB > 0.3f)
                "pixel" -> Heads.pixel(canvas)
                "alien" -> Heads.alien(canvas, mouth)
            }
            canvas.restore()
            val r = RectF(Heads.BOUNDS)
            place.mapRect(r)
            dirty.union(r)
        }
        val r = Rect(
            (dirty.left.toInt() and 1.inv()).coerceIn(0, w),
            (dirty.top.toInt() and 1.inv()).coerceIn(0, h),
            (dirty.right.toInt() + 1).coerceIn(0, w),
            (dirty.bottom.toInt() + 1).coerceIn(0, h),
        )
        blend(bmp, r, y, u, v, sy, su, sv)
    }

    /** Lays the drawn layer onto the frame, turning its colors into light and color (BT.601). */
    private fun blend(bmp: Bitmap, r: Rect, y: ByteArray, u: ByteArray, v: ByteArray, sy: Int, su: Int, sv: Int) {
        val rw = r.width()
        val rh = r.height()
        if (rw <= 0 || rh <= 0) return
        if (pixels.size < rw * rh) pixels = IntArray(rw * rh)
        bmp.getPixels(pixels, 0, rw, r.left, r.top, rw, rh)
        for (j in 0 until rh) {
            val fy = r.top + j
            for (i in 0 until rw) {
                val c = pixels[j * rw + i]
                val a = c ushr 24
                if (a == 0) continue
                val red = c shr 16 and 0xFF
                val green = c shr 8 and 0xFF
                val blue = c and 0xFF
                val fx = r.left + i
                val yi = fy * sy + fx
                y[yi] = mix(y[yi], ((66 * red + 129 * green + 25 * blue + 128) shr 8) + 16, a)
                if (fx and 1 == 0 && fy and 1 == 0) {
                    val ui = (fy / 2) * su + fx / 2
                    val vi = (fy / 2) * sv + fx / 2
                    u[ui] = mix(u[ui], ((-38 * red - 74 * green + 112 * blue + 128) shr 8) + 128, a)
                    v[vi] = mix(v[vi], ((112 * red - 94 * green - 18 * blue + 128) shr 8) + 128, a)
                }
            }
        }
    }

    private fun mix(old: Byte, new: Int, a: Int): Byte =
        (((old.toInt() and 0xFF) * (255 - a) + new.coerceIn(0, 255) * a) / 255).toByte()
}

/**
 * The drawn heads, in units of the distance between the eyes, from the point
 * between them, with y going down. They match web/camera_fx.js.
 */
private object Heads {
    /** Everything any head draws stays inside this. */
    val BOUNDS = RectF(-2.6f, -3.6f, 2.6f, 6.2f)

    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    private fun color(c: Int, shader: Shader? = null) = fill.apply {
        color = c
        this.shader = shader
    }

    private fun stroke(c: Int, width: Float) = line.apply {
        color = c
        strokeWidth = width
    }

    /** An egg: [top] and [chin] below the eyes (negative is above), widest at [wide]. */
    private fun egg(top: Float, chin: Float, half: Float, wide: Float) = Path().apply {
        moveTo(0f, top)
        cubicTo(half * 0.55f, top, half, (top + wide) / 2, half, wide)
        cubicTo(half, wide + (chin - wide) * 0.55f, half * 0.55f, chin, 0f, chin)
        cubicTo(-half * 0.55f, chin, -half, wide + (chin - wide) * 0.55f, -half, wide)
        cubicTo(-half, (top + wide) / 2, -half * 0.55f, top, 0f, top)
        close()
    }

    // The cartoon: a big bald head with big eyes and a gap-toothed grin.
    private val cartoonHead = egg(-2.3f, 2.2f, 2.05f, -0.2f)
    private val skin = RadialGradient(-0.5f, -0.9f, 3.2f, Color.rgb(250, 216, 186), Color.rgb(232, 172, 136), Shader.TileMode.CLAMP)
    private val blush = RadialGradient(0f, 0f, 0.45f, Color.argb(120, 255, 120, 120), Color.argb(0, 255, 120, 120), Shader.TileMode.CLAMP)
    private val brown = Color.rgb(92, 58, 38)
    private val dark = Color.rgb(58, 30, 22)

    fun cartoon(c: Canvas, mouth: Float, openA: Boolean, openB: Boolean) {
        c.drawRect(-0.55f, 1.4f, 0.55f, 6.2f, color(Color.rgb(226, 166, 128)))
        for (side in listOf(-1f, 1f)) {
            c.drawOval(side * 2.0f - 0.24f, -0.15f, side * 2.0f + 0.24f, 0.65f, color(Color.rgb(234, 176, 140)))
            c.drawOval(side * 2.0f - 0.12f, 0f, side * 2.0f + 0.12f, 0.5f, color(Color.rgb(214, 148, 112)))
        }
        c.drawPath(cartoonHead, color(Color.BLACK, skin))
        fill.shader = null
        for (side in listOf(-1f, 1f)) {
            c.save()
            c.translate(side * 1.15f, 0.85f)
            c.drawCircle(0f, 0f, 0.45f, color(Color.BLACK, blush))
            fill.shader = null
            c.restore()
            // Eyebrow
            c.drawPath(
                Path().apply {
                    moveTo(side * 0.22f, -0.5f)
                    quadTo(side * 0.55f, -0.72f, side * 0.88f, -0.52f)
                },
                stroke(brown, 0.11f),
            )
            val open = if (side < 0) openA else openB
            val ex = side * 0.52f
            if (open) {
                c.drawCircle(ex, 0.05f, 0.38f, color(Color.WHITE))
                c.drawCircle(ex, 0.05f, 0.38f, stroke(dark, 0.045f))
                c.drawCircle(ex, 0.08f, 0.26f, color(Color.rgb(110, 68, 40)))
                c.drawCircle(ex, 0.08f, 0.13f, color(Color.rgb(20, 14, 10)))
                c.drawCircle(ex - 0.09f, -0.02f, 0.065f, color(Color.WHITE))
                c.drawArc(ex - 0.38f, -0.33f, ex + 0.38f, 0.43f, 200f, 140f, false, stroke(dark, 0.08f))
            } else {
                c.drawArc(ex - 0.34f, -0.25f, ex + 0.34f, 0.3f, 20f, 140f, false, stroke(dark, 0.08f))
            }
        }
        // The grin: white teeth with a gap, a dark mouth under them.
        c.save()
        c.translate(0f, mouth)
        val grin = Path().apply {
            moveTo(-1.05f, 0f)
            quadTo(0f, 0.3f, 1.05f, 0f)
            quadTo(0f, 0.9f, -1.05f, 0f)
            close()
        }
        c.drawPath(grin, color(Color.rgb(74, 30, 30)))
        c.save()
        c.clipPath(grin)
        c.drawRect(-1.2f, -0.2f, 1.2f, 0.34f, color(Color.WHITE))
        c.restore()
        c.drawLine(0f, 0.16f, 0f, 0.34f, stroke(dark, 0.05f))
        c.drawPath(grin, stroke(dark, 0.06f))
        c.restore()
    }

    // The block head: a face made of squares.
    private val PIXEL_ROWS = arrayOf(
        "HHHHHHHHHH",
        "HHHHHHHHHH",
        "HHHHHHHHHH",
        "HhHHHHHHhH",
        "HSSSSSSSSH",
        "SSHHSSHHSS",
        "SSWESSEWSS",
        "SSSSSSSSSs",
        "SSSSNNSSSs",
        "SCSSSSSSCs",
        "SSMSSSSMSs",
        "SSSMTTMSSs",
        "SSSSSSSSss",
    )
    private val PIXEL_COLORS = mapOf(
        'H' to Color.rgb(74, 47, 27), 'h' to Color.rgb(107, 69, 41),
        'S' to Color.rgb(233, 185, 143), 's' to Color.rgb(217, 163, 122),
        'W' to Color.WHITE, 'E' to Color.rgb(46, 125, 50), 'N' to Color.rgb(201, 142, 102),
        'C' to Color.rgb(242, 154, 154), 'M' to Color.rgb(110, 42, 42), 'T' to Color.WHITE,
    )
    private const val CELL = 0.32f

    fun pixel(c: Canvas) {
        fill.isAntiAlias = false
        c.drawRect(-2 * CELL, 6.5f * CELL, 2 * CELL, 6.2f, color(Color.rgb(217, 163, 122)))
        for ((r, row) in PIXEL_ROWS.withIndex()) {
            for ((col, ch) in row.withIndex()) {
                val x = (col - 5) * CELL
                val y = (r - 6.5f) * CELL // the eyes are row 6
                c.drawRect(x, y, x + CELL + 0.01f, y + CELL + 0.01f, color(PIXEL_COLORS.getValue(ch)))
            }
        }
        fill.isAntiAlias = true
    }

    // The alien: a green head, big black slanted eyes and two feelers.
    private val alienHead = egg(-2.4f, 2.1f, 2.0f, -0.4f)
    private val green = RadialGradient(-0.4f, -1.2f, 3.4f, Color.rgb(170, 240, 125), Color.rgb(88, 182, 60), Shader.TileMode.CLAMP)
    private val greenDark = Color.rgb(46, 107, 30)

    fun alien(c: Canvas, mouth: Float) {
        c.drawRect(-0.5f, 1.3f, 0.5f, 6.2f, color(Color.rgb(88, 182, 60)))
        for (side in listOf(-1f, 1f)) {
            c.drawPath(
                Path().apply {
                    moveTo(side * 0.55f, -2.1f)
                    quadTo(side * 0.75f, -2.9f, side * 1.25f, -3.2f)
                },
                stroke(Color.rgb(78, 158, 51), 0.1f),
            )
            c.drawCircle(side * 1.25f, -3.2f, 0.2f, color(Color.rgb(244, 224, 77)))
        }
        c.drawPath(alienHead, color(Color.BLACK, green))
        fill.shader = null
        for (side in listOf(-1f, 1f)) {
            c.save()
            c.translate(side * 0.62f, 0.05f)
            c.rotate(-side * 25f)
            c.drawOval(-0.6f, -0.32f, 0.6f, 0.32f, color(Color.rgb(17, 17, 17)))
            c.drawOval(-0.36f, -0.22f, -0.08f, -0.06f, color(Color.argb(200, 255, 255, 255)))
            c.restore()
            c.drawCircle(side * 0.1f, 0.75f, 0.045f, color(greenDark))
        }
        c.drawPath(
            Path().apply {
                moveTo(-0.35f, mouth)
                quadTo(0f, mouth + 0.2f, 0.35f, mouth)
            },
            stroke(greenDark, 0.07f),
        )
    }
}
