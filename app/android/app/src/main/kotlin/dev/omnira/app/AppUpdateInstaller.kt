package dev.omnira.app

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.ContextCompat
import androidx.core.content.IntentCompat
import androidx.core.content.pm.PackageInfoCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

private const val READER = "dev.omnira.app"
private const val MAX_APK_BYTES = 256L * 1024 * 1024

/** Rust supplies the private basename and signed SHA-256 together. Bind the
 * bytes written into this session, even if the cache changed after review. */
internal class ReviewedApk private constructor(val name: String, private val digest: ByteArray) {
    companion object {
        private val fileName = Regex("""omnira-update-[A-Za-z0-9_-]{6,64}-([0-9a-f]{64})\.apk""")

        fun parse(name: String): ReviewedApk? {
            val hex = fileName.matchEntire(name)?.groupValues?.get(1) ?: return null
            val digest = ByteArray(32) { i -> hex.substring(i * 2, i * 2 + 2).toInt(16).toByte() }
            return ReviewedApk(name, digest)
        }
    }

    fun stage(input: InputStream, output: OutputStream, size: Long, cancelled: () -> Boolean): Boolean {
        if (size !in 1L..MAX_APK_BYTES) return false
        val sha = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(64 * 1024)
        var remaining = size
        while (remaining > 0) {
            if (cancelled()) return false
            val count = input.read(buffer, 0, minOf(remaining, buffer.size.toLong()).toInt())
            if (count <= 0) return false
            sha.update(buffer, 0, count)
            output.write(buffer, 0, count)
            remaining -= count
        }
        return !cancelled() && input.read() == -1 && MessageDigest.isEqual(digest, sha.digest())
    }
}

internal data class UpdateIdentity<T>(
    val name: String,
    val version: String?,
    val build: Long,
    val signers: Set<T>,
) {
    fun accepts(next: UpdateIdentity<T>, reviewed: String): Boolean =
        name == READER && next.name == name && reviewed.isNotBlank() &&
            next.version == reviewed && next.build > build &&
            signers.isNotEmpty() && next.signers == signers
}

internal fun updatePermissionUri(packageName: String, active: Boolean, busy: Boolean): String? =
    if (active && !busy && packageName == READER) "package:$READER" else null

internal fun canRequestInstallPermission(
    packageName: String,
    sdkInt: Int,
    canRequest: Boolean,
): Boolean? = if (packageName == READER) sdkInt < 26 || canRequest else null

/** A single package-scoped callback can open one system consent prompt.
 * PackageInstaller already owns the bytes. No URI permissions are needed. */
internal class UpdateConsent(private val session: Int) {
    val action = "$READER.update.${UUID.randomUUID()}"
    private var consumed = false

    fun accepts(targetSession: Int, flags: Int, hasClip: Boolean): Boolean {
        val grants = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
        return targetSession == session && !hasClip && flags and grants == 0
    }

    fun receive(
        receivedAction: String?, receivedSession: Int, status: Int, active: () -> Boolean,
        launch: () -> Boolean, finish: (String?) -> Unit,
    ) {
        if (consumed || receivedAction != action || receivedSession != session) return
        consumed = true
        val failure = try {
            when {
                !active() -> "cancelled"
                status != PackageInstaller.STATUS_PENDING_USER_ACTION -> "installer"
                launch() -> null
                else -> "installer"
            }
        } catch (_: Exception) {
            "installer"
        }
        finish(failure)
    }
}

/** The engine has already authenticated the release and pinned the exact APK.
 * Only a foreground user action may hand that file to Android's installer. */
