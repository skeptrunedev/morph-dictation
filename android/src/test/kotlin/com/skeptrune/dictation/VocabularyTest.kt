package com.skeptrune.dictation

import org.junit.Assert.*
import org.junit.Test

class VocabularyTest {
    @Test fun bothModelsGetTheSameSpellingOnlyOnce() {
        assertEquals(listOf("Acme", "New York", "AB123"),
            vocabularyTerms(" Acme, New York\nAB123, Acme,\n"))
        assertTrue(vocabularyTerms("").isEmpty())
    }

    @Test fun countsDistinctTermsAndCloudSeparators() {
        val hundred = (1..100).joinToString("\n")
        assertTrue(validVocabulary("$hundred, 1, "))
        assertFalse(validVocabulary("$hundred, 101"))
        val limit = "a".repeat(1997) + "\nb"
        assertTrue(validVocabulary(limit))
        assertFalse(validVocabulary(limit + "c"))
    }

    @Test fun cloudPromptStaysUnderTheLimitAtATermBoundary() {
        val terms = listOf("Alpha", "Beta", "Gamma")
        assertEquals("Alpha, Beta, Gamma", cloudPrompt(terms))
        assertEquals("Alpha, Beta", cloudPrompt(terms, 11))
        assertEquals("Alphabet", cloudPrompt(listOf("Alphabetical"), 8))
    }

    @Test fun disallowsSpecialTagsAndControlCharacters() {
        assertFalse(validVocabulary("abc, <def>"))
        assertFalse(validVocabulary("abc\tdef"))
    }
}
