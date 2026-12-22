package com.fastpix.videoplayer

/**
 * Which of a player's SurfaceViews shows its video, per player (`textureId`).
 *
 * Pure — generic over the view type — so it is unit-testable without Android.
 *
 * ## Why a list, not one view
 *
 * One player can have several views alive at once. Entering fullscreen builds
 * a second view while the inline one stays mounted underneath the fullscreen
 * route (better_player_plus keeps the inline widget in the tree). The newest
 * view shows the video. When it goes — leaving fullscreen — the video must go
 * back to the newest view still alive, not to the texture: the inline view is
 * not rebuilt on the way back, so nothing would re-attach it, and an L1 video
 * on the texture is black. Only when no view is left does the texture get the
 * video back.
 *
 * ## Except for an L1 session
 *
 * An L1 secure decoder cannot output to the texture: the picture is green. So
 * when an L1 player's last view goes (fullscreen exit before the inline view
 * is rebuilt, backgrounding), the answer is [Detach.Wait]: the player keeps no
 * video output until the next view is created and binds itself.
 */
internal class FastPixSurfaceRegistry<V : Any> {

    /** What a view's removal asks of the player. */
    sealed class Detach<out V> {
        /** The view was not the one showing video; nothing changes. */
        object NotCurrent : Detach<Nothing>()

        /** The view was showing video; [view] — the newest still alive — takes over. */
        data class Next<V>(val view: V) : Detach<V>()

        /** The view was the last one; the texture takes the video back. */
        object Texture : Detach<Nothing>()

        /**
         * The view was the last one of an L1 session; the player keeps no video
         * output until the next view binds itself. Never the texture.
         */
        object Wait : Detach<Nothing>()
    }

    private val views = HashMap<Long, MutableList<V>>()

    /** Players whose current source is an L1 session. */
    private val l1Sessions = HashSet<Long>()

    /** Records whether [textureId]'s current source is an L1 session. */
    fun setL1Session(textureId: Long, active: Boolean) {
        if (active) l1Sessions.add(textureId) else l1Sessions.remove(textureId)
    }

    fun isL1Session(textureId: Long): Boolean = textureId in l1Sessions

    /** Every player whose current source is an L1 session. */
    fun l1Sessions(): Set<Long> = l1Sessions.toSet()

    /** Adds [view] as [textureId]'s newest view, which now shows its video. */
    fun attach(textureId: Long, view: V) {
        val list = views.getOrPut(textureId) { mutableListOf() }
        list.removeAll { it === view }
        list.add(view)
    }

    /** The view showing [textureId]'s video, or null. */
    fun current(textureId: Long): V? = views[textureId]?.lastOrNull()

    fun hasView(textureId: Long): Boolean = views[textureId]?.isNotEmpty() == true

    /** Removes [view] and answers what the player must do about it. */
    fun detach(textureId: Long, view: V): Detach<V> {
        val list = views[textureId] ?: return Detach.NotCurrent
        val wasCurrent = list.lastOrNull() === view
        if (!list.removeAll { it === view }) return Detach.NotCurrent
        if (list.isEmpty()) views.remove(textureId)
        if (!wasCurrent) return Detach.NotCurrent
        val next = list.lastOrNull()
        return when {
            next != null -> Detach.Next(next)
            isL1Session(textureId) -> Detach.Wait
            else -> Detach.Texture
        }
    }

    /** Drops everything about [textureId], whose player is gone. */
    fun forget(textureId: Long) {
        views.remove(textureId)
        l1Sessions.remove(textureId)
    }
}
