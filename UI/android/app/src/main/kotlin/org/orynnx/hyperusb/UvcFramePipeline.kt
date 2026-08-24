package org.orynnx.hyperusb

import java.io.Closeable
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * A capacity-one mailbox: producer callbacks replace an older frame rather
 * than queueing latency. Encoding only happens after the socket reports that
 * the Host is streaming.
 */
class UvcFramePipeline<T>(
    private val hostStreaming: () -> Boolean,
    private val encodeAndSend: (T) -> Unit,
) : Closeable {
    private val latest = AtomicReference<T?>(null)
    private val scheduled = AtomicBoolean(false)
    private val closed = AtomicBoolean(false)
    private val worker: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "hyperusb-uvc-frame-pipeline").apply { isDaemon = true }
    }

    fun offer(frame: T) {
        if (closed.get()) return
        latest.set(frame)
        if (scheduled.compareAndSet(false, true)) worker.execute(::drain)
    }

    private fun drain() {
        try {
            while (!closed.get()) {
                val frame = latest.getAndSet(null) ?: return
                if (hostStreaming()) encodeAndSend(frame)
            }
        } finally {
            scheduled.set(false)
            if (latest.get() != null && !closed.get() && scheduled.compareAndSet(false, true)) {
                worker.execute(::drain)
            }
        }
    }

    override fun close() {
        if (closed.compareAndSet(false, true)) {
            latest.set(null)
            worker.shutdownNow()
        }
    }
}
