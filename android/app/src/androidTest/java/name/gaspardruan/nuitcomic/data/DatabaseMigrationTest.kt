package name.gaspardruan.nuitcomic.data

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import androidx.room.Room
import androidx.sqlite.db.SupportSQLiteDatabase
import androidx.sqlite.db.SupportSQLiteOpenHelper
import androidx.sqlite.db.framework.FrameworkSQLiteOpenHelperFactory
import androidx.test.core.app.ApplicationProvider
import androidx.test.platform.app.InstrumentationRegistry
import java.util.UUID
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DatabaseMigrationTest {
    @Test
    fun openingTheVersionOneDatabasePreservesEveryKindOfStoredData() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val name = "migration-${UUID.randomUUID()}.db"
        val schema = InstrumentationRegistry.getInstrumentation().context.assets
            .open("name.gaspardruan.nuitcomic.data.ComicDatabase/1.json").bufferedReader().use { it.readText() }
            .let(Json::parseToJsonElement).jsonObject.getValue("database").jsonObject
        val helper = FrameworkSQLiteOpenHelperFactory().create(
            SupportSQLiteOpenHelper.Configuration.builder(context).name(name)
                .callback(object : SupportSQLiteOpenHelper.Callback(1) {
                    override fun onCreate(db: SupportSQLiteDatabase) {
                        schema.getValue("entities").jsonArray.forEach { value ->
                            val entity = value.jsonObject
                            db.execSQL(entity.getValue("createSql").jsonPrimitive.content.replace(
                                "\${TABLE_NAME}", entity.getValue("tableName").jsonPrimitive.content))
                        }
                        schema.getValue("setupQueries").jsonArray.forEach { db.execSQL(it.jsonPrimitive.content) }
                    }
                    override fun onUpgrade(db: SupportSQLiteDatabase, oldVersion: Int, newVersion: Int) = Unit
                }).build()
        )
        try {
            val db = helper.writableDatabase
            val comic = ContentValues().apply {
                put("id", 42); put("comic_id", 42); put("comic_title", "Legacy book")
                put("comic_image", "https://example.test/cover.jpg"); put("comic_cover", "")
                put("comic_description", "Stored description"); put("comic_author", "Stored author")
                put("comic_keyword", "Stored keyword"); put("comic_follow", 1); put("comic_view", 2L)
                put("comic_isOver", 0); put("comic_score", 9.0); put("comic_updateTime", 1_000L)
            }
            db.insert("search_comics", SQLiteDatabase.CONFLICT_ABORT, comic)
            db.insert("library", SQLiteDatabase.CONFLICT_ABORT, ContentValues(comic).apply {
                put("isCollected", 1); put("lastReadChapterIndex", 2); put("lastReadPageIndex", 7)
                put("chapterCount", 5); put("updatedAt", 123L)
            })
            db.execSQL("INSERT INTO search_metadata(id,lastSyncAt) VALUES(1,123)")
            db.execSQL("INSERT INTO search_history(query,updatedAt) VALUES('Legacy search',123)")
            db.execSQL("INSERT INTO chapter_cache(comicID,chapters,fetchedAt) VALUES(42,?,123)",
                arrayOf("""[{"id":7,"title":"Cached chapter","imagelist":"/existing.jpg"}]"""))
            helper.close()

            val upgraded = Room.databaseBuilder(context, ComicDatabase::class.java, name)
                .addMigrations(ComicDatabase.MIGRATION_1_2).build()
            try {
                val dao = upgraded.comics()
                val stored = dao.library().first().single()
                assertTrue(stored.isCollected)
                assertEquals(2, stored.lastReadChapterIndex)
                assertEquals(7, stored.lastReadPageIndex)
                assertEquals("Legacy book", dao.search("%Legacy%").single().comic.title)
                assertEquals(listOf("Legacy search"), dao.searchHistory().first())
                assertEquals(7, ChapterCache.decode(dao.cachedChapters(42)!!.chapters).single().id)
                assertEquals(123L, dao.searchMetadata()?.lastSyncAt)
                assertNull(dao.searchMetadata()?.lastFullSyncAt)
                assertEquals(CatalogWatermark(1_000, 42), dao.searchWatermark())
                assertEquals(2, upgraded.openHelper.writableDatabase.version)
            } finally {
                upgraded.close()
            }
        } finally {
            helper.close()
            context.deleteDatabase(name)
        }
    }
}
