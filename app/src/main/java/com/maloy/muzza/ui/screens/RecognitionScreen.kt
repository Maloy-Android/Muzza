package com.maloy.muzza.ui.screens

import android.Manifest
import android.annotation.SuppressLint
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.navigation.NavController
import coil.compose.AsyncImage
import com.maloy.innertube.YouTube
import com.maloy.innertube.models.WatchEndpoint
import com.maloy.muzza.LocalPlayerAwareWindowInsets
import com.maloy.muzza.LocalPlayerConnection
import com.maloy.muzza.R
import com.maloy.muzza.constants.ThumbnailCornerRadius
import com.maloy.muzza.models.toMediaMetadata
import com.maloy.muzza.playback.queues.YouTubeQueue
import com.maloy.muzza.recognition.RecognitionState
import com.maloy.muzza.recognition.RecognitionViewModel
import com.maloy.muzza.recognition.isSongRecognitionSupported
import com.maloy.muzza.ui.component.IconButton
import com.maloy.muzza.ui.component.ListenButton
import com.maloy.muzza.ui.utils.backToMain
import com.maloy.muzza.utils.urlEncode
import com.maloy.soundsearch.RecognizedSong
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt

@SuppressLint("MissingPermission", "NewApi")
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RecognitionScreen(
    navController: NavController,
    viewModel: RecognitionViewModel = viewModel(),
) {
    val context = LocalContext.current
    val playerConnection = LocalPlayerConnection.current
    val coroutineScope = rememberCoroutineScope()
    val state by viewModel.state.collectAsState()
    val level by viewModel.level.collectAsState()

    val permissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted -> if (granted) viewModel.start() }

    val listen: () -> Unit = {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            viewModel.start()
        } else {
            permissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
        }
    }

    LaunchedEffect(Unit) {
        if (isSongRecognitionSupported && !viewModel.autoStarted) {
            viewModel.autoStarted = true
            listen()
        }
    }
    // Leaving the screen stops the microphone; results stay for when the user comes back.
    DisposableEffect(Unit) { onDispose { viewModel.stopListening() } }

    val onSearch: (RecognizedSong) -> Unit = { song ->
        navController.navigate("search/${listOfNotNull(song.title, song.artist).joinToString(" ").urlEncode()}")
    }
    val onPlay: (RecognizedSong) -> Unit = { song ->
        val videoId = song.youtubeVideoId
        if (videoId == null || playerConnection == null) {
            onSearch(song)
        } else {
            coroutineScope.launch {
                withContext(Dispatchers.IO) { YouTube.queue(listOf(videoId)) }
                    .onSuccess { queue ->
                        val item = queue.firstOrNull() ?: return@onSuccess onSearch(song)
                        playerConnection.playQueue(
                            YouTubeQueue(
                                context = context,
                                title = item.title,
                                endpoint = WatchEndpoint(videoId = item.id),
                                preloadItem = item.toMediaMetadata(),
                            )
                        )
                    }
                    .onFailure { onSearch(song) }
            }
        }
    }

    val colors = MaterialTheme.colorScheme
    val background by animateColorAsState(
        if (state == RecognitionState.Listening) colors.primaryContainer else colors.surface,
        tween(600),
        label = "background",
    )

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(background),
    ) {
        AnimatedContent(
            targetState = state is RecognitionState.Found,
            transitionSpec = { fadeIn(tween(300)) togetherWith fadeOut(tween(200)) },
            label = "content",
            modifier = Modifier.fillMaxSize(),
        ) { showResults ->
            val found = state as? RecognitionState.Found
            if (showResults && found != null) {
                ResultsList(
                    songs = found.songs,
                    onPlay = onPlay,
                    onSearch = onSearch,
                    onTryAgain = listen,
                )
            } else {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                    modifier = Modifier
                        .fillMaxSize()
                        .windowInsetsPadding(LocalPlayerAwareWindowInsets.current)
                        .padding(horizontal = 32.dp),
                ) {
                    when {
                        !isSongRecognitionSupported -> StatusMessage(
                            title = stringResource(R.string.recognize_song_unsupported),
                            onTryAgain = null,
                        )
                        state == RecognitionState.NotFound -> StatusMessage(
                            title = stringResource(R.string.recognize_song_no_match),
                            onTryAgain = listen,
                        )
                        state is RecognitionState.Failed -> StatusMessage(
                            title = stringResource(R.string.recognize_song_failed),
                            detail = (state as RecognitionState.Failed).message,
                            onTryAgain = listen,
                        )
                        else -> ListeningContent(
                            listening = state == RecognitionState.Listening,
                            level = level,
                            onClick = { if (state == RecognitionState.Listening) viewModel.stopListening() else listen() },
                        )
                    }
                }
            }
        }

        TopAppBar(
            title = {
                if (state is RecognitionState.Found) Text(stringResource(R.string.recognize_song_results))
            },
            navigationIcon = {
                IconButton(
                    onClick = navController::navigateUp,
                    onLongClick = navController::backToMain,
                ) {
                    Icon(painterResource(R.drawable.arrow_back), contentDescription = null)
                }
            },
            colors = TopAppBarDefaults.topAppBarColors(
                containerColor = if (state is RecognitionState.Found) colors.surface else Color.Transparent,
            ),
        )
    }
}

