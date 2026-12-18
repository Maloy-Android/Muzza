package com.maloy.muzza.recognition

import android.Manifest
import android.os.Build
import androidx.annotation.RequiresApi
import androidx.annotation.RequiresPermission
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.maloy.soundsearch.RecognitionResult
import com.maloy.soundsearch.RecognizedSong
import com.maloy.soundsearch.SoundSearch
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import java.util.Locale

sealed class RecognitionState {
    data object Idle : RecognitionState()
    data object Listening : RecognitionState()
    data class Found(val songs: List<RecognizedSong>) : RecognitionState()
    data object NotFound : RecognitionState()
    data class Failed(val message: String) : RecognitionState()
}

class RecognitionViewModel : ViewModel() {
    private val _state = MutableStateFlow<RecognitionState>(RecognitionState.Idle)
    val state: StateFlow<RecognitionState> = _state

    /** Microphone loudness while listening, 0 to 1. */
    private val _level = MutableStateFlow(0f)
    val level: StateFlow<Float> = _level

    /** The screen starts listening on its first visit only, not when navigating back to it. */
    var autoStarted = false

    private var job: Job? = null

    @RequiresApi(Build.VERSION_CODES.Q)
    @RequiresPermission(Manifest.permission.RECORD_AUDIO)
    fun start() {
        job?.cancel()
        _state.value = RecognitionState.Listening
        val locale = Locale.getDefault()
        job = viewModelScope.launch {
            val result = runCatching {
                SoundSearch.recognize(
                    oggAudio = microphoneOggOpus(onLevel = { _level.value = it }),
                    language = locale.toLanguageTag(),
                    country = locale.country.ifEmpty { "US" },
                )
            }.getOrElse { RecognitionResult.Failure(it.message ?: it.javaClass.simpleName, it) }
            _level.value = 0f
            _state.value = when (result) {
                is RecognitionResult.Match -> RecognitionState.Found(result.songs)
                RecognitionResult.NoMatch -> RecognitionState.NotFound
                is RecognitionResult.Failure -> RecognitionState.Failed(result.message)
            }
        }
    }

    /** Stops listening. Results already shown are kept. */
    fun stopListening() {
        if (_state.value != RecognitionState.Listening) return
        job?.cancel()
        job = null
        _level.value = 0f
        _state.value = RecognitionState.Idle
    }
}
