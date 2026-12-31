package io.github.quer3q.ps5dumpforge

import android.Manifest
import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.storage.StorageManager
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.system.Os
import android.webkit.WebView
import androidx.activity.result.ActivityResult
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import app.tauri.annotation.ActivityCallback
import app.tauri.annotation.Command
import app.tauri.annotation.TauriPlugin
import app.tauri.plugin.Invoke
import app.tauri.plugin.JSArray
import app.tauri.plugin.JSObject
import app.tauri.plugin.Plugin
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

@TauriPlugin
class ForgeAndroidPlugin(private val activity: Activity) : Plugin(activity) {

    companion object {
        private const val PREFS_NAME = "forge_saf_grants"
        private const val KEY_GRANTS = "grants_json"
        private const val REQ_NOTIFICATIONS = 4102
        private const val REQ_LEGACY_STORAGE = 4103
        // Reuses detached seekable FDs per content URI to avoid leaking duplicate FDs on re-pick.
        private val detachedFds = java.util.concurrent.ConcurrentHashMap<String, Int>()
        @Volatile
        private var multicastLock: WifiManager.MulticastLock? = null
        @Volatile
        private var lifecycleRegistered = false

        @JvmStatic
        external fun nativeCancelJob(jobId: Long)

        fun cancelFromNotification(jobId: Long) {
            try {
                ForgeCrashLogger.log("job", "INFO", "Cancel tapped in notification for jobId=$jobId")
                nativeCancelJob(jobId)
            } catch (e: UnsatisfiedLinkError) {
                ForgeCrashLogger.logThrowable("job", "nativeCancelJob unavailable", e)
            }
        }
    }

    init {
        ForgeCrashLogger.init(activity)
        ForgeCrashLogger.log("plugin", "INFO", "ForgeAndroidPlugin initialized")
    }

