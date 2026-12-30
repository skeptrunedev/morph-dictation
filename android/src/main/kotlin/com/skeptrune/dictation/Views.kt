package com.skeptrune.dictation

import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView

val ink = Color.rgb(16, 23, 24)
val panel = Color.rgb(34, 45, 46)
val mint = Color.rgb(144, 241, 205)
val muted = Color.rgb(178, 195, 192)
val white = Color.rgb(247, 250, 249)

fun Context.dp(value: Int) = (resources.displayMetrics.density * value).toInt()

fun Context.rounded(color: Int, radius: Int) = GradientDrawable().apply {
    setColor(color)
    cornerRadius = dp(radius).toFloat()
}

fun Context.label(title: String, sp: Int, color: Int = white, bold: Boolean = false) =
    TextView(this).apply {
        text = title
        textSize = sp.toFloat()
        setTextColor(color)
        if (bold) typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
    }

fun Context.action(title: String, primary: Boolean = false, click: () -> Unit) =
    Button(this).apply {
        isAllCaps = false
        text = title
        textSize = 16f
        setTextColor(if (primary) ink else white)
        background = rounded(if (primary) mint else panel, 28)
        minHeight = dp(50)
        setOnClickListener { click() }
    }

fun LinearLayout.row(view: android.view.View, top: Int = 0) {
    addView(view, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply { topMargin = context.dp(top) })
}

fun Context.pair(first: android.view.View, second: android.view.View) =
    LinearLayout(this).apply {
        gravity = Gravity.CENTER_VERTICAL
        addView(first, LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f))
        addView(second, LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f).apply { leftMargin = dp(12) })
    }
