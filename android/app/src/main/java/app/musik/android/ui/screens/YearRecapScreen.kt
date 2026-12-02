package app.musik.android.ui.screens

import android.animation.ValueAnimator
import android.content.Intent
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.util.Base64
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.ExperimentalSharedTransitionApi
import androidx.compose.animation.SharedTransitionLayout
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.scaleIn
import androidx.compose.animation.core.*
import androidx.compose.foundation.Image
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.draw.rotate
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.filled.ChevronLeft
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.VolumeOff
import androidx.compose.material.icons.filled.VolumeUp
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.musik.android.data.ArtistCount
import app.musik.android.data.jsonBody
import app.musik.android.ui.App
import app.musik.android.ui.Artwork
import app.musik.android.ui.ArtistCutouts
import app.musik.android.ui.MusikColors
import app.musik.android.ui.MusicMist
import app.musik.android.ui.CoverColor
import app.musik.android.ui.displayStyle
import app.musik.android.playback.AudioLight
import app.musik.android.playback.RecapClipSource
import app.musik.android.playback.RecapLightEnvelope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.delay
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.text.NumberFormat
import kotlin.math.abs

@Serializable
internal data class RecapAvailability(val available: Boolean, val year: Int)

@Serializable
internal data class RecapTrack(
    @SerialName("track_id") val id: Int,
    val title: String,
    val artist: String,
    val count: Int,
)

@Serializable
internal data class RecapStats(
    @SerialName("listened_seconds") val seconds: Double,
    val plays: Int,
    val tracks: List<RecapTrack>,
    val artists: List<ArtistCount>,
)

@Serializable
internal data class RecapPayload(
    val year: Int,
    val stats: RecapStats,
    @SerialName("artist_track") val artistTrack: RecapTrack? = null,
) {
    val chart get() = stats.tracks.withIndex().filter { it.value.valid }
    val artists get() = stats.artists.withIndex().filter { it.value.count > 0 && it.value.artist.isNotBlank() }
    val topTrack get() = stats.tracks.firstOrNull()?.takeIf { it.valid }
    val topArtist get() = stats.artists.firstOrNull()?.takeIf {
        it.count > 0 && it.artist.isNotBlank() && artistTrack?.valid == true && artistTrack.artist == it.artist
    }
    val repeatTrack get() = chart.firstOrNull { (_, track) ->
        track.count > 1 && stats.artists.any { it.artist == track.artist && it.count == track.count }
    }?.value

    fun soundtrack(page: RecapPage) = when (page) {
        RecapPage.Intro, RecapPage.Finish -> null
        RecapPage.Time -> chart.lastOrNull()?.value
        RecapPage.Track -> topTrack
        RecapPage.Tracks -> chart.getOrNull(1)?.value
        RecapPage.Artist -> artistTrack
        RecapPage.Artists -> if (topArtist != null) artistTrack else chart.firstOrNull {
            it.value.artist == artists.firstOrNull()?.value?.artist
        }?.value
        RecapPage.Repeat -> repeatTrack
    }

    fun pages() = RecapPage.entries.filter { page ->
        when (page) {
            RecapPage.Intro, RecapPage.Finish -> true
            RecapPage.Time -> stats.seconds >= 1
            RecapPage.Track -> topTrack != null
            RecapPage.Tracks -> chart.size > 1
            RecapPage.Artist -> topArtist != null
            RecapPage.Artists -> artists.size > 1
            RecapPage.Repeat -> repeatTrack != null
        }
    }
}

private val RecapTrack.valid get() = id > 0 && title.isNotBlank() && artist.isNotBlank() && count > 0

@Serializable
private data class RecapClip(val audio: String)

internal enum class RecapPage(val tint: Color) {
    Intro(Color(0xFFF1772D)),
    Time(Color(0xFFBA4930)),
    Track(Color(0xFFF0453A)),
    Tracks(Color(0xFF6744B6)),
    Artist(Color(0xFF9C3271)),
    Artists(Color(0xFF973866)),
    Repeat(Color(0xFFCB6847)),
    Finish(Color(0xFFF1772D)),
}

