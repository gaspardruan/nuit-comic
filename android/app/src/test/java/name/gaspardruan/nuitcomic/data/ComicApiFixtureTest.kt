package name.gaspardruan.nuitcomic.data

import java.io.File
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import okhttp3.FormBody
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertTrue
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Test

/** Optional contract replay: provide a directory of saved website responses without making test HTTP requests. */
class ComicApiFixtureTest {
    @Test
    fun replaysCurrentWebsiteResponsesThroughTheProductionClient() = runBlocking {
        val path = System.getenv("NUITCOMIC_API_FIXTURES")
        assumeTrue("Set NUITCOMIC_API_FIXTURES to replay captured website responses.", path != null)
        val directory = File(path!!)
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            val fixture = when (request.url.encodedPath.substringAfterLast('/')) {
                "home.html" -> "home"
                "getJphc.html" -> "featured"
                "getCnxh.html" -> "random"
                "getpage.html" -> if (request.url.queryParameter("tp")?.startsWith("6-") == true) "list-empty" else "list"
                "rank.html" -> "rank"
                "chapterList.html" -> if (request.url.queryParameter("tp")?.startsWith("361-") == true) "chapters-long" else "chapters"
                else -> error("Unexpected endpoint: ${request.url}")
            }
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(200).message("Fixture")
                .body(File(directory, "$fixture.json").readText().toResponseBody("application/json".toMediaType())).build()
        }.build()
        val api = ComicApi(client, "https://fixture.invalid/api")
        val home = api.home()
        assertTrue(home.sections.getValue(HomeSection.NEW).isNotEmpty())
        assertTrue(home.sections.values.flatten().all { it.id > 0 && it.coverUrl.startsWith("https://") })
        assertTrue(api.random().isNotEmpty())
        assertTrue(api.list(HomeSection.NEW, 1).comics.isNotEmpty())
        assertTrue(api.list(HomeSection.NEW, 1, 6).lastPage)
        assertTrue(api.list(HomeSection.RANKING, 1).comics.isNotEmpty())
        assertTrue(api.chapters(2680).flatMap { it.images }.all { it.startsWith("https://") })
        assertTrue(api.chapters(361).size > 300)
    }

    @Test
    fun replaysEveryCatalogPageThroughTheProductionDownloader() = runBlocking {
        val path = System.getenv("NUITCOMIC_CATALOG_FIXTURES")
        assumeTrue("Set NUITCOMIC_CATALOG_FIXTURES to replay a captured catalog sync.", path != null)
        val directory = File(path!!)
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            val form = request.body as FormBody
            val start = (0 until form.size).first { form.name(it) == "start" }.let(form::value)
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(200).message("Fixture")
                .body(File(directory, "page-$start.json").readText().toResponseBody("application/json".toMediaType())).build()
        }.build()
        val comics = ComicApi(client, "https://fixture.invalid/api").allComics()
        assertTrue(comics.size > 1_000)
        assertTrue(comics.map { it.id }.distinct().size == comics.size)
        assertTrue(comics.all { it.id > 0 && (it.coverUrl.isBlank() || it.coverUrl.startsWith("https://")) })
    }

    @Test
    fun currentAndHistoricalWatermarksReplayOnlyTheNeededIncrementalPages() = runBlocking {
        val categoryPath = System.getenv("NUITCOMIC_INCREMENTAL_FIXTURES")
        val catalogPath = System.getenv("NUITCOMIC_CATALOG_FIXTURES")
        assumeTrue("Set incremental and catalog fixture directories to replay delta sync.", categoryPath != null && catalogPath != null)
        val category = File(categoryPath!!)
        val catalog = File(catalogPath!!)
        fun updatedPage(page: Int) = Json.parseToJsonElement(File(category, "category-updated-$page.json").readText())
            .jsonObject.getValue("result").jsonObject.getValue("list").jsonArray.map(ComicJson::comic)
        val first = updatedPage(1)
        val second = updatedPage(2)
        val maxID = Json.parseToJsonElement(File(catalog, "page-0.json").readText()).jsonObject
            .getValue("data").jsonArray.map(ComicJson::comic).maxOf { it.id }
        var requests = 0
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            requests++
            val body = if (request.url.encodedPath.endsWith("cate.html")) {
                val page = request.url.queryParameter("tp")!!.substringAfterLast('-')
                File(category, "category-updated-$page.json").readText()
            } else File(catalog, "page-0.json").readText()
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(200).message("Fixture")
                .body(body.toResponseBody("application/json".toMediaType())).build()
        }.build()
        val api = ComicApi(client, "https://fixture.invalid/api")
        val recent = api.changedComics(CatalogWatermark(first.first().updateTime, maxID))
        assertEquals(first.takeWhile { it.updateTime == first.first().updateTime }.map { it.id }, recent.map { it.id })
        assertEquals(2, requests)
        requests = 0
        val historical = api.changedComics(CatalogWatermark(second.first().updateTime, maxID))
        val expected = (first + second).filter { it.updateTime >= second.first().updateTime }
        assertEquals(expected.map { it.id }, historical.map { it.id })
        assertEquals(3, requests)
    }

}
