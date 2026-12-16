package com.atjog.spb.spb_mobile

import android.content.Context
import android.media.AudioManager
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AudioEffect
import android.os.Build
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.embedding.android.FlutterFragmentActivity
import android.content.Intent
import android.os.Bundle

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
