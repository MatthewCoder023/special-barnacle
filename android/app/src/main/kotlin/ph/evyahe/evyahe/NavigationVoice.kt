package ph.evyahe.evyahe

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

/** One active instruction, including while the speech engine is starting. */
internal class NavigationVoice(private val context: Context) : MethodChannel.MethodCallHandler {
    private val main = Handler(Looper.getMainLooper())
    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val attributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .build()
    private var engine: TextToSpeech? = null
    private var ready = false
    private var generation = 0
    private var sequence = 0
    private var releaseFocus: (() -> Unit)? = null
    private var focusOwner: String? = null
    private var waiting: MethodChannel.Result? = null
    private data class Cue(val id: String, val text: String, val reply: MethodChannel.Result)
    private var current: Cue? = null
    private val unplugged = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            // Do not let an in-progress prompt spill onto the phone speaker.
            if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) finish()
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "stop" -> {
                finish()
                result.success(null)
            }
            "speak" -> {
                if (waiting != null) {
                    // Keep the existing focus request. The new reply replaces
                    // the old one, without retaining any text to play later.
                    waiting?.success(true)
                    waiting = result
                    return
                }
                finish()
                current = Cue((++sequence).toString(), call.arguments as String, result)
                if (ready) play() else if (engine == null) initialize()
            }
            else -> result.notImplemented()
        }
    }

    private val startupTimeout = Runnable { unavailable() }

    private fun initialize() {
        val token = ++generation
        main.postDelayed(startupTimeout, 5000)
        try {
            engine = TextToSpeech(context) { status ->
                main.post {
                    if (token != generation) return@post
                    main.removeCallbacks(startupTimeout)
                    val tts = engine ?: return@post
                    val configured = runCatching {
                        status == TextToSpeech.SUCCESS &&
                            tts.setLanguage(Locale.US) >= TextToSpeech.LANG_AVAILABLE &&
                            tts.setAudioAttributes(attributes) == TextToSpeech.SUCCESS &&
                            tts.setOnUtteranceProgressListener(listener) == TextToSpeech.SUCCESS
                    }.getOrDefault(false)
                    if (!configured) {
                        unavailable()
                    } else {
                        ready = true
                        play()
                    }
                }
            }
        } catch (_: RuntimeException) {
            unavailable()
        }
    }

    private val listener = object : UtteranceProgressListener() {
        override fun onStart(id: String) {}
        override fun onDone(id: String) = complete(id, true)
        @Deprecated("Required by UtteranceProgressListener")
        override fun onError(id: String) = complete(id, false)
        override fun onError(id: String, errorCode: Int) = complete(id, false)
        override fun onStop(id: String, interrupted: Boolean) = complete(id, "busy")
    }

    private fun complete(id: String, outcome: Any) {
        main.post {
            if (current?.id == id) finish(outcome, stop = false)
        }
    }

    private val interruptionTimeout = Runnable { finish("busy") }

    private fun waitForFocus() {
        val cue = current ?: return
        waiting = cue.reply
        current = null
        main.removeCallbacks(playbackTimeout)
        runCatching { engine?.stop() }
        main.postDelayed(interruptionTimeout, 30_000)
    }

    @Suppress("DEPRECATION")
    private fun takeFocus(id: String): Int {
        focusOwner = id
        val change = AudioManager.OnAudioFocusChangeListener { focus ->
            if (focusOwner != id) return@OnAudioFocusChangeListener
            when (focus) {
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> waitForFocus()
                AudioManager.AUDIOFOCUS_LOSS -> finish()
                AudioManager.AUDIOFOCUS_GAIN -> if (waiting != null) finish("refresh")
            }
        }
        val gain = AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val request = AudioFocusRequest.Builder(gain)
                .setAudioAttributes(attributes)
                .setWillPauseWhenDucked(true)
                .setAcceptsDelayedFocusGain(true)
                .setOnAudioFocusChangeListener(change, main)
                .build()
            releaseFocus = { audio.abandonAudioFocusRequest(request) }
            audio.requestAudioFocus(request)
        } else {
            releaseFocus = { audio.abandonAudioFocus(change) }
            audio.requestAudioFocus(change, AudioManager.STREAM_MUSIC, gain)
        }
    }

    private val playbackTimeout = Runnable { unavailable() }

    private fun play() {
        val cue = current ?: return
        try {
            // A call may have begun during the asynchronous TTS startup.
            when (audio.mode) {
                AudioManager.MODE_IN_CALL, AudioManager.MODE_IN_COMMUNICATION,
                AudioManager.MODE_RINGTONE -> return finish("busy", stop = false)
            }
            val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
            if (Build.VERSION.SDK_INT >= 33) {
                context.registerReceiver(unplugged, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                context.registerReceiver(unplugged, filter)
            }
            when (takeFocus(cue.id)) {
                AudioManager.AUDIOFOCUS_REQUEST_DELAYED -> return waitForFocus()
                AudioManager.AUDIOFOCUS_REQUEST_GRANTED -> Unit
                else -> return finish("busy")
            }
            main.postDelayed(playbackTimeout, 20000)
            if (engine?.speak(cue.text, TextToSpeech.QUEUE_FLUSH, null, cue.id) != TextToSpeech.SUCCESS) {
                unavailable()
            }
        } catch (_: RuntimeException) {
            unavailable()
        }
    }

    private fun finish(outcome: Any = true, stop: Boolean = true) {
        val reply = current?.reply ?: waiting ?: return
        val ownsRequest = focusOwner != null
        current = null
        waiting = null
        focusOwner = null
        main.removeCallbacks(playbackTimeout)
        main.removeCallbacks(interruptionTimeout)
        if (ownsRequest) {
            if (stop) runCatching { engine?.stop() }
            runCatching { context.unregisterReceiver(unplugged) }
        }
        runCatching { releaseFocus?.invoke() }
        releaseFocus = null
        reply.success(outcome)
    }

    private fun unavailable() {
        finish(false)
        close()
    }

    fun close() {
        finish()
        generation++
        main.removeCallbacks(startupTimeout)
        ready = false
        runCatching { engine?.shutdown() }
        engine = null
    }
}
