package com.skeptrune.dictation

import android.util.Base64
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONArray
import org.json.JSONObject
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.TimeUnit
import kotlin.math.roundToInt

/** One socket per microphone activation. Buffer only during the handshake.
 * On a slow connection stop uploading and let the local stream finish. */
class CodexStream(
    key: String,
    terms: List<String>,
    private val route: (String) -> Unit
) : WebSocketListener() {
    private val result = CompletableDeferred<String?>()
    private val ready = CompletableDeferred<Boolean>()
    private val pending = mutableListOf<String>()
    private val resampler = Resampler(SAMPLE_RATE, CLOUD_RATE)
    private val update = JSONObject().apply {
        put("type", "session.update")
        put("session", JSONObject().apply {
            put("type", "realtime")
            put("model", MODEL)
            put("output_modalities", JSONArray().put("text"))
            put("instructions", "Transcribe the user's speech.")
            put("audio", JSONObject().apply {
                put("input", JSONObject().apply {
                    put("format", JSONObject().apply {
                        put("type", "audio/pcm")
                        put("rate", CLOUD_RATE)
                    })
                    put("turn_detection", JSONObject.NULL)
                    put("transcription", JSONObject().apply {
                        put("model", TRANSCRIBE_MODEL)
                        put("language", "en")
                        val prompt = cloudPrompt(terms)
                        if (prompt.isNotEmpty()) put("prompt", prompt)
                    })
                })
            })
        })
    }.toString()
    private val socket = client.newWebSocket(
        Request.Builder().url(URL).header("Authorization", "Bearer $key").build(), this
    )

    suspend fun watchSetup() {
        if (withTimeoutOrNull(5000) { ready.await() } == null) offline("Slow connection")
    }

    @Synchronized
    fun append(pcm: ShortArray) {
        if (result.isCompleted) return
        val samples = resampler.resample(pcm)
        if (samples.isEmpty()) return
        val bytes = ByteBuffer.allocate(samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
        bytes.asShortBuffer().put(samples)
        val audio = Base64.encodeToString(bytes.array(), Base64.NO_WRAP)
        val message = """{"type":"input_audio_buffer.append","audio":"$audio"}"""
        if (!ready.isCompleted) {
            pending.add(message)
        } else if (socket.queueSize() > 320_000 || !socket.send(message)) {
            offline("Slow connection")
        }
    }

    suspend fun finish(): String? {
        val text = withTimeoutOrNull(8000) {
            if (ready.await() && !result.isCompleted) {
                if (!socket.send("""{"type":"input_audio_buffer.commit"}""")) offline("Disconnected")
            }
            result.await()
        }
        if (!result.isCompleted) offline("Slow response")
        return text
    }

    @Synchronized
    private fun offline(reason: String) {
        if (result.complete(null)) {
            ready.complete(false)
            pending.clear()
            socket.cancel()
            route("On device · $reason")
        }
    }

    @Synchronized
    fun cancel() {
        ready.complete(false)
        result.complete(null)
        pending.clear()
        socket.cancel()
    }

    @Synchronized
    override fun onMessage(webSocket: WebSocket, text: String) {
        if (result.isCompleted) return
        try {
            val event = JSONObject(text)
            when (event.getString("type")) {
                "session.created" -> if (!webSocket.send(update)) offline("Disconnected")
                "session.updated" -> {
                    if (!pending.all { webSocket.send(it) }) return offline("Disconnected")
                    pending.clear()
                    ready.complete(true)
                    route("Codex · Cloud")
                }
                "conversation.item.input_audio_transcription.completed" -> {
                    val transcript = event.optString("transcript").trim()
                    if (transcript.isBlank()) return offline("Empty result")
                    result.complete(transcript)
                    webSocket.close(1000, null)
                }
                "conversation.item.input_audio_transcription.failed", "error" -> offline("Codex unavailable")
            }
        } catch (_: org.json.JSONException) {
            offline("Invalid response")
        }
    }

    override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
        offline(when (response?.code) {
            401, 403 -> "Check API key"
            402 -> "Check billing"
            429 -> "Rate limited"
            else -> "Connection lost"
        })
    }

    override fun onClosing(webSocket: WebSocket, code: Int, reason: String) = offline("Disconnected")

    companion object {
        // Codex Realtime through the CLI proxy. The proxy maps gpt-realtime to
        // the Codex live model, and accepts only 24 kHz or higher PCM input.
        private const val URL = "wss://hp-ubuntu.taila7d3a9.ts.net:8317/v1/realtime?model=gpt-realtime"
        private const val MODEL = "gpt-realtime"
        private const val TRANSCRIBE_MODEL = "gpt-4o-transcribe"
        private const val CLOUD_RATE = 24000
        internal val client = OkHttpClient.Builder()
            .connectTimeout(3, TimeUnit.SECONDS)
            .pingInterval(5, TimeUnit.SECONDS)
            .followRedirects(false)
            .retryOnConnectionFailure(false)
            .build()
    }
}

/** Codex accepts at most 1,024 characters for the transcription prompt. */
internal fun cloudPrompt(terms: List<String>, limit: Int = 1024): String {
    val prompt = StringBuilder()
    for (term in terms) {
        val piece = if (prompt.isEmpty()) term else ", $term"
        if (prompt.length + piece.length > limit) {
            return if (prompt.isEmpty()) term.take(limit) else prompt.toString()
        }
        prompt.append(piece)
    }
    return prompt.toString()
}

/** Linear interpolation from the microphone's rate to the cloud model's rate. */
class Resampler(private val inputRate: Int, private val outputRate: Int) {
    private var buffer = ShortArray(0)
    private var base = 0L
    private var nextOutput = 0L
    private val step = inputRate.toDouble() / outputRate

    fun resample(input: ShortArray): ShortArray {
        if (input.isEmpty()) return ShortArray(0)
        val merged = ShortArray(buffer.size + input.size)
        buffer.copyInto(merged)
        input.copyInto(merged, buffer.size)
        buffer = merged
        val maxOut = buffer.size * outputRate / inputRate + 2
        val out = ShortArray(maxOut)
        var count = 0
        while (count < maxOut) {
            val x = nextOutput * step
            val index = x.toLong()
            val offset = index - base
            if (offset + 1 >= buffer.size) break
            val i = offset.toInt()
            val a = buffer[i].toInt()
            val b = buffer[i + 1].toInt()
            val fraction = x - index
            out[count++] = (a + (b - a) * fraction).roundToInt().toShort()
            nextOutput++
        }
        val keepFrom = (nextOutput * step).toLong()
        val drop = (keepFrom - base).toInt().coerceIn(0, buffer.size)
        if (drop > 0) {
            buffer = buffer.copyOfRange(drop, buffer.size)
            base += drop
        }
        return out.copyOf(count)
    }
}
