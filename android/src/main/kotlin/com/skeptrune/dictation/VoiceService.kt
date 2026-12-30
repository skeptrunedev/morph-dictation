package com.skeptrune.dictation

import android.Manifest.permission.RECORD_AUDIO
import android.content.Context
import android.content.res.Configuration
import android.content.pm.PackageManager.PERMISSION_GRANTED
import android.graphics.Canvas
import android.graphics.Paint
import android.inputmethodservice.InputMethodService
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.WindowInsets
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import kotlinx.coroutines.*
import java.util.Locale

private class Levels(context: Context) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = mint }
    private val levels = FloatArray(38)
    private var head = 0

    fun update(level: Float) {
        levels[head] = level
        head = (head + 1) % levels.size
        invalidate()
    }

    fun reset() {
        levels.fill(0f)
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val step = width.toFloat() / levels.size
        val y = height * 0.5f
        val r = step * 0.23f
        for (i in levels.indices) {
            val x = (i + 0.5f) * step
            val h = r + (y - r) * kotlin.math.sqrt(levels[(head + i) % levels.size])
            canvas.drawRoundRect(x - r, y - h, x + r, y + h, r, r, paint)
        }
    }
}

private fun EditorInfo.isPassword(): Boolean {
    val variation = inputType and InputType.TYPE_MASK_VARIATION
    return when (inputType and InputType.TYPE_MASK_CLASS) {
        InputType.TYPE_CLASS_NUMBER -> variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD
        InputType.TYPE_CLASS_TEXT -> variation == InputType.TYPE_TEXT_VARIATION_PASSWORD ||
            variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
            variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD
        else -> false
    }
}

private data class Editor(
    val packageName: String, val fieldId: Int, val type: Int, val privateField: Boolean
) {
    constructor(info: EditorInfo) : this(info.packageName.orEmpty(), info.fieldId, info.inputType,
        info.imeOptions and EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0)
}

open class VoiceService : InputMethodService() {
    private var editor: Editor? = null
    private var target: InputConnection? = null
    private var ownsView = false
    private val scope = MainScope()
    private var job: Job? = null
    private var active: Dictation? = null
    private lateinit var source: TextView
    private lateinit var timer: TextView
    private lateinit var preview: TextView
    private lateinit var levels: Levels
    private lateinit var done: Button

    override fun onEvaluateFullscreenMode() = false

