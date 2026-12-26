package app.smallharbor.analytics

import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.pm.ApplicationInfo
import android.os.Build
import android.os.Bundle
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit

internal class SharedPreferencesStorage(context: Context) : AnalyticsStorage {
    private val prefs = context.getSharedPreferences("smallharbor_analytics", Context.MODE_PRIVATE)
    override fun get(key: String): String? = prefs.getString(key, null)
    override fun set(key: String, value: String?) {
        prefs.edit().apply { if (value == null) remove(key) else putString(key, value) }.apply()
    }
}

internal class ThreadScheduler : Scheduler {
    private val pool = ScheduledThreadPoolExecutor(1) { r ->
        Thread(r, "smallharbor-analytics").apply { isDaemon = true }
    }.apply { removeOnCancelPolicy = true }

    override fun execute(r: Runnable) { pool.execute(r) }
    override fun schedule(delayMs: Long, r: Runnable) { pool.schedule(r, delayMs, TimeUnit.MILLISECONDS) }
    override fun repeat(periodMs: Long, r: Runnable) {
        pool.scheduleWithFixedDelay(r, periodMs, periodMs, TimeUnit.MILLISECONDS)
    }
}

internal class HttpTransport : Transport {
    private val io = Executors.newCachedThreadPool { r -> Thread(r, "smallharbor-http").apply { isDaemon = true } }

    override fun post(url: String, body: String, callback: (Int) -> Unit) {
        io.execute {
            var status = 0
            var conn: HttpURLConnection? = null
            try {
                conn = (URL(url).openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    connectTimeout = 10_000
                    readTimeout = 10_000
                    doOutput = true
                    setRequestProperty("content-type", "application/json")
                }
                conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
                status = conn.responseCode
                (if (status in 200..299) conn.inputStream else conn.errorStream)?.close()
            } catch (_: Exception) {
                status = 0
            } finally {
                conn?.disconnect()
            }
            callback(status)
        }
    }
}

internal fun deviceInfo(context: Context): () -> DeviceInfo = {
    val versionName = runCatching {
        context.packageManager.getPackageInfo(context.packageName, 0).versionName
    }.getOrNull()
    DeviceInfo(
        platform = "android",
        osVersion = Build.VERSION.RELEASE,
        appVersion = versionName,
        deviceModel = listOf(Build.MANUFACTURER, Build.MODEL).filter { !it.isNullOrBlank() }.joinToString(" "),
        locale = Locale.getDefault().toLanguageTag(),
    )
}

internal fun isDebuggable(context: Context): Boolean =
    (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0

/** Foreground/background from activity counts; rotations (config changes) are ignored. */
internal class LifecycleBinder(
    private val engine: Engine,
    private val autoScreens: Boolean,
) : Application.ActivityLifecycleCallbacks {
    private var started = 0
    private var launchSeen = false

    override fun onActivityStarted(activity: Activity) {
        if (started++ == 0) {
            // The first start after configure() is the launch itself, already recorded by the engine.
            if (launchSeen) engine.appDidBecomeActive()
            launchSeen = true
        }
    }

    override fun onActivityStopped(activity: Activity) {
        if (activity.isChangingConfigurations) { started--; return }
        if (--started <= 0) { started = 0; engine.appDidEnterBackground() } // <0: configure() ran after the first start
    }

    override fun onActivityResumed(activity: Activity) {
        if (autoScreens) engine.screen(activity.javaClass.simpleName, null)
    }

    override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
    override fun onActivityPaused(activity: Activity) {}
    override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
    override fun onActivityDestroyed(activity: Activity) {}
}