@Composable
private fun ListeningContent(listening: Boolean, level: Float, onClick: () -> Unit) {
    // While listening, nudge the user to keep going once the quick-match window has passed.
    var longListen by remember { mutableStateOf(false) }
    LaunchedEffect(listening) {
        longListen = false
        if (listening) {
            delay(8_000)
            longListen = true
        }
    }
    ListenButton(
        listening = listening,
        level = level,
        onClick = onClick,
        contentDescription = stringResource(R.string.recognize_song),
    )
    Spacer(Modifier.height(16.dp))
    AnimatedContent(
        targetState = Triple(listening, longListen, Unit),
        transitionSpec = { fadeIn(tween(250)) togetherWith fadeOut(tween(150)) },
        label = "status",
    ) { (isListening, isLong, _) ->
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(
                text = stringResource(if (isListening) R.string.recognize_song_listening else R.string.recognize_song_tap),
                style = MaterialTheme.typography.titleMedium,
                color = MaterialTheme.colorScheme.onSurface,
                textAlign = TextAlign.Center,
            )
            Spacer(Modifier.height(4.dp))
            Text(
                text = stringResource(
                    when {
                        !isListening -> R.string.recognize_song_tap_hint
                        isLong -> R.string.recognize_song_keep_going
                        else -> R.string.recognize_song_listening_hint
                    }
                ),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
            )
        }
    }
}

@Composable
private fun StatusMessage(title: String, onTryAgain: (() -> Unit)?, detail: String? = null) {
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(56.dp)
            .clip(CircleShape)
            .background(MaterialTheme.colorScheme.secondaryContainer),
    ) {
        Text(
            text = "!",
            style = MaterialTheme.typography.titleLarge,
            fontWeight = FontWeight.Bold,
            color = MaterialTheme.colorScheme.onSecondaryContainer,
        )
    }
    Spacer(Modifier.height(16.dp))
    Text(
        text = title,
        style = MaterialTheme.typography.titleMedium,
        textAlign = TextAlign.Center,
    )
    if (detail != null) {
        Spacer(Modifier.height(4.dp))
        Text(
            text = detail,
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
        )
    }
    if (onTryAgain != null) {
        Spacer(Modifier.height(24.dp))
        FilledTonalButton(onClick = onTryAgain) {
            Text(stringResource(R.string.recognize_song_try_again))
        }
    }
}

@Composable
private fun ResultsList(
    songs: List<RecognizedSong>,
    onPlay: (RecognizedSong) -> Unit,
    onSearch: (RecognizedSong) -> Unit,
    onTryAgain: () -> Unit,
) {
    val insets = LocalPlayerAwareWindowInsets.current
    LazyColumn(
        modifier = Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.surface)
            .windowInsetsPadding(insets),
    ) {
        items(songs) { song ->
            RecognizedSongRow(song = song, onClick = { onPlay(song) }, onSearch = { onSearch(song) })
        }
        item {
            Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) {
                FilledTonalButton(onClick = onTryAgain) {
                    Text(stringResource(R.string.recognize_song_try_again))
                }
            }
        }
    }
}

@Composable
private fun RecognizedSongRow(song: RecognizedSong, onClick: () -> Unit, onSearch: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(16.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 10.dp),
    ) {
        AsyncImage(
            model = song.artworkUrl,
            contentDescription = null,
            modifier = Modifier
                .size(56.dp)
                .clip(RoundedCornerShape(ThumbnailCornerRadius * 2))
                .background(MaterialTheme.colorScheme.surfaceVariant),
        )
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = song.title,
                style = MaterialTheme.typography.bodyLarge,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = listOfNotNull(song.artist, song.album).joinToString(" • "),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            song.score?.let { score ->
                Text(
                    text = stringResource(R.string.recognize_song_match_percent, (score * 100).roundToInt()),
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.primary,
                )
            }
        }
        IconButton(onClick = onSearch, onLongClick = {}) {
            Icon(painterResource(R.drawable.search), contentDescription = stringResource(R.string.search))
        }
    }
}
