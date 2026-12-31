package com.skeptrune.dictation

private val dotfile = Regex("""\.[A-Za-z][A-Za-z0-9_-]*""")

// Cloud models trim punctuation from the ends of each hint. Keep the leading
// period inside a phrase. Moonshine receives the original spelling.
fun cloudTerms(terms: List<String>) = terms.map { if (dotfile.matches(it)) "the $it file" else it }

/** Only format filenames the user saved, and require an explicit dot. */
class Filenames(terms: List<String>) {
    private val names = terms.filter { dotfile.matches(it) || it.matches(markdown) }
    private val rules = names.map { name ->
        val stem = name.substringBefore('.').let { if (it.equals("readme", true)) "read ?me" else it }
        val extension = name.substringAfter('.')
        // The model can punctuate spelled letters or split "dot. Env".
        val suffix = when {
            extension.length <= 3 -> extension.toList().joinToString("[. ]*")
            extension.equals("gitignore", true) -> "git ?ignore"
            else -> extension
        }
        val separator = if (stem.isEmpty()) """(?:dot\.? +|\. *)""" else """(?: +dot\.? +|\. *)"""
        val pattern = Regex("""(?<![\w@.])$stem$separator$suffix(?![\w-]|\.\w)""", RegexOption.IGNORE_CASE)
        pattern to name
    }

    fun format(text: String): String {
        var formatted = text
        for ((pattern, name) in rules) formatted = pattern.replace(formatted, name)
        // A dictated filename on its own should be usable as a literal.
        val bare = formatted.removeSuffix(".")
        return if (bare in names) bare else formatted
    }

    fun startsWithDotfile(text: String) = text.startsWith('.') && dotfile.matchAt(text, 0)?.value in names

    // A short spoken suffix can lose sounds before "file". Require the same
    // prefix and following word in the independent preview. Never guess from
    // a single letter alone or overwrite a filename already recognized.
    fun formatCloud(text: String, preview: String): String {
        val formatted = format(text)
        if (preview.isEmpty() || names.isEmpty()) return formatted
        return partialFile.replace(formatted) { match ->
            val prefix = formatted.substring(0, match.range.first)
            val fragment = match.groupValues[1]
            names.firstOrNull { name ->
                name.startsWith('.') && name.length <= 4 && name.contains(fragment, ignoreCase = true) &&
                    preview.startsWith("$prefix$name", ignoreCase = true) &&
                    fileWord.matchesAt(preview, prefix.length + name.length)
            } ?: match.value
        }
    }

    private companion object {
        val markdown = Regex("""[A-Za-z][A-Za-z0-9_-]*\.md""", RegexOption.IGNORE_CASE)
        val partialFile = Regex("""\bdot ([a-z])(?= file\b)""", RegexOption.IGNORE_CASE)
        val fileWord = Regex(""" file\b""", RegexOption.IGNORE_CASE)
    }
}
