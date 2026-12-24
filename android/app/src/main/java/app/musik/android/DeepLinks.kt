package app.musik.android

import android.content.Intent
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/** What a `musik://` link asks for. */
sealed interface DeepLink {
    data class Track(val id: Int) : DeepLink
    data class Artist(val name: String) : DeepLink
    data class Album(val album: String, val artist: String?) : DeepLink
}

/**
 * `musik://track/{id}`, `musik://artist?name=`, `musik://album?album=&artist=`.
 * A link can arrive before the app has signed in, so it waits here until the main screen shows up.
 */
object DeepLinks {
    var pending by mutableStateOf<DeepLink?>(null)

    fun accept(intent: Intent?) {
        if (intent?.action != Intent.ACTION_VIEW) return
        parse(intent.data)?.let { pending = it }
    }

    fun parse(uri: Uri?): DeepLink? {
        if (uri?.scheme == "https" && uri.host == BuildConfig.LINK_HOST) {
            val parts = uri.pathSegments
            if (parts.size != 3 || parts[0] != "open") return null
            val value = parts[2]
            val id = when (parts[1]) {
                "track" -> value.toIntOrNull()
                "preview" -> value.takeIf { it.matches(Regex("[1-9][0-9]{0,18}-[0-9a-f]{32}")) }
                    ?.substringBefore('-')?.toIntOrNull()
                else -> null
            }
            return id?.takeIf { it > 0 }?.let { DeepLink.Track(it) }
        }
        if (uri == null || uri.scheme != "musik") return null
        return when (uri.host) {
            "track" -> uri.pathSegments.firstOrNull()?.toIntOrNull()?.let { DeepLink.Track(it) }
            "artist" -> uri.getQueryParameter("name")?.takeIf { it.isNotBlank() }?.let { DeepLink.Artist(it) }
            "album" -> uri.getQueryParameter("album")?.takeIf { it.isNotBlank() }
                ?.let { DeepLink.Album(it, uri.getQueryParameter("artist")?.takeIf { a -> a.isNotBlank() }) }
            else -> null
        }
    }
}
