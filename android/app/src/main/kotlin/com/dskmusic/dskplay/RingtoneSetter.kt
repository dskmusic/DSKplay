package com.dskmusic.dskplay

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * "Establecer como tono": copia un mp3 a Ringtones (MediaStore) y lo fija como
 * tono de llamada por defecto. Necesita el permiso especial WRITE_SETTINGS.
 */
object RingtoneSetter {
  private const val CHANNEL = "dskplay/ringtone"

  fun register(messenger: BinaryMessenger, ctx: Context) {
    MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
      when (call.method) {
        // true si ya hay permiso; si no, abre la pantalla de ajustes y devuelve false.
        "ensurePermission" -> {
          if (Settings.System.canWrite(ctx)) {
            result.success(true)
          } else {
            ctx.startActivity(
              Intent(Settings.ACTION_MANAGE_WRITE_SETTINGS, Uri.parse("package:${ctx.packageName}"))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
            result.success(false)
          }
        }
        "set" -> {
          val path = call.argument<String>("path")
          val title = call.argument<String>("title")
          if (path == null || title == null) {
            result.error("bad_args", "path y title son obligatorios", null)
            return@setMethodCallHandler
          }
          Thread {
            val ok = try {
              apply(ctx, File(path), title)
            } catch (e: Exception) {
              false
            }
            Handler(Looper.getMainLooper()).post { result.success(ok) }
          }.start()
        }
        else -> result.notImplemented()
      }
    }
  }

  private fun apply(ctx: Context, src: File, title: String): Boolean {
    val resolver = ctx.contentResolver
    val name = "$title.mp3"
    val collection = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI

    // Si ya pusimos un tono con ese nombre, se sustituye en vez de acumular copias.
    runCatching {
      resolver.delete(collection, "${MediaStore.Audio.Media.DISPLAY_NAME}=? AND ${MediaStore.Audio.Media.IS_RINGTONE}=1", arrayOf(name))
    }

    val values = ContentValues().apply {
      put(MediaStore.Audio.Media.DISPLAY_NAME, name)
      put(MediaStore.Audio.Media.TITLE, title)
      put(MediaStore.Audio.Media.MIME_TYPE, "audio/mpeg")
      put(MediaStore.Audio.Media.IS_RINGTONE, true)
      put(MediaStore.Audio.Media.IS_MUSIC, false)
    }

    val uri: Uri
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
      values.put(MediaStore.Audio.Media.RELATIVE_PATH, Environment.DIRECTORY_RINGTONES)
      values.put(MediaStore.Audio.Media.IS_PENDING, 1)
      uri = resolver.insert(collection, values) ?: return false
      resolver.openOutputStream(uri)?.use { out -> src.inputStream().use { it.copyTo(out) } }
        ?: return false
      resolver.update(uri, ContentValues().apply { put(MediaStore.Audio.Media.IS_PENDING, 0) }, null, null)
    } else {
      val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_RINGTONES)
      dir.mkdirs()
      val dest = File(dir, name)
      src.copyTo(dest, overwrite = true)
      @Suppress("DEPRECATION")
      values.put(MediaStore.Audio.Media.DATA, dest.absolutePath)
      uri = resolver.insert(collection, values) ?: return false
    }

    RingtoneManager.setActualDefaultRingtoneUri(ctx, RingtoneManager.TYPE_RINGTONE, uri)
    return true
  }
}
