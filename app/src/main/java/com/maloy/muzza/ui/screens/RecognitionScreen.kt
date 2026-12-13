package com.maloy.muzza.ui.screens

import android.Manifest
import android.annotation.SuppressLint
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarScrollBehavior
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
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
import com.maloy.muzza.constants.ListThumbnailSize
import com.maloy.muzza.constants.ThumbnailCornerRadius
import com.maloy.muzza.models.toMediaMetadata
import com.maloy.muzza.playback.queues.YouTubeQueue
import com.maloy.muzza.recognition.RecognitionState
import com.maloy.muzza.recognition.RecognitionViewModel
import com.maloy.muzza.recognition.isSongRecognitionSupported
import com.maloy.muzza.ui.component.IconButton
import com.maloy.muzza.ui.utils.backToMain
import com.maloy.muzza.utils.urlEncode
import com.maloy.soundsearch.RecognizedSong
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@SuppressLint("MissingPermission", "NewApi")
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RecognitionScreen(
    navController: NavController,
    scrollBehavior: TopAppBarScrollBehavior,
    viewModel: RecognitionViewModel = viewModel(),
) {
    val context = LocalContext.current
    val playerConnection = LocalPlayerConnection.current
    val coroutineScope = rememberCoroutineScope()
    val state by viewModel.state.collectAsState()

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
        if (isSongRecognitionSupported && viewModel.state.value == RecognitionState.Idle) listen()
    }
    DisposableEffect(Unit) { onDispose { viewModel.cancel() } }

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

    Column(
        modifier = Modifier
            .fillMaxSize()
            .windowInsetsPadding(LocalPlayerAwareWindowInsets.current),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Spacer(Modifier.height(64.dp))
        if (!isSongRecognitionSupported) {
            Text(
                text = stringResource(R.string.recognize_song_unsupported),
                textAlign = TextAlign.Center,
                modifier = Modifier.padding(24.dp),
            )
            return@Column
        }

        ListenButton(
            listening = state == RecognitionState.Listening,
            onClick = { if (state == RecognitionState.Listening) viewModel.cancel() else listen() },
        )
        Spacer(Modifier.height(24.dp))
        Text(
            text = when (val s = state) {
                RecognitionState.Idle -> stringResource(R.string.recognize_song_tap)
                RecognitionState.Listening -> stringResource(R.string.recognize_song_listening)
                is RecognitionState.Found -> stringResource(R.string.recognize_song_found)
                RecognitionState.NotFound -> stringResource(R.string.recognize_song_no_match)
                is RecognitionState.Failed -> stringResource(R.string.recognize_song_failed, s.message)
            },
            style = MaterialTheme.typography.titleMedium,
            textAlign = TextAlign.Center,
            modifier = Modifier.padding(horizontal = 24.dp),
        )
        Spacer(Modifier.height(16.dp))
        (state as? RecognitionState.Found)?.let { found ->
            LazyColumn(modifier = Modifier.fillMaxWidth()) {
                items(found.songs) { song ->
                    RecognizedSongRow(song = song, onClick = { onPlay(song) }, onSearch = { onSearch(song) })
                }
            }
        }
    }

    TopAppBar(
        title = { Text(stringResource(R.string.recognize_song)) },
        navigationIcon = {
            IconButton(
                onClick = navController::navigateUp,
                onLongClick = navController::backToMain,
            ) {
                Icon(painterResource(R.drawable.arrow_back), contentDescription = null)
            }
        },
        scrollBehavior = scrollBehavior,
    )
}

@Composable
private fun ListenButton(listening: Boolean, onClick: () -> Unit) {
    val pulse by rememberInfiniteTransition(label = "pulse").animateFloat(
        initialValue = 1f,
        targetValue = if (listening) 1.15f else 1f,
        animationSpec = infiniteRepeatable(tween(700), RepeatMode.Reverse),
        label = "scale",
    )
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(144.dp)
            .scale(pulse)
            .clip(CircleShape)
            .background(MaterialTheme.colorScheme.primaryContainer)
            .clickable(onClick = onClick),
    ) {
        Icon(
            painter = painterResource(if (listening) R.drawable.close else R.drawable.music_recognize),
            contentDescription = stringResource(R.string.recognize_song),
            tint = MaterialTheme.colorScheme.onPrimaryContainer,
            modifier = Modifier.size(64.dp),
        )
    }
}

@Composable
private fun RecognizedSongRow(song: RecognizedSong, onClick: () -> Unit, onSearch: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 8.dp),
    ) {
        AsyncImage(
            model = song.artworkUrl,
            contentDescription = null,
            modifier = Modifier
                .size(ListThumbnailSize)
                .clip(RoundedCornerShape(ThumbnailCornerRadius)),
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
        }
        IconButton(onClick = onSearch, onLongClick = {}) {
            Icon(painterResource(R.drawable.search), contentDescription = stringResource(R.string.search))
        }
    }
}
