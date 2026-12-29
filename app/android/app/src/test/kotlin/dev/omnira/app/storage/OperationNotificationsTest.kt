package dev.omnira.app.storage

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OperationNotificationsTest {
    @Test
    fun knownOperationIdsMapToDistinctSlotsOutsideDownloadWorkerRange() {
        val known = listOf(
            "downloads",
            "media_downloads",
            "library_update",
            "backup",
            "restore",
            "import",
            "export",
            "translation",
            "audio_cache",
            "background_backup",
            "background_library",
        )
        val ids = known.map(OperationNotificationSpec::notificationId)
        assertEquals(known.size, ids.toSet().size)
        for (id in ids) {
            assertTrue(id in OperationNotificationSpec.BASE_ID until OperationNotificationSpec.BASE_ID + OperationNotificationSpec.SLOT_COUNT)
            assertNotEquals(4102, id)
            assertNotEquals(4103, id)
        }
    }

    @Test
    fun unknownOperationIdsStayWithinReservedSlotRange() {
        val custom = OperationNotificationSpec.notificationId("custom-op-123")
        assertTrue(custom in OperationNotificationSpec.BASE_ID until OperationNotificationSpec.BASE_ID + OperationNotificationSpec.SLOT_COUNT)
    }

    @Test
    fun progressNormalizationHandlesIndeterminateClampingAndScaling() {
        val ind = OperationNotificationSpec.normalizeProgress(5, 0, false)
        assertTrue(ind.indeterminate)
        assertEquals(0, ind.max)
        assertEquals(0, ind.current)

        val normal = OperationNotificationSpec.normalizeProgress(3, 10, false)
        assertFalse(normal.indeterminate)
        assertEquals(10, normal.max)
        assertEquals(3, normal.current)

        val clamped = OperationNotificationSpec.normalizeProgress(50, 10, false)
        assertEquals(10, clamped.current)

        val scaled = OperationNotificationSpec.normalizeProgress(25_000, 100_000, false)
        assertFalse(scaled.indeterminate)
        assertEquals(10_000, scaled.max)
        assertEquals(2_500, scaled.current)
    }

    @Test
    fun sanitizeTextStripsControlCharactersAndBoundsLength() {
        assertNull(OperationNotificationSpec.sanitizeText("   \n\t  "))
        assertEquals("Downloading 3/10", OperationNotificationSpec.sanitizeText("Downloading\n3/10\u0000"))
        assertEquals("a".repeat(20), OperationNotificationSpec.sanitizeText("a".repeat(50), maxLength = 20))
    }
}
