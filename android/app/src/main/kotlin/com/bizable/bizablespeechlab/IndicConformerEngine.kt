package com.bizable.bizablespeechlab

import android.content.Context
import android.os.SystemClock
import ai.onnxruntime.OnnxJavaType
import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import ai.onnxruntime.TensorInfo
import java.io.File
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.nio.LongBuffer
import java.nio.charset.StandardCharsets
import java.security.MessageDigest

internal class IndicConformerEngine private constructor(
    private val session: OrtSession,
    private val vocabulary: List<String>,
    private val modelFile: File,
    private val loadElapsedMs: Long,
) : AutoCloseable {
    private val environment = OrtEnvironment.getEnvironment()

    fun status(reused: Boolean = false): Map<String, Any> = mapOf(
        "initialized" to true,
        "reused" to reused,
        "modelBytes" to modelFile.length(),
        // A reused engine did no loading work for this request.
        "loadElapsedMs" to if (reused) 0L else loadElapsedMs,
        "modelRevision" to MODEL_REVISION,
    )

    fun transcribe(wavPath: String): Map<String, Any> {
        val startedAt = SystemClock.elapsedRealtime()
        val samples = readPcm16MonoWav(File(wavPath))
        require(samples.size <= MAX_AUDIO_SAMPLES) {
            "Recording exceeds the IndicConformer 60-second limit."
        }
        val features = Nemo80Preprocessor.compute(samples)
        val featureTensor = OnnxTensor.createTensor(
            environment,
            FloatBuffer.wrap(features.values),
            longArrayOf(1, MEL_BINS.toLong(), features.frameCount.toLong()),
        )
        val lengthTensor = OnnxTensor.createTensor(
            environment,
            LongBuffer.wrap(longArrayOf(features.validFrameCount.toLong())),
            longArrayOf(1),
        )

        val inputs = mutableMapOf<String, OnnxTensor>("audio_signal" to featureTensor)
        if ("length" in session.inputNames) inputs["length"] = lengthTensor

        val text = try {
            session.run(inputs).use { outputs ->
                val tensor = outputs.get("logprobs").orElseThrow {
                    IllegalStateException("ONNX model did not return logprobs.")
                } as? OnnxTensor
                    ?: throw IllegalStateException("ONNX logprobs output is not a tensor.")
                val info = tensor.info as? TensorInfo
                    ?: throw IllegalStateException("ONNX logprobs output has invalid metadata.")
                require(info.type == OnnxJavaType.FLOAT) {
                    "ONNX logprobs output must use float32."
                }
                IndicConformerDecoder.decode(
                    tensor.floatBuffer
                        ?: throw IllegalStateException("ONNX logprobs output has no float buffer."),
                    info.shape,
                    features.validFrameCount,
                    vocabulary,
                )
            }
        } finally {
            featureTensor.close()
            lengthTensor.close()
        }

        return mapOf(
            "text" to text,
            "elapsedMs" to (SystemClock.elapsedRealtime() - startedAt),
            "audioDurationSeconds" to (samples.size.toDouble() / SAMPLE_RATE),
            "detectedLanguage" to "ne",
            "modelBytes" to modelFile.length(),
        )
    }

    override fun close() {
        session.close()
    }

    companion object {
        const val MODEL_REVISION = "5b29dcf7cf27dfc6dbd2e5d2f72583cb9001ddb6"
        const val MODEL_SHA256 =
            "d0ebb2298f49af137296169a9b2e7511e0aae62a780649a941ec7e10d2071513"
        const val MODEL_BYTES = 137_677_313L
        private const val MODEL_FILE_NAME = "model.int8.onnx"
        private const val VOCAB_FILE_NAME = "vocab.txt"
        private const val VERIFIED_STAMP_FILE_NAME = "model.int8.onnx.verified"
        private const val SAMPLE_RATE = 16_000
        private const val MEL_BINS = 80
        private const val MAX_AUDIO_SAMPLES = 60 * SAMPLE_RATE

        fun modelStatus(context: Context): Map<String, Any> {
            val root = appFilesRoot(context)
            val directory = File(root, "models/indicconformer-ne")
            val model = File(directory, MODEL_FILE_NAME)
            val vocabulary = File(directory, VOCAB_FILE_NAME)
            val filesPresent = model.isFile && vocabulary.isFile
            val modelSizeMatches = model.length() == MODEL_BYTES
            val available = filesPresent && modelSizeMatches
            val detail = when {
                !filesPresent -> "Stage model.int8.onnx and vocab.txt in ${directory.absolutePath}."
                !modelSizeMatches ->
                    "Model size is ${model.length()} bytes; expected $MODEL_BYTES bytes from revision $MODEL_REVISION."
                else -> "Model files are staged. SHA-256 is checked when initializing."
            }
            return mapOf(
                "available" to available,
                "modelPath" to model.absolutePath,
                "vocabularyPath" to vocabulary.absolutePath,
                "modelDirectory" to directory.absolutePath,
                "evaluationDirectory" to File(root, "evaluation").absolutePath,
                "modelBytes" to model.length(),
                "expectedModelBytes" to MODEL_BYTES,
                "expectedModelSha256" to MODEL_SHA256,
                "modelRevision" to MODEL_REVISION,
                "detail" to detail,
            )
        }

        fun create(context: Context): IndicConformerEngine {
            val startedAt = SystemClock.elapsedRealtime()
            val directory = modelDirectory(context)
            val model = File(directory, MODEL_FILE_NAME)
            val vocabularyFile = File(directory, VOCAB_FILE_NAME)
            require(model.isFile && vocabularyFile.isFile) {
                modelStatus(context)["detail"] as String
            }
            require(model.length() == MODEL_BYTES) {
                "IndicConformer model size mismatch. Expected $MODEL_BYTES bytes; " +
                    "received ${model.length()} bytes."
            }
            // Hashing 137 MB takes seconds on a phone, so it runs once per
            // downloaded file; the stamp is invalidated if the file changes.
            val stamp = File(directory, VERIFIED_STAMP_FILE_NAME)
            val stampValue = "$MODEL_SHA256 ${model.length()} ${model.lastModified()}"
            val alreadyVerified =
                stamp.isFile && runCatching { stamp.readText() }.getOrNull() == stampValue
            if (!alreadyVerified) {
                val actualHash = sha256(model)
                require(actualHash.equals(MODEL_SHA256, ignoreCase = true)) {
                    "IndicConformer model SHA-256 mismatch. Verify the pinned model revision."
                }
                runCatching { stamp.writeText(stampValue) }
            }
            val vocabulary = IndicConformerDecoder.parseVocabulary(
                vocabularyFile.readText(StandardCharsets.UTF_8)
            )
            require(vocabulary.size == EXPECTED_VOCAB_SIZE) {
                "IndicConformer vocabulary must contain $EXPECTED_VOCAB_SIZE tokens."
            }
            require(vocabulary.indexOf(IndicConformerDecoder.BLANK_TOKEN) == 256) {
                "IndicConformer CTC blank token must have id 256."
            }

            val environment = OrtEnvironment.getEnvironment()
            val options = OrtSession.SessionOptions()
            options.setIntraOpNumThreads(2)
            val session = try {
                environment.createSession(model.absolutePath, options)
            } finally {
                options.close()
            }
            try {
                validateModelInterface(session)
                return IndicConformerEngine(
                    session,
                    vocabulary,
                    model,
                    SystemClock.elapsedRealtime() - startedAt,
                )
            } catch (error: Exception) {
                session.close()
                throw error
            }
        }

        private fun validateModelInterface(session: OrtSession) {
            val inputInfo = session.inputInfo
            val audioInfo = inputInfo["audio_signal"]?.info as? TensorInfo
                ?: throw IllegalStateException(
                    "Expected float32 audio_signal input in the IndicConformer ONNX model."
                )
            require(audioInfo.type == OnnxJavaType.FLOAT && audioInfo.shape.size == 3) {
                "Expected audio_signal input with float32 shape [1, 80, time]."
            }
            require(audioInfo.shape[1] == MEL_BINS.toLong() || audioInfo.shape[1] < 0) {
                "Expected audio_signal to contain $MEL_BINS mel features."
            }
            inputInfo["length"]?.info?.let { info ->
                val lengthInfo = info as? TensorInfo
                    ?: throw IllegalStateException("The ONNX length input is not a tensor.")
                require(
                    lengthInfo.type == OnnxJavaType.INT64 &&
                        lengthInfo.shape.size == 1
                ) {
                    "Expected optional length input with int64 shape [1]."
                }
            }
            val outputInfo = session.outputInfo["logprobs"]?.info as? TensorInfo
                ?: throw IllegalStateException(
                    "Expected logprobs output in the IndicConformer ONNX model."
                )
            require(outputInfo.type == OnnxJavaType.FLOAT && outputInfo.shape.size == 3) {
                "Expected float32 logprobs output with shape [1, time, vocabulary]."
            }
            require(
                outputInfo.shape[2] == EXPECTED_VOCAB_SIZE.toLong() ||
                    outputInfo.shape[2] < 0
            ) {
                "The ONNX output vocabulary dimension does not match vocab.txt."
            }
        }

        private fun modelDirectory(context: Context): File {
            return File(appFilesRoot(context), "models/indicconformer-ne")
        }

        private fun appFilesRoot(context: Context): File =
            context.getExternalFilesDir(null) ?: context.filesDir

        private fun sha256(file: File): String {
            val digest = MessageDigest.getInstance("SHA-256")
            FileInputStream(file).use { input ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    digest.update(buffer, 0, count)
                }
            }
            return digest.digest().joinToString("") { "%02x".format(it) }
        }

        private fun readPcm16MonoWav(file: File): FloatArray {
            require(file.isFile) { "Recording file does not exist: ${file.absolutePath}" }
            require(file.length() <= MAX_AUDIO_SAMPLES * 2L + MAX_WAV_HEADER_BYTES) {
                "Recording exceeds the IndicConformer 60-second limit."
            }
            val bytes = file.readBytes()
            require(bytes.size >= 44 && ascii(bytes, 0, 4) == "RIFF" &&
                ascii(bytes, 8, 4) == "WAVE"
            ) {
                "Recording is not a valid RIFF/WAVE file."
            }
            val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
            val riffEnd = (buffer.getInt(4).toLong() and 0xffffffffL) + 8
            require(riffEnd <= bytes.size) { "WAV file is truncated." }

            var format: Int? = null
            var channels: Int? = null
            var sampleRate: Long? = null
            var bitsPerSample: Int? = null
            var dataOffset = -1
            var dataSize = 0
            var offset = 12
            while (offset + 8 <= riffEnd.toInt()) {
                val chunkId = ascii(bytes, offset, 4)
                val chunkSize = buffer.getInt(offset + 4).toLong() and 0xffffffffL
                val chunkStart = offset + 8
                val chunkEnd = chunkStart.toLong() + chunkSize
                require(chunkEnd <= riffEnd) { "WAV chunk exceeds the declared file size." }
                if (chunkId == "fmt ") {
                    require(chunkSize >= 16) { "WAV format chunk is incomplete." }
                    format = buffer.getShort(chunkStart).toInt() and 0xffff
                    channels = buffer.getShort(chunkStart + 2).toInt() and 0xffff
                    sampleRate = buffer.getInt(chunkStart + 4).toLong() and 0xffffffffL
                    bitsPerSample = buffer.getShort(chunkStart + 14).toInt() and 0xffff
                } else if (chunkId == "data") {
                    dataOffset = chunkStart
                    dataSize = chunkSize.toInt()
                }
                offset = chunkEnd.toInt() + (chunkSize.toInt() and 1)
            }

            require(format == 1 && channels == 1 && sampleRate == SAMPLE_RATE.toLong() &&
                bitsPerSample == 16
            ) {
                "IndicConformer requires mono 16 kHz PCM16 WAV audio."
            }
            require(dataOffset >= 0 && dataSize >= 0 && dataOffset + dataSize <= bytes.size) {
                "WAV file contains no valid PCM data chunk."
            }
            require(dataSize % 2 == 0) { "PCM16 WAV data has an incomplete sample." }
            val sampleCount = dataSize / 2
            require(sampleCount >= SAMPLE_RATE / 4) {
                "Recording is shorter than 0.25 seconds."
            }
            require(sampleCount <= MAX_AUDIO_SAMPLES) {
                "Recording exceeds the IndicConformer 60-second limit."
            }

            return FloatArray(sampleCount) { index ->
                buffer.getShort(dataOffset + index * 2).toFloat() / 32768f
            }
        }

        private fun ascii(bytes: ByteArray, offset: Int, length: Int): String =
            String(bytes, offset, length, StandardCharsets.US_ASCII)

        private const val EXPECTED_VOCAB_SIZE = 257
        private const val MAX_WAV_HEADER_BYTES = 128 * 1024
    }
}
