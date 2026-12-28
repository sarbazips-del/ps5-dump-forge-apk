package io.github.quer3q.ps5dumpforge

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.os.Bundle
import android.view.Gravity
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast

/**
 * Pure-native Android crash screen (zero dependency on Rust or WebView).
 * Displayed automatically when a fatal crash happens during launch or runtime,
 * letting the user inspect, copy, or share the full diagnostic report right on device.
 */
class CrashActivity : Activity() {

    companion object {
        const val EXTRA_REPORT = "forge_crash_report"
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val report = intent?.getStringExtra(EXTRA_REPORT)?.takeIf { it.isNotBlank() }
            ?: ForgeCrashLogger.readCrashLatest().takeIf { it.isNotBlank() }
            ?: ForgeCrashLogger.buildReport(this)

        ForgeCrashLogger.markCrashShown()

        val density = resources.displayMetrics.density
        fun dp(v: Int): Int = (v * density).toInt()

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.parseColor("#0e0e15"))
            setPadding(dp(16), dp(24), dp(16), dp(16))
        }

        val header = TextView(this).apply {
            text = "PS5 Dump Forge — Crash Report"
            setTextColor(Color.parseColor("#ff6b6b"))
            textSize = 19f
            setTypeface(typeface, Typeface.BOLD)
            setPadding(0, 0, 0, dp(6))
        }
        root.addView(header)

        val pathHint = TextView(this).apply {
            val ext = ForgeCrashLogger.externalLogDirPath(this@CrashActivity)
            text = "Saved to:\n$ext/crash-latest.log"
            setTextColor(Color.parseColor("#9aa3b8"))
            textSize = 12f
            setPadding(0, 0, 0, dp(10))
        }
        root.addView(pathHint)

        val btnRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(10))
        }

        fun makeBtn(label: String, bgHex: String, onClick: () -> Unit): Button {
            return Button(this).apply {
                text = label
                setTextColor(Color.WHITE)
                setBackgroundColor(Color.parseColor(bgHex))
                setOnClickListener { onClick() }
                layoutParams = LinearLayout.LayoutParams(
                    0,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    1f
                ).apply {
                    marginEnd = dp(6)
                }
            }
        }

        btnRow.addView(makeBtn("Copy", "#28304a") {
            ForgeCrashLogger.copyToClipboard(this, report)
            Toast.makeText(this, "Crash report copied", Toast.LENGTH_SHORT).show()
        })
        btnRow.addView(makeBtn("Share", "#2563eb") {
            try {
                ForgeCrashLogger.shareReport(this, report)
            } catch (e: Exception) {
                Toast.makeText(this, "Share failed: ${e.message}", Toast.LENGTH_SHORT).show()
            }
        })
        btnRow.addView(makeBtn("Retry", "#1f7a4c") {
            val launch = packageManager.getLaunchIntentForPackage(packageName)
            if (launch != null) {
                launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
                startActivity(launch)
            }
            finish()
        })
        root.addView(btnRow)

        val scroll = ScrollView(this).apply {
            setBackgroundColor(Color.parseColor("#161a26"))
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                0,
                1f
            )
        }
        val body = TextView(this).apply {
            text = report
            setTextColor(Color.parseColor("#e5e9f5"))
            typeface = Typeface.MONOSPACE
            textSize = 11.5f
            setTextIsSelectable(true)
            setPadding(dp(12), dp(12), dp(12), dp(12))
        }
        scroll.addView(body)
        root.addView(scroll)

        setContentView(root)
    }
}