internal class AppUpdateInstaller(
    private val activity: Activity,
    private val active: () -> Boolean,
) {
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val packages = activity.packageManager
    private val installer get() = packages.packageInstaller
    private var pending: Request? = null

    private class Request(val id: String, val result: MethodChannel.Result) {
        @Volatile var cancelled = false
        var session: Int? = null
        var receiver: BroadcastReceiver? = null
        var callback: PendingIntent? = null
        var timeout: Runnable? = null
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "appVersion" -> {
                    // The synthetic probe applications cannot initiate app updates.
                    if (activity.packageName != READER) return result.error("unsupported", null, null)
                    result.success(packages.getPackageInfo(READER, 0).versionName)
                }
                "canInstallAppUpdate" -> {
                    val allowed = canRequestInstallPermission(
                        activity.packageName,
                        Build.VERSION.SDK_INT,
                        Build.VERSION.SDK_INT < 26 || packages.canRequestPackageInstalls(),
                    ) ?: return result.error("unsupported", null, null)
                    result.success(allowed)
                }
                "cancelAppUpdate" -> {
                    cancel(call.arguments as? String ?: return result.error("argument", null, null))
                    result.success(null)
                }
                "appUpdatePermission" -> {
                    val uri = updatePermissionUri(activity.packageName, active(), pending != null)
                        ?: return result.error("cancelled", null, null)
                    if (Build.VERSION.SDK_INT >= 26 && !packages.canRequestPackageInstalls()) {
                        activity.startActivity(
                            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse(uri)),
                        )
                    }
                    result.success(null)
                }
                "installAppUpdate" -> {
                    if (!active() || activity.packageName != READER) return result.error("cancelled", null, null)
                    if (pending != null) return result.error("busy", null, null)
                    val id = call.argument<String>("id")
                    val apk = call.argument<String>("file")?.let { ReviewedApk.parse(it) }
                    val version = call.argument<String>("version")
                    if (id == null || !id.matches(Regex("[a-f0-9]{32}")) || apk == null ||
                        version.isNullOrBlank() || version.length > 128
                    ) {
                        return result.error("signature", null, null)
                    }
                    val request = Request(id, result)
                    pending = request
                    worker.execute { prepare(request, apk, version) }
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            result.error("unsupported", null, null)
        }
    }

    private fun PackageInfo.identity(): UpdateIdentity<Signature> {
        val signedBy = if (Build.VERSION.SDK_INT >= 28) signingInfo?.apkContentsSigners else signatures
        return UpdateIdentity(packageName, versionName, PackageInfoCompat.getLongVersionCode(this), signedBy.orEmpty().toSet())
    }

    private fun prepare(request: Request, apk: ReviewedApk, version: String) {
        var session: Int? = null
        try {
            val directory = activity.cacheDir.canonicalFile
            val file = File(directory, apk.name)
            val size = file.length()
            if (file.canonicalFile != file || !file.isFile || size !in 1L..MAX_APK_BYTES) {
                return fail(request, "signature")
            }
            val flags = if (Build.VERSION.SDK_INT >= 28) {
                PackageManager.GET_SIGNING_CERTIFICATES
            } else {
                PackageManager.GET_SIGNATURES
            }
            val current = packages.getPackageInfo(READER, flags).identity()
            val update = packages.getPackageArchiveInfo(file.path, flags)?.identity()
            if (update == null) return fail(request, "signature")
            if (!current.accepts(update, version)) return fail(request, "incompatible")
            if (request.cancelled) return
            if (Build.VERSION.SDK_INT >= 26 && !packages.canRequestPackageInstalls()) {
                return fail(request, "permission")
            }
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
            params.setAppPackageName(READER)
            params.setSize(size)
            if (Build.VERSION.SDK_INT >= 31) {
                params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
            }
            val created = installer.createSession(params)
            session = created
            installer.openSession(created).use { output ->
                file.inputStream().use { source ->
                    output.openWrite("base.apk", 0, size).use { stream ->
                        if (!apk.stage(source, stream, size) { request.cancelled }) {
                            return fail(request, if (request.cancelled) "cancelled" else "signature")
                        }
                        output.fsync(stream)
                    }
                }
            }
            if (main.post { submit(request, created) }) session = null
        } catch (_: SecurityException) {
            fail(request, "permission")
        } catch (_: Exception) {
            fail(request, "installer")
        } finally {
            session?.let { abandon(it) }
        }
    }

    private fun submit(request: Request, session: Int) {
        if (pending !== request) return abandon(session)
        request.session = session
        if (!active()) return finish(request, "cancelled")

        // A package-scoped, one-session receiver is available only while this
        // reader is foregrounded. Only Android supplies the confirmation intent.
        val consent = UpdateConsent(session)
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (pending !== request) return
                consent.receive(
                    intent.action, intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1),
                    intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE),
                    active,
                    launch = prompt@{
                        val intentToShow = IntentCompat.getParcelableExtra(
                            intent, Intent.EXTRA_INTENT, Intent::class.java,
                        ) ?: return@prompt false
                        // Some installers put the session ID only on the outer callback.
                        val target = if (intentToShow.hasExtra(PackageInstaller.EXTRA_SESSION_ID)) {
                            intentToShow.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
                        } else session
                        if (!consent.accepts(target, intentToShow.flags, intentToShow.clipData != null)) {
                            return@prompt false
                        }
                        activity.startActivity(intentToShow)
                        true
                    },
                    finish = { finish(request, it) },
                )
            }
        }
        try {
            ContextCompat.registerReceiver(activity, receiver, IntentFilter(consent.action), ContextCompat.RECEIVER_NOT_EXPORTED)
            request.receiver = receiver
            val flags = if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
            val callback = PendingIntent.getBroadcast(
                activity, session, Intent(consent.action).setPackage(READER), flags or PendingIntent.FLAG_CANCEL_CURRENT,
            )
            request.callback = callback
            request.timeout = Runnable { finish(request, "installer") }.also { main.postDelayed(it, 60_000L) }
            installer.openSession(session).use { it.commit(callback.intentSender) }
        } catch (_: Exception) {
            finish(request, "installer")
        }
    }

    private fun abandon(session: Int) {
        runCatching { installer.abandonSession(session) }
    }

    private fun fail(request: Request, code: String) {
        main.post { finish(request, code) }
    }

    private fun finish(request: Request, failure: String?) {
        if (pending !== request) return
        pending = null
        request.cancelled = true
        request.timeout?.let { main.removeCallbacks(it) }
        request.receiver?.let { runCatching { activity.unregisterReceiver(it) } }
        runCatching { request.callback?.cancel() }
        if (failure == null) {
            // Only the user can complete installation in the Android UI.
            request.result.success(null)
        } else {
            request.session?.let { abandon(it) }
            request.result.error(failure, null, null)
        }
    }

    fun cancel(id: String? = null) {
        pending?.takeIf { id == null || id == it.id }?.let { finish(it, "cancelled") }
    }

    fun close() {
        cancel()
        worker.shutdown()
    }
}
