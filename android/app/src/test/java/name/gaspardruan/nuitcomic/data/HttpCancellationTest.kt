package name.gaspardruan.nuitcomic.data

import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.Call
import okhttp3.EventListener
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.Assert.assertTrue
import org.junit.Test

class HttpCancellationTest {
    @Test
    fun cancellingHomeAlsoCancelsTheOptionalPopularRequest() = runBlocking {
        val popularBodyStarted = CompletableDeferred<Call>()
        val client = OkHttpClient.Builder().eventListener(object : EventListener() {
            override fun responseBodyStart(call: Call) {
                if (call.request().url.encodedPath.endsWith("getJphc.html")) popularBodyStarted.complete(call)
            }
        }).build()
        MockWebServer().use { server ->
            server.dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse =
                    if (request.path == "/api/home.html")
                        MockResponse().setBody("""{"code":200,"data":{"mzsx":[{"id":1}]}}""")
                    else MockResponse().setBody("""{"code":200,"data":[{"id":2}]}""")
                        .throttleBody(1, 100, TimeUnit.MILLISECONDS)
            }
            val response = async { ComicApi(client, server.url("/api").toString()).home() }
            val popularCall = withTimeout(5_000) { popularBodyStarted.await() }
            response.cancelAndJoin()
            withTimeout(5_000) { while (client.dispatcher.runningCallsCount() > 0) delay(10) }
            assertTrue(popularCall.isCanceled())
            assertTrue(response.isCancelled)
        }
        client.connectionPool.evictAll()
        client.dispatcher.executorService.shutdown()
    }

    @Test
    fun cancellingDuringTheBodyClosesTheCall() = runBlocking {
        val bodyStarted = CompletableDeferred<Unit>()
        val client = OkHttpClient.Builder().eventListener(object : EventListener() {
            override fun responseBodyStart(call: Call) { bodyStarted.complete(Unit) }
        }).build()
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody("x".repeat(1_024)).throttleBody(1, 100, TimeUnit.MILLISECONDS))
            val call = client.newCall(Request.Builder().url(server.url("/slow")).build())
            val response = async { call.awaitBody() }
            withTimeout(5_000) { bodyStarted.await() }
            response.cancelAndJoin()
            withTimeout(5_000) {
                while (client.dispatcher.runningCallsCount() > 0) delay(10)
            }
            assertTrue(call.isCanceled())
            assertTrue(response.isCancelled)
        }
        client.connectionPool.evictAll()
        client.dispatcher.executorService.shutdown()
    }

    @Test
    fun cancellingCatalogSyncStopsTheCurrentPageAndNeverRequestsAnotherPage() = runBlocking {
        val secondBodyStarted = CompletableDeferred<Unit>()
        val bodies = AtomicInteger()
        val secondCall = AtomicReference<Call>()
        val client = OkHttpClient.Builder().eventListener(object : EventListener() {
            override fun responseBodyStart(call: Call) {
                if (bodies.incrementAndGet() == 2) {
                    secondCall.set(call)
                    secondBodyStarted.complete(Unit)
                }
            }
        }).build()
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody("""{"code":200,"data":[{"id":1,"title":"First"}]}"""))
            server.enqueue(MockResponse().setBody("""{"code":200,"data":[{"id":2,"title":"Second"}]}""")
                .throttleBody(1, 100, TimeUnit.MILLISECONDS))
            val api = ComicApi(client, server.url("/api").toString())
            val response = async { api.allComics() }
            withTimeout(5_000) { secondBodyStarted.await() }
            response.cancelAndJoin()
            withTimeout(5_000) { while (client.dispatcher.runningCallsCount() > 0) delay(10) }
            assertTrue(secondCall.get().isCanceled())
            assertTrue(server.requestCount == 2)
            assertTrue(response.isCancelled)
        }
        client.connectionPool.evictAll()
        client.dispatcher.executorService.shutdown()
    }

}
