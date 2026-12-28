package io.github.quer3q.ps5dumpforge

import android.app.Activity
import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.StatFs
import android.util.Log
import android.webkit.WebView
import java.io.File
import java.io.PrintWriter
import java.io.StringWriter
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * Persistent multi-layer crash & diagnostic logger for PS5 Dump Forge on Android.
 *
 * Writes to BOTH:
 * - Internal app storage: `<filesDir>/forge-logs/` (always writable)
 * - App-specific external storage: `<externalFilesDir>/forge-logs/`
 *   (`Android/data/io.github.quer3q.ps5dumpforge/files/forge-logs/`, readable via USB/file manager)
 *
 * Captures Java/Kotlin uncaught exceptions, Android 11+ historical native exit reasons
 * (SIGSEGV/SIGABRT/SIGSYS/OOM/ANR), Rust startup/panic logs, and WebView/React errors.
 */
object ForgeCrashLogger {
    const val TAG = "PS5DumpForge"
    private const val DIR_NAME = "forge-logs"
    private const val FILE_EVENTS = "events.log"
    private const val FILE_EVENTS_PREV = "events.prev.log"
    private const val FILE_CRASH = "crash-latest.log"
    private const val FILE_PREV_EXIT = "previous-exit.log"
    private const val FILE_SHOWN_STAMP = "crash-shown.stamp"
    private const val MAX_EVENTS_BYTES = 2L * 1024L * 1024L

    private val lock = Any()

    @Volatile
    private var internalDir: File? = null

    @Volatile
    private var externalDir: File? = null

    @Volatile
    private var appContext: Context? = null

    fun init(context: Context) {
        val ctx = context.applicationContext ?: context
        appContext = ctx
        try {
            val intDir = File(ctx.filesDir, DIR_NAME).apply { mkdirs() }
            internalDir = intDir
        } catch (e: Exception) {
            Log.e(TAG, "Failed to init internal log dir", e)
        }
        try {
            val extBase = ctx.getExternalFilesDir(null)
            if (extBase != null) {
                val extDir = File(extBase, DIR_NAME).apply { mkdirs() }
                externalDir = extDir
            }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to init external log dir", e)
        }
    }

    fun internalLogDirPath(context: Context? = null): String {
        val d = internalDir ?: context?.let { File(it.filesDir, DIR_NAME) }
        return d?.absolutePath ?: ""
    }

    fun externalLogDirPath(context: Context? = null): String {
        val d = externalDir ?: context?.getExternalFilesDir(null)?.let { File(it, DIR_NAME) }
        return d?.absolutePath ?: ""
    }

    private fun timestamp(): String {
        val sdf = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSZ", Locale.US)
        sdf.timeZone = TimeZone.getTimeZone("UTC")
        return sdf.format(Date())
    }

    fun log(section: String, level: String, message: String, detail: String = "") {
        val cleanLevel = level.uppercase(Locale.US)
        val line = buildString {
            append('[')
            append(timestamp())
            append("] [")
            append(cleanLevel)
            append("] [")
            append(section)
            append("] ")
            append(message.replace('\n', ' '))
            if (detail.isNotBlank()) {
                append("\n  DETAIL: ")
                append(detail.trim().replace("\n", "\n  "))
            }
            append('\n')
        }
        when (cleanLevel) {
            "ERROR", "FATAL" -> Log.e(TAG, "[$section] $message${if (detail.isNotBlank()) "\n$detail" else ""}")
            "WARN" -> Log.w(TAG, "[$section] $message")
            else -> Log.i(TAG, "[$section] $message")
        }
        appendToFile(FILE_EVENTS, line, rotate = true)
    }

    fun logThrowable(section: String, message: String, throwable: Throwable) {
        val sw = StringWriter()
        throwable.printStackTrace(PrintWriter(sw))
        log(section, "ERROR", "$message: ${throwable.javaClass.name}: ${throwable.message}", sw.toString())
    }

