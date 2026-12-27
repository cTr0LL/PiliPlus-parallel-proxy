package com.example.piliplus

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Keeps the app running while the save queue works, with the screen off or
 * another app in front. The work itself happens in Dart; this only tells
 * Android not to freeze us, and shows the progress notification that requires.
 */
class SaveService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            // Required even if stop() was called in the meantime.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    PROGRESS_ID, progressNotification(this),
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                )
            } else {
                startForeground(PROGRESS_ID, progressNotification(this))
            }
        } catch (e: RuntimeException) {
            Log.w(TAG, "cannot run in the foreground", e)
            isWanted = false
        }
        if (isWanted) holdWakeLock() else finish()
        return START_NOT_STICKY
    }

    private fun holdWakeLock() {
        if (wakeLock != null) return
        wakeLock = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "PiliPlus:save")
            .apply { acquire(MAX_RUN_MS) }
    }

    /** Android allows six hours a day in the background, then demands a stop. */
    override fun onTimeout(startId: Int, fgsType: Int) = finish()

    private fun finish() {
        @Suppress("DEPRECATION")
        stopForeground(true)
        stopSelf()
    }

    override fun onDestroy() {
        wakeLock?.let { if (it.isHeld) it.release() }
        if (instance === this) instance = null
        super.onDestroy()
    }

    companion object {
        private const val TAG = "SaveService"
        private const val CHANNEL_ID = "com.example.piliplus.save"
        private const val PROGRESS_ID = 7301
        private const val RESULT_ID = 7302
        private const val MAX_RUN_MS = 6 * 60 * 60 * 1000L

        private var instance: SaveService? = null
        private var isWanted = false

        private var title = ""
        private var text = ""
        private var done = 0
        private var total = 0

        fun attach(engine: FlutterEngine, context: Context) {
            val app = context.applicationContext
            MethodChannel(engine.dartExecutor.binaryMessenger, "com.example.piliplus/save_service")
                .setMethodCallHandler { call, result ->
                    when (call.method) {
                        "update" -> {
                            title = call.argument<String>("title") ?: ""
                            text = call.argument<String>("text") ?: ""
                            done = call.argument<Int>("done") ?: 0
                            total = call.argument<Int>("total") ?: 0
                            result.success(startOrUpdate(app))
                        }

                        "stop" -> {
                            stop()
                            call.argument<String>("message")?.let { showResult(app, it) }
                            result.success(null)
                        }

                        else -> result.notImplemented()
                    }
                }
            // Without Dart there is nothing left to keep alive.
            engine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
                override fun onPreEngineRestart() = stop()
                override fun onEngineWillDestroy() = stop()
            })
        }

        /** Whether the app may now go to the background. */
        private fun startOrUpdate(app: Context): Boolean {
            if (isWanted && instance != null) {
                manager(app).notify(PROGRESS_ID, progressNotification(app))
                return true
            }
            manager(app).cancel(RESULT_ID)
            isWanted = true
            return try {
                val intent = Intent(app, SaveService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    app.startForegroundService(intent)
                } else {
                    app.startService(intent)
                }
                true
            } catch (e: RuntimeException) {
                // Not allowed while the app is in the background.
                Log.w(TAG, "cannot start", e)
                isWanted = false
                false
            }
        }

        // If the service is still starting, onStartCommand sees isWanted.
        private fun stop() {
            isWanted = false
            instance?.finish()
        }

        private fun manager(context: Context): NotificationManager =
            context.getSystemService(NotificationManager::class.java)

        private fun builder(context: Context): Notification.Builder {
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager(context).createNotificationChannel(
                    NotificationChannel(CHANNEL_ID, "保存到相册", NotificationManager.IMPORTANCE_LOW)
                )
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context).setPriority(Notification.PRIORITY_LOW)
            }
            context.packageManager.getLaunchIntentForPackage(context.packageName)?.let {
                builder.setContentIntent(
                    PendingIntent.getActivity(context, 0, it, PendingIntent.FLAG_IMMUTABLE)
                )
            }
            return builder.setSmallIcon(R.drawable.ic_notification_icon)
        }

        private fun progressNotification(context: Context): Notification {
            val builder = builder(context)
                .setContentTitle(title)
                .setContentText(text)
                .setProgress(total, done, total == 0)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            }
            return builder.build()
        }

        private fun showResult(context: Context, message: String) {
            manager(context).notify(
                RESULT_ID, builder(context).setContentTitle(message).setAutoCancel(true).build()
            )
        }
    }
}
