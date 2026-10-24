package name.gaspardruan.nuitcomic.ui

import android.content.Context
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.viewModelScope
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.delay
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.job
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import name.gaspardruan.nuitcomic.data.Chapter
import name.gaspardruan.nuitcomic.data.Comic
import name.gaspardruan.nuitcomic.data.CatalogWatermark
import name.gaspardruan.nuitcomic.data.ComicPage
import name.gaspardruan.nuitcomic.data.ComicDatabase
import name.gaspardruan.nuitcomic.data.ComicRepository
import name.gaspardruan.nuitcomic.data.ComicSource
import name.gaspardruan.nuitcomic.data.HomeFeed
import name.gaspardruan.nuitcomic.data.HomeSection
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28], manifest = Config.NONE)
class AppViewModelTest {
    private val mainDispatcher = UnconfinedTestDispatcher()
    private val timestamp = AtomicLong(1_000_000L)
    private lateinit var source: FakeComicSource
    private lateinit var client: OkHttpClient
    private lateinit var repository: ComicRepository
    private lateinit var viewModels: ViewModelStore
    private lateinit var viewModel: AppViewModel
    private val firstComic = Comic(1, "First book")
    private val secondComic = Comic(2, "Second book")
    private val firstChapters = listOf(Chapter(11, "First chapter", listOf("https://example.invalid/first.png")))
    private val secondChapters = listOf(Chapter(21, "Other chapter", listOf("https://example.invalid/second.png")))