    override fun onCreateInputView(): View {
        val compact = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
        val margin = dp(if (compact) 10 else 20)
        val measured = Preferences(this).keyboardHeightPx
        source = label("Morph Dictation", 15, mint, true)
        timer = label("", 15, muted).apply { gravity = Gravity.END }
        preview = label("Listening…", 19).apply {
            gravity = Gravity.CENTER_VERTICAL
        }
        levels = Levels(this)
        done = action("Done", true) {
            val turn = active
            if (turn == null) leave()
            else {
                turn.stopped = true
                finishing()
            }
        }
        return LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(ink)
            // The keyboard switcher and down arrow sit over the IME window.
            // Reserve their touch targets inside the measured height.
            fun size(barsBottom: Int, navBottom: Int) {
                val controls = maxOf(barsBottom, dp(48))
                setPadding(dp(22), margin, dp(22), controls + margin)
                minimumHeight = if (measured > 0) measured else {
                    minOf(dp(350) + navBottom, resources.displayMetrics.heightPixels / 2)
                }
            }
            size(0, 0)
            setOnApplyWindowInsetsListener { view, insets ->
                val root = view.rootWindowInsets ?: insets
                size(root.getInsets(WindowInsets.Type.systemBars() or
                    WindowInsets.Type.mandatorySystemGestures()).bottom,
                    root.getInsets(WindowInsets.Type.navigationBars()).bottom)
                insets
            }
            row(pair(source, timer))
            addView(preview, LinearLayout.LayoutParams(-1, 0, 1f))
            addView(levels, LinearLayout.LayoutParams(-1, dp(if (compact) 24 else 48)))
            row(pair(action("Cancel") { leave() }, done), if (compact) 8 else 18)
        }
    }

    override fun onStartInputView(info: EditorInfo, restarting: Boolean) {
        super.onStartInputView(info, restarting)
        val field = Editor(info)
        if (ownsView) {
            // Android can restart input with a new connection while the old
            // transcript is in flight. Never redirect a turn into another field.
            if (!restarting || field != editor || target !== currentInputConnection) leave()
            return
        }
        ownsView = true
        editor = field
        target = currentInputConnection
        done.isEnabled = true
        done.text = "Done"
        timer.text = "0:00"
        preview.text = "Listening…"
        levels.reset()
        source.text = "Morph Dictation"
        if (info.isPassword()) return problem("Dictation is disabled in password fields.")
        if (checkSelfPermission(RECORD_AUDIO) != PERMISSION_GRANTED)
            return problem("Open Morph Dictation and allow microphone access.")
        val connection = target ?: return problem("Tap a text field first.")
        window.window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        lateinit var turn: Dictation
        fun display(block: () -> Unit) {
            scope.launch { if (turn === active) block() }
        }
        turn = Dictation(applicationContext, { display { source.text = it } }, { text ->
            display { if (text.isNotBlank()) preview.text = text.takeLast(96) }
        })
        active = turn
        job = scope.launch {
            try {
                val result = transcribe(turn, field.privateField, { seconds, peak ->
                    display {
                        levels.update(peak)
                        timer.text = String.format(Locale.US, "%d:%02d", seconds / 60, seconds % 60)
                    }
                }, { display { finishing() } })
                if (turn !== active) return@launch
                if (connection !== currentInputConnection || field != currentInputEditorInfo?.let(::Editor)) {
                    leave()
                    return@launch
                }
                if (result.text.isBlank()) return@launch problem("No speech detected. Tap the mic to try again.")
                val text = insertion(result.text, connection.getTextBeforeCursor(1, 0)?.lastOrNull(),
                    connection.getTextAfterCursor(1, 0)?.firstOrNull(), turn.filenames.startsWithDotfile(result.text))
                if (connection.commitText(text, 1)) leave() else problem("Could not insert text in this field.")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (turn !== active) return@launch
                android.util.Log.w("Dictation", "Dictation failed: ${e.javaClass.simpleName}")
                problem(if (turn.stopped) "Check your offline model in Morph Dictation."
                    else "Could not record. Check microphone access and try again.")
            }
        }
    }

    protected open suspend fun transcribe(
        turn: Dictation,
        privateField: Boolean,
        meter: (Int, Float) -> Unit,
        finishing: () -> Unit
    ): Result = withContext(Dispatchers.IO) {
        turn.run(!privateField && hasInternet(applicationContext)) { emit ->
            turn.record(meter, emit)
            finishing()
        }
    }

    private fun finishing() {
        done.text = "Finishing…"
        done.isEnabled = false
    }

    private fun problem(message: String) {
        clearTurn()
        preview.text = message
        done.text = "Keyboard"
        done.isEnabled = true
    }

    private fun clearTurn() {
        active?.stopped = true
        active = null
        job?.cancel()
        job = null
        window.window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    private fun leave(visible: Boolean = true) {
        if (!ownsView) return
        ownsView = false
        target = null
        editor = null
        clearTurn()
        preview.text = ""
        returnToKeyboard(visible)
    }

    protected open fun returnToKeyboard(visible: Boolean) {
        if (!switchToPreviousInputMethod() && visible && !switchToNextInputMethod(false)) {
            getSystemService(InputMethodManager::class.java).showInputMethodPicker()
        }
    }

    override fun onFinishInputView(finishingInput: Boolean) {
        leave(visible = false)
        super.onFinishInputView(finishingInput)
    }

    override fun onWindowHidden() {
        leave(visible = false)
        super.onWindowHidden()
    }

    override fun onUnbindInput() {
        leave(visible = false)
        super.onUnbindInput()
    }

    override fun onDestroy() {
        clearTurn()
        scope.cancel()
        super.onDestroy()
    }
}
