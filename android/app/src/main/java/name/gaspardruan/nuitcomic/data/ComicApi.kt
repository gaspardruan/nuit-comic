package name.gaspardruan.nuitcomic.data

import java.io.IOException
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeParseException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import okhttp3.Call
import okhttp3.Callback
import okhttp3.FormBody
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response

internal interface ComicSource {
    suspend fun home(): HomeFeed
    suspend fun random(excludedID: Int? = null): List<Comic>
    suspend fun list(section: HomeSection, page: Int, day: Int = 0): ComicPage
    suspend fun chapters(comicID: Int): List<Chapter>
    suspend fun allComics(): List<Comic>
    suspend fun changedComics(watermark: CatalogWatermark): List<Comic>
}

internal class ComicApi(
    private val client: OkHttpClient,
    private val baseUrl: String = ServerConfig.apiBaseUrl,
) : ComicSource {
    override suspend fun home(): HomeFeed = coroutineScope {
        val featured = async { request("/home.html").obj("data") }
        val popular = async {
            try {
                request("/getJphc.html", mapOf("limit" to "6")).comics("data")
            } catch (_: IOException) {
                emptyList()
            }
        }
        val index = featured.await()
        HomeFeed(linkedMapOf(
            HomeSection.POPULAR to popular.await(),
            HomeSection.NEW to index.optionalComics("mzsx"),
            HomeSection.RANKING to index.optionalComics("top"),
            HomeSection.RECOMMENDED to index.optionalComics("rmtj"),
        ))
    }

    override suspend fun random(excludedID: Int?): List<Comic> =
        request("/getCnxh.html", mapOf("limit" to "6", "exclude" to "${excludedID ?: 0}")).comics("data")

    override suspend fun list(section: HomeSection, page: Int, day: Int): ComicPage {
        require(page >= 1) { "Pages start at 1." }
        if (section == HomeSection.RANKING) {
            val response = request("/rank.html", query = mapOf("type" to "1", "page" to "$page"))
            return ComicPage(response.obj("result").comics("most_clicks"), response.flag("lastPage"))
        }
        val category = when (section) {
            HomeSection.POPULAR -> "competitive"
            HomeSection.NEW -> "newest"
            HomeSection.RECOMMENDED -> "recommend"
            HomeSection.RANKING -> error("Handled above")
        }
        return request("/getpage.html", query = mapOf("tp" to "$day-$category-$page"))
            .obj("result").comicPage()
    }

    override suspend fun chapters(comicID: Int): List<Chapter> {
        require(comicID > 0)
        val chapters = mutableListOf<Chapter>()
        var page = 1
        do {
            val result = request("/chapterList.html", query = mapOf("tp" to "$comicID-1-$page-1000"))
                .obj("result")
            val next = result.array("list").map(ComicJson::chapter)
            val known = chapters.mapTo(mutableSetOf()) { it.id }
            val additional = next.filter { known.add(it.id) }
            chapters += additional
            if (result.flag("lastPage") || next.isEmpty()) break
            if (additional.isEmpty()) throw IOException("The server repeated a chapter page.")
            page++
        } while (true)
        return chapters
    }

    override suspend fun allComics(): List<Comic> {
        val comics = linkedMapOf<Int, Comic>()
        val limit = 30
        var start = 0
        while (true) {
            // The server caps each response at 30 records, even when a larger limit is requested.
            val page = request("/getbook.html", mapOf(
                "start" to "$start", "limit" to "$limit", "type" to "1", "order" to "id desc",
            )).array("data").map(ComicJson::comic)
            if (page.isEmpty()) break
            val previousCount = comics.size
            page.forEach { comics[it.id] = it }
            if (comics.size == previousCount) throw IOException("The server repeated a catalog page.")
            start += page.size
        }
        return comics.values.toList()
    }

    override suspend fun changedComics(watermark: CatalogWatermark): List<Comic> {
        require(watermark.updatedAt > 0 && watermark.maxID > 0)
        val changes = linkedMapOf<Int, Comic>()
        fun merge(comic: Comic) {
            val existing = changes[comic.id]
            if (existing == null || comic.updateTime >= existing.updateTime) changes[comic.id] = comic
        }

        var pageNumber = 1
        var previousTime = Long.MAX_VALUE
        val seenUpdates = mutableSetOf<Int>()
        while (true) {
            val result = request("/cate.html", query = mapOf("tp" to "1--2-0-$pageNumber")).obj("result")
            val page = result.array("list").map(ComicJson::comic)
            val lastPage = result.flag("lastPage")
            if (page.isEmpty()) {
                if (!lastPage) throw IOException("The server returned an incomplete update page.")
                break
            }
            // Validate the entire page before relying on its date boundary, including equal timestamps.
            page.forEach { comic ->
                if (comic.updateTime <= 0 || comic.updateTime > previousTime)
                    throw IOException("The server returned an invalid update order.")
                previousTime = comic.updateTime
            }
            val newIDs = page.count { seenUpdates.add(it.id) }
            if (newIDs == 0) throw IOException("The server repeated an update page.")
            page.filter { it.updateTime >= watermark.updatedAt }.forEach(::merge)
            if (page.any { it.updateTime < watermark.updatedAt } || lastPage) break
            pageNumber++
        }

        var start = 0
        var previousID = Int.MAX_VALUE
        val seenIDs = mutableSetOf<Int>()
        while (true) {
            val page = request("/getbook.html", mapOf(
                "start" to "$start", "limit" to "30", "type" to "1", "order" to "id desc",
            )).array("data").map(ComicJson::comic)
            if (page.isEmpty()) break
            // New IDs may have old update times, so they need a separate ordered scan.
            page.forEach { comic ->
                if (comic.id > previousID || comic.updateTime <= 0)
                    throw IOException("The server returned an invalid catalog order.")
                previousID = comic.id
            }
            val newIDs = page.count { seenIDs.add(it.id) }
            if (newIDs == 0) throw IOException("The server repeated a catalog page.")
            page.filter { it.id > watermark.maxID }.forEach(::merge)
            if (page.any { it.id <= watermark.maxID }) break
            start += page.size
        }
        return changes.values.toList()
    }

    private suspend fun request(
        path: String,
        form: Map<String, String>? = null,
        query: Map<String, String> = emptyMap(),
    ): JsonObject = withContext(Dispatchers.IO) {
        val url = (baseUrl + path).toHttpUrl().newBuilder()
        query.forEach { (key, value) -> url.addQueryParameter(key, value) }
        val builder = Request.Builder().url(url.build()).header("Referer", ServerConfig.referer)
        if (form != null) {
            val body = FormBody.Builder()
            form.forEach { (key, value) -> body.add(key, value) }
            builder.post(body.build())
        }
        val payload = client.newCall(builder.build()).awaitBody()
        val result = try { Json.parseToJsonElement(payload) as? JsonObject }
            catch (_: IllegalArgumentException) { null }
            ?: throw IOException("The server returned an unexpected response.")
        val code = result.text("code").toIntOrNull()
        val page = result["result"] as? JsonObject
        val emptyPage = (page?.get("list") as? JsonArray)?.isEmpty() == true &&
            page.text("lastPage") in listOf("true", "1")
        if ((code != null && code != 200) || (result.text("succ") == "0" && !emptyPage)) {
            throw IOException(result.text("msg").ifBlank { "The server rejected this request." })
        }
        result
    }
}

