package com.skeptrune.dictation

import android.Manifest.permission.RECORD_AUDIO
import android.graphics.Insets
import android.os.Looper
import android.text.InputType
import android.view.View.MeasureSpec
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.widget.Button
import android.widget.EditText
import kotlinx.coroutines.CompletableDeferred
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class VoiceServiceTest {
    // Replace only the audio source and the OS keyboard switch. Keep the real
    // view, coroutine lifetime and Android input connection.
    class TestKeyboard : VoiceService() {
        val field = EditorInfo().apply {
            inputType = InputType.TYPE_CLASS_TEXT
            packageName = "example.editor"
        }
        lateinit var connection: BaseInputConnection
        val result = CompletableDeferred<Result>()
        var starts = 0
        var switches = 0
        var local = false

        override fun getCurrentInputEditorInfo() = field
        override fun getCurrentInputConnection() = connection
        override fun returnToKeyboard(visible: Boolean) { switches++ }
        override suspend fun transcribe(
            turn: Dictation, privateField: Boolean, meter: (Int, Float) -> Unit, finishing: () -> Unit
        ): Result {
            starts++
            local = privateField
            while (!turn.stopped) kotlinx.coroutines.delay(10)
            finishing()
            return result.await()
        }
    }

    private val controller = Robolectric.buildService(TestKeyboard::class.java)
    private val keyboard = controller.get()
    private lateinit var buttons: ViewGroup
    private val main = shadowOf(Looper.getMainLooper())

    @Before fun create() {
        controller.create()
        shadowOf(keyboard.application).grantPermissions(RECORD_AUDIO)
        keyboard.connection = BaseInputConnection(EditText(keyboard), true)
        val view = keyboard.onCreateInputView() as ViewGroup
        buttons = view.getChildAt(view.childCount - 1) as ViewGroup
    }

    @After fun destroy() {
        controller.destroy()
        main.idle()
    }

    private fun start() {
        keyboard.onStartInputView(keyboard.field, false)
        main.idle()
    }

    private fun tap(label: String) {
        (0 until buttons.childCount).map { buttons.getChildAt(it) as Button }
            .single { it.text == label }.performClick()
        main.idleFor(20, java.util.concurrent.TimeUnit.MILLISECONDS)
    }

    @Test fun voiceMatchesMeasuredKeyboardAndClearsNavigationControls() {
        val height = keyboard.dp(390)
        Preferences(keyboard).keyboardHeightPx = height
        val view = keyboard.onCreateInputView() as ViewGroup
        val actions = view.getChildAt(view.childCount - 1) as ViewGroup
        fun checkLayout(bottomGap: Int) {
            view.measure(MeasureSpec.makeMeasureSpec(keyboard.dp(400), MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(keyboard.dp(860), MeasureSpec.AT_MOST))
            view.layout(0, 0, view.measuredWidth, view.measuredHeight)
            assertEquals(height, view.height)
            assertEquals(bottomGap, view.height - actions.bottom)
            for (i in 0 until actions.childCount) {
                val button = actions.getChildAt(i)
                assertTrue(button.height >= keyboard.dp(48))
                assertTrue(actions.top + button.bottom <= height - bottomGap)
            }
        }
        checkLayout(keyboard.dp(48) + keyboard.dp(20))
        val gestures = keyboard.dp(70)
        view.dispatchApplyWindowInsets(WindowInsets.Builder()
            .setInsets(WindowInsets.Type.mandatorySystemGestures(), Insets.of(0, 0, 0, gestures))
            .build())
        checkLayout(gestures + keyboard.dp(20))
    }

    @Test fun passwordsNeverStartRecording() {
        keyboard.field.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
        start()
        assertEquals(0, keyboard.starts)
        tap("Keyboard")
        assertEquals(1, keyboard.switches)
    }

    @Test fun doneInsertsOnceAndReturns() {
        keyboard.connection.commitText("Hello", 1)
        start()
        assertEquals(1, keyboard.starts)
        tap("Done")
        keyboard.result.complete(Result("world.", true))
        main.idle()
        keyboard.onFinishInputView(true)
        keyboard.onWindowHidden()
        assertEquals("Hello world.", keyboard.connection.editable.toString())
        assertEquals(1, keyboard.switches)
    }

    @Test fun dotfileStartsASeparateWordAtTheCursor() {
        Preferences(keyboard).vocabulary = ".env"
        keyboard.connection.commitText("Check", 1)
        start()
        tap("Done")
        keyboard.result.complete(Result(".env", false))
        main.idle()
        assertEquals("Check .env", keyboard.connection.editable.toString())
    }

    @Test fun cancelDiscardsPendingText() {
        start()
        tap("Cancel")
        keyboard.result.complete(Result("Discard this.", false))
        main.idle()
        assertEquals("", keyboard.connection.editable.toString())
        assertEquals(1, keyboard.switches)
    }

    @Test fun privacyChangeCancelsCloudTurn() {
        start()
        keyboard.field.imeOptions = EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        keyboard.onStartInputView(keyboard.field, true)
        assertEquals(1, keyboard.switches)
        start()
        assertTrue(keyboard.local)
        keyboard.onWindowHidden()
        assertEquals(2, keyboard.switches)
    }

    @Test fun changedEditorNeverGetsLateText() {
        start()
        tap("Done")
        val previous = keyboard.connection
        keyboard.connection = BaseInputConnection(EditText(keyboard), true)
        keyboard.result.complete(Result("Do not insert.", true))
        main.idle()
        assertEquals("", previous.editable.toString())
        assertEquals("", keyboard.connection.editable.toString())
        assertEquals(1, keyboard.switches)
    }
}
