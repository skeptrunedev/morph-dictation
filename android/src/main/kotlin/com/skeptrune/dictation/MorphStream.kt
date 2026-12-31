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

/** One socket per microphone activation. Buffer only during the handshake.
 * On a slow connection stop uploading and let the local stream finish. */
class MorphStream(
    key: String,
    terms: List<String>,
    private val route: (String) -> Unit
) : WebSocketListener() {
    private val result = CompletableDeferred<String?>()
    private val ready = CompletableDeferred<Boolean>()
    private val pending = mutableListOf<String>()
    private val update = JSONObject("""
        {"type":"session.update","session":{"type":"transcription","audio":{"input":{
          "format":{"type":"audio/pcm","rate":$SAMPLE_RATE},"turn_detection":null,
          "transcription":{"model":"morph-transcribe","language":"en","style":"clean",
                           "keyterms":${JSONArray(terms)}}}}}}
    """).toString()
    private val socket = client.newWebSocket(
        Request.Builder().url(URL).header("Authorization", "Bearer $key").build(), this
    )

    suspend fun watchSetup() {
        if (withTimeoutOrNull(4500) { ready.await() } == null) offline("Slow connection")
    }

    @Synchronized
    fun append(pcm: ShortArray) {
        if (result.isCompleted) return
        val bytes = ByteBuffer.allocate(pcm.size * 2).order(ByteOrder.LITTLE_ENDIAN)
        bytes.asShortBuffer().put(pcm)
        val audio = Base64.encodeToString(bytes.array(), Base64.NO_WRAP)
        val message = """{"type":"input_audio_buffer.append","audio":"$audio"}"""
        if (!ready.isCompleted) {
            pending.add(message)
        } else if (socket.queueSize() > 210_000 || !socket.send(message)) {
            offline("Slow connection")
        }
    }

    suspend fun finish(): String? {
        val text = withTimeoutOrNull(2200) {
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
                    route("Morph · Cloud")
                }
                "conversation.item.input_audio_transcription.completed" -> {
                    val transcript = event.optString("transcript").trim()
                    if (transcript.isBlank()) return offline("Empty result")
                    result.complete(transcript)
                    webSocket.close(1000, null)
                }
                "conversation.item.input_audio_transcription.failed", "error" -> offline("Morph unavailable")
            }
        } catch (_: org.json.JSONException) {
            offline("Invalid response")
        }
    }

    override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
        offline(when (response?.code) {
            401, 403 -> "Check API key"
            402 -> "Check billing"
            else -> "Connection lost"
        })
    }

    override fun onClosing(webSocket: WebSocket, code: Int, reason: String) = offline("Disconnected")

    companion object {
        private const val URL = "wss://api.morphllm.com/v1/realtime?intent=transcription&model=morph-transcribe"
        internal val client = OkHttpClient.Builder()
            .connectTimeout(2, TimeUnit.SECONDS)
            .pingInterval(5, TimeUnit.SECONDS)
            .followRedirects(false)
            .retryOnConnectionFailure(false)
            .build()
    }
}
