package com.atjog.spb.spb_mobile

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.RemoteViews

/**
 * 桌面小组件「语音输入」：点一下直接进录音（不需要唤醒词）。
 *
 * ## 为什么不自己开录音
 *
 * 小组件跑在**启动器进程**里，只能发 Intent / PendingIntent，不能自己采音频。
 * 真正的录音在主 App 的 `VoiceActivationController`（只有主 engine 装配）。
 * 故点击等于「用深链把主 App 拉到前台并带上『立刻录一条指令』的请求」——
 * 与静态快捷方式、`partyb://voice/command` 走同一条链路。
 *
 * ## 为什么不启动前台服务
 *
 * 想「息屏也能喊」需要麦克风前台服务，那是另一套决策（见
 * `docs/design-decisions/voice-wake-background-options.md`：常驻通知、Play
 * 类型申报、重启后需用户再点一次）。本组件是**减少点击**的入口，不改变
 * 「后台/息屏不监听」这个已声明的边界。
 *
 * ## PendingIntent 为什么不额外申请后台启动权限
 *
 * 点击由**可见的**启动器发起（它是发送方），属于 Android 14 BAL 收紧
 * 规则下允许的场景；小组件点击本来就是这个模式的标准用法。若改成由本应用
 * 后台的广播再 startActivity，才会撞上那条限制。
 *
 * ## 与 Dart / 清单的一致性
 *
 * `VOICE_COMMAND_URI` 必须与 `lib/auth_deeplink.dart` 的 `VoiceCommandUri`
 * 完全一致，`R.layout.widget_voice_command` 与 `R.id.widget_voice_root` 必须
 * 与布局一致，清单必须注册本 receiver + 元数据。任一处漂移都是静默失败
 * （点了没反应 / 组件列表里没有它），由 `test/android_shortcut_test.dart` 守卫。
 */
class VoiceCommandWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        appWidgetIds.forEach { id ->
            appWidgetManager.updateAppWidget(id, buildViews(context))
        }
    }

    /**
     * 首次放置（含恢复备份后重装）时部分启动器只发 `onEnabled`，不发
     * `onUpdate`——那样第一次点下去会没反应，直到下一次系统刷新。
     * 这里显式刷一遍，避免「刚加的小组件是坏的」这种观感。
     */
    override fun onEnabled(context: Context) {
        super.onEnabled(context)
        refreshAll(context)
    }

    /** 应用更新后启动器可能缓存旧布局。 */
    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        super.onAppWidgetOptionsChanged(context, appWidgetManager, appWidgetId, newOptions)
        refreshAll(context)
    }

    private fun refreshAll(context: Context) {
        val manager = AppWidgetManager.getInstance(context)
        val ids = manager.getAppWidgetIds(ComponentName(context, javaClass))
        if (ids.isEmpty()) return
        ids.forEach { id -> manager.updateAppWidget(id, buildViews(context)) }
    }

    private fun buildViews(context: Context): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.widget_voice_command)
        views.setOnClickPendingIntent(R.id.widget_voice_root, openVoiceCommand(context))
        return views
    }

    private fun openVoiceCommand(context: Context): PendingIntent {
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(VOICE_COMMAND_URI)).apply {
            setClass(context, MainActivity::class.java)
            // singleTop + 空 taskAffinity：回到已有任务而不是新起一个。
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return PendingIntent.getActivity(
            context,
            REQUEST_CODE,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    companion object {
        /** 与 `VoiceCommandUri.launch` 一致（scheme=partyb, host=voice, path=/command）。 */
        const val VOICE_COMMAND_URI = "partyb://voice/command"

        /** 固定值即可：只有一个 Intent，避免每次生成不同的 PendingIntent 堆积。 */
        private const val REQUEST_CODE = 0
    }
}
