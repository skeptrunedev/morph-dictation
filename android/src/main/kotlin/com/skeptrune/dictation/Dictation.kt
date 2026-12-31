package com.skeptrune.dictation

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.SystemClock
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.atomic.AtomicReference

const val SAMPLE_RATE = 16000
const val FRAME = SAMPLE_RATE / 10

data class Result(val text: String, val cloud: Boolean)

fun hasInternet(context: Context): Boolean {
    val network = context.getSystemService(ConnectivityManager::class.java)
    val caps = network.getNetworkCapabilities(network.activeNetwork) ?: return false
    return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) &&
        caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
        caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_SUSPENDED)
}

class Dictation(
    private val context: Context,
    private val route: (String) -> Unit,
    private val preview: (String) -> Unit
) {
    @Volatile var stopped = false
    private val prefs = Preferences(context)
    private val terms = prefs.terms
    val filenames by lazy { Filenames(terms) }

    // Both paths consume the same frames. No replay after a disconnect, no
    // file on disk and only one final result, even if the cloud replies late.
    suspend fun run(
        online: Boolean,
        capture: suspend ((ShortArray) -> Unit) -> Unit
    ): Result = coroutineScope {
        // Do not lose the beginning of a word to Keystore or TLS setup.
        // The microphone has a five minute cap, bounding the raw queue to 9.6 MB.
        val audio = Channel<ShortArray>(Channel.UNLIMITED)
        launch(Dispatchers.IO) {
            try {
                capture { audio.trySend(it) }
            } finally {
                audio.close()
            }
        }
        val frames = Channel<ShortArray>(Channel.UNLIMITED)
        val latestPreview = AtomicReference("")
        val local = async(Dispatchers.Default) {
            try {
                LocalModel.listen(context, terms, frames) {
                    val text = filenames.format(it)
                    latestPreview.set(text)
                    preview(text)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                android.util.Log.w("Dictation", "Local recognition failed: ${e.javaClass.simpleName}")
                null
            } finally {
                frames.cancel()
            }
        }
        val cloud = if (online && !prefs.localOnly && prefs.hasKey) {
            route("Connecting to Codex")
            try {
                prefs.readKey()?.let { CodexStream(it, cloudTerms(terms), route) }
            } catch (_: Exception) {
                route("On device · Check API key")
                null
            }
        } else {
            route("On device · Moonshine")
            null
        }
        val watchdog = launch { cloud?.watchSetup() }
        try {
            for (frame in audio) {
                currentCoroutineContext().ensureActive()
                frames.trySend(frame)
                cloud?.append(frame)
            }
            frames.close()
            val transcript = cloud?.finish()
            if (!transcript.isNullOrBlank()) {
                local.cancel()
                Result(filenames.formatCloud(transcript, latestPreview.get()), true)
            } else {
                val text = local.await() ?: error("Check the offline model in Morph Dictation")
                Result(filenames.format(text), false)
            }
        } finally {
            audio.cancel()
            frames.cancel()
            watchdog.cancel()
            cloud?.cancel()
        }
    }

    @SuppressLint("MissingPermission") // Checked by VoiceService before starting.
    suspend fun record(level: (Int, Float) -> Unit, emit: (ShortArray) -> Unit) {
        withContext(Dispatchers.IO) {
            val recorder = AudioRecord.Builder()
                .setAudioSource(MediaRecorder.AudioSource.VOICE_RECOGNITION)
                .setAudioFormat(AudioFormat.Builder().setSampleRate(SAMPLE_RATE)
                    .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
                .setBufferSizeInBytes(SAMPLE_RATE)
                .build()
            try {
                currentCoroutineContext().ensureActive()
                if (stopped) return@withContext
                recorder.startRecording()
                check(recorder.recordingState == AudioRecord.RECORDSTATE_RECORDING)
                var samples = 0
                var lastRead = SystemClock.elapsedRealtime()
                while (!stopped && samples < SAMPLE_RATE * 300) {
                    val data = ShortArray(FRAME)
                    var count = 0
                    // A blocking read may never wake up if the current audio
                    // device vanishes. Poll in short, cancellable intervals.
                    while (!stopped && count < FRAME) {
                        currentCoroutineContext().ensureActive()
                        val n = recorder.read(data, count, FRAME - count, AudioRecord.READ_NON_BLOCKING)
                        check(n >= 0) { "Microphone unavailable" }
                        if (n == 0) {
                            check(SystemClock.elapsedRealtime() - lastRead < 2500) { "Microphone stalled" }
                            delay(15)
                        } else {
                            count += n
                            lastRead = SystemClock.elapsedRealtime()
                        }
                    }
                    currentCoroutineContext().ensureActive()
                    if (count == 0) break
                    emit(if (count == FRAME) data else data.copyOf(count))
                    samples += count
                    val peak = data.maxOf { kotlin.math.abs(it.toInt()) }
                    level(samples / SAMPLE_RATE, (peak / 7000f).coerceAtMost(1f))
                }
            } finally {
                recorder.release()
            }
        }
    }
}
