package app.musik.android

import app.musik.android.data.ArtistCount
import app.musik.android.ui.screens.RecapPage
import app.musik.android.ui.screens.RecapPayload
import app.musik.android.ui.screens.RecapStats
import app.musik.android.ui.screens.RecapTrack
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class YearRecapSelectionTest {
    @Test
    fun keepsOriginalRanksAndOnlyShowsValidFeaturePages() {
        val unnamed = RecapTrack(1, "", "A", 18)
        val repeat = RecapTrack(2, "Second", "B", 12)
        val last = RecapTrack(3, "Third", "C", 10)
        val recap = RecapPayload(2026, RecapStats(180.0, 40, listOf(unnamed, repeat, last),
            listOf(ArtistCount("A", 18), ArtistCount("B", 12), ArtistCount("C", 15))), repeat)

        assertEquals(listOf(1, 2), recap.chart.map { it.index })
        assertEquals(listOf(RecapPage.Intro, RecapPage.Time, RecapPage.Tracks,
            RecapPage.Artists, RecapPage.Repeat, RecapPage.Finish), recap.pages())
        assertEquals(repeat, recap.soundtrack(RecapPage.Repeat))
        assertEquals(last, recap.soundtrack(RecapPage.Tracks))
        assertNull(recap.soundtrack(RecapPage.Intro))
        assertNull(recap.soundtrack(RecapPage.Finish))
    }
}
