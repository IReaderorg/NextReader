package dev.nextreader.app

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

class BackupRulesTest {
    private fun xml(path: String): Element {
        val factory = DocumentBuilderFactory.newInstance()
        factory.setFeature("http://apache.org/xml/features/disallow-doctype-decl", true)
        return factory.newDocumentBuilder().parse(File("src/main/$path")).documentElement
    }

    private fun Element.assertPrivate() {
        val rules = getElementsByTagName("exclude")
        val entries = (0 until rules.length).map { rules.item(it) as Element }
        // library.sqlite3 and wasm_sources live in filesDir, outside the database domain.
        for (domain in listOf("file", "root", "database", "sharedpref")) {
            assertTrue("Missing private $domain exclusion in $tagName", entries.any {
                it.parentNode == this && it.getAttribute("domain") == domain && it.getAttribute("path") == "."
            })
        }
        val exclusions = entries
            .filter { it.getAttribute("domain") == "sharedpref" }
            .map { it.getAttribute("path") }
        assertTrue("Download consent must stay local in $tagName", "nextreader_downloads.xml" in exclusions)
        assertTrue(
            "Refresh consent must stay local in $tagName",
            "nextreader_library_refresh.xml" in exclusions,
        )
        val namespaces = listOf(
            "nextreader_tracking",
            "nextreader_lock",
            "nextreader_cloud",
            "nextreader.speech.keys.v1",
        )
        for (namespace in namespaces) {
            for (prefix in listOf("", "FlutterSecureKeyStorage:", "FlutterSecureStorageConfiguration:")) {
                val file = "$prefix$namespace.xml"
                assertTrue("$file must stay local in $tagName", file in exclusions)
            }
        }
    }

    @Test fun constrainedDownloadsHaveNetworkAccessAndAPrivatePauseAction() {
        val manifest = xml("AndroidManifest.xml")
        fun declarations(tag: String, name: String): List<Element> {
            val nodes = manifest.getElementsByTagName(tag)
            return (0 until nodes.length).map { nodes.item(it) as Element }
                .filter { it.getAttribute("android:name") == name }
        }
        assertTrue(declarations("uses-permission", "android.permission.ACCESS_NETWORK_STATE").isNotEmpty())
        val receiver = declarations("receiver", ".storage.DownloadPauseReceiver").single()
        assertEquals("false", receiver.getAttribute("android:exported"))
    }

    @Test fun readerLinksUseOnlyTheActivityChannel() {
        val manifest = xml("AndroidManifest.xml")
        fun Element.childrenNamed(tag: String, name: String): Element {
            val nodes = getElementsByTagName(tag)
            return (0 until nodes.length).map { nodes.item(it) as Element }
                .single { it.getAttribute("android:name") == name }
        }
        val activity = manifest.childrenNamed("activity", ".MainActivity")
        val handler = activity.childrenNamed("meta-data", "flutter_deeplinking_enabled")
        assertEquals("false", handler.getAttribute("android:value"))
        val data = activity.getElementsByTagName("data")
        assertTrue((0 until data.length).any {
            (data.item(it) as Element).getAttribute("android:scheme") == "nextreader"
        })
    }

    @Test fun localCredentialsStayOffCloudAndDeviceTransfers() {
        val app = xml("AndroidManifest.xml").getElementsByTagName("application").item(0) as Element
        assertEquals("@xml/backup_rules", app.getAttribute("android:fullBackupContent"))
        assertEquals("@xml/data_extraction_rules", app.getAttribute("android:dataExtractionRules"))
        xml("res/xml/backup_rules.xml").assertPrivate()
        val modern = xml("res/xml/data_extraction_rules.xml")
        for (target in listOf("cloud-backup", "device-transfer")) {
            (modern.getElementsByTagName(target).item(0) as Element).assertPrivate()
        }
    }
}
