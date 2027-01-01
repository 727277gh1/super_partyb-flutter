package com.atjog.spb.spb_mobile

import android.content.Context
import android.media.AudioManager
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AudioEffect
import android.os.Build
import android.speech.tts.TextToSpeech
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.embedding.android.FlutterFragmentActivity
import android.content.Intent
import android.os.Bundle
import java.util.Locale

/**
 * 本机门禁（issue #94）要求 `FlutterFragmentActivity`，不是 `FlutterActivity`。
 *
 * `local_auth` 的 Android 实现用 androidx `BiometricFragment` 弹验证框，而该
 * Fragment 只有 `FragmentActivity` 才有 `FragmentManager`。用 `FlutterActivity`
 * 时的表现是**运行时**抛
 * `java.lang.ClassCastException: ... cannot be cast to FragmentActivity`
 * （插件文档里记为 `AUTHENTICATE_FAILED` / `uiUnavailable`），编译期没有任何
 * 提示——即「设置里能打开开关，但每次解锁都失败」。
 *
 * 行为差异（除 Fragment 支持外）：`FlutterFragmentActivity` 的窗口与
 * `FlutterActivity` 等价，官方模板对需要插件 Fragment 的应用默认用它。
 */
open class MainActivity : FlutterFragmentActivity() {
    private var statusTts: TextToSpeech? = null
    private var statusTtsReady = false
    private var pendingStatusSpeech: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val app = applicationContext
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.atjog.spb/voice_processing")
            .setMethodCallHandler { call, result ->
                if (call.method == "aecStatus") {
                    result.success(runCatching { aecStatus(app) }.getOrDefault("unknown"))
                } else {
                    result.notImplemented()
                }
            }
        // 系统强调色（平台样式层）：Android 12+ 的 Material You 系统强调色。
        // 旧版本没有系统强调色概念，回 null，Dart 侧回退品牌主色。
        // 通道名必须与 Dart 侧 `kSystemAppearanceChannelName` 逐字一致。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.atjog.spb/system_appearance")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "accentColor" ->
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                            result.success(getColor(android.R.color.system_accent1_500))
                        } else {
                            result.success(null)
                        }
                    // 外壳表面色：Material You 的中性色阶（由壁纸派生）。
                    // 只取最浅/最深两档——它们正好是亮/暗主题的侧栏底；
                    // 内容表面仍是品牌色板（见 docs/design-decisions/platform-style.md）。
                    "chromeBackgrounds" ->
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                            result.success(
                                mapOf(
                                    "light" to getColor(android.R.color.system_neutral1_50),
                                    "dark" to getColor(android.R.color.system_neutral1_900),
                                )
                            )
                        } else {
                            result.success(null)
                        }
                    else -> result.notImplemented()
                }
            }
        // 助手页固定状态提示的系统语音（§6.125 §11.41）。只念固定短句，
        // 不朗读回复正文；引擎缺失时静默返回成功，页面不会因提示语音报错。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.atjog.spb/system_tts")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "speak" -> {
                        val text = call.argument<String>("text")?.trim().orEmpty()
                        if (text.isNotEmpty()) speakStatus(text)
                        result.success(null)
                    }
                    "stop" -> {
                        stopStatusSpeech()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun ensureStatusTts() {
        if (statusTts != null) return
        statusTts = TextToSpeech(applicationContext) { status ->
            val engine = statusTts
            if (status == TextToSpeech.SUCCESS && engine != null) {
                // 文案全是中文；引擎缺中文语音包时保持默认语言，能念多少算多少。
                runCatching { engine.setLanguage(Locale.SIMPLIFIED_CHINESE) }
                statusTtsReady = true
                val pending = pendingStatusSpeech
                pendingStatusSpeech = null
                if (pending != null) {
                    engine.speak(pending, TextToSpeech.QUEUE_FLUSH, null, UTTERANCE_ID)
                }
            }
        }
    }

    private fun speakStatus(text: String) {
        ensureStatusTts()
        val engine = statusTts
        if (engine == null || !statusTtsReady) {
            pendingStatusSpeech = text
            return
        }
        engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, UTTERANCE_ID)
    }

    private fun stopStatusSpeech() {
        pendingStatusSpeech = null
        if (statusTtsReady) runCatching { statusTts?.stop() }
    }

    override fun onDestroy() {
        runCatching { statusTts?.shutdown() }
        statusTts = null
        statusTtsReady = false
        super.onDestroy()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        val forwarded = this !is QuickCaptureActivity && QuickCaptureActivity.forwardAuthIntent(intent)
        // 回调只由持有登录草稿的 engine 消费，避免两个 engine 竞争兑换同一授权码。
        if (forwarded) setIntent(Intent(this, MainActivity::class.java).setAction(Intent.ACTION_MAIN))
        super.onCreate(savedInstanceState)
        if (forwarded) finish()
    }

    override fun onNewIntent(intent: Intent) {
        if (this !is QuickCaptureActivity && QuickCaptureActivity.forwardAuthIntent(intent)) return
        super.onNewIntent(intent)
    }
}

// 只读系统效果列表。record_android 持有实际 session，不能创建第二个效果器抢控制权。
// 插件不公开 session ID，匹配结果仅作诊断，不据此决定是否开麦。
private const val UTTERANCE_ID = "spb-status-cue"

private fun aecStatus(context: Context): String {
    val available = AcousticEchoCanceler.isAvailable()
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
        val manager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val input = manager.activeRecordingConfigurations.singleOrNull {
            it.clientAudioSource == MediaRecorder.AudioSource.VOICE_COMMUNICATION &&
                it.clientFormat.sampleRate == 16000 && it.clientFormat.channelCount == 1
        }
        if (input != null && !input.isClientSilenced &&
            input.effects.any { it.type == AudioEffect.EFFECT_TYPE_AEC }) {
            return "reported"
        }
    }
    return if (available) "available" else "unavailable"
}
