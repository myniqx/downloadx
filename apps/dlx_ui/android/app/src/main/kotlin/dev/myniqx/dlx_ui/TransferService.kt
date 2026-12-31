package dev.myniqx.dlx_ui

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * Tells Android that downloads are running, so it doesn't stop the app in the
 * background, and shows their progress. The downloads themselves run in Dart.
 */
class TransferService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_PAUSE -> AppHost.tell("pauseAll")
            // Swiped away: don't bring it back with the next update.
            ACTION_DISMISSED -> dismissed = true
            else -> goForeground()
        }
        // A button of a notification that outlived its downloads.
        if (state == State.STOPPED) stopSelf()
        // Without the Dart side a restarted service would have nothing to show.
        return START_NOT_STICKY
    }

    private fun goForeground() {
        notifications(this) // creates the channel
        val notification = build(this)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    PROGRESS_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
            } else {
                startForeground(PROGRESS_ID, notification)
            }
        } catch (_: IllegalStateException) {
            // Out of background time. The downloads go on for as long as we live.
            state = State.STOPPED
            return
        }
        if (state == State.STOPPING) {
            state = State.STOPPED
            return
        }
        state = State.RUNNING
        holdLocks()
    }

    @SuppressLint("WakelockTimeout") // released in onDestroy
    @Suppress("DEPRECATION") // the replacement only works while the screen is on
    private fun holdLocks() {
        if (wakeLock != null) return
        wakeLock = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "dlx:downloads")
            .apply { acquire() }
        wifiLock = (applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
            .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "dlx:downloads")
            .apply { acquire() }
    }

    /** Android 15 allows six hours a day in the background, then we must stop. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        state = State.STOPPED
        stopSelf()
        AppHost.tell("outOfTime")
    }

    override fun onDestroy() {
        wakeLock?.release()
        wifiLock?.release()
        state = State.STOPPED
        super.onDestroy()
    }

    /**
     * Android crashes an app that stops a service between asking for it and
     * startForeground(), so a stop in STARTING has to wait.
     */
    private enum class State { STOPPED, STARTING, STOPPING, RUNNING }

    companion object {
        private const val ACTION_PAUSE = "pause"
        private const val ACTION_DISMISSED = "dismissed"
        private const val PROGRESS_CHANNEL = "progress"
        private const val RESULT_CHANNEL = "results"
        private const val PROGRESS_ID = 1
        private const val RESULT_ID = 2

        private var state = State.STOPPED
        private var dismissed = false
        private var title = ""
        private var text = ""
        private var percent: Int? = null

        /** Texts in the language of the app, set by Dart. */
        var pauseAll = "Pause all"
        var progressChannel = "Progress"
        var resultChannel = "Finished and failed downloads"

        fun show(context: Context, title: String, text: String, percent: Int?) {
            this.title = title
            this.text = text
            this.percent = percent
            when (state) {
                State.RUNNING ->
                    if (!dismissed) notifications(context).notify(PROGRESS_ID, build(context))
                State.STOPPING -> state = State.STARTING
                State.STARTING -> {}
                State.STOPPED -> start(context)
            }
        }

        private fun start(context: Context) {
            dismissed = false
            val intent = Intent(context, TransferService::class.java)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                state = State.STARTING
            } catch (_: IllegalStateException) {
                // Not allowed from the background. The next update tries again.
            }
        }

        fun stop(context: Context) {
            when (state) {
                State.STARTING -> state = State.STOPPING
                State.RUNNING -> context.stopService(Intent(context, TransferService::class.java))
                else -> {}
            }
        }

        /** A finished or failed download. */
        fun notifyResult(context: Context, tag: String, title: String, text: String) {
            val notification = builder(context, RESULT_CHANNEL)
                .setContentTitle(title)
                .setContentText(text)
                .setAutoCancel(true)
                .build()
            notifications(context).notify(tag, RESULT_ID, notification)
        }

        private fun build(context: Context): Notification {
            val builder = builder(context, PROGRESS_CHANNEL)
                .setContentTitle(title)
                .setContentText(text)
                .setProgress(100, percent ?: 0, percent == null)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setDeleteIntent(command(context, ACTION_DISMISSED))
                .addAction(
                    Notification.Action.Builder(
                        Icon.createWithResource(context, R.drawable.ic_notification),
                        pauseAll,
                        command(context, ACTION_PAUSE),
                    ).build(),
                )
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            }
            return builder.build()
        }

        @Suppress("DEPRECATION") // the constructor without a channel, for Android 7
        private fun builder(context: Context, channel: String): Notification.Builder {
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, channel)
            } else {
                Notification.Builder(context)
            }
            val open = Intent(context, MainActivity::class.java)
                .setAction(Intent.ACTION_MAIN)
                .addCategory(Intent.CATEGORY_LAUNCHER)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            return builder
                .setSmallIcon(R.drawable.ic_notification)
                .setContentIntent(
                    PendingIntent.getActivity(context, 0, open, PendingIntent.FLAG_IMMUTABLE),
                )
        }

        private fun command(context: Context, action: String): PendingIntent =
            PendingIntent.getService(
                context,
                0,
                Intent(context, TransferService::class.java).setAction(action),
                PendingIntent.FLAG_IMMUTABLE,
            )

        private fun notifications(context: Context): NotificationManager {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                // Creating an existing channel changes at most its name.
                manager.createNotificationChannel(
                    NotificationChannel(
                        PROGRESS_CHANNEL, progressChannel, NotificationManager.IMPORTANCE_LOW,
                    ),
                )
                manager.createNotificationChannel(
                    NotificationChannel(
                        RESULT_CHANNEL,
                        resultChannel,
                        NotificationManager.IMPORTANCE_DEFAULT,
                    ),
                )
            }
            return manager
        }
    }
}
