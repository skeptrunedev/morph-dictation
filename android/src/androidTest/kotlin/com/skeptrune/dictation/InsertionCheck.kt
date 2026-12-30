package com.skeptrune.dictation

import android.app.Dialog
import android.app.Instrumentation
import android.content.Context
import android.hardware.display.DisplayManager
import android.view.Display
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.widget.Button
import android.widget.EditText
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeout

// Exercise the installed service and a real Android editor without touching
// the foreground app. Substitute only the captured result and keyboard switch.
private class PracticeKeyboard(context: Context) : VoiceService() {
    init { attachBaseContext(context) }

    private val dialog = Dialog(context)
    val practice = EditText(context).apply {
        setText("Test")
        setSelection(text.length)
    }
    val info = EditorInfo()
    private val input = checkNotNull(practice.onCreateInputConnection(info))
    val finished = CompletableDeferred<Unit>()
    val transcript = CompletableDeferred<Result>()
    var switches = 0

    override fun getWindow() = dialog
    override fun getCurrentInputConnection() = input
    override fun getCurrentInputEditorInfo() = info
    override fun returnToKeyboard(visible: Boolean) {
        switches++
        finished.complete(Unit)
    }
    override suspend fun transcribe(
        turn: Dictation, privateField: Boolean, meter: (Int, Float) -> Unit, finishing: () -> Unit
    ): Result {
        val result = transcript.await()
        check(turn.stopped)
        finishing()
        return result
    }
}

suspend fun Instrumentation.verifyInsertion(result: Result) {
    lateinit var keyboard: PracticeKeyboard
    runOnMainSync {
        val display = targetContext.getSystemService(DisplayManager::class.java)
            .getDisplay(Display.DEFAULT_DISPLAY)
        val context = targetContext.createWindowContext(display, WindowManager.LayoutParams.TYPE_APPLICATION, null)
        keyboard = PracticeKeyboard(context)
        val view = keyboard.onCreateInputView() as ViewGroup
        val buttons = view.getChildAt(view.childCount - 1) as ViewGroup
        keyboard.onStartInputView(keyboard.info, false)
        val done = (0 until buttons.childCount).map { buttons.getChildAt(it) as Button }
            .single { it.text == "Done" }
        check(done.performClick())
        keyboard.transcript.complete(result)
    }
    withTimeout(5000) { keyboard.finished.await() }
    runOnMainSync {
        keyboard.onFinishInputView(true)
        keyboard.onWindowHidden()
        check(keyboard.switches == 1)
        check(keyboard.practice.text.toString() == "Test ${result.text.trim()}")
    }
}