    @Before
    fun setUp() {
        Dispatchers.setMain(mainDispatcher)
        source = FakeComicSource()
        client = OkHttpClient.Builder().addInterceptor { chain ->
            // The optional update check must never make a real network request in these tests.
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1)
                .code(200).message("OK").body("[]".toResponseBody("application/json".toMediaType())).build()
        }.build()
        val context = ApplicationProvider.getApplicationContext<Context>()
        val database = Room.inMemoryDatabaseBuilder(context, ComicDatabase::class.java).build()
        repository = ComicRepository(database, source, client, timestamp::get)
        viewModels = ViewModelStore()
        viewModel = ViewModelProvider(viewModels, AppViewModel.Factory(repository))[AppViewModel::class.java]
    }

    @After
    fun tearDown() {
        val scopeJob = viewModel.viewModelScope.coroutineContext.job
        viewModels.clear()
        source.finishPending()
        try {
            runBlocking { withTimeout(5_000) { scopeJob.join() } }
        } finally {
            repository.close()
            client.dispatcher.executorService.shutdownNow()
            client.connectionPool.evictAll()
            Dispatchers.resetMain()
        }
    }

    @Test
    fun uncachedDetailRemainsLoadingUntilItsChaptersArrive() = runBlocking {
        viewModel.navigate(Destination.Detail(firstComic))
        assertNull(viewModel.chapters.value.value)
        assertTrue(viewModel.chapters.value.loading)
        val request = chapterRequest(firstComic)
        assertNull(viewModel.chapters.value.value)
        assertTrue(viewModel.chapters.value.loading)

        request.response.complete(firstChapters)
        awaitChapters(firstChapters)
        assertNull(viewModel.chapters.value.error)
    }

    @Test
    fun revisitingLoadedBookImmediatelyKeepsItsChaptersDuringRefresh() = runBlocking {
        openLoaded(firstComic, firstChapters)
        viewModel.back()
        timestamp.addAndGet(5 * 60 * 1_000L)

        viewModel.navigate(Destination.Detail(firstComic))
        assertEquals(firstChapters, viewModel.chapters.value.value)
        assertFalse(viewModel.chapters.value.loading)
        val refresh = chapterRequest(firstComic)
        assertEquals(firstChapters, viewModel.chapters.value.value)
        assertFalse(viewModel.chapters.value.loading)

        val updated = firstChapters + Chapter(12, "New chapter", listOf("https://example.invalid/new.png"))
        refresh.response.complete(updated)
        awaitChapters(updated)
    }

    @Test
    fun switchingBooksClearsOldChaptersAndBackIgnoresALateCanceledResponse() = runBlocking {
        openLoaded(firstComic, firstChapters)
        viewModel.navigate(Destination.Detail(secondComic))
        assertNull(viewModel.chapters.value.value)
        assertTrue(viewModel.chapters.value.loading)
        val otherBook = chapterRequest(secondComic)
        assertNull(viewModel.chapters.value.value)
        assertTrue(viewModel.chapters.value.loading)

        viewModel.back()
        assertEquals(Destination.Detail(firstComic), viewModel.destinations.value.last())
        assertEquals(firstChapters, viewModel.chapters.value.value)
        assertFalse(viewModel.chapters.value.loading)
        otherBook.response.complete(secondChapters)
        withTimeout(5_000) { otherBook.job.join() }
        mainDispatcher.scheduler.runCurrent()
        assertEquals(firstChapters, viewModel.chapters.value.value)
        assertFalse(viewModel.chapters.value.loading)
    }

    @Test
    fun delayedRecommendationsDoNotDelayChapterReadiness() = runBlocking {
        val recommendations = CompletableDeferred<List<Comic>>()
        source.recommendations = recommendations
        openLoaded(firstComic, firstChapters)
        assertTrue(viewModel.detailRecommendations.value.loading)
        assertEquals(firstChapters, viewModel.chapters.value.value)
        assertFalse(viewModel.chapters.value.loading)

        recommendations.complete(listOf(secondComic))
        withTimeout(5_000) { viewModel.detailRecommendations.first { !it.loading } }
        assertEquals(listOf(secondComic), viewModel.detailRecommendations.value.value)
        assertEquals(firstChapters, viewModel.chapters.value.value)
    }

    @Test
    fun failedRecommendationsDoNotPreventChapterReadiness() = runBlocking {
        val recommendations = CompletableDeferred<List<Comic>>()
        source.recommendations = recommendations
        viewModel.navigate(Destination.Detail(firstComic))
        val request = chapterRequest(firstComic)
        recommendations.completeExceptionally(IOException("Recommendations unavailable"))
        withTimeout(5_000) { viewModel.detailRecommendations.first { !it.loading } }
        assertEquals("Recommendations unavailable", viewModel.detailRecommendations.value.error)
        assertTrue(viewModel.chapters.value.loading)

        request.response.complete(firstChapters)
        awaitChapters(firstChapters)
        assertNull(viewModel.chapters.value.error)
    }

    @Test
    fun detailRequestsSixRecommendationsWithTheCurrentComicExcluded() = runBlocking {
        val alternatives = (2..7).map { Comic(it, "Alternative $it") }
        source.recommendations = CompletableDeferred(listOf(firstComic) + alternatives)
        openLoaded(firstComic, firstChapters)
        withTimeout(5_000) { viewModel.detailRecommendations.first { !it.loading } }
        assertEquals(alternatives, viewModel.detailRecommendations.value.value)
        assertEquals(firstComic.id, source.recommendationExclusions.last())
    }

    @Test
    fun unchangedQueryRefreshesAfterTheBackgroundIndexSyncCompletes() = runBlocking {
        withTimeout(5_000) { repository.searchStatus.first { it.hasIndex && !it.isRefreshing } }
        viewModel.selectTab(2)
        viewModel.search("book")
        awaitSearch(emptyList())
        assertTrue(viewModel.results.value.value.orEmpty().isEmpty())
        source.comics = listOf(firstComic, secondComic)
        source.catalogGate = CompletableDeferred()
        timestamp.incrementAndGet()
        viewModel.refreshSearch(force = true)
        withTimeout(5_000) { repository.searchStatus.first { it.isRefreshing } }
        source.catalogGate?.complete(Unit)
        withTimeout(5_000) { repository.searchStatus.first { !it.isRefreshing && it.comicCount == 2 } }
        awaitSearch(listOf(firstComic, secondComic))
        assertEquals("book", viewModel.query.value)
        assertEquals(setOf(firstComic, secondComic), viewModel.results.value.value?.toSet())
    }

    @Test
    fun backgroundRefreshAndFailureKeepExistingLocalResultsVisible() = runBlocking {
        withTimeout(5_000) { repository.searchStatus.first { it.hasIndex && !it.isRefreshing } }
        source.comics = listOf(firstComic)
        timestamp.incrementAndGet()
        viewModel.refreshSearch(force = true)
        withTimeout(5_000) { repository.searchStatus.first { !it.isRefreshing && it.comicCount == 1 } }
        viewModel.selectTab(2)
        viewModel.search("book")
        awaitSearch(listOf(firstComic))
        source.catalogGate = CompletableDeferred()
        viewModel.refreshSearch(force = true)
        withTimeout(5_000) { repository.searchStatus.first { it.isRefreshing } }
        assertFalse(viewModel.results.value.loading)
        assertEquals(listOf(firstComic), viewModel.results.value.value)
        source.catalogGate?.completeExceptionally(IOException("Offline"))
        withTimeout(5_000) { repository.searchStatus.first { !it.isRefreshing && it.error != null } }
        assertFalse(viewModel.results.value.loading)
        assertEquals(listOf(firstComic), viewModel.results.value.value)
    }

    @Test
    fun rapidlyRestoringThePreviousQueryCannotLeaveSearchStuckLoading() = runBlocking {
        withTimeout(5_000) { repository.searchStatus.first { it.hasIndex && !it.isRefreshing } }
        source.comics = listOf(firstComic)
        timestamp.incrementAndGet()
        viewModel.refreshSearch(force = true)
        withTimeout(5_000) { repository.searchStatus.first { !it.isRefreshing && it.comicCount == 1 } }
        viewModel.selectTab(2)
        viewModel.search("First")
        awaitSearch(listOf(firstComic))
        viewModel.search("Firstx")
        assertTrue(viewModel.results.value.loading)
        viewModel.search("First")
        awaitSearch(listOf(firstComic))
        assertEquals(listOf(firstComic), viewModel.results.value.value)
    }

    @Test
    fun incrementalIndexMergeRefreshesTheSameLocalSearchQuery() = runBlocking {
        withTimeout(5_000) { repository.searchStatus.first { it.hasIndex && !it.isRefreshing } }
        val original = firstComic.copy(updateTime = 1_000)
        source.comics = listOf(original)
        viewModel.refreshSearch(force = true)
        withTimeout(5_000) { repository.searchStatus.first { !it.isRefreshing && it.comicCount == 1 } }
        viewModel.selectTab(2)
        viewModel.search("book")
        awaitSearch(listOf(original))
        source.comics = listOf(secondComic.copy(updateTime = 2_000))
        timestamp.addAndGet(12 * 60 * 60 * 1_000L)
        viewModel.refreshSearch()
        withTimeout(5_000) { repository.searchStatus.first { !it.isRefreshing && it.comicCount == 2 } }
        awaitSearch(listOf(original, source.comics.single()))
        assertEquals("book", viewModel.query.value)
    }

    @Test
    fun selectingAnotherDayResetsPaginationAndIgnoresTheOldDayResponse() = runBlocking {
        viewModel.navigate(Destination.Section(HomeSection.NEW))
        val today = source.sectionRequests.receive()
        viewModel.selectSectionDay(1)
        val yesterday = source.sectionRequests.receive()
        assertEquals(1, yesterday.day)
        assertEquals(1, yesterday.page)
        yesterday.response.complete(ComicPage(listOf(secondComic), true))
        withTimeout(5_000) { viewModel.section.first { it.finished } }
        today.response.complete(ComicPage(listOf(firstComic), false))
        withTimeout(5_000) { today.job.join() }
        assertEquals(1, viewModel.section.value.day)
        assertEquals(listOf(secondComic), viewModel.section.value.comics)
    }

    private suspend fun awaitSearch(expected: List<Comic>) = withTimeout(5_000) {
        // Room finishes on its own executor; keep the debounce clock moving as its flows resume.
        do {
            mainDispatcher.scheduler.advanceTimeBy(300)
            mainDispatcher.scheduler.runCurrent()
            delay(1)
        } while (viewModel.results.value.loading || viewModel.results.value.value?.toSet() != expected.toSet())
    }

    private suspend fun openLoaded(comic: Comic, chapters: List<Chapter>) {
        viewModel.navigate(Destination.Detail(comic))
        chapterRequest(comic).response.complete(chapters)
        awaitChapters(chapters)
    }

    private suspend fun chapterRequest(comic: Comic): ChapterRequest = withTimeout(5_000) {
        source.chapterRequests.receive().also { assertEquals(comic.id, it.comicID) }
    }

    private suspend fun awaitChapters(chapters: List<Chapter>) {
        withTimeout(5_000) { viewModel.chapters.first { !it.loading && it.value == chapters } }
    }
}

