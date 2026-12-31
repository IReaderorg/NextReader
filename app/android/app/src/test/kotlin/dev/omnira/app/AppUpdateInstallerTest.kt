package dev.omnira.app

import android.content.Intent
import android.content.pm.PackageInstaller
import java.io.ByteArrayOutputStream
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AppUpdateInstallerTest {
    private val running = UpdateIdentity("dev.omnira.app", "1.0.0", 1003L, setOf("first", "second"))
    private val candidate = running.copy(version = "2.0.0", build = 1004L)

    @Test
    fun settingsBelongOnlyToTheActiveReaderAndNeverToAnApkUri() {
        val reader = running.name
        assertEquals("package:dev.omnira.app", updatePermissionUri(reader, active = true, busy = false))
        assertNull(updatePermissionUri(reader, active = false, busy = false))
        assertNull(updatePermissionUri(reader, active = true, busy = true))
        assertNull(updatePermissionUri("$reader.probe", active = true, busy = false))
        assertNull(updatePermissionUri("package:$reader", active = true, busy = false))
    }

    @Test
    fun installPermissionCheckRejectsForeignPackagesAndHonorsSdkLevel() {
        val reader = running.name
        assertEquals(true, canRequestInstallPermission(reader, sdkInt = 25, canRequest = false))
        assertEquals(false, canRequestInstallPermission(reader, sdkInt = 26, canRequest = false))
        assertEquals(true, canRequestInstallPermission(reader, sdkInt = 34, canRequest = true))
        assertNull(canRequestInstallPermission("$reader.probe", sdkInt = 34, canRequest = true))
    }

    @Test
    fun onlyThePendingSessionCanOpenAnInstallerPromptAndOnlyOnce() {
        val pending = PackageInstaller.STATUS_PENDING_USER_ACTION
        val consent = UpdateConsent(42)
        val older = UpdateConsent(42)
        val outcomes = mutableListOf<String?>()
        var prompts = 0
        fun receive(action: String?, session: Int) = consent.receive(
            action, session, pending, { true }, { prompts++; true }, { outcomes.add(it) },
        )
        receive(null, 42)
        receive(older.action, 42)
        receive(consent.action, 41)
        assertTrue(outcomes.isEmpty())
        assertEquals(0, prompts)
        receive(consent.action, 42)
        receive(consent.action, 42)
        assertEquals(1, prompts)
        assertEquals(listOf<String?>(null), outcomes)
    }

    @Test
    fun installerNeverLaunchesForAnInactiveReaderOrAnUnexpectedStatus() {
        val pending = PackageInstaller.STATUS_PENDING_USER_ACTION
        fun deliver(active: Boolean, status: Int, launch: () -> Boolean): String? {
            val consent = UpdateConsent(42)
            val outcomes = mutableListOf<String?>()
            consent.receive(consent.action, 42, status, { active }, launch) { outcomes.add(it) }
            return outcomes.single()
        }
        assertEquals("cancelled", deliver(false, pending) { throw AssertionError("background launch") })
        for (status in listOf(PackageInstaller.STATUS_FAILURE, PackageInstaller.STATUS_SUCCESS)) {
            assertEquals("installer", deliver(true, status) { throw AssertionError("unexpected launch") })
        }
        assertEquals("installer", deliver(true, pending) { false })
        assertEquals("installer", deliver(true, pending) { throw SecurityException() })
    }

    @Test
    fun confirmationCannotChangeSessionsOrForwardFileAccess() {
        val consent = UpdateConsent(42)
        assertTrue(consent.accepts(42, Intent.FLAG_ACTIVITY_NEW_TASK, false))
        assertFalse(consent.accepts(43, 0, false))
        assertFalse(consent.accepts(42, 0, true))
        for (grant in listOf(
            Intent.FLAG_GRANT_READ_URI_PERMISSION, Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION, Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
        )) {
            assertFalse(consent.accepts(42, Intent.FLAG_ACTIVITY_NEW_TASK or grant, false))
        }
    }

    @Test
    fun onlyTheReviewedBytesMayBeCommittedToAndroid() {
        // SHA-256 of the three synthetic bytes "abc".
        val digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        val name = "omnira-update-AbCd12-$digest.apk"
        val apk = requireNotNull(ReviewedApk.parse(name))
        val output = ByteArrayOutputStream()
        assertTrue(apk.stage("abc".byteInputStream(), output, 3L) { false })
        assertArrayEquals("abc".toByteArray(), output.toByteArray())
        for (body in listOf("abd", "ab", "abcd")) {
            assertFalse(apk.stage(body.byteInputStream(), ByteArrayOutputStream(), 3L) { false })
        }
        val cancelled = ByteArrayOutputStream()
        assertFalse(apk.stage("abc".byteInputStream(), cancelled, 3L) { true })
        assertEquals(0, cancelled.size())
        assertNull(ReviewedApk.parse("omnira-update-AbCd12.apk"))
        assertNull(ReviewedApk.parse("../$name"))
        assertNull(ReviewedApk.parse("content://example.test/$name"))
        assertNull(ReviewedApk.parse("file:///$name"))
        assertNull(ReviewedApk.parse("$name?download"))
        assertNull(ReviewedApk.parse(name.replace(digest, digest.drop(1))))
        assertNull(ReviewedApk.parse(name.replace(".apk", ".zip")))
    }

    @Test
    fun acceptsOnlyTheReviewedNewerReaderWithTheSameCompleteSignerSet() {
        assertTrue(running.accepts(candidate, "2.0.0"))
        assertFalse(running.accepts(candidate, "2.0.1"))
        assertFalse(running.accepts(candidate.copy(version = null), "2.0.0"))
        assertFalse(running.accepts(candidate.copy(build = running.build), "2.0.0"))
        assertFalse(running.accepts(candidate.copy(build = 1L), "2.0.0"))
        assertFalse(running.accepts(candidate.copy(name = "dev.omnira.app.probe"), "2.0.0"))
        assertFalse(running.accepts(candidate.copy(signers = setOf("first")), "2.0.0"))
        assertFalse(running.accepts(candidate.copy(signers = setOf("other")), "2.0.0"))
        val unsigned = running.copy(signers = emptySet())
        assertFalse(unsigned.accepts(candidate.copy(signers = emptySet()), "2.0.0"))
        val probe = running.copy(name = "dev.omnira.app.probe")
        assertFalse(probe.accepts(candidate.copy(name = probe.name), "2.0.0"))
    }
}
