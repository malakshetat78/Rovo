package com.example.rovo_mobile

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
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/**
 * Keeps the app's process running while the driver's screen is off: the Bluetooth link to the device, the position
 * and the road alerts. The work itself stays in Dart. Swiping the app away ends it; the device then keeps its reports.
 */
class DriveService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val link = intent?.getBooleanExtra(LINK, false) == true
        val trip = intent?.getBooleanExtra(TRIP, false) == true
        if (!link && !trip) {
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification(), typesFor(this, link, trip))
        } catch (error: RuntimeException) {
            // Android can still refuse it, for example from the background. The app works while it is open.
            Log.w("DriveService", "not started", error)
            stopSelf()
            return START_NOT_STICKY
        }
        if (wakeLock == null) {
            val power = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "rovo:drive").apply { acquire() }
        }
        // Not restarted alone: without the Dart side there is nothing to keep running.
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        wakeLock?.release()
        wakeLock = null
        super.onDestroy()
    }

    private fun notification(): Notification {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(CHANNEL, "Driving", NotificationManager.IMPORTANCE_LOW)
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        }
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_drive)
            .setContentTitle("ROVO is running")
            .setContentText("Road warnings stay on with the screen off.")
            .setContentIntent(open)
            .setOngoing(true)
            .build()
    }

    companion object {
        private const val CHANNEL = "driving"
        private const val NOTIFICATION_ID = 1
        private const val LINK = "link"
        private const val TRIP = "trip"

        /**
         * False before the user has granted the permission: Android 14 then refuses the service, and an app that asked
         * for a foreground service without showing one is closed.
         */
        fun allowed(context: Context, link: Boolean, trip: Boolean) =
            Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || typesFor(context, link, trip) != 0

        fun update(context: Context, link: Boolean, trip: Boolean) {
            val intent = Intent(context, DriveService::class.java).putExtra(LINK, link).putExtra(TRIP, trip)
            // A stop is sent the same way, so it cannot overtake a start that Android has not handled yet.
            if (link || trip) ContextCompat.startForegroundService(context, intent) else context.startService(intent)
        }

        private fun typesFor(context: Context, link: Boolean, trip: Boolean): Int {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return 0
            fun granted(permission: String) =
                ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

            var types = 0
            if (link &&
                (Build.VERSION.SDK_INT < Build.VERSION_CODES.S || granted(Manifest.permission.BLUETOOTH_CONNECT))
            ) {
                types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
            }
            if (trip && (granted(Manifest.permission.ACCESS_FINE_LOCATION) ||
                    granted(Manifest.permission.ACCESS_COARSE_LOCATION))
            ) {
                types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
            }
            return types
        }
    }
}
