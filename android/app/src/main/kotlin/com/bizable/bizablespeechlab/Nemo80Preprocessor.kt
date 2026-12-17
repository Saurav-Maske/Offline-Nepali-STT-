package com.bizable.bizablespeechlab

import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt

internal data class Nemo80Features(
    val values: FloatArray,
    val frameCount: Int,
    val validFrameCount: Int,
)

internal object Nemo80Preprocessor {
    private const val SAMPLE_RATE = 16_000
    private const val FFT_SIZE = 512
    private const val WINDOW_SIZE = 400
    private const val HOP_LENGTH = 160
    private const val MEL_BINS = 80
    private const val PREEMPHASIS = 0.97
    private const val LOG_GUARD = 1.0 / 16_777_216.0
    private val filters by lazy { createMelFilters() }
    private val window by lazy { createWindow() }

    fun compute(samples: FloatArray): Nemo80Features {
        require(samples.size >= HOP_LENGTH * 2) {
            "Audio is too short to compute Nepali ASR features."
        }
        val validFrames = samples.size / HOP_LENGTH
        val frameCount = validFrames + 1
        val emphasized = FloatArray(samples.size)
        emphasized[0] = samples[0]
        for (index in 1 until samples.size) {
            emphasized[index] =
                samples[index] - PREEMPHASIS.toFloat() * samples[index - 1]
        }

        val raw = Array(MEL_BINS) { FloatArray(frameCount) }
        val real = DoubleArray(FFT_SIZE)
        val imaginary = DoubleArray(FFT_SIZE)
        val power = FloatArray(FFT_SIZE / 2 + 1)
        val windowOffset = (FFT_SIZE - WINDOW_SIZE) / 2
        val padding = FFT_SIZE / 2

        for (frame in 0 until frameCount) {
            real.fill(0.0)
            imaginary.fill(0.0)
            val frameStart = frame * HOP_LENGTH
            for (sample in 0 until FFT_SIZE) {
                val sourceIndex = frameStart + sample - padding
                if (sourceIndex in emphasized.indices &&
                    sample >= windowOffset &&
                    sample < windowOffset + WINDOW_SIZE
                ) {
                    real[sample] =
                        emphasized[sourceIndex] * window[sample - windowOffset]
                }
            }
            fft(real, imaginary)
            for (bin in power.indices) {
                power[bin] =
                    (real[bin] * real[bin] + imaginary[bin] * imaginary[bin]).toFloat()
            }

            for (mel in 0 until MEL_BINS) {
                val filter = filters[mel]
                var energy = 0.0
                for (index in filter.weights.indices) {
                    energy += power[filter.startBin + index] * filter.weights[index]
                }
                raw[mel][frame] = ln(energy + LOG_GUARD).toFloat()
            }
        }

        val features = FloatArray(MEL_BINS * frameCount)
        for (mel in 0 until MEL_BINS) {
            var sum = 0.0
            for (frame in 0 until validFrames) {
                sum += raw[mel][frame]
            }
            val mean = sum / validFrames
            var squaredDifferenceSum = 0.0
            for (frame in 0 until validFrames) {
                val difference = raw[mel][frame] - mean
                squaredDifferenceSum += difference * difference
            }
            val standardDeviation =
                sqrt(squaredDifferenceSum / (validFrames - 1)) + 1e-5
            for (frame in 0 until validFrames) {
                features[mel * frameCount + frame] =
                    ((raw[mel][frame] - mean) / standardDeviation).toFloat()
            }
        }

        return Nemo80Features(features, frameCount, validFrames)
    }

    private data class MelFilter(val startBin: Int, val weights: FloatArray)

