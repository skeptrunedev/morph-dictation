package com.skeptrune.dictation

import ai.moonshine.voice.AssetDownloader
import ai.moonshine.voice.JNI
import ai.moonshine.voice.ModelSpec
import ai.moonshine.voice.Transcriber
import ai.moonshine.voice.TranscriptEvent
import android.content.Context
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File

object LocalModel {
    private const val ARCH = JNI.MOONSHINE_MODEL_ARCH_MEDIUM_STREAMING
    private val spec = ModelSpec.stt("en", ARCH, false)
    private val downloader by lazy { AssetDownloader() }
    private val lock = Mutex()
    private fun dir(context: Context) = File(context.noBackupFilesDir, "medium-en-26-11-02")

    fun installed(context: Context) = downloader.isModelPresent(dir(context), spec)

    @Synchronized
    fun install(context: Context, progress: (String) -> Unit) {
        downloader.ensureModelPresent(dir(context), spec) { _, index, count, bytes, total ->
            val percent = if (total > 0) "   ${100 * bytes / total}%" else ""
            progress("Downloading file $index of $count$percent")
        }
        check(installed(context))
    }

    // Each utterance owns a fresh stream. Release the native buffers, including
    // completed lines and their audio, even if the editor disappears midword.
    suspend fun listen(
        context: Context,
        terms: List<String>,
        chunks: ReceiveChannel<ShortArray>,
        preview: (String) -> Unit
    ): String = lock.withLock {
        check(installed(context)) { "Download English in Morph Dictation" }
        val transcriber = Transcriber()
        val lines = linkedMapOf<Long, String>()
        fun text() = lines.values.filter { it.isNotEmpty() }.joinToString(" ")
        try {
            transcriber.loadFromFiles(dir(context).absolutePath, ARCH)
            transcriber.updateInterval = 0.8
            if (terms.isNotEmpty()) transcriber.setKeyterms(terms)
            transcriber.addListener { event ->
                val line = when (event) {
                    is TranscriptEvent.LineTextChanged -> event.line
                    is TranscriptEvent.LineCompleted -> event.line
                    is TranscriptEvent.Error -> throw event.cause
                    else -> return@addListener
                }
                lines[line.id] = line.text.trim()
                preview(text())
            }
            transcriber.start()
            for (chunk in chunks) {
                currentCoroutineContext().ensureActive()
                transcriber.addAudio(FloatArray(chunk.size) { chunk[it] / 32768f }, SAMPLE_RATE)
            }
            transcriber.stop()
            text()
        } finally {
            transcriber.close()
        }
    }
}
