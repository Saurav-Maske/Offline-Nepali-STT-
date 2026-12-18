package com.bizable.bizablespeechlab

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val channelName = "bizablespeechlab/indicconformer"
    private val inferenceExecutor = Executors.newSingleThreadExecutor()
    private var indicConformer: IndicConformerEngine? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "modelStatus" -> result.success(
                        IndicConformerEngine.modelStatus(applicationContext)
                    )

                    "initialize" -> execute(result) {
                        // Switching between engines in the app must not reload
                        // a model that is already in memory.
                        indicConformer?.status(reused = true)
                            ?: IndicConformerEngine.create(applicationContext).also {
                                indicConformer = it
                            }.status()
                    }

                    "recognize" -> {
                        val wavPath = call.argument<String>("wavPath")
                        if (wavPath.isNullOrBlank()) {
                            result.error(
                                "INVALID_ARGUMENT",
                                "A WAV file path is required.",
                                null
                            )
                        } else {
                            execute(result) {
                                val engine = indicConformer
                                    ?: throw IllegalStateException(
                                        "IndicConformer has not been initialized."
                                    )
                                engine.transcribe(wavPath)
                            }
                        }
                    }

                    "evaluate" -> {
                        val manifestPath = call.argument<String>("manifestPath")
                        if (manifestPath.isNullOrBlank()) {
                            result.error(
                                "INVALID_ARGUMENT",
                                "An evaluation manifest path is required.",
                                null
                            )
                        } else {
                            execute(result) {
                                val engine = indicConformer
                                    ?: throw IllegalStateException(
                                        "IndicConformer has not been initialized."
                                    )
                                IndicConformerEvaluator.evaluate(engine, manifestPath)
                            }
                        }
                    }

                    "dispose" -> execute(result) {
                        indicConformer?.close()
                        indicConformer = null
                        mapOf("disposed" to true)
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun <T> execute(result: MethodChannel.Result, work: () -> T) {
        inferenceExecutor.execute {
            try {
                val value = work()
                runOnUiThread { result.success(value) }
            } catch (error: LinkageError) {
                runOnUiThread {
                    result.error(
                        "NATIVE_LINK_ERROR",
                        error.message ?: error.javaClass.simpleName,
                        null
                    )
                }
            } catch (error: Exception) {
                runOnUiThread {
                    result.error(
                        "INDICONFORMER_ERROR",
                        error.message ?: error.javaClass.simpleName,
                        null
                    )
                }
            }
        }
    }

    override fun onDestroy() {
        inferenceExecutor.execute {
            indicConformer?.close()
            indicConformer = null
        }
        inferenceExecutor.shutdown()
        super.onDestroy()
    }
}
