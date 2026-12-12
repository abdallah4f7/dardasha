package com.example.chat

import android.content.ComponentName
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import androidx.core.content.FileProvider
import com.cloudwebrtc.webrtc.FlutterWebRTCPlugin
import com.cloudwebrtc.webrtc.video.LocalVideoTrack
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File

private const val PICK_SOUND = 41

class MainActivity : FlutterActivity() {
    /** Waiting for the phone's sound picker to close. */
    private var pickingSound: MethodChannel.Result? = null

    /** What another app shared, until the app takes it; and the way to tell the app about more. */
    private var shared: Map<String, Any?>? = null
    private var incoming: MethodChannel? = null

    /** Reads a share off the main thread (files are copied), then hands it over. */
    private fun receive(intent: Intent?) {
        if (intent?.action != Intent.ACTION_SEND && intent?.action != Intent.ACTION_SEND_MULTIPLE) return
        Thread {
            val share = IncomingShare.read(applicationContext, intent) ?: return@Thread
            runOnUiThread {
                shared = share
                incoming?.invokeMethod("shared", null)
            }
        }.start()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // A copy, then cleared: turning the phone recreates the screen with the same intent.
        intent?.let { receive(Intent(it)); it.action = null }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        incoming = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dardasha/incoming").apply {
            setMethodCallHandler { call, result ->
                if (call.method != "take") return@setMethodCallHandler result.notImplemented()
                result.success(shared)
                shared = null
            }
        }
        receive(intent)
        // What game is being played: usage access, and the watcher that uses it.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dardasha/games").setMethodCallHandler { call, result ->
            when (call.method) {
                "hasAccess" -> result.success(GameWatchService.hasAccess(this))
                "openAccess" -> {
                    startActivity(Intent(android.provider.Settings.ACTION_USAGE_ACCESS_SETTINGS))
                    result.success(null)
                }
                "start" -> {
                    val intent = Intent(this, GameWatchService::class.java)
                        .putExtra("url", call.argument<String>("url"))
                        .putExtra("apiKey", call.argument<String>("apiKey"))
                        .putExtra("key", call.argument<String>("key"))
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(intent) else startService(intent)
                    result.success(null)
                }
                "stop" -> {
                    GameWatchService.stop(this)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        // The phone's own notification sounds; people can add their own files there too.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dardasha/sounds").setMethodCallHandler { call, result ->
            if (call.method != "pick") return@setMethodCallHandler result.notImplemented()
            pickingSound?.success(null)
            pickingSound = result
            val current = call.argument<String>("current")
            startActivityForResult(
                Intent(RingtoneManager.ACTION_RINGTONE_PICKER).apply {
                    val type = if (call.argument<String>("type") == "ringtone") RingtoneManager.TYPE_RINGTONE else RingtoneManager.TYPE_NOTIFICATION
                    putExtra(RingtoneManager.EXTRA_RINGTONE_TYPE, type)
                    putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_SILENT, false)
                    putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_DEFAULT, false)
                    if (current != null) putExtra(RingtoneManager.EXTRA_RINGTONE_EXISTING_URI, Uri.parse(current))
                },
                PICK_SOUND,
            )
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dardasha/screen").setMethodCallHandler { call, result ->
            val intent = Intent(this, ScreenShareService::class.java)
            when (call.method) {
                "start" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(intent) else startService(intent)
                    result.success(null)
                }
                "stop" -> {
                    stopService(intent)
                    result.success(null)
                }
                // Only the call screen may show over the lock screen, and only during a call.
                "showOnLock" -> {
                    val on = call.arguments as Boolean
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                        setShowWhenLocked(on)
                        setTurnScreenOn(on)
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dardasha/camera_fx").setMethodCallHandler { call, result ->
            when (call.method) {
                "attach" -> {
                    val track = FlutterWebRTCPlugin.sharedSingleton.getLocalTrack(call.argument<String>("track"))
                    (track as? LocalVideoTrack)?.apply {
                        removeProcessor(CameraFx)
                        addProcessor(CameraFx)
                    }
                    result.success(track is LocalVideoTrack)
                }
                "set" -> {
                    CameraFx.brightness = call.argument<Double>("brightness")!!.toFloat()
                    CameraFx.gray = call.argument<Double>("gray")!!.toFloat()
                    CameraFx.blurFaces = call.argument<Boolean>("blur")!!
                    CameraFx.filter = call.argument<String>("filter")!!
                    result.success(null)
                }
                "voice" -> {
                    VoiceFx.voice = call.argument<String>("voice")!!
                    try {
                        FlutterWebRTCPlugin.sharedSingleton.audioProcessingController.capturePostProcessing.apply {
                            removeProcessor(VoiceFx)
                            addProcessor(VoiceFx)
                        }
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false) // WebRTC isn't set up yet; the call sounds as it is
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dardasha/share").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "targets" -> result.success(shareTargets(call.argument<String>("mime")!!, call.argument<Int>("limit")!!))
                    "send" -> {
                        startActivity(sendIntent(call.argument("mime")!!, call.argument("text"), call.argument("path")).apply {
                            component = ComponentName(call.argument<String>("package")!!, call.argument<String>("activity")!!)
                        })
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("share", e.message, null)
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK_SOUND) return
        val result = pickingSound ?: return
        pickingSound = null
        @Suppress("DEPRECATION")
        val uri = data?.getParcelableExtra<Uri>(RingtoneManager.EXTRA_RINGTONE_PICKED_URI)
        if (resultCode != RESULT_OK || uri == null) return result.success(null)
        val title = try {
            RingtoneManager.getRingtone(this, uri)?.getTitle(this)
        } catch (_: Exception) {
            null
        }
        result.success(mapOf("uri" to uri.toString(), "title" to (title ?: "")))
    }

    private fun sendIntent(mime: String, text: String?, path: String?) = Intent(Intent.ACTION_SEND).apply {
        type = mime
        if (text != null) putExtra(Intent.EXTRA_TEXT, text)
        if (path != null) {
            putExtra(Intent.EXTRA_STREAM, FileProvider.getUriForFile(this@MainActivity, "$packageName.share", File(path)))
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
    }

    // Apps that accept this kind of share, the popular messengers first, then in the system's order.
    private fun shareTargets(mime: String, limit: Int): List<Map<String, Any>> {
        val preferred = listOf(
            "com.whatsapp", "com.whatsapp.w4b", "com.snapchat.android", "org.telegram.messenger",
            "com.instagram.android", "com.twitter.android", "com.google.android.apps.messaging", "com.google.android.gm",
        )
        val found = packageManager.queryIntentActivities(Intent(Intent.ACTION_SEND).setType(mime), 0)
            .filter { it.activityInfo.packageName != packageName }
            .distinctBy { it.activityInfo.packageName }
            .sortedBy { preferred.indexOf(it.activityInfo.packageName).let { i -> if (i < 0) preferred.size else i } }
            .take(limit)
        return found.map {
            mapOf(
                "package" to it.activityInfo.packageName,
                "activity" to it.activityInfo.name,
                "label" to it.loadLabel(packageManager).toString(),
                "icon" to iconPng(it.loadIcon(packageManager)),
            )
        }
    }

    private fun iconPng(d: android.graphics.drawable.Drawable): ByteArray {
        val bmp = Bitmap.createBitmap(96, 96, Bitmap.Config.ARGB_8888)
        d.setBounds(0, 0, 96, 96)
        d.draw(Canvas(bmp))
        return ByteArrayOutputStream().also { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
    }
}
