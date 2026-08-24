package org.orynnx.hyperusb

import android.os.SystemClock
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.Closeable
import java.io.InputStream
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock

/** Bounded root socket transport for Core's UVC protocol. */
class UvcSocketClient(
    private val expectedWidth: Int,
    private val expectedHeight: Int,
    private val expectedFps: Int,
    private val socketPath: String,
    private val onControlState: (Boolean, Boolean) -> Unit,
    private val onFailure: (String) -> Unit,
) : Closeable {
    private var process: Process? = null
    private var input: InputStream? = null
    private var output: OutputStream? = null
    private var controlThread: Thread? = null
    @Volatile private var closing = false
    private val writeLock = ReentrantLock()
    @Volatile var streaming = false; private set
    @Volatile private var formatCompatible = false
    val canSendFrames get() = streaming && formatCompatible
    private var sequence = 0L
    fun open() { closing = false; process = ProcessBuilder("su", "-c", "exec toybox nc -U $socketPath").start(); input = BufferedInputStream(process!!.inputStream); output = BufferedOutputStream(process!!.outputStream); writeMessage(1, ByteArray(0)); controlThread = Thread({ readControlLoop() }, "hyperusb-uvc-control").apply { isDaemon = true; start() } }
    fun sendFrame(data: ByteArray) { val payload = ByteBuffer.allocate(24 + data.size).order(ByteOrder.LITTLE_ENDIAN).putLong(sequence++).putLong(SystemClock.elapsedRealtimeNanos()).putInt(data.size).putInt(0).put(data).array(); writeMessage(5, payload) }
    private fun readControlLoop() { try { val source = input ?: return; while (true) { val header = readExact(source, 12); require(header.copyOfRange(0, 4).contentEquals(MAGIC)) { "Invalid UVC socket magic" }; val values = ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN).apply { position(6) }; val type = values.short.toInt() and 0xffff; val size = values.int; require(size in 0..MAX_CONTROL_BYTES) { "Invalid UVC control payload size" }; val payload = readExact(source, size); when (type) { 2 -> if (payload.size == 16) { val f = ByteBuffer.wrap(payload).order(ByteOrder.LITTLE_ENDIAN); formatCompatible = f.int == FOURCC_MJPG && f.int == expectedWidth && f.int == expectedHeight && f.int == expectedFps; onControlState(formatCompatible, streaming) }; 3 -> { streaming = true; onControlState(formatCompatible, streaming) }; 4 -> { streaming = false; onControlState(formatCompatible, streaming) } } } } catch (error: Exception) { streaming = false; formatCompatible = false; if (!closing) onFailure(error.message ?: error.javaClass.simpleName) } }
    private fun writeMessage(type: Int, payload: ByteArray) { writeLock.lock(); try { val sink = output ?: error("UVC socket is closed"); sink.write(ByteBuffer.allocate(12).order(ByteOrder.LITTLE_ENDIAN).put(MAGIC).putShort(1).putShort(type.toShort()).putInt(payload.size).array()); sink.write(payload); sink.flush() } finally { writeLock.unlock() } }
    private fun readExact(stream: InputStream, size: Int): ByteArray { val result = ByteArray(size); var offset = 0; while (offset < size) { val count = stream.read(result, offset, size - offset); if (count < 0) error("UVC socket closed"); offset += count }; return result }
    override fun close() { closing = true; streaming = false; val p = process; val thread = controlThread; process = null; controlThread = null; if (writeLock.tryLock(100, TimeUnit.MILLISECONDS)) try { try { output?.close() } catch (_: Exception) {}; try { input?.close() } catch (_: Exception) {}; output = null; input = null } finally { writeLock.unlock() } else { try { output?.close() } catch (_: Exception) {}; try { input?.close() } catch (_: Exception) {}; output = null; input = null }; thread?.interrupt(); if (p != null) { p.destroy(); try { if (!p.waitFor(500, TimeUnit.MILLISECONDS)) { p.destroyForcibly(); p.waitFor(500, TimeUnit.MILLISECONDS) } } catch (_: InterruptedException) { Thread.currentThread().interrupt(); p.destroyForcibly() } }; try { thread?.join(500) } catch (_: InterruptedException) { Thread.currentThread().interrupt() } }
    private companion object { val MAGIC = byteArrayOf('H'.code.toByte(), 'U'.code.toByte(), 'V'.code.toByte(), 'C'.code.toByte()); const val FOURCC_MJPG = 0x47504a4d; const val MAX_CONTROL_BYTES = 128 * 1024 * 1024 }
}
