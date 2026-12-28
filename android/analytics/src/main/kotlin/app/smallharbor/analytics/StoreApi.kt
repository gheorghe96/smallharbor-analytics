package app.smallharbor.analytics

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

internal class StoreResponse(val status: Int, val body: String)

internal interface StoreApi {
    /** POSTs `body` to `<baseUrl>/<route>`. Status 0 = network error. */
    suspend fun post(route: String, body: JSONObject, ctx: StoreContext): StoreResponse
}

internal class HttpStoreApi : StoreApi {
    override suspend fun post(route: String, body: JSONObject, ctx: StoreContext): StoreResponse = withContext(Dispatchers.IO) {
        body.put("appKey", ctx.appKey).put("appUserId", ctx.userId).put("environment", if (ctx.debug) "debug" else "release")
        ctx.account?.let { body.put("accountId", it) }
        var conn: HttpURLConnection? = null
        try {
            conn = (URL("${ctx.baseUrl}/$route").openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"; connectTimeout = 15_000; readTimeout = 15_000; doOutput = true
                setRequestProperty("content-type", "application/json")
            }
            conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            val status = conn.responseCode
            val text = (if (status in 200..299) conn.inputStream else conn.errorStream)?.bufferedReader()?.use { it.readText() } ?: ""
            StoreResponse(status, text)
        } catch (_: Exception) {
            StoreResponse(0, "")
        } finally {
            conn?.disconnect()
        }
    }
}
