package name.gaspardruan.nuitcomic.data

import java.io.IOException
import java.util.Collections
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import okhttp3.FormBody
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ComicApiTest {
    private val requests = Collections.synchronizedList(mutableListOf<Request>())

    private fun api(response: (Request) -> Pair<Int, String>): ComicApi {
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            requests.add(request)
            val (status, text) = response(request)
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1)
                .code(status).message("Fixture")
                .body(text.toResponseBody("application/json".toMediaType())).build()
        }.build()
        return ComicApi(client, "https://example.test/api")
    }

    @Test
    fun homeUsesTheCurrentWebsiteSectionsAndNumericMetadata() = runBlocking {
        val api = api { request ->
            200 to when (request.url.encodedPath) {
                "/api/home.html" -> """{"code":200,"data":{
                    "mzsx":[{"id":1,"title":"Daily","view":256,"mhstatus":0,"pingfen":9.2,
                        "image":"https://images.example/cover.jpg"}],"mzxm":[],
                    "top":[{"id":2,"title":"Ranking"}],"rmtj":[{"id":3,"title":"Recommended"}],"cnxh":[]}}"""
                "/api/getJphc.html" -> """{"code":200,"data":[{"id":4,"title":"Popular"}]}"""
                else -> throw AssertionError(request.url)
            }
        }
        val home = api.home()
        assertEquals(listOf(HomeSection.POPULAR, HomeSection.NEW,
            HomeSection.RANKING, HomeSection.RECOMMENDED), home.sections.keys.toList())
        val comic = home.sections.getValue(HomeSection.NEW).single()
        assertEquals("https://images.example/cover.jpg", comic.image)
        assertEquals(256L, comic.view)
        assertEquals(9.2, comic.score, 0.0)
        assertEquals(2, requests.size)
        assertTrue(requests.all { it.header("Referer") == ServerConfig.referer })
    }

    @Test
    fun missingAndNullHomeSectionsAreEmptyWithoutHidingOtherSections() = runBlocking {
        val api = api { request ->
            200 to if (request.url.encodedPath.endsWith("home.html"))
                """{"code":200,"data":{"top":null,"rmtj":[{"id":3,"title":"Recommended"}]}}"""
            else """{"code":200,"data":[{"id":4,"title":"Popular"}]}"""
        }
        val sections = api.home().sections
        assertTrue(sections.getValue(HomeSection.NEW).isEmpty())
        assertTrue(sections.getValue(HomeSection.RANKING).isEmpty())
        assertEquals(3, sections.getValue(HomeSection.RECOMMENDED).single().id)
        assertEquals(4, sections.getValue(HomeSection.POPULAR).single().id)
    }

    @Test
    fun aFailedOptionalPopularRequestDoesNotFailHome() = runBlocking {
        for (failure in listOf(
            503 to "Unavailable",
            200 to """{"code":500,"msg":"Unavailable"}""",
            200 to """{"code":200,"data":"invalid"}""",
        )) {
            val api = api { request ->
                if (request.url.encodedPath.endsWith("home.html"))
                    200 to """{"code":200,"data":{"mzsx":[{"id":1,"title":"New"}]}}"""
                else failure
            }
            val sections = api.home().sections
            assertTrue(sections.getValue(HomeSection.POPULAR).isEmpty())
            assertEquals(1, sections.getValue(HomeSection.NEW).single().id)
        }
    }

    @Test
    fun malformedHomeSectionsStillReportAnError() = runBlocking {
        for (body in listOf(
            """{"code":200,"data":{"mzsx":"invalid"}}""",
            """{"code":200,"data":{"top":[{"id":0}]}}""",
            """{"code":200}""",
        )) {
            try {
                api { request ->
                    200 to if (request.url.encodedPath.endsWith("home.html")) body
                    else """{"code":200,"data":[]}"""
                }.home()
                throw AssertionError("Expected malformed home response")
            } catch (_: IOException) { }
        }
    }

    @Test
    fun recommendationsAndRandomUseCaseSensitiveNewPaths() = runBlocking {
        val api = api { request ->
            if (request.url.encodedPath == "/api/getpage.html")
                200 to """{"succ":1,"result":{"list":[],"lastPage":true}}"""
            else 200 to """{"code":200,"data":[]}"""
        }
        assertTrue(api.list(HomeSection.RECOMMENDED, 3).lastPage)
        api.random()
        assertEquals("0-recommend-3", requests[0].url.queryParameter("tp"))
        assertEquals("/api/getCnxh.html", requests[1].url.encodedPath)
        assertEquals("6", (requests[1].body as FormBody).value(0))
        assertEquals("0", (requests[1].body as FormBody).value(1))
    }

    @Test
    fun randomExcludesTheCurrentComicOnTheServerBeforeSelectingSixBooks() = runBlocking {
        val api = api { request ->
            val form = request.body as FormBody
            val values = (0 until form.size).associate { form.name(it) to form.value(it) }
            assertEquals("POST", request.method)
            assertEquals("/api/getCnxh.html", request.url.encodedPath)
            assertEquals("6", values["limit"])
            assertEquals("42", values["exclude"])
            200 to """{"code":200,"data":[${(1..6).joinToString(",") { """{"id":$it}""" }}]}"""
        }
        assertEquals((1..6).toList(), api.random(excludedID = 42).map { it.id })
    }

    @Test
    fun fullCatalogUsesCappedPOSTPagesAndDeduplicatesAfterCountingRawRows() = runBlocking {
        val first = (1..29).toList() + 29
        val api = api { request ->
            val form = request.body as FormBody
            val values = (0 until form.size).associate { form.name(it) to form.value(it) }
            assertEquals("/api/getbook.html", request.url.encodedPath)
            assertEquals("30", values["limit"])
            assertEquals("1", values["type"])
            assertEquals("id desc", values["order"])
            val ids = when (values["start"]) {
                "0" -> first
                "30" -> listOf(29, 30, 31)
                "33" -> emptyList()
                else -> throw AssertionError(values)
            }
            200 to """{"code":200,"data":[${ids.joinToString(",") { """{"id":$it,"title":"Book $it"}""" }}]}"""
        }
        assertEquals((1..31).toList(), api.allComics().map { it.id })
        assertEquals(3, requests.size)
    }

    @Test
    fun catalogContinuesUntilAnEmptyPageIfTheServerLowersItsPageLimit() = runBlocking {
        val api = api { request ->
            val start = (request.body as FormBody).value(0).toInt()
            val ids = (1..5).drop(start).take(2)
            200 to """{"code":200,"data":[${ids.joinToString(",") { """{"id":$it,"title":"Book $it"}""" }}]}"""
        }
        assertEquals((1..5).toList(), api.allComics().map { it.id })
        assertEquals(listOf("0", "2", "4", "5"), requests.map { (it.body as FormBody).value(0) })
    }

    @Test
    fun fullCatalogConsumesAnEmptyFinalPageAfterAFullBatch() = runBlocking {
        val first = (1..30).joinToString(",") { """{"id":$it,"title":"Book $it"}""" }
        val api = api { request ->
            val form = request.body as FormBody
            200 to if (form.value(0) == "0") """{"code":200,"data":[$first]}"""
                else """{"code":200,"data":[]}"""
        }
        assertEquals(30, api.allComics().size)
        assertEquals(2, requests.size)
    }

    @Test
    fun repeatedCatalogPageFailsInsteadOfReplacingTheIndexWithATruncatedCatalog() = runBlocking {
        val batch = (1..30).joinToString(",") { """{"id":$it,"title":"Book $it"}""" }
        try {
            api { 200 to """{"code":200,"data":[$batch]}""" }.allComics()
            throw AssertionError("Expected repeated page failure")
        } catch (expected: IOException) {
            assertTrue(expected.message.orEmpty().contains("repeated"))
            assertEquals(2, requests.size)
        }
    }

    @Test
    fun aLaterCatalogPageFailureRejectsTheWholeDownload() = runBlocking {
        val batch = (1..30).joinToString(",") { """{"id":$it,"title":"Book $it"}""" }
        try {
            api { request ->
                if ((request.body as FormBody).value(0) == "0") 200 to """{"code":200,"data":[$batch]}"""
                else 503 to "Unavailable"
            }.allComics()
            throw AssertionError("Expected failed later page")
        } catch (expected: IOException) {
            assertTrue(expected.message.orEmpty().contains("503"))
            assertEquals(2, requests.size)
        }
    }

    private fun updatedRecord(id: Int, second: Int, title: String = "Book $id"): String =
        """{"id":$id,"title":"$title","update_time":"2026-10-24 00:00:${second.toString().padStart(2, '0')}"}"""

    private fun watermark(second: Int, maxID: Int) = CatalogWatermark(
        ComicJson.comic(Json.parseToJsonElement(updatedRecord(1, second))).updateTime, maxID,
    )

    @Test
    fun incrementalSyncKeepsEqualTimestampPagesAndFindsNewIDsWithOldDates() = runBlocking {
        val api = api { request ->
            if (request.url.encodedPath.endsWith("cate.html")) {
                val records = when (request.url.queryParameter("tp")) {
                    "1--2-0-1" -> listOf(updatedRecord(5, 30, "Updated"), updatedRecord(4, 20))
                    "1--2-0-2" -> listOf(updatedRecord(3, 20))
                    "1--2-0-3" -> listOf(updatedRecord(2, 19))
                    else -> throw AssertionError(request.url)
                }
                200 to """{"succ":1,"result":{"list":[${records.joinToString(",")}],"lastPage":false}}"""
            } else {
                val records = listOf(updatedRecord(8, 10), updatedRecord(5, 29, "Older snapshot"),
                    updatedRecord(4, 20), updatedRecord(3, 20))
                200 to """{"code":200,"data":[${records.joinToString(",")}] }"""
            }
        }
        val changes = api.changedComics(watermark(20, 3))
        assertEquals(listOf(5, 4, 3, 8), changes.map { it.id })
        assertEquals("Updated", changes.first().title)
        assertEquals(4, requests.size)
    }

    @Test
    fun unchangedCatalogNeedsOnlyTheFirstPageOfEachFeed() = runBlocking {
        val old = updatedRecord(3, 19)
        val api = api { request ->
            200 to if (request.url.encodedPath.endsWith("cate.html"))
                """{"succ":1,"result":{"list":[$old],"lastPage":false}}"""
            else """{"code":200,"data":[$old]}"""
        }
        assertTrue(api.changedComics(watermark(20, 3)).isEmpty())
        assertEquals(2, requests.size)
    }

    @Test
    fun invalidUpdateOrderAfterTheWatermarkIsNotSilentlySkipped() = runBlocking {
        try {
            api { 200 to """{"succ":1,"result":{"list":[${updatedRecord(3, 19)},${updatedRecord(4, 30)}],"lastPage":false}}""" }
                .changedComics(watermark(20, 3))
            throw AssertionError("Expected invalid order")
        } catch (expected: IOException) {
            assertTrue(expected.message.orEmpty().contains("order"))
            assertEquals(1, requests.size)
        }
    }

    @Test
    fun incrementalUpdateOrderIsCheckedAcrossPageBoundaries() = runBlocking {
        try {
            api { request ->
                val record = if (request.url.queryParameter("tp") == "1--2-0-1") updatedRecord(5, 20) else updatedRecord(4, 21)
                200 to """{"succ":1,"result":{"list":[$record],"lastPage":false}}"""
            }.changedComics(watermark(10, 3))
            throw AssertionError("Expected cross-page order failure")
        } catch (expected: IOException) {
            assertTrue(expected.message.orEmpty().contains("order"))
            assertEquals(2, requests.size)
        }
    }

    @Test
    fun repeatedIncrementalUpdatePageFailsWithoutLooping() = runBlocking {
        try {
            api { 200 to """{"succ":1,"result":{"list":[${updatedRecord(5, 20)}],"lastPage":false}}""" }
                .changedComics(watermark(10, 3))
            throw AssertionError("Expected duplicate page failure")
        } catch (expected: IOException) {
            assertTrue(expected.message.orEmpty().contains("repeated"))
            assertEquals(2, requests.size)
        }
    }

    @Test
    fun newIDFeedValidatesTheWholePageBeforeStoppingAtAnOldID() = runBlocking {
        try {
            api { request ->
                200 to if (request.url.encodedPath.endsWith("cate.html"))
                    """{"succ":1,"result":{"list":[],"lastPage":true}}"""
                else """{"code":200,"data":[${updatedRecord(3, 20)},${updatedRecord(5, 20)}]}"""
            }.changedComics(watermark(20, 3))
            throw AssertionError("Expected invalid ID order")
        } catch (expected: IOException) {
            assertTrue(expected.message.orEmpty().contains("order"))
        }
    }

    @Test
    fun invalidUpdateDatesAndIncompleteEmptyPagesRejectIncrementalSync() = runBlocking {
        for (body in listOf(
            """{"succ":1,"result":{"list":[{"id":5,"title":"Invalid","update_time":"invalid"}],"lastPage":true}}""",
            """{"succ":1,"result":{"list":[],"lastPage":false}}""",
        )) {
            try {
                api { 200 to body }.changedComics(watermark(20, 3))
                throw AssertionError("Expected invalid update response")
            } catch (_: IOException) { }
        }
    }

    @Test
    fun failureInTheNewIDFeedRejectsAlreadyDownloadedUpdates() = runBlocking {
        try {
            api { request ->
                if (request.url.encodedPath.endsWith("cate.html"))
                    200 to """{"succ":1,"result":{"list":[${updatedRecord(5, 30)}],"lastPage":true}}"""
                else 503 to "Unavailable"
            }.changedComics(watermark(20, 3))
            throw AssertionError("Expected failure in second feed")
        } catch (expected: IOException) {
            assertTrue(expected.message.orEmpty().contains("503"))
            assertEquals(2, requests.size)
        }
    }

    @Test
    fun rankingUsesTopLevelPaginationAndMostClicks() = runBlocking {
        val result = api { 200 to """{"succ":1,"result":{"most_clicks":[{"id":1,"title":"Top"}],"most_search":[]},"lastPage":false}""" }
            .list(HomeSection.RANKING, 2)
        assertFalse(result.lastPage)
        assertEquals(1, result.comics.single().id)
        assertEquals("2", requests.single().url.queryParameter("page"))
    }

    @Test
    fun chapterDirectoryFollowsPaginationBeyondOneThousandAndKeepsAscendingOrder() = runBlocking {
        val first = (1..1000).joinToString(",") { """{"id":$it,"title":"Chapter $it","imagelist":"/page-$it.jpg"}""" }
        val api = api { request ->
            when (request.url.queryParameter("tp")) {
                "42-1-1-1000" -> 200 to """{"succ":1,"result":{"list":[$first],"lastPage":false}}"""
                "42-1-2-1000" -> 200 to """{"succ":1,"result":{"list":[{"id":1001,"title":"Chapter 1001","imagelist":"https://images.example/1001.jpg"}],"lastPage":true}}"""
                else -> throw AssertionError(request.url)
            }
        }
        val chapters = api.chapters(42)
        assertEquals((1..1001).toList(), chapters.map { it.id })
        assertEquals("https://images.example/1001.jpg", chapters.last().images.single())
        assertTrue(requests.all { it.url.encodedPath == "/api/chapterList.html" })
    }

    @Test
    fun repeatedChapterPageFailsInsteadOfLoopingForever() = runBlocking {
        try {
            api { 200 to """{"succ":1,"result":{"list":[{"id":1,"title":"Repeated"}],"lastPage":false}}""" }.chapters(42)
            throw AssertionError("Expected repeated page failure")
        } catch (expected: IOException) {
            assertTrue(expected.message.orEmpty().contains("repeated"))
            assertEquals(2, requests.size)
        }
    }

    @Test
    fun emptyDatedSectionWithSuccZeroIsAValidFinalPage() = runBlocking {
        val result = api { 200 to """{"succ":0,"msg":"暂时没有记录","result":{"list":[],"lastPage":true}}""" }
            .list(HomeSection.NEW, 1, 6)
        assertEquals(ComicPage(emptyList(), true), result)
        assertEquals("6-newest-1", requests.single().url.queryParameter("tp"))
    }

    @Test
    fun serverBusinessErrorsAreRejectedEvenWithHTTP200() = runBlocking {
        for (body in listOf("""{"code":403,"msg":"Login required","data":[]}""", """{"succ":0,"msg":"Unavailable","result":{}}""")) {
            try {
                api { 200 to body }.random()
                throw AssertionError("Expected business error")
            } catch (expected: IOException) {
                assertTrue(expected.message in listOf("Login required", "Unavailable"))
            }
        }
    }

    @Test
    fun httpErrorsAreReportedWithoutTryingToDecodeHTML() = runBlocking {
        try {
            api { 503 to "<html>Unavailable</html>" }.random()
            throw AssertionError("Expected HTTP failure")
        } catch (expected: IOException) {
            assertTrue(expected.message.orEmpty().contains("503"))
        }
    }
}
