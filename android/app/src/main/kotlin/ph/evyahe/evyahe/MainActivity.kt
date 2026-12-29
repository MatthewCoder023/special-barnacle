package ph.evyahe.evyahe

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var voice: NavigationVoice? = null
    private var channel: MethodChannel? = null
    private var guidance: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val speaker = NavigationVoice(applicationContext)
        voice = speaker
        channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, "ph.evyahe/navigation_voice"
        ).apply { setMethodCallHandler(speaker) }
        guidance = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, "ph.evyahe/background_navigation"
        ).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        NavigationService.start(this@MainActivity, call) { started ->
                            result.success(started)
                            if (started && hasWindowFocus()) requestGuidanceNotifications()
                        }
                    }
                    "update" -> result.success(NavigationService.update(call))
                    "stop" -> {
                        NavigationService.stop(this@MainActivity)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun requestGuidanceNotifications() {
        if (Build.VERSION.SDK_INT < 33 || isFinishing ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        ) return
        // Declining only hides notifications. Never prompt again on a reroute
        // or a later drive. The system Settings switch remains available.
        val prefs = getPreferences(MODE_PRIVATE)
        if (prefs.getBoolean("navigationNotificationAsked", false)) return
        prefs.edit().putBoolean("navigationNotificationAsked", true).apply()
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1106)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        guidance?.setMethodCallHandler(null)
        guidance = null
        NavigationService.stop(this)
        channel?.setMethodCallHandler(null)
        channel = null
        voice?.close()
        voice = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