    fun writeFatalCrash(title: String, throwable: Throwable?, detail: String = "", threadName: String = ""): String {
        val ctx = appContext
        val body = buildString {
            appendLine("=== PS5 DUMP FORGE CRASH REPORT ===")
            appendLine("Time (UTC): ${timestamp()}")
            appendLine("Title: $title")
            if (threadName.isNotBlank()) appendLine("Thread: $threadName")
            if (ctx != null) {
                appendLine()
                appendLine("--- Device & App ---")
                appendLine(deviceSummary(ctx))
            }
            if (throwable != null) {
                appendLine()
                appendLine("--- Exception ---")
                val sw = StringWriter()
                throwable.printStackTrace(PrintWriter(sw))
                appendLine(sw.toString())
            }
            if (detail.isNotBlank()) {
                appendLine()
                appendLine("--- Details ---")
                appendLine(detail)
            }
            val events = readFileTail(FILE_EVENTS, 12_000)
            if (events.isNotBlank()) {
                appendLine()
                appendLine("--- Recent Events Tail ---")
                appendLine(events)
            }
        }
        Log.e(TAG, body)
        writeFile(FILE_CRASH, body)
        appendToFile(FILE_EVENTS, "[${timestamp()}] [FATAL] [crash] $title\n", rotate = true)
        return body
    }

    /** Captures Android 11+ (API 30+) historical process exit reasons, including SIGSEGV/SIGABRT/SIGSYS/OOM/ANR. */
    fun capturePreviousExitReasons(context: Context) {
        if (Build.VERSION.SDK_INT < 30) return
        try {
            val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager ?: return
            val reasons = am.getHistoricalProcessExitReasons(context.packageName, 0, 5)
            if (reasons.isEmpty()) return
            val text = buildString {
                appendLine("=== Previous Process Exit Reasons (API ${Build.VERSION.SDK_INT}) ===")
                for (info in reasons) {
                    val reasonName = exitReasonName(info.reason)
                    val whenStr = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSZ", Locale.US).apply {
                        timeZone = TimeZone.getTimeZone("UTC")
                    }.format(Date(info.timestamp))
                    appendLine("[$whenStr] reason=$reasonName(${info.reason}) status=${info.status} pid=${info.pid} importance=${info.importance} pss=${info.pss}KB rss=${info.rss}KB")
                    if (!info.description.isNullOrBlank()) {
                        appendLine("  description: ${info.description}")
                    }
                    try {
                        info.traceInputStream?.bufferedReader()?.use { reader ->
                            val trace = reader.readText().take(8000)
                            if (trace.isNotBlank()) {
                                appendLine("  trace:")
                                appendLine(trace.lines().joinToString("\n") { "    $it" })
                            }
                        }
                    } catch (_: Exception) {
                    }
                    appendLine()
                }
            }
            writeFile(FILE_PREV_EXIT, text)
            val latest = reasons.first()
            if (latest.reason == ApplicationExitInfo.REASON_CRASH ||
                latest.reason == ApplicationExitInfo.REASON_CRASH_NATIVE ||
                latest.reason == ApplicationExitInfo.REASON_ANR ||
                latest.reason == ApplicationExitInfo.REASON_LOW_MEMORY ||
                latest.reason == ApplicationExitInfo.REASON_SIGNALED
            ) {
                log(
                    "prev-exit",
                    "WARN",
                    "Previous process ended abnormally: ${exitReasonName(latest.reason)} status=${latest.status}",
                    latest.description ?: ""
                )
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to read historical process exit reasons", e)
        }
    }