    private fun createMelFilters(): Array<MelFilter> {
        val minimumMel = hzToSlaneyMel(0.0)
        val maximumMel = hzToSlaneyMel(SAMPLE_RATE / 2.0)
        val melPoints = torchCompatibleLinspace(minimumMel, maximumMel, MEL_BINS + 2)
            .map(::slaneyMelToHz)
        val frequencies = torchCompatibleLinspace(0.0, SAMPLE_RATE / 2.0, FFT_SIZE / 2 + 1)

        return Array(MEL_BINS) { mel ->
            val left = melPoints[mel]
            val center = melPoints[mel + 1]
            val right = melPoints[mel + 2]
            val normalization = 2.0 / (right - left)
            val weights = FloatArray(frequencies.size)
            for (bin in frequencies.indices) {
                val frequency = frequencies[bin]
                val rising = (frequency - left) / (center - left)
                val falling = (right - frequency) / (right - center)
                weights[bin] = (max(0.0, min(rising, falling)) * normalization).toFloat()
            }
            val first = weights.indexOfFirst { it > 0f }
            val last = weights.indexOfLast { it > 0f }
            require(first >= 0 && last >= first) { "Invalid NeMo mel filterbank." }
            MelFilter(first, weights.copyOfRange(first, last + 1))
        }
    }

    private fun torchCompatibleLinspace(start: Double, stop: Double, count: Int): DoubleArray {
        val startFloat = start.toFloat().toDouble()
        val stopFloat = stop.toFloat().toDouble()
        if (count <= 1) return doubleArrayOf(startFloat)
        val step = ((stopFloat - startFloat) / (count - 1)).toFloat().toDouble()
        return DoubleArray(count) { index ->
            val value = if (index < count / 2) {
                startFloat + step * index
            } else {
                stopFloat - step * (count - index - 1)
            }
            value.toFloat().toDouble()
        }
    }

    private fun hzToSlaneyMel(frequency: Double): Double =
        if (frequency < 1_000.0) {
            3.0 * frequency / 200.0
        } else {
            15.0 + 27.0 * ln(
                frequency / 1_000.0 + 1.1920928955078125e-7
            ) / ln(6.4)
        }

    private fun slaneyMelToHz(mel: Double): Double =
        if (mel < 15.0) {
            200.0 * mel / 3.0
        } else {
            1_000.0 * 6.4.pow((mel - 15.0) / 27.0)
        }

    private fun createWindow(): DoubleArray =
        DoubleArray(WINDOW_SIZE) { index ->
            0.5 - 0.5 * cos(2.0 * Math.PI * index / (WINDOW_SIZE - 1))
        }

    private fun fft(real: DoubleArray, imaginary: DoubleArray) {
        var reversed = 0
        for (index in 1 until FFT_SIZE) {
            var bit = FFT_SIZE shr 1
            while (reversed and bit != 0) {
                reversed = reversed xor bit
                bit = bit shr 1
            }
            reversed = reversed xor bit
            if (index < reversed) {
                val realValue = real[index]
                real[index] = real[reversed]
                real[reversed] = realValue
                val imaginaryValue = imaginary[index]
                imaginary[index] = imaginary[reversed]
                imaginary[reversed] = imaginaryValue
            }
        }

        var size = 2
        while (size <= FFT_SIZE) {
            val angle = -2.0 * Math.PI / size
            val stepReal = cos(angle)
            val stepImaginary = kotlin.math.sin(angle)
            val half = size / 2
            var block = 0
            while (block < FFT_SIZE) {
                var weightReal = 1.0
                var weightImaginary = 0.0
                for (offset in 0 until half) {
                    val even = block + offset
                    val odd = even + half
                    val oddReal =
                        real[odd] * weightReal - imaginary[odd] * weightImaginary
                    val oddImaginary =
                        real[odd] * weightImaginary + imaginary[odd] * weightReal
                    real[odd] = real[even] - oddReal
                    imaginary[odd] = imaginary[even] - oddImaginary
                    real[even] += oddReal
                    imaginary[even] += oddImaginary
                    val nextWeightReal =
                        weightReal * stepReal - weightImaginary * stepImaginary
                    weightImaginary =
                        weightReal * stepImaginary + weightImaginary * stepReal
                    weightReal = nextWeightReal
                }
                block += size
            }
            size = size shl 1
        }
    }
}
