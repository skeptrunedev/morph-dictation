package com.skeptrune.dictation

fun insertion(value: String, before: Char?, after: Char?, startsWithDotfile: Boolean = false): String {
    val text = value.trim()
    if (text.isEmpty()) return ""
    val spaceBefore = before != null && !before.isWhitespace() && before !in "([{“‘/" &&
        (startsWithDotfile || text.first() !in ".,?!:;)]}”’")
    val spaceAfter = after?.isLetterOrDigit() == true && text.last() !in "([{“‘/"
    return (if (spaceBefore) " " else "") + text + (if (spaceAfter) " " else "")
}
