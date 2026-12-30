package com.skeptrune.dictation

import org.junit.Assert.assertEquals
import org.junit.Test

class InsertionTest {
    @Test fun noExtraSpace() {
        assertEquals("Hello.", insertion(" Hello. ", null, null))
        assertEquals("test", insertion("test", ' ', '.'))
        assertEquals("Hello", insertion("Hello", '(', ')'))
        assertEquals("", insertion("   ", 'a', 'b'))
    }

    @Test fun separatesWords() {
        assertEquals(" example ", insertion("example", 'a', 'c'))
        assertEquals(" Next.", insertion("Next.", '.', null))
        assertEquals("Hello. ", insertion("Hello.", null, 'a'))
        assertEquals(", please.", insertion(", please.", 'x', null))
    }
}
