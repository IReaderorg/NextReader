package dev.nextreader.app.extensions

import android.app.Service
import java.io.Closeable
import java.lang.reflect.Modifier
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class WorkerBindingTest {
    @Test
    fun nativeCallUsesTheVerifiedJniSymbolAndOneIntegerFd() {
        assertTrue(Service::class.java.isAssignableFrom(IsolatedSourceService::class.java))
        val worker = NativeWorker::class.java
        assertEquals("dev.nextreader.app.extensions.NativeWorker", worker.name)
        val run = worker.getDeclaredMethod("run", Int::class.javaPrimitiveType)
        assertTrue(Modifier.isNative(run.modifiers))
        assertEquals(Int::class.javaPrimitiveType, run.returnType)
    }

    @Test
    fun clientAndChannelAreDisposable() {
        assertTrue(Closeable::class.java.isAssignableFrom(SourceWorkerChannel::class.java))
        assertTrue(Closeable::class.java.isAssignableFrom(
            IsolatedSourceClient::class.java.declaredMethods.single { it.name == "execute" }.returnType
        ))
    }
}