    override fun load(webView: WebView) {
        super.load(webView)
        ForgeCrashLogger.log("plugin", "INFO", "ForgeAndroidPlugin.load webView=${webView.javaClass.simpleName}")
        activity.runOnUiThread {
            try {
                // Keep Android status/navigation bar icons crisp white on dark cobalt background.
                val darkBg = Color.parseColor("#0a0f1a")
                webView.setBackgroundColor(darkBg)
                val win = activity.window
                if (win != null) {
                    val insets = WindowCompat.getInsetsController(win, webView)
                    insets.isAppearanceLightStatusBars = false
                    insets.isAppearanceLightNavigationBars = false
                    if (Build.VERSION.SDK_INT < 35) {
                        @Suppress("DEPRECATION")
                        win.statusBarColor = darkBg
                        @Suppress("DEPRECATION")
                        win.navigationBarColor = darkBg
                    }
                }
            } catch (e: Exception) {
                ForgeCrashLogger.logThrowable("plugin", "Could not apply system bar styling", e)
            }
        }
        acquireMulticastLockAndLogNet()
        val unread = ForgeCrashLogger.unreadCrashReport()
        if (unread != null) {
            ForgeCrashLogger.log("plugin", "WARN", "Previous launch left an unread crash report; surfacing CrashActivity")
            activity.runOnUiThread {
                try {
                    val intent = Intent(activity, CrashActivity::class.java).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        putExtra(CrashActivity.EXTRA_REPORT, unread.take(200_000))
                    }
                    activity.startActivity(intent)
                } catch (e: Exception) {
                    ForgeCrashLogger.logThrowable("plugin", "Could not launch CrashActivity", e)
                }
            }
        }
    }

    private fun acquireMulticastLock(appContext: Context) {
        try {
            if (multicastLock == null) {
                val wifi = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                val lock = wifi?.createMulticastLock("forge_discovery_lock")
                lock?.setReferenceCounted(false)
                multicastLock = lock
            }
            if (multicastLock?.isHeld == false) {
                multicastLock?.acquire()
            }
        } catch (e: Exception) {
            ForgeCrashLogger.logThrowable("net", "Could not acquire MulticastLock", e)
        }
    }

    private fun releaseMulticastLock() {
        try {
            if (multicastLock?.isHeld == true) {
                multicastLock?.release()
            }
        } catch (e: Exception) {
            ForgeCrashLogger.logThrowable("net", "Could not release MulticastLock", e)
        }
    }

    private fun acquireMulticastLockAndLogNet() {
        val appContext = activity.applicationContext
        acquireMulticastLock(appContext)
        if (!lifecycleRegistered) {
            lifecycleRegistered = true
            activity.application.registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
                override fun onActivityResumed(a: Activity) {
                    if (a is MainActivity) acquireMulticastLock(a.applicationContext)
                }
                override fun onActivityPaused(a: Activity) {
                    if (a is MainActivity) releaseMulticastLock()
                }
                override fun onActivityCreated(a: Activity, savedInstanceState: Bundle?) {}
                override fun onActivityStarted(a: Activity) {}
                override fun onActivityStopped(a: Activity) {}
                override fun onActivitySaveInstanceState(a: Activity, outState: Bundle) {}
                override fun onActivityDestroyed(a: Activity) {}
            })
        }
        try {
            val cm = activity.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            val vpnActive = if (cm != null) {
                cm.allNetworks.any { n ->
                    cm.getNetworkCapabilities(n)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
                }
            } else {
                false
            }
            val addrs = mutableListOf<String>()
            val ifaces = java.net.NetworkInterface.getNetworkInterfaces()
            while (ifaces != null && ifaces.hasMoreElements()) {
                val nif = ifaces.nextElement()
                if (!nif.isUp || nif.isLoopback) continue
                val ips = nif.inetAddresses
                while (ips.hasMoreElements()) {
                    val ip = ips.nextElement()
                    if (ip is java.net.Inet4Address) {
                        addrs.add("${nif.name}=${ip.hostAddress}")
                    }
                }
            }
            ForgeCrashLogger.log("net", "INFO", "vpnActive=$vpnActive ifaces=[${addrs.joinToString(", ")}]")
        } catch (e: Exception) {
            ForgeCrashLogger.logThrowable("net", "Could not inspect network interfaces", e)
        }
    }

    @Command
    fun getStorageInfo(invoke: Invoke) {
        val ret = JSObject()
        val extDirs = JSArray()
        val filesDirs = activity.getExternalFilesDirs(null)
        var primaryExternalFiles = ""
        for ((idx, d) in filesDirs.withIndex()) {
            if (d != null) {
                if (!d.exists()) d.mkdirs()
                extDirs.put(d.absolutePath)
                if (idx == 0) primaryExternalFiles = d.absolutePath
            }
        }
        ret.put("internalPath", activity.filesDir.absolutePath)
        ret.put("primaryExternalFiles", primaryExternalFiles)
        ret.put("externalFilesDirs", extDirs)
        ret.put("primaryStorage", Environment.getExternalStorageDirectory().absolutePath)
        ret.put("removableVolumes", removableVolumePaths())
        ret.put("safGrants", loadGrantsJs())
        ret.put("notificationsGranted", hasNotificationPermission())
        ret.put("allFilesGranted", hasAllFilesAccess())
        ret.put("apiLevel", Build.VERSION.SDK_INT)
        ret.put("deviceModel", "${Build.MANUFACTURER} ${Build.MODEL}".trim())
        invoke.resolve(ret)
    }

    @Command
    fun requestAllFilesAccess(invoke: Invoke) {
        if (hasAllFilesAccess()) {
            invoke.resolve(JSObject().put("granted", true).put("opened", false))
            return
        }
        if (Build.VERSION.SDK_INT >= 30) {
            val pkgUri = Uri.parse("package:${activity.packageName}")
            val candidates = listOf(
                Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, pkgUri),
                Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION),
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, pkgUri)
            )
            var opened = false
            for (intent in candidates) {
                try {
                    intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    activity.startActivity(intent)
                    opened = true
                    ForgeCrashLogger.log("perm", "INFO", "Opened All Files Access settings: ${intent.action}")
                    break
                } catch (e: Exception) {
                    ForgeCrashLogger.logThrowable("perm", "Intent ${intent.action} failed", e)
                }
            }
            invoke.resolve(JSObject().put("granted", hasAllFilesAccess()).put("opened", opened))
        } else {
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(
                    Manifest.permission.READ_EXTERNAL_STORAGE,
                    Manifest.permission.WRITE_EXTERNAL_STORAGE
                ),
                REQ_LEGACY_STORAGE
            )
            invoke.resolve(JSObject().put("granted", hasAllFilesAccess()).put("opened", true))
        }
    }

    @Command
    fun pickFolder(invoke: Invoke) {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
            )
        }
        try {
            startActivityForResult(invoke, intent, "onFolderPicked")
        } catch (e: Exception) {
            invoke.reject("Could not open Android folder picker: ${e.message}")
        }
    }

    @ActivityCallback
    private fun onFolderPicked(invoke: Invoke, result: ActivityResult) {
        if (result.resultCode != Activity.RESULT_OK) {
            val ret = JSObject()
            ret.put("cancelled", true)
            invoke.resolve(ret)
            return
        }
        val uri = result.data?.data
        if (uri == null) {
            invoke.reject("No folder selected")
            return
        }
        val modeFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        var persisted = false
        try {
            activity.contentResolver.takePersistableUriPermission(uri, modeFlags)
            persisted = true
        } catch (_: SecurityException) {
            try {
                activity.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                persisted = true
            } catch (_: SecurityException) {
                persisted = false
            }
        }
        val resolvedPath = resolveTreeUriPath(uri)
        val displayName = uriDisplayName(uri) ?: resolvedPath?.substringAfterLast('/') ?: uri.toString()
        saveGrant(uri.toString(), displayName, resolvedPath)

        val ret = JSObject()
        ret.put("cancelled", false)
        ret.put("uri", uri.toString())
        ret.put("name", displayName)
        ret.put("path", resolvedPath ?: "")
        ret.put("persisted", persisted)
        ret.put("directAccess", resolvedPath != null && File(resolvedPath).canRead())
        invoke.resolve(ret)
    }

    @Command
    fun pickFile(invoke: Invoke) {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
            )
        }
        try {
            startActivityForResult(invoke, intent, "onFilePicked")
        } catch (e: Exception) {
            invoke.reject("Could not open Android file picker: ${e.message}")
        }
    }

    @ActivityCallback
    private fun onFilePicked(invoke: Invoke, result: ActivityResult) {
        if (result.resultCode != Activity.RESULT_OK) {
            val ret = JSObject()
            ret.put("cancelled", true)
            invoke.resolve(ret)
            return
        }
        val uri = result.data?.data
        if (uri == null) {
            invoke.reject("No file selected")
            return
        }
        try {
            activity.contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION
            )
        } catch (_: SecurityException) {
            // Provider did not grant persistable permission; temporary grant still applies.
        }
        val resolvedPath = resolveDocumentUriPath(uri) ?: queryDataColumn(uri)
        val displayName = queryDisplayName(uri) ?: resolvedPath?.substringAfterLast('/') ?: "file"
        val size = queryFileSize(uri)
        var finalPath = resolvedPath
        var isFd = false
        if (finalPath == null || !File(finalPath).canRead()) {
            // Open a seekable ParcelFileDescriptor so Rust can stream/seek large files without copying into RAM.
            val uriKey = uri.toString()
            val fd: Int
            val cachedFd = detachedFds[uriKey]
            if (cachedFd != null && File("/proc/self/fd/$cachedFd").canRead()) {
                fd = cachedFd
            } else {
                try {
                    val pfd = activity.contentResolver.openFileDescriptor(uri, "r")
                    if (pfd == null) {
                        invoke.reject("Cannot open selected file via SAF")
                        return
                    }
                    fd = pfd.detachFd()
                    detachedFds[uriKey] = fd
                } catch (e: Exception) {
                    ForgeCrashLogger.logThrowable("saf", "openFileDescriptor failed for $uriKey", e)
                    invoke.reject("Cannot read selected file via SAF: ${e.message}")
                    return
                }
            }
            // Prefer the kernel symlink target if it resolves to a real readable file path (preserves name & extension).
            val target = try {
                Os.readlink("/proc/self/fd/$fd")
            } catch (_: Exception) {
                ""
            }
            if (target.startsWith("/") && !target.startsWith("/proc/") && File(target).canRead()) {
                finalPath = target
                isFd = false
                ForgeCrashLogger.log("saf", "INFO", "Resolved SAF fd to real path: $target")
            } else {
                // Expose a named symlink preserving the original filename & extension (e.g. .fpkg/.pkg/.exfat)
                // so zero bytes are copied AND Rust recognizes the file format immediately.
                val linkPath = makeNamedFdLink(fd, displayName)
                finalPath = linkPath ?: "/proc/self/fd/$fd"
                isFd = true
                ForgeCrashLogger.log("saf", "INFO", "Exposed SAF fd via named link: $finalPath (name=$displayName)")
            }
        } else {
            ForgeCrashLogger.log("saf", "INFO", "Resolved SAF URI directly: $finalPath")
        }
        val ret = JSObject()
        ret.put("cancelled", false)
        ret.put("uri", uri.toString())
        ret.put("name", displayName)
        ret.put("path", finalPath ?: "")
        ret.put("size", size)
        ret.put("isFd", isFd)
        invoke.resolve(ret)
    }

    private fun makeNamedFdLink(fd: Int, displayName: String): String? {
        return try {
            val safeName = displayName.replace(Regex("[/\\\\\\x00]"), "_").ifBlank { "source_file" }
            val dir = File(activity.cacheDir, "saf-links").apply { mkdirs() }
            val link = File(dir, safeName)
            if (link.exists() || isSymlink(link)) {
                link.delete()
            }
            Os.symlink("/proc/self/fd/$fd", link.absolutePath)
            link.absolutePath
        } catch (e: Exception) {
            ForgeCrashLogger.logThrowable("saf", "Failed to create named symlink for fd=$fd ($displayName)", e)
            null
        }
    }

    private fun isSymlink(file: File): Boolean {
        return try {
            val st = Os.lstat(file.absolutePath)
            (st.st_mode and 0xF000) == 0xA000
        } catch (_: Exception) {
            false
        }
    }

    @Command
    fun forgetSafUri(invoke: Invoke) {
        val uriStr = invoke.getArgs().getString("uri", "") ?: ""
        if (uriStr.isNotEmpty()) {
            try {
                val uri = Uri.parse(uriStr)
                activity.contentResolver.releasePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                )
            } catch (_: Exception) {
            }
            removeGrant(uriStr)
        }
        val ret = JSObject()
        ret.put("ok", true)
        invoke.resolve(ret)
    }

    @Command
    fun openAppSettings(invoke: Invoke) {
        try {
            val intent = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", activity.packageName, null)
            )
            activity.startActivity(intent)
            invoke.resolve(JSObject().put("ok", true))
        } catch (e: Exception) {
            invoke.reject("Could not open app settings: ${e.message}")
        }
    }

    @Command
    fun requestNotifications(invoke: Invoke) {
        if (Build.VERSION.SDK_INT >= 33 && !hasNotificationPermission()) {
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQ_NOTIFICATIONS
            )
        }
        invoke.resolve(JSObject().put("granted", hasNotificationPermission()))
    }

    @Command
    fun openUrl(invoke: Invoke) {
        val url = invoke.getArgs().getString("url", "") ?: ""
        if (!url.startsWith("https://") && !url.startsWith("http://")) {
            invoke.reject("Only http/https URLs are permitted")
            return
        }
        try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(intent)
            invoke.resolve(JSObject().put("ok", true))
        } catch (e: Exception) {
            invoke.reject("Could not open URL: ${e.message}")
        }
    }

    @Command
    fun revealPath(invoke: Invoke) {
        val raw = invoke.getArgs().getString("path", "") ?: ""
        try {
            val file = File(raw)
            if (!file.exists()) {
                invoke.reject("Path does not exist: $raw")
                return
            }
            val dir = if (file.isDirectory) file else (file.parentFile ?: file)
            val candidates = ArrayList<Pair<String, Intent>>()
            val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or
                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                Intent.FLAG_ACTIVITY_NEW_TASK
            val docUri = folderUri(dir)
            if (docUri != null) {
                candidates.add("documents-view" to Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(docUri, DocumentsContract.Document.MIME_TYPE_DIR)
                    addFlags(flags)
                })
                val docId = try { DocumentsContract.getDocumentId(docUri) } catch (_: Exception) { null }
                if (docId != null) {
                    val treeUri = DocumentsContract.buildTreeDocumentUri(
                        "com.android.externalstorage.documents", docId
                    )
                    candidates.add("documents-tree-view" to Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(treeUri, DocumentsContract.Document.MIME_TYPE_DIR)
                        addFlags(flags)
                    })
                    candidates.add("documents-picker" to Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                        putExtra(DocumentsContract.EXTRA_INITIAL_URI, treeUri)
                        addFlags(flags)
                    })
                }
            }
            val errors = ArrayList<String>()
            for ((name, intent) in candidates) {
                try {
                    if (activity.packageManager.queryIntentActivities(intent, 0).isEmpty()) {
                        errors.add("$name: no handler")
                        continue
                    }
                    activity.startActivity(intent)
                    ForgeCrashLogger.log("reveal", "INFO", "Opened folder via $name", dir.absolutePath)
                    invoke.resolve(JSObject().put("ok", true).put("path", dir.absolutePath).put("method", name))
                    return
                } catch (e: Exception) {
                    errors.add("$name: ${e.javaClass.simpleName}: ${e.message}")
                    ForgeCrashLogger.logThrowable("reveal", "$name failed", e)
                }
            }
            throw IllegalStateException(
                errors.joinToString("; ").ifEmpty { "no compatible file manager (folderUri=${docUri})" }
            )
        } catch (e: Exception) {
            ForgeCrashLogger.logThrowable("reveal", "Could not open folder: $raw", e)
            invoke.reject("Could not open folder: ${e.message}")
        }
    }

    private fun folderUri(dir: File): Uri? {
        val path = dir.absolutePath
        val primary = Environment.getExternalStorageDirectory().absolutePath
        var volumeId: String? = null
        if (path == primary || path.startsWith("$primary/")) {
            volumeId = "primary"
        } else {
            val sm = activity.getSystemService(Context.STORAGE_SERVICE) as? StorageManager
            sm?.storageVolumes?.forEach { vol ->
                val root = vol.directory?.absolutePath
                if (root != null && (path == root || path.startsWith("$root/"))) {
                    val uuid = vol.uuid
                    if (!uuid.isNullOrEmpty()) volumeId = uuid
                }
            }
            if (volumeId == null) {
                val root = File("/storage").listFiles()?.firstOrNull { p ->
                    p.isDirectory && p.name != "emulated" && p.name != "self" &&
                        (path == p.absolutePath || path.startsWith(p.absolutePath + "/"))
                }
                if (root != null) volumeId = root.name
            }
        }
        val id = volumeId ?: return null
        val rootPath = if (id == "primary") primary else "/storage/$id"
        val rel = if (path == rootPath) "" else path.removePrefix(rootPath).trimStart('/')
        val docId = if (rel.isEmpty()) id else "$id:$rel"
        return DocumentsContract.buildDocumentUri("com.android.externalstorage.documents", docId)
    }

    @Command
    fun jobStarted(invoke: Invoke) {
        val args = invoke.getArgs()
        val jobId = args.optLong("jobId", 0L)
        val title = args.getString("title", "PS5 Dump Forge") ?: "PS5 Dump Forge"
        ForgeJobService.start(activity, jobId, title)
        invoke.resolve(JSObject().put("ok", true))
    }

    @Command
    fun jobProgress(invoke: Invoke) {
        val args = invoke.getArgs()
        val jobId = args.optLong("jobId", 0L)
        val title = args.getString("title", "PS5 Dump Forge") ?: "PS5 Dump Forge"
        val stage = args.getString("stage", "") ?: ""
        val done = args.optLong("done", 0L)
        val total = args.optLong("total", 0L)
        ForgeJobService.update(activity, jobId, title, stage, done, total)
        invoke.resolve(JSObject().put("ok", true))
    }

    @Command
    fun jobFinished(invoke: Invoke) {
        val args = invoke.getArgs()
        val jobId = args.optLong("jobId", 0L)
        val title = args.getString("title", "PS5 Dump Forge") ?: "PS5 Dump Forge"
        val ok = args.getBoolean("ok", false)
        val detail = args.getString("detail", "") ?: ""
        ForgeJobService.finish(activity, jobId, title, ok, detail)
        invoke.resolve(JSObject().put("ok", true))
    }

    @Command
    fun diagReadLogs(invoke: Invoke) {
        val ret = JSObject()
        ret.put("internalLogDir", ForgeCrashLogger.internalLogDirPath(activity))
        ret.put("externalLogDir", ForgeCrashLogger.externalLogDirPath(activity))
        ret.put("deviceSummary", ForgeCrashLogger.deviceSummary(activity))
        ret.put("crashLatest", ForgeCrashLogger.readCrashLatest())
        ret.put("previousExit", ForgeCrashLogger.readPreviousExit())
        ret.put("eventsTail", ForgeCrashLogger.readEventsTail(48_000))
        ret.put("report", ForgeCrashLogger.buildReport(activity))
        invoke.resolve(ret)
    }

    @Command
    fun diagWriteEvent(invoke: Invoke) {
        val args = invoke.getArgs()
        val section = args.getString("section", "ui") ?: "ui"
        val level = args.getString("level", "INFO") ?: "INFO"
        val message = args.getString("message", "") ?: ""
        val detail = args.getString("detail", "") ?: ""
        if (message.isNotEmpty()) {
            ForgeCrashLogger.log(section, level, message, detail)
        }
        invoke.resolve(JSObject().put("ok", true))
    }

    @Command
    fun diagClearLogs(invoke: Invoke) {
        ForgeCrashLogger.clearLogs()
        invoke.resolve(JSObject().put("ok", true))
    }

    @Command
    fun diagShareLogs(invoke: Invoke) {
        try {
            ForgeCrashLogger.shareReport(activity)
            invoke.resolve(JSObject().put("ok", true))
        } catch (e: Exception) {
            ForgeCrashLogger.logThrowable("diag", "Share logs failed", e)
            invoke.reject("Could not share logs: ${e.message}")
        }
    }

    @Command
    fun showFatalCrash(invoke: Invoke) {
        val args = invoke.getArgs()
        val title = args.getString("title", "Fatal error") ?: "Fatal error"
        val detail = args.getString("detail", "") ?: ""
        val report = ForgeCrashLogger.writeFatalCrash(title = title, throwable = null, detail = detail, threadName = "rust")
        activity.runOnUiThread {
            try {
                ForgeCrashLogger.markCrashShown()
                val intent = Intent(activity, CrashActivity::class.java).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
                    putExtra(CrashActivity.EXTRA_REPORT, report.take(200_000))
                }
                activity.startActivity(intent)
            } catch (e: Exception) {
                ForgeCrashLogger.logThrowable("diag", "Could not start CrashActivity", e)
            }
        }
        invoke.resolve(JSObject().put("ok", true))
    }

    private fun hasAllFilesAccess(): Boolean {
        return if (Build.VERSION.SDK_INT >= 30) {
            Environment.isExternalStorageManager()
        } else {
            ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.READ_EXTERNAL_STORAGE
            ) == PackageManager.PERMISSION_GRANTED &&
                ContextCompat.checkSelfPermission(
                    activity,
                    Manifest.permission.WRITE_EXTERNAL_STORAGE
                ) == PackageManager.PERMISSION_GRANTED
        }
    }

    private fun hasNotificationPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= 33) {
            ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    private fun removableVolumePaths(): JSArray {
        val arr = JSArray()
        val seen = HashSet<String>()
        val sm = activity.getSystemService(Context.STORAGE_SERVICE) as? StorageManager
        if (sm != null) {
            for (vol in sm.storageVolumes) {
                if (vol.isRemovable) {
                    val dirPath = if (Build.VERSION.SDK_INT >= 30) {
                        vol.directory?.absolutePath
                    } else {
                        val uuid = vol.uuid
                        if (!uuid.isNullOrEmpty()) "/storage/$uuid" else null
                    }
                    if (!dirPath.isNullOrEmpty() && seen.add(dirPath) && File(dirPath).exists()) {
                        arr.put(dirPath)
                    }
                }
            }
        }
        val storageDir = File("/storage")
        storageDir.listFiles()?.forEach { child ->
            if (child.isDirectory && child.name != "emulated" && child.name != "self") {
                if (seen.add(child.absolutePath)) {
                    arr.put(child.absolutePath)
                }
            }
        }
        return arr
    }

    private fun resolveTreeUriPath(uri: Uri): String? {
        return try {
            val docId = DocumentsContract.getTreeDocumentId(uri)
            resolveDocId(uri.authority, docId)
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveDocumentUriPath(uri: Uri): String? {
        return try {
            if (DocumentsContract.isDocumentUri(activity, uri)) {
                val docId = DocumentsContract.getDocumentId(uri)
                resolveDocId(uri.authority, docId)
            } else if ("file" == uri.scheme) {
                uri.path
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveDocId(authority: String?, docId: String): String? {
        if (authority == "com.android.externalstorage.documents") {
            val parts = docId.split(":", limit = 2)
            val vol = parts[0]
            val rel = if (parts.size > 1) parts[1] else ""
            val base = if (vol.equals("primary", ignoreCase = true)) {
                Environment.getExternalStorageDirectory().absolutePath
            } else {
                findVolumePath(vol) ?: "/storage/$vol"
            }
            return if (rel.isEmpty()) base else "$base/$rel"
        }
        if (authority == "com.android.providers.downloads.documents") {
            if (docId.startsWith("raw:")) {
                return docId.removePrefix("raw:")
            }
            val numId = when {
                docId.startsWith("msf:") -> docId.removePrefix("msf:").toLongOrNull()
                else -> docId.toLongOrNull()
            }
            if (numId != null && Build.VERSION.SDK_INT >= 29) {
                val dlUri = Uri.withAppendedPath(MediaStore.Downloads.EXTERNAL_CONTENT_URI, numId.toString())
                queryDataColumn(dlUri)?.let { return it }
            }
            if (numId != null) {
                val legacyUri = Uri.parse("content://downloads/public_downloads/$numId")
                queryDataColumn(legacyUri)?.let { return it }
            }
        }
        if (authority == "com.android.providers.media.documents") {
            val parts = docId.split(":", limit = 2)
            if (parts.size == 2) {
                val baseUri = when (parts[0]) {
                    "image" -> MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                    "video" -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                    "audio" -> MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
                    else -> MediaStore.Files.getContentUri("external")
                }
                val id = parts[1]
                try {
                    activity.contentResolver.query(
                        baseUri,
                        arrayOf(MediaStore.MediaColumns.DATA),
                        "_id=?",
                        arrayOf(id),
                        null
                    )?.use { c ->
                        if (c.moveToFirst()) {
                            val path = c.getString(0)
                            if (!path.isNullOrBlank()) return path
                        }
                    }
                } catch (_: Exception) {
                }
            }
        }
        return null
    }

    private fun queryDataColumn(uri: Uri): String? {
        return try {
            activity.contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.DATA), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val path = c.getString(0)
                    if (!path.isNullOrBlank()) path else null
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun findVolumePath(uuid: String): String? {
        val sm = activity.getSystemService(Context.STORAGE_SERVICE) as? StorageManager ?: return null
        if (Build.VERSION.SDK_INT >= 30) {
            for (vol in sm.storageVolumes) {
                if (vol.uuid != null && vol.uuid.equals(uuid, ignoreCase = true)) {
                    return vol.directory?.absolutePath
                }
            }
        }
        val candidate = File("/storage/$uuid")
        return if (candidate.exists()) candidate.absolutePath else null
    }

    private fun uriDisplayName(uri: Uri): String? {
        return try {
            val docId = DocumentsContract.getTreeDocumentId(uri)
            val parts = docId.split(":", limit = 2)
            val rel = if (parts.size > 1) parts[1].trimEnd('/') else ""
            if (rel.isNotEmpty()) rel.substringAfterLast('/') else parts[0]
        } catch (_: Exception) {
            null
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            activity.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun queryFileSize(uri: Uri): Long {
        return try {
            activity.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) else 0L
            } ?: 0L
        } catch (_: Exception) {
            0L
        }
    }

    private fun prefs() = activity.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    private fun loadGrantsJson(): JSONArray {
        val raw = prefs().getString(KEY_GRANTS, "[]") ?: "[]"
        return try {
            JSONArray(raw)
        } catch (_: Exception) {
            JSONArray()
        }
    }

    private fun loadGrantsJs(): JSArray {
        val arr = JSArray()
        val stored = loadGrantsJson()
        val activeUris = activity.contentResolver.persistedUriPermissions.map { it.uri.toString() }.toSet()
        for (i in 0 until stored.length()) {
            val obj = stored.optJSONObject(i) ?: continue
            val uri = obj.optString("uri")
            if (uri.isEmpty()) continue
            val js = JSObject()
            js.put("uri", uri)
            js.put("name", obj.optString("name", uri))
            js.put("path", obj.optString("path", ""))
            js.put("persisted", activeUris.contains(uri))
            arr.put(js)
        }
        return arr
    }

    private fun saveGrant(uri: String, name: String, path: String?) {
        val current = loadGrantsJson()
        val next = JSONArray()
        for (i in 0 until current.length()) {
            val obj = current.optJSONObject(i) ?: continue
            if (obj.optString("uri") != uri) next.put(obj)
        }
        next.put(
            JSONObject().apply {
                put("uri", uri)
                put("name", name)
                put("path", path ?: "")
            }
        )
        prefs().edit().putString(KEY_GRANTS, next.toString()).apply()
    }

    private fun removeGrant(uri: String) {
        val current = loadGrantsJson()
        val next = JSONArray()
        for (i in 0 until current.length()) {
            val obj = current.optJSONObject(i) ?: continue
            if (obj.optString("uri") != uri) next.put(obj)
        }
        prefs().edit().putString(KEY_GRANTS, next.toString()).apply()
    }
}