private class ChapterRequest(val comicID: Int, val job: Job) {
    val response = CompletableDeferred<List<Chapter>>()
}

private class SectionPageRequest(val day: Int, val page: Int, val job: Job) {
    val response = CompletableDeferred<ComicPage>()
}

private class FakeComicSource : ComicSource {
    val chapterRequests = Channel<ChapterRequest>(Channel.UNLIMITED)
    val sectionRequests = Channel<SectionPageRequest>(Channel.UNLIMITED)
    private val pendingPages = CopyOnWriteArrayList<CompletableDeferred<ComicPage>>()
    private val pending = CopyOnWriteArrayList<ChapterRequest>()
    private val closed = AtomicBoolean(false)
    @Volatile var recommendations: CompletableDeferred<List<Comic>>? = null
    val recommendationExclusions = CopyOnWriteArrayList<Int?>()

    override suspend fun changedComics(watermark: CatalogWatermark) = comics
    override suspend fun home() = HomeFeed(emptyMap())
    var comics = emptyList<Comic>()
    var catalogGate: CompletableDeferred<Unit>? = null
    override suspend fun allComics(): List<Comic> {
        catalogGate?.await()
        return comics
    }
    override suspend fun list(section: HomeSection, page: Int, day: Int): ComicPage {
        val request = SectionPageRequest(day, page, currentCoroutineContext().job)
        pendingPages += request.response
        sectionRequests.trySend(request)
        return withContext(NonCancellable) { request.response.await() }
    }
    override suspend fun random(excludedID: Int?): List<Comic> {
        recommendationExclusions += excludedID
        return recommendations?.await()?.filter { it.id != excludedID }.orEmpty()
    }

    override suspend fun chapters(comicID: Int): List<Chapter> {
        val request = ChapterRequest(comicID, currentCoroutineContext().job)
        pending += request
        if (closed.get()) request.response.complete(emptyList())
        chapterRequests.trySend(request)
        // Simulate a server response that can arrive after the caller has canceled navigation.
        return withContext(NonCancellable) { request.response.await() }
    }

    fun finishPending() {
        closed.set(true)
        pending.forEach { it.response.complete(emptyList()) }
        pendingPages.forEach { it.complete(ComicPage(emptyList(), true)) }
        recommendations?.complete(emptyList())
        catalogGate?.complete(Unit)
    }
}