    private fun exitReasonName(reason: Int): String = when (reason) {
        ApplicationExitInfo.REASON_ANR -> "ANR"
        ApplicationExitInfo.REASON_CRASH -> "CRASH_JAVA"
        ApplicationExitInfo.REASON_CRASH_NATIVE -> "CRASH_NATIVE"
        ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "DEPENDENCY_DIED"
        ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "EXCESSIVE_RESOURCE"
        ApplicationExitInfo.REASON_EXIT_SELF -> "EXIT_SELF"
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "INIT_FAILURE"
        ApplicationExitInfo.REASON_LOW_MEMORY -> "LOW_MEMORY"
        ApplicationExitInfo.REASON_OTHER -> "OTHER"
        ApplicationExitInfo.REASON_PERMISSION_CHANGE -> "PERMISSION_CHANGE"
        ApplicationExitInfo.REASON_SIGNALED -> "SIGNALED"
        ApplicationExitInfo.REASON_USER_REQUESTED -> "USER_REQUESTED"
        ApplicationExitInfo.REASON_USER_STOPPED -> "USER_STOPPED"
        else -> "UNKNOWN"
    }

    fun readCrashLatest(): String = readFileTail(FILE_CRASH, 64_000)

    fun readPreviousExit(): String = readFileTail(FILE_PREV_EXIT, 32_000)

    fun readEventsTail(maxBytes: Int = 64_000): String = readFileTail(FILE_EVENTS, maxBytes)

    /** Returns an unshown crash report if one was written after the last acknowledgement stamp. */
    fun unreadCrashReport(): String? {
        synchronized(lock) {
            val crash = internalDir?.let { File(it, FILE_CRASH) } ?: return null
            if (!crash.exists() || crash.length() == 0L) return null
            val stamp = internalDir?.let { File(it, FILE_SHOWN_STAMP) }
            val shownMod = stamp?.takeIf { it.exists() }?.readText()?.trim()?.toLongOrNull() ?: 0L
            if (crash.lastModified() <= shownMod) return null
            return try {
                crash.readText().take(64_000)
            } catch (_: Exception) {
                null
            }
        }
    }

    fun markCrashShown() {
        synchronized(lock) {
            try {
                val crash = internalDir?.let { File(it, FILE_CRASH) }
                val ts = crash?.takeIf { it.exists() }?.lastModified() ?: System.currentTimeMillis()
                internalDir?.let { File(it, FILE_SHOWN_STAMP).writeText(ts.toString()) }
            } catch (_: Exception) {
            }
        }
    }

    fun clearLogs() {
        synchronized(lock) {
            for (dir in listOfNotNull(internalDir, externalDir)) {
                for (name in listOf(FILE_EVENTS, FILE_EVENTS_PREV, FILE_CRASH, FILE_PREV_EXIT, FILE_SHOWN_STAMP)) {
                    try {
                        val f = File(dir, name)
                        if (f.exists()) f.delete()
                    } catch (_: Exception) {
                    }
                }
            }
        }
        log("diag", "INFO", "Logs cleared by user")
    }

    fun deviceSummary(context: Context): String {
        val pkgInfo = try {
            if (Build.VERSION.SDK_INT >= 33) {
                context.packageManager.getPackageInfo(context.packageName, PackageManager.PackageInfoFlags.of(0))
            } else {
                @Suppress("DEPRECATION")
                context.packageManager.getPackageInfo(context.packageName, 0)
            }
        } catch (_: Exception) {
            null
        }
        val verName = pkgInfo?.versionName ?: "unknown"
        val verCode = if (pkgInfo != null && Build.VERSION.SDK_INT >= 28) pkgInfo.longVersionCode else 0L
        val webViewVer = try {
            WebView.getCurrentWebViewPackage()?.let { "${it.packageName} ${it.versionName}" } ?: "unavailable"
        } catch (e: Exception) {
            "error: ${e.message}"
        }
        val memInfo = try {
            val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
            val mi = ActivityManager.MemoryInfo()
            am?.getMemoryInfo(mi)
            "avail=${mi.availMem / (1024 * 1024)}MB total=${mi.totalMem / (1024 * 1024)}MB lowMem=${mi.lowMemory}"
        } catch (_: Exception) {
            "unknown"
        }
        val diskInfo = try {
            val st = StatFs(context.filesDir.absolutePath)
            "avail=${st.availableBytes / (1024 * 1024)}MB total=${st.totalBytes / (1024 * 1024)}MB"
        } catch (_: Exception) {
            "unknown"
        }
        return buildString {
            appendLine("App: ${context.packageName} v$verName (code $verCode)")
            appendLine("Device: ${Build.MANUFACTURER} ${Build.MODEL} (${Build.DEVICE} / ${Build.HARDWARE})")
            appendLine("Android: ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT}, patch ${Build.VERSION.SECURITY_PATCH})")
            appendLine("ABIs: ${Build.SUPPORTED_ABIS.joinToString(", ")}")
            appendLine("WebView: $webViewVer")
            appendLine("Memory: $memInfo")
            appendLine("Internal Storage: $diskInfo")
            appendLine("Internal Log Dir: ${internalLogDirPath(context)}")
            appendLine("External Log Dir: ${externalLogDirPath(context)}")
        }.trimEnd()
    }

