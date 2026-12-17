package com.bizable.bizablespeechlab

import java.io.File
import java.util.Locale

internal object IndicConformerEvaluator {
    private const val MINIMUM_SAMPLES = 30
    private const val MAXIMUM_SAMPLES = 50

    fun evaluate(engine: IndicConformerEngine, manifestPath: String): Map<String, Any> {
        val manifest = File(manifestPath).absoluteFile
        require(manifest.isFile) {
            "Evaluation manifest does not exist: ${manifest.absolutePath}"
        }
        val samples = readSamples(manifest)
        require(samples.size in MINIMUM_SAMPLES..MAXIMUM_SAMPLES) {
            "IndicConformer evaluation requires 30–50 samples; found ${samples.size}."
        }
        val speakerCount = samples.map { it.speaker }.toSet().size
        require(speakerCount >= 2) {
            "Evaluation manifest must contain at least two non-identifying speaker IDs."
        }

        var wordErrors = 0
        var referenceWordCount = 0
        var characterErrors = 0
        var referenceCharacterCount = 0
        var emptyTranscripts = 0
        var audioSeconds = 0.0
        var processingSeconds = 0.0
        val results = mutableListOf<Map<String, Any>>()

        for (sample in samples) {
            val prediction = engine.transcribe(sample.audio.absolutePath)
            val hypothesis = prediction["text"] as String
            val elapsedMs = prediction["elapsedMs"] as Long
            val clipSeconds = prediction["audioDurationSeconds"] as Double
            val normalizedReference = normalizeNepaliText(sample.reference)
            val normalizedHypothesis = normalizeNepaliText(hypothesis)
            val referenceWords = words(normalizedReference)
            val hypothesisWords = words(normalizedHypothesis)
            val referenceCharacters = normalizedReference.codePoints().toArray().toList()
            val hypothesisCharacters = normalizedHypothesis.codePoints().toArray().toList()
            require(referenceWords.isNotEmpty() && referenceCharacters.isNotEmpty()) {
                "Reference transcript normalizes to empty text for ${sample.audio.name}."
            }

            wordErrors += editDistance(referenceWords, hypothesisWords)
            referenceWordCount += referenceWords.size
            characterErrors += editDistance(referenceCharacters, hypothesisCharacters)
            referenceCharacterCount += referenceCharacters.size
            if (normalizedHypothesis.isEmpty()) emptyTranscripts += 1
            audioSeconds += clipSeconds
            processingSeconds += elapsedMs / 1000.0
            results.add(
                mapOf(
                    "speaker" to sample.speaker,
                    "audioSeconds" to clipSeconds,
                    "processingMs" to elapsedMs,
                    "reference" to sample.reference,
                    "hypothesis" to hypothesis,
                )
            )
        }

        val engineStatus = engine.status()
        return mapOf(
            "sampleCount" to samples.size,
            "speakerCount" to speakerCount,
            "modelBytes" to (engineStatus["modelBytes"] as Long),
            "modelRevision" to (engineStatus["modelRevision"] as String),
            "wordErrors" to wordErrors,
            "referenceWordCount" to referenceWordCount,
            "wordErrorRate" to ratio(wordErrors, referenceWordCount),
            "characterErrors" to characterErrors,
            "referenceCharacterCount" to referenceCharacterCount,
            "characterErrorRate" to ratio(characterErrors, referenceCharacterCount),
            "emptyTranscripts" to emptyTranscripts,
            "audioSeconds" to audioSeconds,
            "processingSeconds" to processingSeconds,
            "realTimeFactor" to ratio(processingSeconds, audioSeconds),
            "samples" to results,
            "resultsPersisted" to false,
        )
    }

    fun normalizeNepaliText(text: String): String {
        val punctuation = ".,!?;:।॥()[]{}\"“”‘’'-–—/\\"
        val normalized = StringBuilder()
        for (character in text.lowercase(Locale.ROOT)) {
            when {
                character.code in 0x0966..0x096f ->
                    normalized.append(('0'.code + character.code - 0x0966).toChar())
                character in punctuation -> normalized.append(' ')
                else -> normalized.append(character)
            }
        }
        return normalized.toString().replace(Regex("\\s+"), " ").trim()
    }

    fun <T> editDistance(reference: List<T>, hypothesis: List<T>): Int {
        var previous = IntArray(hypothesis.size + 1) { it }
        for (row in 1..reference.size) {
            val current = IntArray(hypothesis.size + 1)
            current[0] = row
            for (column in 1..hypothesis.size) {
                val substitutionCost =
                    if (reference[row - 1] == hypothesis[column - 1]) 0 else 1
                current[column] = minOf(
                    current[column - 1] + 1,
                    previous[column] + 1,
                    previous[column - 1] + substitutionCost,
                )
            }
            previous = current
        }
        return previous[hypothesis.size]
    }

    private fun readSamples(manifest: File): List<EvaluationSample> {
        val parent = manifest.parentFile
            ?: throw IllegalArgumentException("Evaluation manifest has no parent directory.")
        val samples = mutableListOf<EvaluationSample>()
        for ((index, line) in manifest.readLines().withIndex()) {
            if (line.isBlank() || line.startsWith("#")) continue
            val fields = line.split('\t')
            require(
                fields.size == 3 &&
                    fields[0].isNotBlank() &&
                    fields[1].isNotBlank() &&
                    fields[2].isNotBlank()
            ) {
                "Expected speaker<TAB>wav-path<TAB>reference on line ${index + 1}."
            }
            val suppliedAudio = File(fields[1])
            val audio = if (suppliedAudio.isAbsolute) {
                suppliedAudio
            } else {
                File(parent, fields[1])
            }
            require(audio.isFile) {
                "Evaluation WAV file does not exist: ${audio.absolutePath}"
            }
            samples.add(EvaluationSample(fields[0], audio, fields[2]))
        }
        return samples
    }

    private fun words(text: String): List<String> =
        if (text.isEmpty()) emptyList() else text.split(' ')

    private fun ratio(numerator: Int, denominator: Int): Double =
        if (denominator == 0) 0.0 else numerator.toDouble() / denominator

    private fun ratio(numerator: Double, denominator: Double): Double =
        if (denominator == 0.0) 0.0 else numerator / denominator

    private data class EvaluationSample(
        val speaker: String,
        val audio: File,
        val reference: String,
    )
}
