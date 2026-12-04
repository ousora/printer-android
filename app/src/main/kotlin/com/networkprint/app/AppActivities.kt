package com.networkprint.app

import android.app.Activity
import android.app.Application
import android.os.Bundle
import java.lang.ref.WeakReference

/**
 * app 自己的 Application：只为注册 [AppActivities] 的生命周期回调（打印腿需要，理由见那个文件）。
 * 清单里的 `android:name=".NetworkPrintApp"` 是它唯一的接线点。
 */
class NetworkPrintApp : Application() {
    override fun onCreate() {
        super.onCreate()
        registerActivityLifecycleCallbacks(AppActivities.callbacks)
    }
}

/**
 * 「最近一个还活着的 Activity」的持有者。存在的唯一理由是一条实测：
 * 用 application context 调 `PrintManager.print(...)` 会被拒 ——
 * `IllegalStateException: Can print only from an activity`（`tmp/S3-P2b.logcat.txt` 2026-12-04 20:05:45）。
 * 而判据 3/4 的入口是自检广播（广播的 context 不是 Activity）⇒ 送打必须借 app 自己记下的那个 Activity。
 *
 * 只存弱引用、Activity 销毁就清空：拿不到就明说「要把 app 界面开着」，不许静默换个 context 硬试。
 */
object AppActivities {
    private var reference: WeakReference<Activity>? = null

    /** 当前可用来送打的 Activity；没有（app 没开/界面已关）= `null`。 */
    fun current(): Activity? = reference?.get()

    val callbacks = object : Application.ActivityLifecycleCallbacks {
        override fun onActivityResumed(activity: Activity) {
            reference = WeakReference(activity)
        }

        override fun onActivityDestroyed(activity: Activity) {
            if (reference?.get() === activity) reference = null
        }

        override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
        override fun onActivityStarted(activity: Activity) = Unit
        override fun onActivityPaused(activity: Activity) = Unit
        override fun onActivityStopped(activity: Activity) = Unit
        override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
    }
}
