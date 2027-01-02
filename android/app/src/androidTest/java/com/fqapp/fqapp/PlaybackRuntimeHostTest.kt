package com.fqapp.fqapp

import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertSame
import org.junit.Test
import java.util.concurrent.FutureTask

class PlaybackRuntimeHostTest {
    @Test fun serviceKeepsRealEngineAndMessengerForTheNextActivityHost() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val task = FutureTask {
            val firstHost = Any()
            val service = Any()
            val nextHost = Any()
            val context = instrumentation.targetContext
            val engine = PlaybackRuntimeHost.attach(firstHost, context, emptyArray())
            val messenger = engine.dartExecutor.binaryMessenger
            try {
                PlaybackRuntimeHost.retainForService(service)
                PlaybackRuntimeHost.release(firstHost)
                val reconnected = PlaybackRuntimeHost.attach(nextHost, context, emptyArray())
                assertSame(engine, reconnected)
                assertSame(messenger, reconnected.dartExecutor.binaryMessenger)
            } finally {
                PlaybackRuntimeHost.release(firstHost)
                PlaybackRuntimeHost.release(nextHost)
                PlaybackRuntimeHost.release(service)
            }
        }
        instrumentation.runOnMainSync(task)
        task.get()
    }
}
