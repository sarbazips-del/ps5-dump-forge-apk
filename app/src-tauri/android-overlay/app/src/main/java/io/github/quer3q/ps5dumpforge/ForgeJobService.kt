package io.github.quer3q.ps5dumpforge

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
import androidx.core.app.NotificationCompat
import java.util.concurrent.ConcurrentHashMap

/**
 * Keeps active PS5 Dump Forge conversions and transfers alive while the app is backgrounded
 * or the screen rotates, displaying progress and a direct Cancel action.
 */
class ForgeJobService : Service() {

    companion object {
        private const val CHANNEL_PROGRESS = "forge_jobs_progress"
        private const val CHANNEL_DONE = "forge_jobs_done"
        private const val NOTIFICATION_ID_FOREGROUND = 1001

        private const val ACTION_START = "io.github.quer3q.ps5dumpforge.ACTION_JOB_START"
        private const val ACTION_UPDATE = "io.github.quer3q.ps5dumpforge.ACTION_JOB_UPDATE"
        private const val ACTION_FINISH = "io.github.quer3q.ps5dumpforge.ACTION_JOB_FINISH"
        private const val ACTION_CANCEL = "io.github.quer3q.ps5dumpforge.ACTION_JOB_CANCEL"

        private const val EXTRA_JOB_ID = "job_id"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_STAGE = "stage"
        private const val EXTRA_DONE = "done"
        private const val EXTRA_TOTAL = "total"
        private const val EXTRA_OK = "ok"
        private const val EXTRA_DETAIL = "detail"

        private val activeJobs = ConcurrentHashMap<Long, String>()

        fun start(context: Context, jobId: Long, title: String) {
            val intent = Intent(context, ForgeJobService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_JOB_ID, jobId)
                putExtra(EXTRA_TITLE, title)
            }
            try {
                if (Build.VERSION.SDK_INT >= 26) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: Exception) {
                // Background launch restricted by OS; conversion continues while app stays open.
                ForgeCrashLogger.logThrowable("job-service", "startForegroundService failed for jobId=$jobId", e)
            }
        }

