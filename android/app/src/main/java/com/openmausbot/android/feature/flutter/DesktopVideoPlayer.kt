package com.openmausbot.android.feature.flutter

import android.content.Context
import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.util.Log
import android.view.Surface
import com.openmausbot.android.RemoteComputerFailure
import com.openmausbot.android.RemoteComputerLink
import io.flutter.view.TextureRegistry
import java.io.BufferedInputStream
import java.io.EOFException
import java.io.InputStream
import java.net.HttpURLConnection
import java.util.concurrent.ConcurrentSkipListMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Hardware-accelerated AVC (H.264) desktop/window receiver backed by Flutter's
 * [TextureRegistry.SurfaceTextureEntry]. Video frames decode directly onto a GPU
 * Surface without crossing JNI or Dart image codecs.
 */
class DesktopVideoPlayer(
    private val context: Context,
    private val textureEntry: TextureRegistry.SurfaceTextureEntry,
    private val onStats: (Map<String, Any?>) -> Unit,
    private val onError: (String, String) -> Unit,
    private val onUnsupported: () -> Unit,
) {
    private val surface = Surface(textureEntry.surfaceTexture())
    private data class Picture(val seq: Long, val width: Int, val height: Int, val received: Long)

    /**
     * One start()..stopWorkerOnly() lifetime. Workers, the output drainer and
     * frame callbacks check their own run instead of shared mutable fields, so
     * a slow thread from an earlier run can never touch the codec, surface or
     * callbacks of a newer run.
     */
    private class Run(val generation: Long) {
        val stopped = AtomicBoolean(false)
        val scheduled = ConcurrentSkipListMap<Long, Picture>()
        @Volatile var activeDecoder: MediaCodec? = null
        @Volatile var activeConn: HttpURLConnection? = null
        @Volatile var worker: Thread? = null
        @Volatile var drainer: Thread? = null
        val startedNs: Long = System.nanoTime()
        var lastPicture = 0L
        var lastSample = 0L
        var lastLog = 0L
        var count = 0
    }

    // Serializes run publication/cancellation with surface/codec setup and
    // callback delivery; joins happen outside this lock.
    private val stateLock = Any()
    private val generation = AtomicLong(0)
    @Volatile private var current: Run? = null
    @Volatile private var released = false

    private fun isCurrent(run: Run): Boolean = !run.stopped.get() && current === run

    private fun emitStats(run: Run, stats: Map<String, Any?>) {
        synchronized(stateLock) {
            if (isCurrent(run)) onStats(stats)
        }
    }

    private fun emitError(run: Run, code: String, message: String) {
        synchronized(stateLock) {
            if (isCurrent(run)) onError(code, message)
        }
    }

    private fun emitUnsupported(run: Run) {
        synchronized(stateLock) {
            if (isCurrent(run)) onUnsupported()
        }
    }

    // Called on Flutter's raster thread after updateTexImage(). A codec output
    // alone cannot tell us which image Flutter picked when buffers coalesce.
    private fun consumed(run: Run) {
        synchronized(stateLock) {
            if (!isCurrent(run)) return
            val stamp = runCatching { textureEntry.surfaceTexture().timestamp }.getOrNull() ?: return
            val picture = run.scheduled.remove(stamp) ?: return
            val now = System.nanoTime()
            if (stamp <= run.lastPicture || now - picture.received >= 1_500_000_000L) return
            val interval = stamp - run.lastPicture
            run.lastPicture = stamp
            val first = run.lastSample == 0L
            val elapsed = now - run.lastSample
            run.count++
            if (!first && elapsed < 400_000_000L) return
            val rate = if (first) 0.0 else run.count * 1e9 / elapsed
            if (first || now - run.lastLog >= 5_000_000_000L) {
                Log.i("MozeVideo", "texture=$textureId consumed seq=${picture.seq} fps=${rate.toInt()} ageMs=${(now-picture.received)/1000000}")
                run.lastLog = now
            }
            onStats(mapOf(
                "codec" to "h264", "textureId" to textureId,
                "width" to picture.width, "height" to picture.height,
                "seq" to picture.seq, "rendered" to run.count, "fps" to rate,
                "firstRenderMs" to if (first) (now - run.startedNs) / 1_000_000L else null,
                "renderIntervalMs" to if (first) null else interval / 1e6,
                "receivedAt" to System.currentTimeMillis() - (now - picture.received) / 1_000_000L,
            ))
            run.lastSample = now
            run.count = 0
        }
    }

    val textureId: Long get() = textureEntry.id()

    fun start(computerId: String, maxWidth: Int, fps: Int = 60, bitrate: Int = 10_000_000) {
        stopWorkerOnly()
        val run = Run(generation.incrementAndGet())
        val thread = Thread({
            runWorker(run, computerId, maxWidth, fps, bitrate)
        }, "moze-h264-decode").apply { isDaemon = true }
        run.worker = thread
        synchronized(stateLock) {
            if (released) return
            textureEntry.setOnFrameConsumedListener { consumed(run) }
            current = run
        }
        thread.start()
    }

    private fun runWorker(run: Run, computerId: String, maxWidth: Int, fps: Int, bitrate: Int) {
        if (run.stopped.get()) return
        var conn: HttpURLConnection? = null
        var codec: MediaCodec? = null
        var currentWidth = 0
        var currentHeight = 0
        val sequenceByPts = ConcurrentSkipListMap<Long, Picture>()
        var drainer: Thread? = null

        fun closeCodec() {
            if (run.activeDecoder === codec) run.activeDecoder = null
            runCatching { drainer?.join(DRAINER_JOIN_MS) }
            if (run.drainer === drainer) run.drainer = null
            drainer = null
            run.scheduled.clear()
            sequenceByPts.clear()
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            codec = null
        }

        var ptsCounter = 0L
        try {
            if (!isCurrent(run)) return
            conn = RemoteComputerLink.openDesktopH264Stream(
                context = context,
                id = computerId,
                maxWidth = maxWidth,
                fps = fps,
                bitrate = bitrate,
            )
            val opened = conn
            if (opened == null) {
                emitUnsupported(run)
                return
            }
            synchronized(stateLock) {
                if (!isCurrent(run)) {
                    runCatching { opened.disconnect() }
                    return
                }
                run.activeConn = opened
            }
            val input = BufferedInputStream(opened.inputStream, 64 * 1024)
            val header = ByteArray(13)
            while (!run.stopped.get() && !Thread.currentThread().isInterrupted) {
                readFully(input, header)
                if (run.stopped.get()) break
                val payloadLen = ((header[0].toInt() and 0xff) shl 24) or
                    ((header[1].toInt() and 0xff) shl 16) or
                    ((header[2].toInt() and 0xff) shl 8) or
                    (header[3].toInt() and 0xff)
                require(payloadLen in 1..8 * 1024 * 1024) { "无效的视频帧长度" }
                val flags = header[4].toInt() and 0xff
                val isKeyframe = (flags and 1) != 0
                val width = ((header[5].toInt() and 0xff) shl 8) or (header[6].toInt() and 0xff)
                val height = ((header[7].toInt() and 0xff) shl 8) or (header[8].toInt() and 0xff)
                val seq = (((header[9].toInt() and 0xff).toLong() shl 24) or
                    ((header[10].toInt() and 0xff).toLong() shl 16) or
                    ((header[11].toInt() and 0xff).toLong() shl 8) or
                    (header[12].toInt() and 0xff).toLong())
                val received = System.nanoTime()
                val payload = ByteArray(payloadLen)
                readFully(input, payload)
                if (run.stopped.get()) break

                if (width <= 0 || height <= 0) continue
                if (codec == null || width != currentWidth || height != currentHeight) {
                    if (!isKeyframe) continue
                    closeCodec()
                    if (run.stopped.get() || !isCurrent(run)) break
                    var built: MediaCodec? = null
                    synchronized(stateLock) {
                        if (isCurrent(run)) {
                            var decoder: MediaCodec? = null
                            try {
                                textureEntry.surfaceTexture().setDefaultBufferSize(width, height)
                                val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height)
                                format.setInteger(MediaFormat.KEY_PRIORITY, 0)
                                format.setInteger(MediaFormat.KEY_OPERATING_RATE, Short.MAX_VALUE.toInt())
                                if (Build.VERSION.SDK_INT >= 30) {
                                    format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                                }
                                val candidate = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
                                decoder = candidate
                                candidate.configure(format, surface, null, 0)
                                run.activeDecoder = candidate
                                candidate.start()
                                built = candidate
                            } catch (t: Throwable) {
                                if (run.activeDecoder === decoder) run.activeDecoder = null
                                runCatching { decoder?.release() }
                                throw t
                            }
                        }
                    }
                    val decoder = built ?: break
                    codec = decoder
                    if (run.stopped.get()) break
                    // A static Mac may not send the next packet for a while.
                    // Drain the decoder independently so the last frame isn't
                    // held hostage by a blocking socket read.
                    val output = Thread({
                        try {
                            val info = MediaCodec.BufferInfo()
                            while (!run.stopped.get() && decoder === run.activeDecoder) {
                                val index = decoder.dequeueOutputBuffer(info, 10_000)
                                if (index < 0) continue
                                val frame = sequenceByPts.remove(info.presentationTimeUs)
                                if (frame == null || decoder !== run.activeDecoder || !isCurrent(run) ||
                                    System.nanoTime() - frame.received >= 1_500_000_000L) {
                                    decoder.releaseOutputBuffer(index, false)
                                    continue
                                }
                                // MediaCodec forwards this timestamp to SurfaceTexture.
                                val stamp = System.nanoTime()
                                run.scheduled[stamp] = frame
                                while (run.scheduled.size > 12) run.scheduled.pollFirstEntry()
                                decoder.releaseOutputBuffer(index, stamp)
                            }
                        } catch (e: Exception) {
                            if (decoder === run.activeDecoder) {
                                emitError(run, "computer_failed", e.message ?: "视频输出异常。")
                            }
                        }
                    }, "moze-h264-output").apply { isDaemon = true; start() }
                    drainer = output
                    run.drainer = output
                    currentWidth = width
                    currentHeight = height
                    emitStats(run, mapOf(
                        "codec" to "h264", "textureId" to textureId,
                        "width" to width, "height" to height,
                        "configured" to true, "rendered" to 0, "fps" to 0.0,
                    ))
                    if (run.stopped.get()) break
                }

                val activeCodec = codec ?: continue
                var inIdx = activeCodec.dequeueInputBuffer(20_000)
                // Do not drop H.264 reference frames on a transient stall.
                while (inIdx < 0 && !run.stopped.get()) inIdx = activeCodec.dequeueInputBuffer(20_000)
                if (run.stopped.get()) break
                if (inIdx >= 0) {
                    val inBuf = activeCodec.getInputBuffer(inIdx)
                    if (inBuf != null) {
                        inBuf.clear()
                        require(payload.size <= inBuf.remaining()) { "视频帧超过解码缓冲区" }
                        val size = payload.size
                        inBuf.put(payload, 0, size)
                        val ptsUs = (ptsCounter++ * 1_000_000L) / fps.coerceAtLeast(1)
                        val codecFlags = if (isKeyframe) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
                        sequenceByPts[ptsUs] = Picture(seq, width, height, received)
                        while (sequenceByPts.size > 120) sequenceByPts.pollFirstEntry()
                        activeCodec.queueInputBuffer(inIdx, 0, size, ptsUs, codecFlags)
                    }
                }
            }
        } catch (failure: RemoteComputerFailure) {
            emitError(run, "computer_${failure.state}", failure.message)
        } catch (_: EOFException) {
            emitError(run, "computer_offline", "Mac 视频流已断开。")
        } catch (t: Throwable) {
            emitError(run, "computer_failed", t.message ?: "硬件解码流异常。")
        } finally {
            closeCodec()
            runCatching { conn?.disconnect() }
            if (run.activeConn === conn) run.activeConn = null
        }
    }

    private fun stopWorkerOnly() {
        val old = synchronized(stateLock) {
            val previous = current
            current = null
            previous?.stopped?.set(true)
            previous
        } ?: return
        old.activeDecoder = null
        runCatching { old.activeConn?.disconnect() }
        old.activeConn = null
        old.worker?.interrupt()
        old.drainer?.interrupt()
        // Reap both threads before the caller reuses or releases the surface.
        runCatching { old.worker?.join(WORKER_JOIN_MS) }
        runCatching { old.drainer?.join(DRAINER_JOIN_MS) }
        old.scheduled.clear()
    }

    fun release() {
        synchronized(stateLock) { released = true }
        stopWorkerOnly()
        synchronized(stateLock) {
            textureEntry.setOnFrameConsumedListener(null)
            runCatching { surface.release() }
            runCatching { textureEntry.release() }
        }
    }

    private fun readFully(input: InputStream, target: ByteArray) {
        var offset = 0
        while (offset < target.size) {
            val n = input.read(target, offset, target.size - offset)
            if (n < 0) throw EOFException("stream ended")
            offset += n
        }
    }

    private companion object {
        const val WORKER_JOIN_MS = 500L
        const val DRAINER_JOIN_MS = 200L
    }
}