    fun buildReport(context: Context): String = buildString {
        appendLine("=== PS5 Dump Forge Diagnostic Bundle ===")
        appendLine("Generated (UTC): ${timestamp()}")
        appendLine()
        appendLine("--- Device & App ---")
        appendLine(deviceSummary(context))
        val crash = readCrashLatest()
        if (crash.isNotBlank()) {
            appendLine()
            appendLine("--- Latest Crash Report ---")
            appendLine(crash)
        }
        val prev = readPreviousExit()
        if (prev.isNotBlank()) {
            appendLine()
            appendLine(prev)
        }
        val events = readEventsTail(48_000)
        if (events.isNotBlank()) {
            appendLine()
            appendLine("--- Events Log Tail ---")
            appendLine(events)
        }
    }

    fun copyToClipboard(context: Context, text: String) {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        cm.setPrimaryClip(ClipData.newPlainText("PS5 Dump Forge Logs", text))
    }

    fun shareReport(activity: Activity, overrideText: String? = null) {
        val report = overrideText?.takeIf { it.isNotBlank() } ?: buildReport(activity)
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_SUBJECT, "PS5 Dump Forge Diagnostic Logs")
            putExtra(Intent.EXTRA_TEXT, report.take(250_000))
        }
        val chooser = Intent.createChooser(intent, "Share PS5 Dump Forge logs")
        chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        activity.startActivity(chooser)
    }

    private fun writeFile(name: String, content: String) {
        synchronized(lock) {
            for (dir in listOfNotNull(internalDir, externalDir)) {
                try {
                    if (!dir.exists()) dir.mkdirs()
                    File(dir, name).writeText(content)
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun appendToFile(name: String, line: String, rotate: Boolean) {
        synchronized(lock) {
            for (dir in listOfNotNull(internalDir, externalDir)) {
                try {
                    if (!dir.exists()) dir.mkdirs()
                    val file = File(dir, name)
                    if (rotate && file.exists() && file.length() > MAX_EVENTS_BYTES) {
                        val prev = File(dir, FILE_EVENTS_PREV)
                        if (prev.exists()) prev.delete()
                        file.renameTo(prev)
                    }
                    file.appendText(line)
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun readFileTail(name: String, maxBytes: Int): String {
        synchronized(lock) {
            val file = listOfNotNull(internalDir, externalDir)
                .map { File(it, name) }
                .firstOrNull { it.exists() && it.length() > 0L }
                ?: return ""
            return try {
                val len = file.length()
                if (len <= maxBytes) {
                    file.readText()
                } else {
                    file.inputStream().use { ins ->
                        ins.skip(len - maxBytes)
                        "...[truncated]...\n" + ins.readBytes().toString(Charsets.UTF_8)
                    }
                }
            } catch (e: Exception) {
                "Failed to read $name: ${e.message}"
            }
        }
    }
}
