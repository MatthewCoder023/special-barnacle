package ph.evyahe.evyahe

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall

/** Keeps the existing Flutter GPS stream eligible while a drive is in progress.
 * The service has no location listener, persisted trip or restart policy. */
class NavigationService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private val notifications by lazy { getSystemService(NotificationManager::class.java) }
    private val stale = Runnable {
        if (running === this && latest != null) {
            notifications.notify(ID, notification(null))
        }
    }

    companion object {
        private const val CHANNEL = "route_guidance"
        private const val ID = 1106
        // All calls are on the main looper. Coalesce fixes during startup
        // and never restart a stopped service from a background update.
        private var latest: MethodCall? = null
        private var running: NavigationService? = null
        private var onStart: ((Boolean) -> Unit)? = null

        private fun started(success: Boolean) {
            val reply = onStart
            onStart = null
            if (!success) latest = null
            reply?.invoke(success)
        }

        fun start(context: Context, cue: MethodCall, reply: (Boolean) -> Unit) {
            if (listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
                    .none { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
            ) return reply(false)
            onStart = reply
            latest = cue
            try {
                // Called from the visible activity, promoted in onStartCommand.
                if (context.startService(Intent(context, NavigationService::class.java)) == null) {
                    started(false)
                }
            } catch (_: RuntimeException) {
                started(false)
            }
        }

        fun update(cue: MethodCall): Boolean {
            if (latest == null) return false
            latest = cue
            running?.refresh(cue)
            return true
        }

        fun stop(context: Context) {
            if (latest == null && running == null) return
            started(false)
            running = null
            context.stopService(Intent(context, NavigationService::class.java))
        }
    }

    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val cue = latest
        if (cue == null) {
            stopSelf(startId)
            return START_NOT_STICKY
        }
        if (Build.VERSION.SDK_INT >= 26) {
            notifications.createNotificationChannel(
                NotificationChannel(CHANNEL, "Navigation", NotificationManager.IMPORTANCE_LOW)
            )
        }
        try {
            val initial = notification(cue)
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(ID, initial, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
            } else {
                startForeground(ID, initial)
            }
            running = this
            armExpiry()
        } catch (_: RuntimeException) {
            // The location grant or foreground eligibility can change at lock.
            started(false)
            stopSelf(startId)
            return START_NOT_STICKY
        }
        started(true)
        return START_NOT_STICKY
    }

    private fun refresh(cue: MethodCall) {
        notifications.notify(ID, notification(cue))
        armExpiry()
    }

    private fun armExpiry() {
        main.removeCallbacks(stale)
        main.postDelayed(stale, 30_000)
    }

    @Suppress("DEPRECATION")
    private fun notification(cue: MethodCall?): Notification {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val title = listOfNotNull(
            cue?.argument<String>("distance"),
            cue?.argument<String>("instruction") ?: "Waiting for location"
        ).joinToString(" · ")
        val detail = cue?.argument<String>("summary") ?: "Open EVyahe for guidance"
        fun builder() = (if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL)
            else Notification.Builder(this))
            .setCategory(Notification.CATEGORY_NAVIGATION)
            .setSmallIcon(R.drawable.ic_guidance)
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .apply {
                if (Build.VERSION.SDK_INT >= 31) {
                    setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
                }
            }
        return builder()
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(builder().setContentTitle("Navigation in progress").build())
            .setContentTitle(title)
            .setContentText(detail)
            .setStyle(Notification.BigTextStyle().bigText("$title\n$detail"))
            .build()
    }

    override fun onDestroy() {
        main.removeCallbacks(stale)
        if (running === this) {
            running = null
            latest = null
        }
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }
}
