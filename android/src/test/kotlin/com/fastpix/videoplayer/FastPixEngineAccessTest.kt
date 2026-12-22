package com.fastpix.videoplayer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [FastPixEngineAccess] reads private fields of the pinned engine (1.2.1): the
 * prerender first-frame detector needs the first two, and the Widevine L1
 * patches need all four. A better_player_plus upgrade that renames or retypes
 * any of them fails here, not silently on a device.
 */
class FastPixEngineAccessTest {
    private val access = FastPixEngineAccess

    @Test
    fun `the engine's player registry is reachable`() {
        val field = access.field(access.PLUGIN_CLASS, access.PLAYERS_FIELD)
        assertNotNull(field)
        assertEquals("android.util.LongSparseArray", field!!.type.name)
    }

    @Test
    fun `each engine player's ExoPlayer is reachable`() {
        val field = access.field(access.PLAYER_CLASS, access.EXO_PLAYER_FIELD)
        assertNotNull(field)
        assertEquals("androidx.media3.exoplayer.ExoPlayer", field!!.type.name)
    }

    @Test
    fun `each engine player's DRM session manager is reachable`() {
        val field = access.field(access.PLAYER_CLASS, access.DRM_SESSION_MANAGER_FIELD)
        assertNotNull(field)
        assertEquals("androidx.media3.exoplayer.drm.DrmSessionManager", field!!.type.name)
    }

    @Test
    fun `each engine player's texture surface is reachable`() {
        val field = access.field(access.PLAYER_CLASS, access.SURFACE_FIELD)
        assertNotNull(field)
        assertEquals("android.view.Surface", field!!.type.name)
    }

    @Test
    fun `every field the patches need resolves`() {
        assertTrue(access.hasPlayerAccess())
        assertTrue(access.isSupported())
    }

    @Test
    fun `the consumer R8 rules keep every reflected class and field`() {
        // Unit tests run with the module directory (android/) as working dir.
        val rules = java.io.File("consumer-rules.pro").readText()
        val kept = listOf(
            access.PLUGIN_CLASS to access.PLAYERS_FIELD,
            access.PLAYER_CLASS to access.EXO_PLAYER_FIELD,
            access.PLAYER_CLASS to access.DRM_SESSION_MANAGER_FIELD,
            access.PLAYER_CLASS to access.SURFACE_FIELD,
        )
        for ((className, fieldName) in kept) {
            val type = access.field(className, fieldName)!!.type.name
            val block = Regex("""-keep class ${Regex.escape(className)} \{([^}]*)\}""")
                .find(rules)?.groupValues?.get(1)
            assertNotNull("no -keep block for $className", block)
            assertTrue(
                "$className.$fieldName ($type) is not kept",
                Regex("""\b${Regex.escape(type)}\s+$fieldName;""").containsMatchIn(block!!),
            )
        }
    }

    @Test
    fun `a renamed field is reported as missing`() {
        assertNull(access.field(access.PLAYER_CLASS, "exoPlayerRenamed"))
    }
}
