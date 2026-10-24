package name.gaspardruan.nuitcomic.data

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put

internal object ChapterCache {
    fun encode(chapters: List<Chapter>): String = buildJsonObject {
        put("schema", 2)
        put("chapters", JsonArray(chapters.map { chapter ->
            buildJsonObject {
                put("id", chapter.id)
                put("title", chapter.title)
                put("imagelist", JsonArray(chapter.images.map(::JsonPrimitive)))
            }
        }))
    }.toString()

    fun decode(json: String): List<Chapter> {
        val value = Json.parseToJsonElement(json)
        // The website retained chapter IDs and image paths, so existing offline caches remain usable.
        val chapters = if (value is JsonArray) value else {
            val objectValue = value.jsonObject
            require(objectValue["schema"]?.jsonPrimitive?.content == "2")
            objectValue.getValue("chapters").jsonArray
        }
        return chapters.map(ComicJson::chapter)
    }

    fun current(json: String): List<Chapter>? = try { decode(json) }
        catch (_: Exception) { null }
}
