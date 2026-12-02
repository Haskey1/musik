package app.musik.android.ui

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.Crossfade
import androidx.compose.foundation.Image
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.FilterQuality
import androidx.core.graphics.drawable.toBitmap
import android.graphics.Bitmap
import android.util.LruCache
import coil.imageLoader
import coil.request.ImageRequest
import coil.request.SuccessResult
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.*
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp

/** Already soft pixels render consistently on every supported Android version. */
@Composable
fun HazeTexture(modifier: Modifier = Modifier) {
    val haze = remember { AmbientBitmaps.haze.asImageBitmap() }
    Image(haze, contentDescription = null, modifier = modifier, contentScale = ContentScale.FillBounds,
        filterQuality = FilterQuality.High)
}

private data class AmbientCover(val image: ImageBitmap, val tint: Color?)
private val ambientCache = LruCache<String, AmbientCover>(32)

@Composable
private fun ambientCover(trackId: Int): AmbientCover? {
    val context = LocalContext.current
    val model = App.offline.artworkFile(trackId) ?: App.api.artworkUrl(trackId, 128)
    val cover by produceState<AmbientCover?>(null, model) {
        val key = model?.toString() ?: run { value = null; return@produceState }
        ambientCache.get(key)?.let { value = it; return@produceState }
        val request = ImageRequest.Builder(context).data(model).size(128).allowHardware(false).build()
        val result = context.imageLoader.execute(request) as? SuccessResult ?: run { value = null; return@produceState }
        val prepared = withContext(Dispatchers.Default) {
            val bitmap = result.drawable.toBitmap(64, 64, Bitmap.Config.ARGB_8888)
            AmbientCover(AmbientBitmaps.blur(bitmap, 10).asImageBitmap(), CoverColor.dominant(bitmap))
        }
        ambientCache.put(key, prepared)
        value = prepared
    }
    return cover
}

@Composable
private fun AmbientArtwork(cover: AmbientCover?, modifier: Modifier) {
    Crossfade(cover, modifier, animationSpec = tween(450), label = "Фон обложки") { artwork ->
        artwork?.let { Image(it.image, contentDescription = null, modifier = Modifier.fillMaxSize(),
            contentScale = ContentScale.Crop, filterQuality = FilterQuality.High) }
    }
}

/** Blurred artwork and its dominant colour supply the same ambient light as iOS. */
@Composable
fun CoverBackdrop(trackId: Int) {
    val cover = ambientCover(trackId)
    val color by animateColorAsState(cover?.tint ?: MusikColors.surfaceHigh, tween(450), label = "ambient")
    Box(Modifier.fillMaxSize().clipToBounds().background(MusikColors.background)) {
        AmbientArtwork(cover, Modifier.fillMaxSize().scale(1.45f).alpha(0.85f))
        Box(Modifier.fillMaxSize().drawBehind {
            drawRect(Brush.radialGradient(listOf(color.copy(alpha = 0.9f), color.copy(alpha = 0.4f), Color.Transparent),
                center = Offset(size.width * 0.5f, 0f), radius = size.height.coerceAtLeast(1f) * 0.8f))
            drawRect(Brush.radialGradient(listOf(color.copy(alpha = 0.36f), Color.Transparent),
                center = Offset(size.width * 0.16f, size.height * 0.62f), radius = size.width.coerceAtLeast(1f)))
        })
        Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.18f))
            .background(Brush.verticalGradient(listOf(Color.Transparent, MusikColors.background.copy(alpha = 0.6f)))))
    }
}

/** Artist portrait at the right of the hero, fading into the warm smoky backdrop. */
@Composable
fun RadioArtistBackdrop(artist: String?, fallbackTrackId: Int?, animate: Boolean, modifier: Modifier = Modifier) {
    val photo = App.state.photos.fullUrl(App.api, artist)
    val context = LocalContext.current.applicationContext
    val cutout by produceState<Bitmap?>(null, photo) {
        value = photo?.let { ArtistCutouts.load(context, it) }
    }
    val cover = if (fallbackTrackId != null) ambientCover(fallbackTrackId) else null
    val tint by animateColorAsState(cover?.tint ?: MusikColors.accent, tween(650), label = "Цвет радио")
    val portrait = remember(cutout) { cutout?.asImageBitmap() }
    val portraitAlpha by animateFloatAsState(if (portrait != null) 1f else 0f, tween(350), label = "person")
    BoxWithConstraints(modifier.fillMaxSize().background(Brush.linearGradient(listOf(MusikColors.background, tint.withBrightness(0.8f), Color(0xFF304438))))) {
        if (fallbackTrackId != null) {
            AmbientArtwork(cover, Modifier.fillMaxSize().alpha(0.25f))
        }
        MusicMist(Modifier.matchParentSize(), tint, animate) {
            if (App.player.isPlaying) App.player.audioLight() else app.musik.android.playback.AudioLight()
        }
        Crossfade(portrait, Modifier.fillMaxHeight().fillMaxWidth(0.76f).align(Alignment.BottomEnd),
            animationSpec = tween(430), label = "Портрет радио") { image ->
        if (image != null) {
            Image(bitmap = image, contentDescription = null, contentScale = ContentScale.Fit,
                alignment = Alignment.BottomEnd,
                modifier = Modifier.fillMaxSize().alpha(portraitAlpha)
                    .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
                    .drawWithContent {
                        drawContent()
                        drawRect(Brush.horizontalGradient(0f to Color.Transparent, 0.22f to Color.White, 0.9f to Color.White, 1f to Color.Transparent), blendMode = BlendMode.DstIn)
                        drawRect(Brush.verticalGradient(0f to Color.Transparent, 0.15f to Color.White, 0.88f to Color.White, 1f to Color.Transparent), blendMode = BlendMode.DstIn)
                    })
        }
        }
        Box(Modifier.fillMaxSize().background(Brush.horizontalGradient(listOf(Color.Black.copy(alpha = 0.46f), Color.Black.copy(alpha = 0.22f), Color.Transparent))))
        HazeTexture(Modifier.fillMaxSize().alpha(0.65f)
            .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
            .drawWithContent {
                drawContent()
                drawRect(Brush.verticalGradient(listOf(Color.Transparent, Color.White)), blendMode = BlendMode.DstIn)
            })
        Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color.Transparent, Color.Transparent, Color.Black.copy(alpha = 0.42f)))))
    }
}


