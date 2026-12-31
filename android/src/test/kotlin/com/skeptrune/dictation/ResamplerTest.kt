package com.skeptrune.dictation

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.roundToInt
import kotlin.math.sin

class ResamplerTest {
    @Test fun upsamplesSixteenToTwentyFourKilohertzContinuously() {
        val input = ShortArray(3200) { (Short.MAX_VALUE * 0.5 * sin(2 * PI * 440 * it / 16000)).roundToInt().toShort() }
        val whole = Resampler(16000, 24000).resample(input)
        val streamed = Resampler(16000, 24000).let { resampler ->
            resampler.resample(input.copyOfRange(0, 1600)) + resampler.resample(input.copyOfRange(1600, 3200))
        }
        assertEquals(4799, whole.size)
        assertArrayEquals(whole, streamed)
        // A 440 Hz sine keeps its shape at the higher rate.
        assertTrue(kotlin.math.abs(whole[240] - input[160]) < 8)
    }

    @Test fun emptyInputProducesNoAudio() {
        assertEquals(0, Resampler(16000, 24000).resample(ShortArray(0)).size)
    }
}