        fun update(
            context: Context,
            jobId: Long,
            title: String,
            stage: String,
            done: Long,
            total: Long
        ) {
            if (!activeJobs.containsKey(jobId)) return
            val intent = Intent(context, ForgeJobService::class.java).apply {
                action = ACTION_UPDATE
                putExtra(EXTRA_JOB_ID, jobId)
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_STAGE, stage)
                putExtra(EXTRA_DONE, done)
                putExtra(EXTRA_TOTAL, total)
            }
            try {
                context.startService(intent)
            } catch (_: Exception) {
            }
        }

        fun finish(context: Context, jobId: Long, title: String, ok: Boolean, detail: String) {
            val intent = Intent(context, ForgeJobService::class.java).apply {
                action = ACTION_FINISH
                putExtra(EXTRA_JOB_ID, jobId)
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_OK, ok)
                putExtra(EXTRA_DETAIL, detail)
            }
            try {
                context.startService(intent)
            } catch (_: Exception) {
            }
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannels()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action ?: return START_NOT_STICKY
        val jobId = intent.getLongExtra(EXTRA_JOB_ID, 0L)
        val title = intent.getStringExtra(EXTRA_TITLE) ?: "PS5 Dump Forge"

        when (action) {
            ACTION_START -> {
                activeJobs[jobId] = title
                acquireWakeLock()
                val notif = buildProgressNotification(jobId, title, "Starting…", 0L, 0L)
                if (Build.VERSION.SDK_INT >= 29) {
                    startForeground(
                        NOTIFICATION_ID_FOREGROUND,
                        notif,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                    )
                } else {
                    startForeground(NOTIFICATION_ID_FOREGROUND, notif)
                }
            }
            ACTION_UPDATE -> {
                val stage = intent.getStringExtra(EXTRA_STAGE) ?: ""
                val done = intent.getLongExtra(EXTRA_DONE, 0L)
                val total = intent.getLongExtra(EXTRA_TOTAL, 0L)
                val notif = buildProgressNotification(jobId, activeJobs[jobId] ?: title, stage, done, total)
                val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                try {
                    nm.notify(NOTIFICATION_ID_FOREGROUND, notif)
                } catch (_: SecurityException) {
                }
            }
            ACTION_CANCEL -> {
                if (jobId > 0L) {
                    ForgeAndroidPlugin.cancelFromNotification(jobId)
                }
            }
            ACTION_FINISH -> {
                val ok = intent.getBooleanExtra(EXTRA_OK, false)
                val detail = intent.getStringExtra(EXTRA_DETAIL) ?: ""
                val displayTitle = activeJobs.remove(jobId) ?: title
                postDoneNotification(jobId, displayTitle, ok, detail)
                val next = activeJobs.entries.firstOrNull()
                if (next == null) {
                    releaseWakeLock()
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                } else {
                    val notif = buildProgressNotification(next.key, next.value, "Running…", 0L, 0L)
                    val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                    try {
                        nm.notify(NOTIFICATION_ID_FOREGROUND, notif)
                    } catch (_: SecurityException) {
                    }
                }
            }
        }
        return START_NOT_STICKY
    }

    /** Required on Android 15+ (API 35+) when the system dataSync FGS timeout expires. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        ForgeCrashLogger.log("job-service", "WARN", "dataSync FGS timeout reached (startId=$startId, fgsType=$fgsType)")
        activeJobs.clear()
        releaseWakeLock()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        releaseWakeLock()
        super.onDestroy()
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "ps5dumpforge:job").apply {
            setReferenceCounted(false)
            // Bounded to 4 hours max as a safety ceiling.
            acquire(4L * 60L * 60L * 1000L)
        }
    }

    private fun releaseWakeLock() {
        try {
            wakeLock?.let {
                if (it.isHeld) it.release()
            }
        } catch (_: Exception) {
        }
        wakeLock = null
    }

    private fun ensureChannels() {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.createNotificationChannel(
            NotificationChannel(
                CHANNEL_PROGRESS,
                "Active Jobs",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Progress of running conversions and transfers"
            }
        )
        nm.createNotificationChannel(
            NotificationChannel(
                CHANNEL_DONE,
                "Job Results",
                NotificationManager.IMPORTANCE_DEFAULT
            ).apply {
                description = "Alerts when a conversion or transfer finishes or fails"
            }
        )
    }

    private fun contentIntent(): PendingIntent {
        val launch = packageManager.getLaunchIntentForPackage(packageName)
            ?: Intent(this, MainActivity::class.java)
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        return PendingIntent.getActivity(this, 0, launch, flags)
    }

    private fun cancelIntent(jobId: Long): PendingIntent {
        val cancel = Intent(this, ForgeJobService::class.java).apply {
            action = ACTION_CANCEL
            putExtra(EXTRA_JOB_ID, jobId)
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        return PendingIntent.getService(this, (jobId and 0x7FFF).toInt(), cancel, flags)
    }

    private fun buildProgressNotification(
        jobId: Long,
        title: String,
        stage: String,
        done: Long,
        total: Long
    ): Notification {
        val pct = if (total > 0L) ((done * 100L) / total).toInt().coerceIn(0, 100) else -1
        val text = when {
            pct >= 0 && stage.isNotEmpty() -> "$stage · $pct%"
            pct >= 0 -> "$pct%"
            stage.isNotEmpty() -> stage
            else -> "Working…"
        }
        val builder = NotificationCompat.Builder(this, CHANNEL_PROGRESS)
            .setSmallIcon(R.drawable.ic_stat_forge)
            .setContentTitle(title)
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(contentIntent())
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Cancel", cancelIntent(jobId))
        if (pct >= 0) {
            builder.setProgress(100, pct, false)
        } else {
            builder.setProgress(100, 0, true)
        }
        return builder.build()
    }

    private fun postDoneNotification(jobId: Long, title: String, ok: Boolean, detail: String) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val statusTitle = if (ok) "$title — Done" else "$title — Failed"
        val notif = NotificationCompat.Builder(this, CHANNEL_DONE)
            .setSmallIcon(R.drawable.ic_stat_forge)
            .setContentTitle(statusTitle)
            .setContentText(detail.take(180))
            .setStyle(NotificationCompat.BigTextStyle().bigText(detail))
            .setAutoCancel(true)
            .setContentIntent(contentIntent())
            .build()
        val id = 2000 + ((jobId and 0x3FFF).toInt())
        try {
            nm.notify(id, notif)
        } catch (_: SecurityException) {
        }
    }
}
