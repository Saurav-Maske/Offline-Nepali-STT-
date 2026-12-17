package com.bizable.bizablespeechlab

import java.nio.FloatBuffer

internal object IndicConformerDecoder {
    const val BLANK_TOKEN = "<blk>"

    fun parseVocabulary(contents: String): List<String> {
        val tokens = mutableListOf<String>()
        var blankCount = 0

        for (line in contents.lineSequence()) {
            if (line.isBlank()) continue
            val normalizedLine = line.trimEnd('\r')
            val separator = normalizedLine.lastIndexOf(' ')
            require(separator > 0 && separator < normalizedLine.lastIndex) {
                "Vocabulary line is malformed: $line"
            }
            val token = normalizedLine.substring(0, separator)
            val id = normalizedLine.substring(separator + 1).toIntOrNull()
                ?: throw IllegalArgumentException("Invalid vocabulary id: $line")
            require(id == tokens.size) {
                "Vocabulary ids must be contiguous and ordered; expected ${tokens.size}, got $id."
            }
            if (token == BLANK_TOKEN) blankCount += 1
            tokens.add(token.replace("▁", " "))
        }

        require(tokens.isNotEmpty()) { "The IndicConformer vocabulary is empty." }
        require(blankCount == 1) { "Vocabulary must contain exactly one $BLANK_TOKEN token." }
        return tokens
    }

    fun decode(
        values: FloatBuffer,
        outputShape: LongArray,
        validInputFrames: Int,
        vocabulary: List<String>,
        subsamplingFactor: Int = 4,
    ): String {
        require(outputShape.size == 3 && outputShape[0] == 1L) {
            "Expected CTC logits with shape [1, time, vocabulary]."
        }
        val timeSteps = outputShape[1].toInt()
        val tokenCount = outputShape[2].toInt()
        require(timeSteps > 0 && tokenCount == vocabulary.size) {
            "CTC output dimensions do not match the vocabulary."
        }
        val blankId = vocabulary.indexOf(BLANK_TOKEN)
        require(blankId >= 0) { "The CTC blank token is missing." }

        val validOutputFrames =
            ((validInputFrames - 1) / subsamplingFactor + 1).coerceIn(0, timeSteps)
        val logits = values.duplicate()
        val decoded = StringBuilder()
        var previousId = -1

        for (time in 0 until validOutputFrames) {
            var bestId = 0
            var bestScore = Float.NEGATIVE_INFINITY
            val offset = time * tokenCount
            for (tokenId in 0 until tokenCount) {
                val score = logits.get(offset + tokenId)
                if (score > bestScore) {
                    bestScore = score
                    bestId = tokenId
                }
            }

            if (bestId != previousId && bestId != blankId) {
                decoded.append(vocabulary[bestId])
            }
            previousId = bestId
        }

        return stripSpacesBeforePunctuation(decoded.toString()).trim()
    }

    private fun stripSpacesBeforePunctuation(text: String): String {
        val result = StringBuilder(text.length)
        var index = 0
        while (index < text.length) {
            val codePoint = text.codePointAt(index)
            if (Character.isWhitespace(codePoint)) {
                var next = index
                while (next < text.length && Character.isWhitespace(text.codePointAt(next))) {
                    next += Character.charCount(text.codePointAt(next))
                }
                if (next < text.length && isPunctuation(text.codePointAt(next))) {
                    index = next
                    continue
                }
                result.append(text, index, next)
                index = next
            } else {
                result.appendCodePoint(codePoint)
                index += Character.charCount(codePoint)
            }
        }
        return result.toString()
    }

    private fun isPunctuation(codePoint: Int): Boolean =
        when (Character.getType(codePoint)) {
            Character.CONNECTOR_PUNCTUATION.toInt(),
            Character.DASH_PUNCTUATION.toInt(),
            Character.START_PUNCTUATION.toInt(),
            Character.END_PUNCTUATION.toInt(),
            Character.INITIAL_QUOTE_PUNCTUATION.toInt(),
            Character.FINAL_QUOTE_PUNCTUATION.toInt(),
            Character.OTHER_PUNCTUATION.toInt() -> true
            else -> false
        }
}
