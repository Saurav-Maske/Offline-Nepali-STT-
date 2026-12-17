package com.bizable.bizablespeechlab

import java.nio.FloatBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class IndicConformerUnitTest {
    @Test
    fun ctcDecoderCollapsesRepeatsButKeepsTokensAfterBlank() {
        val vocabulary = MutableList(257) { "x" }
        vocabulary[1] = "▁नम".replace("▁", " ")
        vocabulary[2] = "स्ते"
        vocabulary[256] = IndicConformerDecoder.BLANK_TOKEN
        val scores = FloatArray(5 * 257)
        for (frame in 0 until 5) {
            val token = when (frame) {
                0, 1, 3 -> 1
                4 -> 2
                else -> 256
            }
            scores[frame * 257 + token] = 5f
        }

        val text = IndicConformerDecoder.decode(
            FloatBuffer.wrap(scores),
            longArrayOf(1, 5, 257),
            validInputFrames = 20,
            vocabulary = vocabulary,
        )

        assertEquals("नम नमस्ते", text)
    }

    @Test
    fun vocabularyRequiresContiguousIdsAndCTCBlank() {
        val tokens = IndicConformerDecoder.parseVocabulary(
            "<unk> 0\n▁नम 1\n<blk> 2\n"
        )

        assertEquals(3, tokens.size)
        assertEquals(" नम", tokens[1])
        assertEquals(2, tokens.indexOf(IndicConformerDecoder.BLANK_TOKEN))
    }

    @Test(expected = IllegalArgumentException::class)
    fun vocabularyRejectsGapsInTokenIds() {
        IndicConformerDecoder.parseVocabulary("<unk> 0\nनम 2\n<blk> 3\n")
    }

    @Test
    fun nemoFrontendReturnsFiniteNormalizedFeaturesAndValidLengths() {
        val features = Nemo80Preprocessor.compute(FloatArray(16_000))

        assertEquals(101, features.frameCount)
        assertEquals(100, features.validFrameCount)
        assertEquals(80 * 101, features.values.size)
        assertTrue(features.values.all { it.isFinite() })
    }

    @Test
    fun evaluationNormalizationMatchesWhisperEvaluatorRules() {
        assertEquals(
            "आज 12 राम्रो",
            IndicConformerEvaluator.normalizeNepaliText("आज, १२ राम्रो ।"),
        )
    }

    @Test
    fun evaluationEditDistanceCountsInsertionsAndSubstitutions() {
        assertEquals(
            1,
            IndicConformerEvaluator.editDistance(
                listOf("आज", "बिक्री"),
                listOf("आज", "नयाँ", "बिक्री"),
            ),
        )
        assertEquals(
            1,
            IndicConformerEvaluator.editDistance(
                listOf("आज", "बिक्री"),
                listOf("आज", "किनमेल"),
            ),
        )
    }
}
