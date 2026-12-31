package dev.myniqx.dlx_ui

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.DownloadManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Keeps the Dart side alive independently of the activity and answers its calls.
 * The other end is lib/services/android.dart. Main thread only.
 */
@SuppressLint("StaticFieldLeak") // only the application context, and the activity while it lives
object AppHost : MethodChannel.MethodCallHandler {
    private const val STORAGE_REQUEST = 1
    private const val NOTIFICATION_REQUEST = 2

    private val main = Handler(Looper.getMainLooper())
    private lateinit var context: Context
    private var engine: FlutterEngine? = null
    private var channel: MethodChannel? = null

    /** Text shared with dlx that Dart hasn't fetched yet. */
    private var shared: String? = null
    private var storageAnswer: MethodChannel.Result? = null

    var activity: Activity? = null
    var visible = false

    fun engine(context: Context): FlutterEngine = engine ?: run {
        this.context = context.applicationContext
        FlutterEngine(this.context).also {
            engine = it
            channel = MethodChannel(it.dartExecutor.binaryMessenger, "dlx/android")
                .apply { setMethodCallHandler(this@AppHost) }
        }
    }

    fun share(text: String) {
        shared = text
        // Not heard while Dart is still starting; it asks for the text itself then.
        tell("shared")
    }

    /** Sends an event to Dart. */
    fun tell(event: String) {
        channel?.invokeMethod(event, null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "downloadsFolder" -> result.success(downloadsFolder().path)
            "takeShared" -> {
                result.success(shared)
                shared = null
            }
            "askStorage" -> askStorage(result)
            "askNotifications" -> {
                askNotifications()
                result.success(null)
            }
            "openFile" -> openFile(call.arguments as String, result)
            "openDownloads" -> openDownloads(result)
            "openLink" -> launch(
                Intent(Intent.ACTION_VIEW, Uri.parse(call.arguments as String)),
                "This phone has no browser",
                result,
            )
            "freeBytes" -> result.success(File(call.arguments as String).usableSpace)
            "texts" -> {
                TransferService.pauseAll = call.argument<String>("pauseAll")!!
                TransferService.progressChannel = call.argument<String>("progress")!!
                TransferService.resultChannel = call.argument<String>("results")!!
                result.success(null)
            }
            "scan" -> {
                MediaScannerConnection.scanFile(
                    context, arrayOf(call.arguments as String), null, null,
                )
                result.success(null)
            }
            "progress" -> {
                TransferService.show(
                    context,
                    title = call.argument<String>("title")!!,
                    text = call.argument<String>("text")!!,
                    percent = call.argument<Int>("percent"),
                )
                result.success(null)
            }
            "idle" -> {
                TransferService.stop(context)
                result.success(null)
            }
            "notify" -> {
                // Whoever looks at the app sees it there.
                if (!visible) {
                    TransferService.notifyResult(
                        context,
                        tag = call.argument<String>("id")!!,
                        title = call.argument<String>("title")!!,
                        text = call.argument<String>("text")!!,
                    )
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    @Suppress("DEPRECATION") // still the only way to a plain path, which the engine needs
    private fun downloadsFolder(): File =
        Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)

    // -- Permissions ----------------------------------------------------------

    private fun has(permission: String) =
        context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    /** Android 10 and older ask the user before an app may write to Download. */
    private fun askStorage(result: MethodChannel.Result) {
        val permission = Manifest.permission.WRITE_EXTERNAL_STORAGE
        val activity = activity
        if (Build.VERSION.SDK_INT > Build.VERSION_CODES.Q || has(permission)) {
            result.success(true)
        } else if (activity == null || storageAnswer != null) {
            result.success(false)
        } else {
            storageAnswer = result
            activity.requestPermissions(arrayOf(permission), STORAGE_REQUEST)
        }
    }

    private fun askNotifications() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val permission = Manifest.permission.POST_NOTIFICATIONS
        if (!has(permission)) {
            activity?.requestPermissions(arrayOf(permission), NOTIFICATION_REQUEST)
        }
    }

    fun onPermissionResult(request: Int) {
        if (request != STORAGE_REQUEST) return
        storageAnswer?.success(has(Manifest.permission.WRITE_EXTERNAL_STORAGE))
        storageAnswer = null
    }

    // -- Files ----------------------------------------------------------------

    private fun openFile(path: String, result: MethodChannel.Result) {
        // Installing needs a permission dlx doesn't ask for; the Downloads app has it.
        if (path.endsWith(".apk", ignoreCase = true)) return openDownloads(result)
        // Other apps can't use our path. The media index gives an address they can.
        MediaScannerConnection.scanFile(context, arrayOf(path), null) { _, uri: Uri? ->
            main.post {
                if (uri == null) {
                    result.error("open", "Android can't open files in this folder", null)
                    return@post
                }
                val type = context.contentResolver.getType(uri) ?: "*/*"
                launch(
                    Intent(Intent.ACTION_VIEW)
                        .setDataAndType(uri, type)
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
                    "No app on this phone opens this kind of file",
                    result,
                )
            }
        }
    }

    private fun openDownloads(result: MethodChannel.Result) = launch(
        Intent(DownloadManager.ACTION_VIEW_DOWNLOADS),
        "This phone has no app that shows downloads",
        result,
    )

    private fun launch(intent: Intent, problem: String, result: MethodChannel.Result) {
        try {
            context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            result.success(null)
        } catch (_: ActivityNotFoundException) {
            result.error("open", problem, null)
        } catch (_: SecurityException) {
            result.error("open", problem, null)
        }
    }
}
