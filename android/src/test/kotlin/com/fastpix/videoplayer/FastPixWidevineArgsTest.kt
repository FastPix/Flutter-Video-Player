package com.fastpix.videoplayer

import com.fastpix.videoplayer.FastPixWidevineArgs.Decision
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Only a Widevine `setDataSource` on an L1 device is rewritten, and the rewrite
 * is exactly the shape that sends better_player_plus 1.2.1 down its ClearKey
 * branch — which leaves the patch's session manager in place. Everything else
 * reaches the engine untouched.
 */
class FastPixWidevineArgsTest {
    private val licenseUrl = "https://api.fastpix.com/license/widevine/video-1?token=t"

    private fun dataSource(
        licenseUrl: String? = this.licenseUrl,
        clearKey: String? = null,
        drmHeaders: Map<String, Any?>? = mapOf("X-Custom" to "1"),
    ): Map<String, Any?> = mapOf(
        "key" to "",
        "uri" to "https://stream.fastpix.com/video-1.m3u8",
        "useCache" to false,
        "licenseUrl" to licenseUrl,
        "drmHeaders" to drmHeaders,
        "clearKey" to clearKey,
    )

    private fun call(source: Map<String, Any?>?, textureId: Any? = 7) =
        mapOf("textureId" to textureId, "dataSource" to source)

    private fun decide(
        arguments: Any?,
        l1Active: Boolean = true,
        method: String = "setDataSource",
    ) = FastPixWidevineArgs.decide(method, arguments, l1Active)

    @Test
    fun `a Widevine source on an L1 device is rewritten onto the ClearKey branch`() {
        val decision = decide(call(dataSource())) as Decision.Rewrite

        assertEquals(7L, decision.textureId)
        assertEquals(licenseUrl, decision.licenseUrl)
        assertEquals(mapOf("X-Custom" to "1"), decision.drmHeaders)

        val rewritten = decision.arguments["dataSource"] as Map<*, *>
        assertNull(rewritten["licenseUrl"])
        assertTrue(rewritten.containsKey("licenseUrl"))
        assertEquals(FastPixWidevineArgs.CLEAR_KEY_PLACEHOLDER, rewritten["clearKey"])
        // Everything else the engine reads is carried over unchanged.
        assertEquals("https://stream.fastpix.com/video-1.m3u8", rewritten["uri"])
        assertEquals(false, rewritten["useCache"])
        assertEquals(7, decision.arguments["textureId"])
    }

    @Test
    fun `the original arguments are not mutated`() {
        val source = dataSource()
        decide(call(source))
        assertEquals(licenseUrl, source["licenseUrl"])
        assertNull(source["clearKey"])
    }

    @Test
    fun `an L3 device passes through`() {
        assertSame(Decision.PassThrough, decide(call(dataSource()), l1Active = false))
    }

    @Test
    fun `other methods pass through`() {
        assertSame(Decision.PassThrough, decide(call(dataSource()), method = "play"))
        assertSame(Decision.PassThrough, decide(call(dataSource()), method = "create"))
    }

    @Test
    fun `clear content passes through`() {
        assertSame(Decision.PassThrough, decide(call(dataSource(licenseUrl = null))))
        assertSame(Decision.PassThrough, decide(call(dataSource(licenseUrl = ""))))
    }

    @Test
    fun `a ClearKey source passes through`() {
        assertSame(
            Decision.PassThrough,
            decide(call(dataSource(licenseUrl = null, clearKey = "{\"keys\":[]}"))),
        )
        assertSame(Decision.PassThrough, decide(call(dataSource(clearKey = "k"))))
    }

    @Test
    fun `a payload the engine would not read passes through`() {
        assertSame(Decision.PassThrough, decide(null))
        assertSame(Decision.PassThrough, decide("setDataSource"))
        assertSame(Decision.PassThrough, decide(call(null)))
        assertSame(Decision.PassThrough, decide(call(dataSource(), textureId = null)))
        assertSame(Decision.PassThrough, decide(call(dataSource(), textureId = "7")))
    }

    @Test
    fun `a large texture id is read as a long`() {
        val decision = decide(call(dataSource(), textureId = 5_000_000_000L)) as Decision.Rewrite
        assertEquals(5_000_000_000L, decision.textureId)
    }

    @Test
    fun `an unmarked source is not gated and has no fallback`() {
        val decision = decide(call(dataSource())) as Decision.Rewrite
        assertFalse(decision.gated)
        assertNull(decision.fallbackArguments)
    }

    @Test
    fun `a marked warm source is gated, and the marker never reaches the engine`() {
        val marked = dataSource().toMutableMap().apply {
            put("uri", "https://stream.fastpix.com/video-1.m3u8${FastPixWidevineArgs.GATED_WARM_MARKER}")
        }
        val decision = decide(call(marked)) as Decision.Rewrite

        assertTrue(decision.gated)
        val rewritten = decision.arguments["dataSource"] as Map<*, *>
        assertEquals("https://stream.fastpix.com/video-1.m3u8", rewritten["uri"])
        assertEquals(FastPixWidevineArgs.CLEAR_KEY_PLACEHOLDER, rewritten["clearKey"])

        // The fallback is the original call — licence URL and all — minus the marker.
        val fallbackArguments = requireNotNull(decision.fallbackArguments)
        val fallback = fallbackArguments["dataSource"] as Map<*, *>
        assertEquals("https://stream.fastpix.com/video-1.m3u8", fallback["uri"])
        assertEquals(licenseUrl, fallback["licenseUrl"])
        assertNull(fallback["clearKey"])
        assertEquals(7, fallbackArguments["textureId"])
    }

    @Test
    fun `missing or mistyped licence headers become an empty map`() {
        val none = decide(call(dataSource(drmHeaders = null))) as Decision.Rewrite
        assertEquals(emptyMap<String, String>(), none.drmHeaders)

        val mixed = decide(
            call(dataSource(drmHeaders = mapOf("A" to "1", "B" to 2, "C" to null))),
        ) as Decision.Rewrite
        assertEquals(mapOf("A" to "1"), mixed.drmHeaders)
    }
}
