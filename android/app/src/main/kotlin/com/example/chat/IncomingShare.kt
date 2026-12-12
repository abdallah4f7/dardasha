package com.example.chat

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import java.io.File

/**
 * What another app shared to this one ("Share" → this app): its text, and its
 * files copied into the cache so the app can read and upload them.
 */
object IncomingShare {
    fun read(context: Context, intent: Intent?): Map<String, Any?>? {
        if (intent == null || (intent.action != Intent.ACTION_SEND && intent.action != Intent.ACTION_SEND_MULTIPLE)) return null
        val uris = mutableListOf<Uri>()
        if (intent.action == Intent.ACTION_SEND) {
            stream(intent)?.let(uris::add)
        } else {
            uris.addAll(streams(intent))
        }
        val text = intent.getStringExtra(Intent.EXTRA_TEXT)?.takeIf { it.isNotBlank() }
        val dir = File(context.cacheDir, "shared").apply { mkdirs() }
        val files = uris.mapIndexedNotNull { i, uri -> copy(context, uri, dir, i) }
        if (text == null && files.isEmpty()) return null
        return mapOf("text" to text, "files" to files)
    }

    @Suppress("DEPRECATION")
    private fun stream(intent: Intent): Uri? =
        if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        else intent.getParcelableExtra(Intent.EXTRA_STREAM)

    @Suppress("DEPRECATION")
    private fun streams(intent: Intent): List<Uri> =
        (if (Build.VERSION.SDK_INT >= 33) intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
        else intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)) ?: emptyList()

    private fun copy(context: Context, uri: Uri, dir: File, index: Int): Map<String, Any?>? = try {
        val resolver = context.contentResolver
        var name: String? = null
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) name = it.getString(0)
        }
        val mime = resolver.getType(uri)
        val safe = (name ?: "shared_$index").replace(Regex("[\\\\/:*?\"<>|]"), "_")
        val file = File(dir, "${System.currentTimeMillis()}_$index-$safe")
        resolver.openInputStream(uri)?.use { input -> file.outputStream().use { input.copyTo(it) } }
        if (file.exists()) mapOf("path" to file.absolutePath, "name" to safe, "mime" to mime) else null
    } catch (_: Exception) {
        null
    }
}
