package com.skeptrune.dictation

import android.app.Activity
import android.app.Instrumentation
import android.os.Bundle
import android.util.Base64
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Runs on an attached phone with a fixture. Never opens the microphone. */
class DeviceCheck : Instrumentation() {
    private var additions: String? = null
    private var vocabularySample = false
    private var showSample = false

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        additions = arguments?.getString("addVocabulary")
        vocabularySample = arguments?.getString("vocabularySample") == "1"
        showSample = arguments?.getString("showSample") == "1"
        start()
    }

    private enum class Test { OFFLINE, ONLINE, DISCONNECT }

    override fun onStart() {
        val context = targetContext
        fun report(status: String) = sendStatus(0, Bundle().apply { putString("progress", status) })
        try {
            val prefs = Preferences(context)
            val existing = prefs.terms
            additions?.let {
                val extra = Base64.decode(it, Base64.DEFAULT).toString(Charsets.UTF_8).replace("\r\n", "\n")
                val merged = (existing + vocabularyTerms(extra)).distinct()
                val value = merged.joinToString(", ")
                check(validVocabulary(extra) && validVocabulary(value)) { "Invalid or oversized vocabulary" }
                if (merged != existing) prefs.vocabulary = value
                check(prefs.terms == merged)
            }
            val terms = prefs.terms
            report("Vocabulary: ${terms.size} terms, ${terms.size - existing.size} added")
            val key = File(context.noBackupFilesDir, "setup")
            if (key.exists()) {
                val value = try { key.readText().trim() } finally { check(key.delete()) }
                prefs.saveKey(value)
                check(value.isNotBlank() && prefs.readKey() == value)
            }
            report("Validated network = ${hasInternet(context)}, key saved = ${prefs.hasKey}")
            var last = ""
            LocalModel.install(context) {
                if (it.substringBefore("   ") != last) {
                    last = it.substringBefore("   ")
                    report(last)
                }
            }
            report("Model installed")
            val fixture = this.context.assets.open("sample.pcm").use { it.readBytes() }
            val input = ByteBuffer.wrap(fixture).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
            val tests = if (prefs.hasKey && !prefs.localOnly) Test.entries else listOf(Test.OFFLINE)
            runBlocking(Dispatchers.IO) {
                for (test in tests) {
                    input.rewind()
                    var ended = 0L
                    val started = System.nanoTime()
                    fun elapsed() = (System.nanoTime() - started) / 1_000_000
                    val connected = java.util.concurrent.atomic.AtomicBoolean()
                    var first = true
                    val turn = Dictation(context, { status ->
                        report("$test ${elapsed()} ms $status")
                        if (status == "Morph · Cloud") connected.set(true)
                    }, {
                        if (first && it.isNotBlank()) report("Preview at ${elapsed()} ms")
                        first = false
                    })
                    var dropped = false
                    val result = turn.run(test != Test.OFFLINE) { emit ->
                        while (input.remaining() >= FRAME) {
                            emit(ShortArray(FRAME).also { input.get(it) })
                            delay(100)
                            if (test == Test.DISCONNECT && connected.get() && !dropped) {
                                MorphStream.client.dispatcher.cancelAll()
                                dropped = true
                            }
                        }
                        ended = elapsed()
                    }
                    report("Cloud = ${result.cloud}, final in ${elapsed() - ended} ms, ${result.text.length} characters")
                    if (vocabularySample) {
                        if (showSample) report("$test sample: ${result.text}")
                        val matches = terms.indices.filter {
                            Regex("(?<!\\w)${Regex.escape(terms[it])}(?!\\w)").containsMatchIn(result.text)
                        }
                        report("$test exact vocabulary matches (zero based): $matches")
                        check(matches.isNotEmpty())
                    } else {
                        check(result.text.contains("best of times", true))
                        check(result.text.contains("worst of times", true))
                    }
                    check(result.cloud == (test == Test.ONLINE))
                    if (test == Test.DISCONNECT) check(dropped)
                    verifyInsertion(result)
                    report("$test inserted text exactly once")
                }
            }
            finish(Activity.RESULT_OK, Bundle().apply { putString("result", "PASS") })
        } catch (e: Throwable) {
            finish(Activity.RESULT_CANCELED, Bundle().apply {
                putString("failure", e.javaClass.name + " " + e.stackTrace.take(6))
            })
        }
    }
}
