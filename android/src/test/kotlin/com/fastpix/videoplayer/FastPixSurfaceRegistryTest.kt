package com.fastpix.videoplayer

import com.fastpix.videoplayer.FastPixSurfaceRegistry.Detach
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The newest live view shows a player's video, and the video goes back to the
 * newest view still alive when it is removed — never to the texture while a
 * view remains. Leaving fullscreen is the case this exists for: the fork this
 * replaces handed the video to the texture there, and the inline L1 video went
 * black.
 */
class FastPixSurfaceRegistryTest {
    private val registry = FastPixSurfaceRegistry<String>()

    @Test
    fun `the newest view shows the video`() {
        registry.attach(1, "inline")
        assertEquals("inline", registry.current(1))
        registry.attach(1, "fullscreen")
        assertEquals("fullscreen", registry.current(1))
    }

    @Test
    fun `leaving fullscreen hands the video back to the inline view`() {
        registry.attach(1, "inline")
        registry.attach(1, "fullscreen")

        assertEquals(Detach.Next("inline"), registry.detach(1, "fullscreen"))
        assertEquals("inline", registry.current(1))
    }

    @Test
    fun `removing the last view gives the video back to the texture`() {
        registry.attach(1, "inline")
        assertSame(Detach.Texture, registry.detach(1, "inline"))
        assertFalse(registry.hasView(1))
        assertNull(registry.current(1))
    }

    @Test
    fun `removing a view that is not showing changes nothing`() {
        registry.attach(1, "inline")
        registry.attach(1, "fullscreen")

        // The fullscreen route built its view before the old one went.
        assertSame(Detach.NotCurrent, registry.detach(1, "inline"))
        assertEquals("fullscreen", registry.current(1))
        assertSame(Detach.Texture, registry.detach(1, "fullscreen"))
    }

    @Test
    fun `removing an unknown view changes nothing`() {
        assertSame(Detach.NotCurrent, registry.detach(1, "never-attached"))
        registry.attach(1, "inline")
        assertSame(Detach.NotCurrent, registry.detach(1, "other"))
        assertEquals("inline", registry.current(1))
    }

    @Test
    fun `re-attaching a view makes it newest without duplicating it`() {
        registry.attach(1, "a")
        registry.attach(1, "b")
        registry.attach(1, "a")
        assertEquals("a", registry.current(1))
        assertEquals(Detach.Next("b"), registry.detach(1, "a"))
        assertSame(Detach.Texture, registry.detach(1, "b"))
    }

    @Test
    fun `players are independent`() {
        registry.attach(1, "one")
        registry.attach(2, "two")
        assertSame(Detach.Texture, registry.detach(1, "one"))
        assertEquals("two", registry.current(2))
    }

    @Test
    fun `forgetting a player drops its views`() {
        registry.attach(1, "inline")
        registry.forget(1)
        assertFalse(registry.hasView(1))
        assertTrue(registry.current(1) == null)
    }

    // An L1 secure decoder on the texture shows green, so the last view of an
    // L1 session going must never hand the video to the texture.
    @Test
    fun `an L1 player's last view going waits instead of using the texture`() {
        registry.setL1Session(1, true)
        registry.attach(1, "fullscreen")
        assertSame(Detach.Wait, registry.detach(1, "fullscreen"))
        assertFalse(registry.hasView(1))
    }

    @Test
    fun `an L1 player leaving fullscreen still goes to the inline view`() {
        registry.setL1Session(1, true)
        registry.attach(1, "inline")
        registry.attach(1, "fullscreen")
        assertEquals(Detach.Next("inline"), registry.detach(1, "fullscreen"))
        assertSame(Detach.Wait, registry.detach(1, "inline"))
    }

    @Test
    fun `a clear source after an L1 one gets the texture again`() {
        registry.setL1Session(1, true)
        registry.setL1Session(1, false)
        registry.attach(1, "inline")
        assertSame(Detach.Texture, registry.detach(1, "inline"))
    }

    @Test
    fun `an L1 session affects only its own player`() {
        registry.setL1Session(1, true)
        registry.attach(2, "two")
        assertSame(Detach.Texture, registry.detach(2, "two"))
    }

    @Test
    fun `forgetting a player ends its L1 session`() {
        registry.setL1Session(1, true)
        registry.forget(1)
        assertFalse(registry.isL1Session(1))
    }
}
