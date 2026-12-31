package com.skeptrune.dictation

import android.Manifest.permission.RECORD_AUDIO
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager.PERMISSION_GRANTED
import android.os.Bundle
import android.provider.Settings
import android.text.InputType
import android.view.View
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView
import android.widget.Toast
import kotlinx.coroutines.*

class SettingsActivity : Activity() {
    private val scope = MainScope()
    private val prefs by lazy { Preferences(this) }
    private lateinit var offline: TextView
    private lateinit var download: View
    private lateinit var permission: View
    private lateinit var status: TextView
    private lateinit var key: EditText
    private lateinit var forget: View

    private fun field(hint: String) = EditText(this).apply {
        this.hint = hint
        setTextColor(white)
        setHintTextColor(muted)
        textSize = 16f
        setPadding(dp(16), dp(14), dp(16), dp(14))
        background = rounded(panel, 16)
        isSaveEnabled = false
        importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
    }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val practice = field("Try dictation here").apply {
            minLines = 2
            maxLines = 5
            contentDescription = "Practice"
        }
        val scroll = ScrollView(this).apply {
            setBackgroundColor(ink)
            setOnApplyWindowInsetsListener { view, insets ->
                val bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.ime())
                view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
                // Only the editor can see the height of the regular keyboard.
                // Ignore password/number layouts and our own voice panel.
                if (practice.hasFocus() && insets.isVisible(WindowInsets.Type.ime())) {
                    val ime = Settings.Secure.getString(contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)
                    if (ime != null && ime.substringBefore('/') != packageName) {
                        prefs.keyboardHeightPx = insets.getInsets(WindowInsets.Type.ime()).bottom
                    }
                }
                insets
            }
        }
        val stack = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(24), dp(30), dp(24), dp(32))
        }
        scroll.addView(stack)
        setContentView(scroll)

        stack.row(label("Morph Dictation", 30, white, true))
        status = label("", 15, mint)
        stack.row(status, 8)
        stack.row(label("Tap your keyboard mic, speak, then tap Done. Your words appear at the cursor.", 16, muted), 16)
        stack.row(practice, 14)
        stack.row(Switch(this).apply {
            text = "On device only"
            textSize = 18f
            setTextColor(white)
            minHeight = dp(48)
            isChecked = prefs.localOnly
            setOnCheckedChangeListener { _, value -> prefs.localOnly = value }
        }, 16)
        stack.row(label("When off, Codex receives audio through the CLI proxy over a working connection. Moonshine previews English on your phone and finishes if the connection drops. Recordings are never saved.", 15, muted))
        offline = label("Checking offline model…", 15, mint)
        stack.row(offline, 16)
        download = action("Download English · 269 MB", true) { install() }.apply { visibility = View.GONE }
        stack.row(download, 12)

        stack.row(label("Keyboard", 20, white, true), 24)
        permission = action("Allow microphone") { requestPermissions(arrayOf(RECORD_AUDIO), 1) }
        stack.row(permission, 10)
        stack.row(action("Manage keyboards") { startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS)) }, 10)
        stack.row(label("Keep your typing keyboard selected. Enable Morph Dictation and turn off other voice keyboards.", 15, muted), 10)
        val futo = packageManager.getLaunchIntentForPackage("org.futo.inputmethod.latin")
        if (futo != null) {
            stack.row(action("Open FUTO voice settings") {
                startActivity(futo.putExtra("navDest", "voiceInput"))
            }, 12)
            stack.row(label("In FUTO, turn on the first switch to use an external voice app.", 15, muted), 10)
        }

        stack.row(label("CLI proxy API key", 20, white, true), 24)
        key = field("").apply {
            isSingleLine = true
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
        }
        stack.row(key, 12)
        forget = action("Remove") { saveKey("") }
        stack.row(pair(forget, action("Save key", true) {
            if (key.text.isNotBlank()) saveKey(key.text.toString())
        }), 12)

        stack.row(label("Vocabulary", 20, white, true), 24)
        stack.row(label("Separate names and terms with commas or new lines. Moonshine uses these on your phone. Codex receives them as a prompt during cloud dictation.", 15, muted), 6)
        val terms = field("Names and terms").apply { setText(prefs.vocabulary) }
        stack.row(terms, 12)
        stack.row(action("Save vocabulary") {
            val value = terms.text.toString()
            if (!validVocabulary(value)) {
                terms.error = "Use up to 100 terms and 2,000 characters including separators. Avoid angle brackets and control characters."
            } else {
                prefs.vocabulary = value
                Toast.makeText(this, "Vocabulary saved", Toast.LENGTH_SHORT).show()
            }
        }, 12)
        refreshKey()
        scope.launch {
            val present = withContext(Dispatchers.IO) { LocalModel.installed(applicationContext) }
            showModel(present)
        }
    }

    override fun onResume() {
        super.onResume()
        val enabled = getSystemService(InputMethodManager::class.java)
            .enabledInputMethodList.any { it.packageName == packageName }
        val allowed = checkSelfPermission(RECORD_AUDIO) == PERMISSION_GRANTED
        permission.visibility = if (allowed) View.GONE else View.VISIBLE
        status.text = when {
            !allowed -> "Microphone access needed"
            !enabled -> "Enable Morph in Manage keyboards"
            else -> "Voice keyboard enabled"
        }
    }

    private fun showModel(present: Boolean) {
        offline.text = if (present) "Moonshine Medium · English installed" else "Offline model needed"
        download.visibility = if (present) View.GONE else View.VISIBLE
    }

    private fun install() {
        download.isEnabled = false
        scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    LocalModel.install(applicationContext) { text -> launch(Dispatchers.Main) { offline.text = text } }
                }
                showModel(true)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                offline.text = "Download interrupted. Tap Download to resume."
            } finally {
                download.isEnabled = true
            }
        }
    }

    private fun refreshKey() {
        key.text.clear()
        key.hint = if (prefs.hasKey) "Key saved on this device" else "Paste your API key"
        forget.visibility = if (prefs.hasKey) View.VISIBLE else View.GONE
    }

    private fun saveKey(value: String) {
        scope.launch {
            try {
                withContext(Dispatchers.IO) { prefs.saveKey(value) }
                refreshKey()
            } catch (_: Exception) {
                key.error = "Could not update the key"
            }
        }
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }
}
