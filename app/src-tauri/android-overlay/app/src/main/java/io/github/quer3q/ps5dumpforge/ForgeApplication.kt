package io.github.quer3q.ps5dumpforge

import android.app.Application
import android.content.Intent
import android.os.Process
import android.system.Os
import android.util.Log
import kotlin.system.exitProcess

/**
 * Custom Application class that runs BEFORE MainActivity, Rust native library loading, and WebView.
 * Guarantees that startup breadcrumbs, Java/Kotlin crashes, and Android 11+ native exit reasons
 * are captured to persistent storage even if the app crashes during the very first millisecond.
 */
class ForgeApplication : Application() {

    override fun onCreate() {
        super.onCreate()
        ForgeCrashLogger.init(this)

        // Expose writable log directories to Rust before libps5_dump_forge_gui_lib.so starts.
        try {
            val intDir = ForgeCrashLogger.internalLogDirPath(this)
            if (intDir.isNotEmpty()) Os.setenv("FORGE_LOG_DIR", intDir, true)
            val extDir = ForgeCrashLogger.externalLogDirPath(this)
            if (extDir.isNotEmpty()) Os.setenv("FORGE_EXT_LOG_DIR", extDir, true)
        } catch (e: Exception) {
            Log.w(ForgeCrashLogger.TAG, "Could not set FORGE_LOG_DIR env vars", e)
        }

        ForgeCrashLogger.capturePreviousExitReasons(this)
        ForgeCrashLogger.log(
            "app",
            "INFO",
            "ForgeApplication.onCreate",
            ForgeCrashLogger.deviceSummary(this)
        )

        val previousHandler = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, throwable ->
            try {
                val report = ForgeCrashLogger.writeFatalCrash(
                    title = "Uncaught ${throwable.javaClass.simpleName}: ${throwable.message ?: "no message"}",
                    throwable = throwable,
                    threadName = thread.name
                )
                ForgeCrashLogger.markCrashShown()
                val intent = Intent(this, CrashActivity::class.java).apply {
                    addFlags(
                        Intent.FLAG_ACTIVITY_NEW_TASK or
                            Intent.FLAG_ACTIVITY_CLEAR_TASK or
                            Intent.FLAG_ACTIVITY_NO_ANIMATION
                    )
                    putExtra(CrashActivity.EXTRA_REPORT, report.take(200_000))
                }
                startActivity(intent)
                Thread.sleep(250)
            } catch (e: Throwable) {
                Log.e(ForgeCrashLogger.TAG, "Error inside uncaught exception handler", e)
                previousHandler?.uncaughtException(thread, throwable)
            } finally {
                Process.killProcess(Process.myPid())
                exitProcess(10)
            }
        }
    }
}
