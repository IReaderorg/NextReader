package dev.omnira.app.speech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class SpeechProtocolTest {
    @Test
    fun replacingTheEngineRevokesTheOldStreamBeforeReleasingItsRenderer() {
        // Identity matters even if two channel handles compare equal.
        data class Channel(val name: String)
        val original = Channel("speech")
        val replacement = original.copy()
        val released = mutableListOf<Channel>()
        lateinit var channels: SpeechChannels<Channel, String>
        channels = SpeechChannels {
            assertEquals(null, channels.events)
            released += requireNotNull(channels.channel)
        }
        channels.attach(original)
        assertEquals(true, channels.listen(original, "first"))
        channels.attach(replacement)
        assertEquals(1, released.size)
        assertEquals(true, released.single() === original)
        assertEquals(false, channels.owns(original))
        assertEquals(null, channels.events)
        assertEquals(true, channels.listen(replacement, "current"))
        assertEquals(false, channels.listen(original, "stale"))
        assertEquals(false, channels.listen(original, null))
        channels.detach(original)
        assertEquals(true, channels.owns(replacement))
        assertEquals("current", channels.events)
        channels.detach(replacement)
        channels.detach(replacement)
        assertEquals(2, released.size)
        assertEquals(true, released.last() === replacement)
        assertEquals(null, channels.channel)
        assertEquals(false, channels.listen(replacement, "late"))
    }

    @Test
    fun liveParameterChangeCannotRestartAClipAfterItsSleepDeadline() {
        val session = PlaybackSession(Chapter("a", "One", "Read this.")).apply { ready = true }
        val id = requireNotNull(session.next()).id
        var expired = false
        var writes = 0
        fun update() = applyServerPlayback(id, canStart = {
            if (expired) session.pause()
            session.active(it)
        }, failed = { error("Deadline is not a decoder failure") }) { writes++ }

        assertEquals(true, update())
        expired = true
        assertEquals(false, update())
        assertEquals("paused", session.phase)
        assertEquals(1, writes)
        session.resume()
        val replacement = requireNotNull(session.next())
        expired = false
        assertEquals(false, update())
        assertEquals(true, session.active(replacement.id))
        assertEquals(1, writes)
    }

    @Test
    fun explicitEngineCannotUseTheDefaultOrAnotherClientWithTheSameVoice() {
        val requested = "test.engine"
        assertEquals(true, acceptsSpeechClient("", null, fellBack = false))
        assertEquals(true, acceptsSpeechClient(requested, requested, fellBack = false))
        assertEquals(false, acceptsSpeechClient(requested, requested, fellBack = true))
        assertEquals(false, acceptsSpeechClient(requested, null, fellBack = false))
        assertEquals(false, acceptsSpeechClient(requested, "other.engine", fellBack = false))
        assertEquals(false, acceptsSpeechClient("", requested, fellBack = false))
    }

    @Test
    fun privatePlaybackRedactsOnlyTheExternalTitle() {
        val args = mapOf("id" to "a", "title" to "Book · Chapter", "text" to "By sea.")
        val regular = Chapter.from(args)
        val privateChapter = Chapter.from(args + ("remember" to false))
        assertEquals(regular.title, regular.mediaTitle)
        assertEquals("Omnira", privateChapter.mediaTitle)
        val session = PlaybackSession(privateChapter)
        assertEquals(regular.id, session.snapshot()["id"])
        assertEquals(regular.title, session.snapshot()["title"])
        assertEquals(false, session.canSavePosition)
        assertEquals("Omnira", session.replace("a", privateChapter.copy(id = "b"))?.chapter?.mediaTitle)
    }

    @Test
    fun aBoundVoiceMustKeepItsInstalledIdentityLanguageAndNetworkRequirement() {
        val selected = DeviceVoice("local", "en-US", "English", online = false)
        assertEquals(true, selected.matches(selected.copy(language = "Inglés")))
        assertEquals(false, selected.matches(null))
        assertEquals(false, selected.matches(selected.copy(id = "fallback")))
        assertEquals(false, selected.matches(selected.copy(tag = "en-GB")))
        assertEquals(false, selected.matches(selected.copy(online = true)))
        assertEquals(false, selected.matches(selected.copy(installed = false)))
    }

    @Test
    fun onlyOpaqueRendererSessionsAreAccepted() {
        val valid = mapOf("id" to "one", "title" to "Chapter", "text" to "Read this.")
        val token = "0123456789abcdef".repeat(2)
        assertEquals(null, Chapter.from(valid).renderer)
        assertEquals(token, Chapter.from(valid + ("renderer" to token)).renderer)
        for (invalid in listOf("", 42, "https://invalid.example", token + "0")) {
            assertThrows(IllegalArgumentException::class.java) {
                Chapter.from(valid + ("renderer" to invalid))
            }
        }
    }

    @Test
    fun inMemoryAudioHonorsReadBoundsAndReleasesBytes() {
        val bytes = WaveBuffer(byteArrayOf(1, 2, 3, 4))
        val target = ByteArray(3)
        assertEquals(4L, bytes.size)
        assertEquals(2, bytes.readAt(2, target, 1, 2))
        assertEquals(listOf<Byte>(0, 3, 4), target.toList())
        assertEquals(-1, bytes.readAt(Long.MAX_VALUE, target, 0, 1))
        assertEquals(-1, bytes.readAt(-1, target, 0, 1))
        assertEquals(0, bytes.readAt(1, target, 0, 0))
        bytes.close()
        assertEquals(0L, bytes.size)
        assertEquals(-1, bytes.readAt(0, target, 0, 1))
    }

    @Test
    fun chapterInputIsBoundedAndBlankMessagesFailBeforeStartingService() {
        val valid = mapOf("id" to "abc", "title" to "Dawn", "text" to "There was light.")
        assertEquals(Chapter("abc", "Dawn", "There was light."), Chapter.from(valid))
        for (invalid in listOf("", "  ", "x".repeat(2_000_001))) {
            assertThrows(IllegalArgumentException::class.java) {
                Chapter.from(valid + ("text" to invalid))
            }
        }
    }

    @Test
    fun partialControlsMergeAndRejectUnsafeValues() {
        val settings = SpeechOptions(voice = "A")
        assertEquals(SpeechOptions(1.5f, "A", 15), settings.update(mapOf("rate" to 1.5, "minutes" to 15)))
        assertThrows(IllegalArgumentException::class.java) { settings.update(mapOf("rate" to Double.NaN)) }
        assertThrows(IllegalArgumentException::class.java) { settings.update(mapOf("minutes" to -1)) }
    }

    @Test
    fun pitchIsPreservedAcrossSpeedChanges() {
        val options = SpeechOptions().update(mapOf("pitch" to 0.9))
        assertEquals(0.9f, options.update(mapOf("rate" to 1.3)).pitch)
        assertThrows(IllegalArgumentException::class.java) { options.update(mapOf("pitch" to 9)) }
    }

    @Test
    fun networkVoicesRequireExplicitApprovalForThatEngineAndVoice() {
        val remote = DeviceVoice("cloud", "en-US", "English", true)
        val local = DeviceVoice("local", "en-US", "English", false)
        val unavailable = local.copy(id = "install", installed = false)
        val voices = listOf(remote, unavailable, local)
        assertEquals(local, SpeechOptions().selectVoice(voices, "cloud"))
        assertEquals(null, SpeechOptions().selectVoice(listOf(remote, unavailable), "cloud"))
        val choice = SpeechOptions().update(mapOf("engine" to "test.engine", "voice" to "cloud", "online" to true))
        assertEquals(remote, choice.selectVoice(voices, "local"))
        assertEquals(null, choice.update(mapOf("voice" to "changed")).selectVoice(voices, "local"))
        assertEquals(false, choice.update(mapOf("engine" to "other.engine")).online)
        assertEquals("", choice.update(mapOf("engine" to "other.engine")).voice)
        assertEquals(true, choice.update(mapOf("rate" to 1.2)).online)
        assertThrows(IllegalArgumentException::class.java) {
            SpeechOptions().update(mapOf("online" to true, "voice" to "cloud"))
        }
    }

    @Test
    fun initialOffsetIsOptionalAndMustPointToAReadablePosition() {
        val args = mapOf("id" to "chapter", "title" to "One", "text" to "🌸 First.\nSecond. ")
        assertEquals(10, Chapter.from(args + ("offset" to 10)).offset)
        for (offset in listOf(-1, 1, 17, 99, "5", 0.5, true)) {
            assertThrows(IllegalArgumentException::class.java) { Chapter.from(args + ("offset" to offset)) }
        }
    }

    @Test
    fun notificationMetadataShowsParagraphProgressAndBookAndRedactsPrivateMode() {
        val cover = byteArrayOf(1, 2, 3, 4)
        val args = mapOf(
            "id" to "ch-1",
            "title" to "Shadow Slave · First Nightmare",
            "bookTitle" to "Shadow Slave",
            "chapterTitle" to "First Nightmare",
            "cover" to cover,
            "text" to "One.\nTwo.",
        )
        val regular = Chapter.from(args)
        assertEquals("First Nightmare", regular.mediaTitle)
        assertEquals("Shadow Slave", regular.mediaBookTitle)
        assertEquals(true, regular.mediaCover?.contentEquals(cover))
        assertEquals("25 / 50 · Shadow Slave", notificationSubtitle(regular, 25, 50))
        assertEquals("25 / 50", notificationSubtitle(regular.copy(bookTitle = ""), 25, 50))

        val privateChapter = Chapter.from(args + ("remember" to false))
        assertEquals("Omnira", privateChapter.mediaTitle)
        assertEquals("", privateChapter.mediaBookTitle)
        assertEquals(null, privateChapter.mediaCover)
        assertEquals("Omnira", notificationSubtitle(privateChapter, 25, 50))
    }

    @Test
    fun notificationSessionUriTargetsTheTtsScreenAndRedactsPrivateChapters() {
        val base = Chapter("ch-1", "One", "Read this.")
        assertEquals("omnira://tts", ttsSessionUri(null))
        assertEquals("omnira://tts", ttsSessionUri(base))
        assertEquals("omnira://tts/42/0", ttsSessionUri(base.copy(bookId = 42)))
        assertEquals("omnira://tts/42/7", ttsSessionUri(base.copy(bookId = 42, chapterIndex = 7)))
        assertEquals(
            "omnira://tts",
            ttsSessionUri(base.copy(bookId = 42, chapterIndex = 7, remember = false)),
        )
    }
}
