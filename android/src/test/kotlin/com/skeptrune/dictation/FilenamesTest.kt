package com.skeptrune.dictation

import org.junit.Assert.*
import org.junit.Test

class FilenamesTest {
    private val files = Filenames(listOf(".env", ".gitignore", "AGENTS.md", "README.md", "Example"))

    @Test fun spellingsAndPunctuation() {
        assertEquals(".env", files.format("Dot env."))
        assertEquals(".env", files.format(".ENV."))
        assertEquals(".env", files.format("dot E.N.V."))
        assertEquals("In the .env file.", files.format("In the dot. Env file."))
        assertEquals("Put .env in .gitignore.", files.format("Put dot E N V in dot git ignore."))
        assertEquals("Check AGENTS.md and README.md.", files.format("Check agents.md and read me dot M D."))
    }

    @Test fun preservesOtherWordsAndPaths() {
        for (text in listOf("env", "dotenv", "environment", "dot envy", "dot environment", "my.env",
            "example.env.local", ".envrc", "3.14", "end. Env file", "dot config", "README", "agents")) {
            assertEquals(text, files.format(text))
        }
        assertEquals("dot env", Filenames(emptyList()).format("dot env"))
    }

    @Test fun onlySavedDotfilesNeedWordSpacing() {
        assertTrue(files.startsWithDotfile(".env file"))
        assertTrue(files.startsWithDotfile(".gitignore"))
        assertFalse(files.startsWithDotfile(".env_backup"))
        assertFalse(files.startsWithDotfile(".com"))
        assertFalse(files.startsWithDotfile("."))
    }

    @Test fun ambiguousLetterRequiresLocalFilenameAndMatchingContext() {
        val cloud = "The dot n file goes here."
        assertEquals("The .env file goes here.", files.formatCloud(cloud, "The .env file"))
        assertEquals(cloud, files.formatCloud(cloud, ""))
        assertEquals(cloud, files.formatCloud(cloud, "Another .env file"))
        assertEquals(cloud, files.formatCloud(cloud, "The .env key"))
        assertEquals(cloud, files.formatCloud(cloud, "The .env filename"))
        assertEquals(cloud, files.formatCloud(cloud, "The .gitignore file"))
        assertEquals(cloud, files.formatCloud(cloud, "The .unknown file"))
        assertEquals("The dot x file", files.formatCloud("The dot x file", "The .env file"))
        assertEquals("The .n file", Filenames(listOf(".n", ".env")).formatCloud("The dot n file", "The .env file"))
        assertEquals("dot n", files.formatCloud("dot n", ".env"))
    }

    @Test fun cloudContextPreservesLeadingDotsWithinTheLimit() {
        assertEquals(listOf("the .env file", "Example", "AGENTS.md"),
            cloudTerms(listOf(".env", "Example", "AGENTS.md")))
        assertFalse(validVocabulary(".env, " + "a".repeat(1994)))
    }
}