internal fun defaultHttpClient(): OkHttpClient = OkHttpClient.Builder()
    .connectTimeout(15, TimeUnit.SECONDS)
    .readTimeout(30, TimeUnit.SECONDS)
    .callTimeout(60, TimeUnit.SECONDS)
    .addInterceptor { chain ->
        chain.proceed(chain.request().newBuilder().header("Referer", ServerConfig.referer).build())
    }
    .build()

internal suspend fun Call.awaitBody(): String = suspendCancellableCoroutine { continuation ->
    // Cancellation stays attached while the body is being read, not just until headers arrive.
    continuation.invokeOnCancellation { cancel() }
    enqueue(object : Callback {
        override fun onFailure(call: Call, error: IOException) {
            if (!continuation.isCancelled) continuation.resumeWithException(error)
        }

        override fun onResponse(call: Call, response: Response) {
            try {
                val text = response.use {
                    if (!it.isSuccessful) throw IOException("Server request failed (HTTP ${it.code}).")
                    it.body?.string() ?: throw IOException("The server returned an empty response.")
                }
                continuation.resume(text)
            } catch (error: IOException) {
                if (!continuation.isCancelled) continuation.resumeWithException(error)
            }
        }
    })
}

internal object ComicJson {
    private val dateFormat = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss")
    private val serverTimeZone = ZoneId.of("Asia/Shanghai")

    fun comic(value: JsonElement): Comic {
        val item = value as? JsonObject ?: throw IOException("Invalid comic record.")
        return Comic(
            id = item.requiredID(),
            title = item.text("title"),
            image = ServerConfig.imageUrl(item.text("image")),
            cover = ServerConfig.imageUrl(item.text("cover")),
            description = item.text("desc"),
            author = item.text("auther"),
            keyword = item.text("keyword"),
            follow = item.text("mark").toIntOrNull() ?: 0,
            view = item.text("view").toLongOrNull() ?: 0,
            isOver = item.text("mhstatus") == "1",
            score = item.text("pingfen").toDoubleOrNull() ?: 9.0,
            updateTime = parseDate(item.text("update_time")),
        )
    }

    fun chapter(value: JsonElement): Chapter {
        val item = value as? JsonObject ?: throw IOException("Invalid chapter record.")
        val images = when (val list = item["imagelist"]) {
            is JsonArray -> list.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }
            is JsonPrimitive -> list.contentOrNull.orEmpty().split(',')
            else -> emptyList()
        }
        return Chapter(
            id = item.requiredID(),
            title = item.text("title"),
            images = images.map { it.trim() }.filter { it.isNotEmpty() }
                .map(ServerConfig::imageUrl),
        )
    }

    private fun parseDate(value: String): Long = try {
        LocalDateTime.parse(value, dateFormat).atZone(serverTimeZone).toInstant().toEpochMilli()
    } catch (_: DateTimeParseException) {
        0
    }
}

private fun JsonObject.text(key: String): String =
    (get(key) as? JsonPrimitive)?.takeUnless { it == JsonNull }?.contentOrNull.orEmpty()

private fun JsonObject.requiredID(): Int = text("id").toIntOrNull()?.takeIf { it > 0 }
    ?: throw IOException("The server returned an invalid record ID.")

private fun JsonObject.obj(key: String): JsonObject = get(key) as? JsonObject
    ?: throw IOException("The server response is missing '$key'.")

private fun JsonObject.array(key: String): JsonArray = get(key) as? JsonArray
    ?: throw IOException("The server response is missing '$key'.")

private fun JsonObject.comics(key: String): List<Comic> =
    array(key).map(ComicJson::comic).distinctBy { it.id }

private fun JsonObject.optionalComics(key: String): List<Comic> =
    if (get(key) == null || get(key) == JsonNull) emptyList() else comics(key)

private fun JsonObject.flag(key: String): Boolean = when (text(key)) {
    "true", "1" -> true
    "false", "0" -> false
    else -> throw IOException("The server response is missing '$key'.")
}

private fun JsonObject.comicPage(): ComicPage = ComicPage(comics("list"), flag("lastPage"))