private val recapCream = Color(0xFFF6E9DC)

@Composable
internal fun YearRecapBanner(year: Int, animate: Boolean, onOpen: () -> Unit) {
    val context = LocalContext.current
    val trackId = App.player.current?.id
    val coverColor by produceState<Color?>(null, trackId) {
        value = trackId?.let { CoverColor.forTrack(context, it) }
    }
    val tint by animateColorAsState(coverColor ?: MusikColors.accentBright, tween(650), label = "Цвет баннера")
    Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp))
            .background(Brush.horizontalGradient(listOf(Color(0xFF49251C), Color(0xFF9C441E), MusikColors.accent)))
            .clickable(onClick = onOpen)) {
        MusicMist(Modifier.matchParentSize(), tint, animate) {
            if (App.player.isPlaying) App.player.audioLight() else AudioLight()
        }
        Row(Modifier.fillMaxWidth().padding(19.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text("Твой $year", style = displayStyle(25), color = recapCream)
            Text("Смотреть итоги", fontWeight = FontWeight.SemiBold, color = recapCream)
        }
        Icon(Icons.AutoMirrored.Filled.ArrowForward, null, tint = recapCream)
        }
    }
}

@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
internal fun YearRecapScreen(onClose: () -> Unit) {
    val player = App.player
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val context = LocalContext.current
    val sound = remember { RecapSound() }
    val clips = remember { mutableMapOf<Int, ByteArray>() }
    val envelopes = remember { mutableMapOf<Int, RecapLightEnvelope>() }
    val restoreMusic = remember { mutableStateOf(false) }
    var active by remember { mutableStateOf(lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) }
    var recap by remember { mutableStateOf<RecapPayload?>(null) }
    var failed by remember { mutableStateOf(false) }
    var retry by remember { mutableIntStateOf(0) }
    var index by remember { mutableIntStateOf(0) }
    var progress by remember { mutableFloatStateOf(0f) }
    var drag by remember { mutableFloatStateOf(0f) }
    var holding by remember { mutableStateOf(false) }
    var paused by remember { mutableStateOf(false) }
    var muted by remember { mutableStateOf(false) }
    var ready by remember { mutableStateOf(false) }
    val pages = remember(recap) {
        recap?.pages().orEmpty()
    }
    val page = pages.getOrNull(index) ?: RecapPage.Intro
    val backingTrack = recap?.soundtrack(page)
    val visualTrack = if (page == RecapPage.Tracks && recap?.topTrack != null) recap?.topTrack else backingTrack
    val coverTint by produceState<Color?>(null, visualTrack?.id) {
        value = visualTrack?.let { CoverColor.forTrack(context, it.id) }
    }
    val running = page != RecapPage.Intro && page != RecapPage.Finish
    val enabled = active && running && !paused && !holding
    val playSound by rememberUpdatedState(enabled)
    val tint by animateColorAsState(coverTint ?: page.tint, tween(430), label = "Фон итогов")
    val clipLight: () -> AudioLight = {
        if (muted || !ready || !enabled) AudioLight()
        else backingTrack?.let { envelopes[it.id]?.at(sound.positionMillis()) } ?: AudioLight()
    }

    fun select(target: Int) {
        if (target in pages.indices && target != index) {
            progress = if (pages[target] == RecapPage.Finish) 1f else 0f
            index = target
        }
    }

    DisposableEffect(lifecycle) {
        restoreMusic.value = player.isPlaying
        if (restoreMusic.value) player.pause()
        val observer = LifecycleEventObserver { _, _ ->
            active = lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)
        }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            sound.close()
            if (restoreMusic.value) player.resume()
        }
    }
    LaunchedEffect(retry) {
        failed = false
        try {
            recap = App.api.get("/api/year-recap")
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        }
    }
    LaunchedEffect(page, backingTrack?.id) {
        sound.fadeOut()
        ready = false
        val track = backingTrack ?: return@LaunchedEffect
        if (!running) return@LaunchedEffect
        try {
            val bytes = clips[track.id] ?: App.api.get<RecapClip>("/api/year-recap/clips/${track.id}").let {
                Base64.decode(it.audio, Base64.DEFAULT).also { data -> clips[track.id] = data }
            }
            sound.prepare(bytes, { progress }) {
                sound.mute(muted)
                ready = true
                sound.setPlaying(playSound)
            }
            if (track.id !in envelopes) {
                try {
                    envelopes[track.id] = withContext(Dispatchers.Default) { RecapLightEnvelope.decode(bytes) }
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    // The slide can play on devices that do not expose PCM for this decoder.
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            ready = true
        }
    }
    LaunchedEffect(enabled, muted) { sound.mute(muted); sound.setPlaying(enabled) }
    LaunchedEffect(index, running, paused, active, muted, ready, holding) {
        if (!running || paused || holding || !active) return@LaunchedEffect
        if (!muted && backingTrack != null && !ready) return@LaunchedEffect
        while (progress < 1f) {
            delay(100)
            progress = sound.fraction() ?: (progress + 1f / 160).coerceAtMost(1f)
        }
        select(index + 1)
    }

    Dialog(
        onDismissRequest = onClose,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        CompositionLocalProvider(LocalContentColor provides recapCream) {
            Box(Modifier.fillMaxSize().background(MusikColors.background)
                .background(Brush.verticalGradient(listOf(tint.copy(alpha = 0.58f), Color.Transparent, tint.copy(alpha = 0.2f))))) {
                MusicMist(Modifier.matchParentSize(), tint, active && !holding && !paused, clipLight)
                Column(Modifier.fillMaxSize().safeDrawingPadding().padding(horizontal = 20.dp, vertical = 10.dp)) {
                    if (pages.isNotEmpty()) {
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                            pages.indices.forEach { i ->
                                val amount = when {
                                    i < index -> 1f
                                    i == index -> progress
                                    else -> 0f
                                }
                                Box(
                                    Modifier.weight(1f).height(22.dp).semantics { contentDescription = "Слайд ${i + 1}" }
                                        .clickable { select(i) },
                                    contentAlignment = Alignment.CenterStart,
                                ) {
                                    Box(Modifier.fillMaxWidth().height(4.dp).background(Color.White.copy(alpha = 0.24f), CircleShape))
                                    Box(Modifier.fillMaxWidth(amount).height(4.dp).background(MusikColors.accentBright, CircleShape))
                                }
                            }
                        }
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(recap?.let { "musik · ${it.year}" } ?: "musik · Итоги года",
                            Modifier.weight(1f), fontWeight = FontWeight.Bold)
                        IconButton(onClick = { muted = !muted }) {
                            Icon(if (muted) Icons.Filled.VolumeOff else Icons.Filled.VolumeUp,
                                if (muted) "Включить звук" else "Выключить звук")
                        }
                        IconButton(onClick = onClose) { Icon(Icons.Filled.Close, "Закрыть итоги") }
                    }

                    val data = recap
                    if (data == null) {
                        Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                            if (failed) Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                Text("Итоги сейчас недоступны")
                                TextButton(onClick = { retry++ }) { Text("Повторить") }
                            } else CircularProgressIndicator(color = MusikColors.accent)
                        }
                    } else {
                        BoxWithConstraints(
                            Modifier.weight(1f).fillMaxWidth().pointerInput(index) {
                                detectHorizontalDragGestures(
                                    onDragStart = { drag = 0f },
                                    onDragCancel = { drag = 0f },
                                    onDragEnd = {
                                        if (abs(drag) > 50.dp.toPx()) select(index + if (drag < 0) 1 else -1)
                                        drag = 0f
                                    },
                                ) { change, dx -> change.consume(); drag += dx }
                            }
                            .pointerInput(index) {
                                detectTapGestures(
                                    onPress = {
                                        holding = true
                                        try {
                                            tryAwaitRelease()
                                        } finally {
                                            holding = false
                                        }
                                    },
                                    onTap = {
                                        if (running && it.x < size.width * 0.24f) select(index - 1)
                                        if (running && it.x > size.width * 0.76f) select(index + 1)
                                    },
                                )
                            },
                        ) {
                            val artworkSize = minOf(maxHeight * 0.46f, maxWidth, 285.dp)
                            SharedTransitionLayout(Modifier.fillMaxSize()) {
                            AnimatedContent(
                                targetState = index,
                                modifier = Modifier.fillMaxSize().graphicsLayer { translationX = drag * 0.8f },
                                transitionSpec = {
                                    val sign = if (targetState > initialState) 1 else -1
                                    (scaleIn(tween(550), initialScale = 0.84f) + fadeIn(tween(500)) + slideInHorizontally(tween(420)) { sign * it / 2 }) togetherWith
                                        (fadeOut(tween(340)) + slideOutHorizontally(tween(420)) { -sign * it / 2 })
                                },
                                label = "Слайды итогов",
                            ) { visibleIndex ->
                                val visiblePage = pages[visibleIndex]
                                val featuredCover = if (visiblePage == RecapPage.Track || visiblePage == RecapPage.Tracks) {
                                    Modifier.sharedElement(
                                        rememberSharedContentState("recap-featured-${data.topTrack?.id}"),
                                        animatedVisibilityScope = this@AnimatedContent,
                                    )
                                } else Modifier
                                RecapContent(data, pages[visibleIndex], artworkSize,
                                    featuredCover = featuredCover,
                                    playing = enabled && visibleIndex == index,
                                    tint = tint,
                                    light = clipLight,
                                    onStart = { select(1) },
                                    onReplay = { select(0) },
                                    onPlaylist = {
                                        restoreMusic.value = false
                                        sound.close()
                                        player.play(jsonBody("track_ids" to data.chart.map { it.value.id }, "name" to "Твой ${data.year}"))
                                        onClose()
                                    },
                                    onShare = {
                                        val text = listOfNotNull(
                                            "Мой ${data.year} в musik",
                                            data.listeningTime()?.let { "$it музыки" },
                                            data.topTrack?.let { "${it.title} — ${it.artist}" },
                                            data.topArtist?.let { "Артист года — ${it.artist}" },
                                        ).joinToString(" · ")
                                        context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply {
                                            type = "text/plain"
                                            putExtra(Intent.EXTRA_TEXT, text)
                                        }, null))
                                    },
                                )
                            }
                            }
                        }
                    }

                    if (running) {
                        Row(
                            Modifier.fillMaxWidth().background(Color.White.copy(alpha = 0.08f), RoundedCornerShape(18.dp)),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            IconButton(onClick = { select(index - 1) }) { Icon(Icons.Filled.ChevronLeft, "Предыдущий слайд") }
                            Text(backingTrack?.title.orEmpty(), Modifier.weight(1f), maxLines = 1, fontWeight = FontWeight.SemiBold)
                            IconButton(onClick = { paused = !paused }) {
                                Icon(if (paused) Icons.Filled.PlayArrow else Icons.Filled.Pause, if (paused) "Продолжить" else "Пауза")
                            }
                            IconButton(onClick = { select(index + 1) }) { Icon(Icons.Filled.ChevronRight, "Следующий слайд") }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun RecapContent(
    recap: RecapPayload,
    page: RecapPage,
    artworkSize: androidx.compose.ui.unit.Dp,
    featuredCover: Modifier,
    playing: Boolean,
    tint: Color,
    light: () -> AudioLight,
    onStart: () -> Unit,
    onReplay: () -> Unit,
    onPlaylist: () -> Unit,
    onShare: () -> Unit,
) {
    val track = recap.topTrack
    val artist = recap.topArtist
    val chart = recap.chart.map { it.value }
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterVertically)) {
        when (page) {
            RecapPage.Intro -> {
                CoverFan(chart, artworkSize)
                Text("Твой\n${recap.year}", style = displayStyle(76))
                Text("У каждого года есть своё звучание", style = MaterialTheme.typography.titleLarge)
                RecapButton("Начать →", onStart)
            }
            RecapPage.Time -> {
                Text("Музыка была рядом", style = displayStyle(28))
                val minutes = (recap.stats.seconds / 60).toInt()
                val count = remember(recap.stats.seconds) { Animatable(0f) }
                LaunchedEffect(count) { count.animateTo((if (minutes > 0) minutes else recap.stats.seconds.toInt()).toFloat(), tween(950)) }
                Text(number(count.value.toInt()), style = displayStyle(63), maxLines = 1)
                Text(if (minutes > 0) "минут с музыкой" else "секунд с музыкой", style = MaterialTheme.typography.titleLarge)
                Column(Modifier.fillMaxWidth().recapReveal(200).recapGlass().padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text("Прослушиваний за год · ${number(recap.stats.plays)}")
                    if (minutes >= 60) Text("Если включить всё подряд — ${minutes / 60} ч ${minutes % 60} мин")
                }
            }
            RecapPage.Track -> if (track != null) {
                Text("Твой трек года", style = displayStyle(28))
                RecapCover(track, featuredCover, artworkSize, tint, playing, light)
                Text(track.title, style = displayStyle(30), maxLines = 2)
                Text(track.artist, color = MusikColors.muted, maxLines = 1)
                Text("Прослушиваний · ${number(track.count)}")
            }
            RecapPage.Artist -> if (artist != null) {
                Text("Твой артист года", style = displayStyle(28))
                Text(artist.artist, style = displayStyle(42), maxLines = 2)
                val url = App.state.photos.fullUrl(App.api, artist.artist)
                val context = LocalContext.current.applicationContext
                val cutout by produceState<androidx.compose.ui.graphics.ImageBitmap?>(null, url) {
                    value = url?.let { ArtistCutouts.load(context, it)?.asImageBitmap() }
                }
                Box(Modifier.size(artworkSize)) {
                    MusicMist(Modifier.matchParentSize(), tint, playing, light)
                    val portrait = cutout
                    if (portrait != null) {
                        Image(portrait, contentDescription = artist.artist, contentScale = ContentScale.Fit,
                            modifier = Modifier.fillMaxSize())
                    } else {
                        Artwork(recap.artistTrack?.id, Modifier.fillMaxSize(), 640, artist.artist, RoundedCornerShape(22.dp),
                            photo = App.state.photos.url(App.api, artist.artist, 640))
                    }
                }
                Text("Прослушиваний · ${number(artist.count)}")
            }
            RecapPage.Tracks -> {
                Text("Твой хит-парад", style = displayStyle(38))
                Text("Песни, к которым ты возвращался чаще всего.")
                Column(Modifier.recapGlass().padding(horizontal = 10.dp)) {
                recap.chart.take(5).forEachIndexed { order, (i, item) ->
                    if (order > 0) HorizontalDivider(color = Color.White.copy(alpha = 0.12f))
                    Row(Modifier.fillMaxWidth().recapReveal(80 + order * 85).padding(vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Text("${i + 1}", Modifier.width(30.dp), style = displayStyle(26))
                        RecapCover(item, if (i == 0) featuredCover else Modifier,
                            minOf(55.dp, artworkSize / 5), tint, playing && i == 0, light)
                        Column(Modifier.weight(1f)) {
                            Text(item.title, maxLines = 1, fontWeight = FontWeight.Bold)
                            Text(item.artist, maxLines = 1, style = MaterialTheme.typography.bodySmall)
                        }
                        Text("×${item.count}", style = MaterialTheme.typography.labelMedium)
                    }
                }
                }
            }
            RecapPage.Artists -> {
                Text("Твои люди", style = displayStyle(42))
                Text("Эти голоса звучали у тебя чаще других.")
                Column(Modifier.recapGlass().padding(horizontal = 10.dp)) {
                recap.artists.take(3).forEachIndexed { order, (i, item) ->
                    if (order > 0) HorizontalDivider(color = Color.White.copy(alpha = 0.12f))
                    Row(Modifier.fillMaxWidth().recapReveal(80 + order * 120).padding(vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                        Text("${i + 1}", style = displayStyle(30))
                        Artwork(recap.stats.tracks.firstOrNull { it.artist == item.artist }?.id,
                            Modifier.size(minOf(76.dp, artworkSize / 3)).clip(CircleShape), fallback = item.artist,
                            photo = App.state.photos.url(App.api, item.artist, 320))
                        Column {
                            Text(item.artist, style = displayStyle(22), maxLines = 2)
                            Text("Прослушиваний · ${item.count}", style = MaterialTheme.typography.bodySmall)
                        }
                    }
                }
                }
            }
            RecapPage.Repeat -> recap.repeatTrack?.let {
                Text("Один трек на повторе", style = displayStyle(36))
                RecapCover(it, Modifier, artworkSize, tint, playing, light)
                Text(it.title, style = displayStyle(30), maxLines = 2)
                Text(it.artist)
                Text("Прослушиваний · ${number(it.count)}")
                Text("За год у этого артиста ты включал только этот трек.", Modifier.recapReveal(240))
            } ?: Unit
            RecapPage.Finish -> {
                Text("Так звучал\nтвой ${recap.year}", style = displayStyle(44))
                CoverFan(chart, artworkSize * 0.7f)
                val time = recap.listeningTime()
                if (time != null || track != null || artist != null) {
                    Column(Modifier.fillMaxWidth().recapReveal(130).recapGlass().padding(15.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        if (time != null) Text("$time с музыкой", fontWeight = FontWeight.Bold)
                        if (track != null) Text("Трек года — ${track.title}", maxLines = 2)
                        if (artist != null) Text("Артист года — ${artist.artist}", maxLines = 2)
                    }
                }
                if (chart.isNotEmpty()) RecapButton("Слушать плейлист года", onPlaylist)
                if (time != null || track != null || artist != null) {
                    OutlinedButton(onClick = onShare) { Text("Поделиться итогами", color = recapCream) }
                }
                if (recap.pages().size == 2) Text("Пока мало данных для итогов года.")
                TextButton(onClick = onReplay) { Text("Смотреть снова", color = recapCream) }
            }
        }
    }
}

private fun RecapPayload.listeningTime(): String? {
    val seconds = stats.seconds.toInt()
    return when {
        seconds >= 60 -> "${number(seconds / 60)} мин"
        seconds >= 1 -> "${number(seconds)} сек"
        else -> null
    }
}

private fun Modifier.recapGlass() = background(Color.Black.copy(alpha = 0.25f), RoundedCornerShape(22.dp))

@Composable
private fun Modifier.recapReveal(delayMillis: Int): Modifier {
    val progress = remember { Animatable(0f) }
    LaunchedEffect(progress) { progress.animateTo(1f, tween(360, delayMillis = delayMillis)) }
    return graphicsLayer {
        alpha = progress.value
        translationY = 12.dp.toPx() * (1f - progress.value)
    }
}

@Composable
private fun RecapCover(
    track: RecapTrack,
    modifier: Modifier,
    side: androidx.compose.ui.unit.Dp,
    tint: Color,
    playing: Boolean,
    light: () -> AudioLight,
) {
    val drift = remember { Animatable(0f) }
    LaunchedEffect(playing) {
        if (playing && side > 100.dp) {
            drift.animateTo(1f, infiniteRepeatable(tween(3700, easing = FastOutSlowInEasing), RepeatMode.Reverse))
        } else {
            drift.animateTo(0f, tween(250))
        }
    }
    Box(modifier.size(side)) {
        MusicMist(Modifier.matchParentSize().graphicsLayer { scaleX = 1.65f; scaleY = 1.65f }, tint, playing, light)
        Artwork(track.id, Modifier.fillMaxSize().graphicsLayer {
            rotationZ = 1.5f * drift.value
            scaleX = 1f + 0.025f * drift.value
            scaleY = scaleX
        }, if (side > 100.dp) 640 else 96, track.title, RoundedCornerShape(if (side > 100.dp) 22.dp else 8.dp))
    }
}

@Composable
private fun CoverFan(tracks: List<RecapTrack>, artworkSize: androidx.compose.ui.unit.Dp) {
    Row(Modifier.padding(vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy((-18).dp)) {
        tracks.take(3).forEachIndexed { i, item ->
            Artwork(item.id, Modifier.size(minOf(120.dp, artworkSize * 0.42f)).rotate((i - 1) * 9f), fallback = item.title)
        }
    }
}

@Composable
private fun RecapButton(label: String, onClick: () -> Unit) {
    Button(onClick = onClick, colors = ButtonDefaults.buttonColors(containerColor = MusikColors.accentBright, contentColor = Color.Black)) {
        Text(label, fontWeight = FontWeight.Bold)
    }
}

private fun number(value: Int) = NumberFormat.getIntegerInstance().format(value)

private class RecapSound {
    private var current: MediaPlayer? = null
    private var prepared = false
    private val fading = mutableMapOf<MediaPlayer, ValueAnimator>()

    private var completed = false
    private var silent = false
    private var gain = 0f
    private var attack: ValueAnimator? = null

    fun mute(value: Boolean) {
        silent = value
        if (prepared) current?.setVolume(if (silent) 0f else gain, if (silent) 0f else gain)
    }

    fun fraction(): Float? {
        val media = current ?: return null
        if (!prepared || media.duration <= 0) return null
        return if (completed) 1f else (media.currentPosition.toFloat() / media.duration).coerceIn(0f, 1f)
    }

    fun positionMillis(): Int = if (prepared) current?.currentPosition ?: 0 else 0

    fun prepare(bytes: ByteArray, position: () -> Float, onReady: () -> Unit) {
        val next = MediaPlayer()
        current = next
        completed = false
        gain = 0f
        try {
            next.setAudioAttributes(AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            next.setDataSource(RecapClipSource(bytes))
            next.setOnPreparedListener {
                if (current == next) {
                    if (position() > 0) next.seekTo((position() * next.duration).toInt())
                    prepared = true
                    onReady()
                }
            }
            next.setOnCompletionListener { if (current == next) completed = true }
            next.setOnErrorListener { _, _, _ ->
                if (current == next) {
                    releaseCurrent()
                    onReady()
                }
                true
            }
            next.prepareAsync()
        } catch (error: Exception) {
            releaseCurrent()
            throw error
        }
    }

    fun setPlaying(play: Boolean) {
        val media = current ?: return
        if (!prepared) return
        if (play && !completed && !media.isPlaying) {
            attack?.cancel()
            gain = 0f
            media.setVolume(0f, 0f)
            media.start()
            attack = ValueAnimator.ofFloat(0f, 1f).apply {
                duration = 1250
                addUpdateListener {
                    gain = it.animatedValue as Float
                    val level = if (silent) 0f else gain
                    media.setVolume(level, level)
                }
                start()
            }
        }
        if (!play && media.isPlaying) media.pause()
    }

    fun fadeOut() {
        attack?.cancel()
        val old = current ?: return
        val playing = prepared && old.isPlaying
        current = null
        prepared = false
        if (!playing) {
            old.release()
            return
        }
        val fade = ValueAnimator.ofFloat(if (silent) 0f else gain, 0f).apply {
            duration = 250
            addUpdateListener {
                val volume = it.animatedValue as Float
                old.setVolume(volume, volume)
            }
            addListener(object : android.animation.AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: android.animation.Animator) {
                    if (fading.remove(old) != null) old.release()
                }
            })
        }
        fading[old] = fade
        fade.start()
    }

    fun close() {
        releaseCurrent()
        for ((media, fade) in fading.toMap()) {
            fading.remove(media)
            fade.cancel()
            media.release()
        }
    }

    private fun releaseCurrent() {
        attack?.cancel()
        current?.release()
        current = null
        prepared = false
    }
}
