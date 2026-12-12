package com.example.chat

import android.app.AppOpsManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Process
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * While someone shares what they play: every 30 seconds, looks at which app is
 * in front and, if it is a game, tells the server its name (and again every
 * minute, so it stays fresh); when they stop playing, says so once. Android only
 * lets this run in the background as a foreground service, hence the quiet
 * notification, and only with "usage access", which the person grants.
 *
 * It signs in with a key that can do nothing but set the game (see
 * set_activity_by_key in supabase/schema.sql), not with the person's account.
 */
class GameWatchService : Service() {
    private lateinit var thread: HandlerThread
    private lateinit var handler: Handler
    private var url = ""
    private var apiKey = ""
    private var key = ""
    private var front: String? = null
    private var sent: String? = null
    private var sentAt = 0L

    /** Up to when the app moves have been read; the first look goes back ten minutes. */
    private var readTo = 0L

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        thread = HandlerThread("games").apply { start() }
        handler = Handler(thread.looper)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        if (intent?.hasExtra("key") == true) {
            prefs.edit()
                .putString("url", intent.getStringExtra("url"))
                .putString("apiKey", intent.getStringExtra("apiKey"))
                .putString("key", intent.getStringExtra("key"))
                .apply()
        }
        url = prefs.getString("url", "") ?: ""
        apiKey = prefs.getString("apiKey", "") ?: ""
        key = prefs.getString("key", "") ?: ""
        if (key.isEmpty() || !hasAccess(this)) {
            stopSelf()
            return START_NOT_STICKY
        }
        goForeground(notification())
        handler.removeCallbacksAndMessages(null)
        handler.post(::look)
        return START_STICKY
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        handler.post {
            if (sent != null) send(null)
            thread.quitSafely()
        }
        super.onDestroy()
    }

    private fun notification(): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, getString(R.string.games_channel), NotificationManager.IMPORTANCE_MIN),
            )
        }
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setContentTitle(getString(R.string.app_name))
            .setContentText(getString(R.string.games_watching))
            .setSmallIcon(R.drawable.ic_notification)
            .setContentIntent(open)
            .setOngoing(true)
            .build()
    }

    private fun goForeground(n: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(ID, n)
        }
    }

    private fun look() {
        try {
            val game = currentGame()
            val now = System.currentTimeMillis()
            if (game != sent || (game != null && now - sentAt > 60_000)) send(game)
        } catch (_: Exception) {
        }
        handler.postDelayed(::look, 30_000)
    }

    /** The app in front, followed through the moves since the last look; its name if it is a game. */
    private fun currentGame(): String? {
        val usage = getSystemService(UsageStatsManager::class.java)
        val now = System.currentTimeMillis()
        val events = usage.queryEvents(if (readTo == 0L) now - 600_000 else readTo, now)
        readTo = now
        val e = UsageEvents.Event()
        while (events.hasNextEvent()) {
            events.getNextEvent(e)
            @Suppress("DEPRECATION")
            when (e.eventType) {
                UsageEvents.Event.MOVE_TO_FOREGROUND -> front = e.packageName
                UsageEvents.Event.MOVE_TO_BACKGROUND -> if (front == e.packageName) front = null
            }
        }
        val pkg = front ?: return null
        if (pkg == packageName) return null
        return try {
            val info = packageManager.getApplicationInfo(pkg, 0)
            if (isGame(info)) packageManager.getApplicationLabel(info).toString() else null
        } catch (_: PackageManager.NameNotFoundException) {
            null
        }
    }

    private fun isGame(info: ApplicationInfo): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && info.category == ApplicationInfo.CATEGORY_GAME) return true
        @Suppress("DEPRECATION")
        return info.flags and ApplicationInfo.FLAG_IS_GAME != 0
    }

    private fun send(game: String?) {
        try {
            val conn = URL("$url/rest/v1/rpc/set_activity_by_key").openConnection() as HttpURLConnection
            conn.requestMethod = "POST"
            conn.connectTimeout = 10_000
            conn.readTimeout = 10_000
            conn.doOutput = true
            conn.setRequestProperty("apikey", apiKey)
            conn.setRequestProperty("Content-Type", "application/json")
            val body = JSONObject().put("k", key).put("game", game ?: JSONObject.NULL).toString()
            conn.outputStream.use { it.write(body.toByteArray()) }
            if (conn.responseCode in 200..299) {
                sent = game
                sentAt = System.currentTimeMillis()
            }
            conn.disconnect()
        } catch (_: Exception) {
        }
    }

    companion object {
        private const val CHANNEL = "games"
        private const val ID = 4202
        private const val PREFS = "games"

        fun hasAccess(context: Context): Boolean {
            val ops = context.getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                ops.unsafeCheckOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), context.packageName)
            } else {
                @Suppress("DEPRECATION")
                ops.checkOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), context.packageName)
            }
            return mode == AppOpsManager.MODE_ALLOWED
        }

        fun stop(context: Context) {
            context.getSharedPreferences(PREFS, MODE_PRIVATE).edit().clear().apply()
            context.stopService(Intent(context, GameWatchService::class.java))
        }
    }
}
