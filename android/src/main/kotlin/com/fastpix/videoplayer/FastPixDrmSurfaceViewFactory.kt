package com.fastpix.videoplayer

import android.content.Context
import android.content.pm.ApplicationInfo
import android.util.Log
import android.view.Gravity
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.annotation.OptIn
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.ui.AspectRatioFrameLayout
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * The `fastpix/drm_surface` platform view: a native SurfaceView showing one
 * engine player's video, used for Widevine on L1 devices.
 *
 * ## Why a SurfaceView
 *
 * An L1 session decodes on a secure decoder whose output only a SurfaceView
 * can show. Flutter has to read a texture to composite it, so the engine's
 * texture shows L1 video black or green. L3 output shows on a SurfaceView too,
 * so a source that falls back to L3 still plays here.
 *
 * ## How the surface is bound
 *
 * Explicitly, the way video_player_android's platform view does it, rather
 * than through `ExoPlayer.setVideoSurfaceView`:
 *
 * * the newest view of a player is the one that shows its video;
 * * it is bound to the player whenever its surface is valid — on attach, and
 *   again every time the surface is (re)created, e.g. when shown again;
 * * it is unbound before its surface is destroyed, and on removal the video
 *   goes to the newest view still alive, or back to the texture.
 *
 * Before an L1 source reaches the engine, the texture is taken off the player
 * when no SurfaceView surface is ready yet ([prepareForL1Session]), so the
 * secure decoder is configured on the SurfaceView itself rather than created
 * on the texture and moved.
 *
 * ## Why the fit is done natively
 *
 * A SurfaceView's picture is composited by the system, not drawn by Flutter,
 * so Flutter's transforms (`FittedBox`) do not move it correctly. Dart gives
 * this view the whole player box, untransformed, and the view fits the video
 * inside it: an [AspectRatioFrameLayout] sized from the player's video size,
 * centred and clipped — `RESIZE_MODE_FIT` for contain, `ZOOM` for cover.
 *
 * Creation params: `{"textureId": <engine player id>, "fit": "contain"|"cover"|"fill"}`.
 */
@OptIn(UnstableApi::class)
internal class FastPixDrmSurfaceViewFactory(
    private val engine: () -> FlutterEngine?,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {

    private val registry = FastPixSurfaceRegistry<SurfaceView>()

    /** Players whose texture [prepareForL1Session] took off, still owed it back. */
    private val texturesDetached = HashSet<Long>()

    /** Told each time a SurfaceView's surface is bound to its player; see [FastPixDrmGates]. */
    var onSurfaceBound: ((Long) -> Unit)? = null

    /** Every player whose current source is an L1 session. */
    fun l1Sessions(): Set<Long> = registry.l1Sessions()

    /** Whether [textureId]'s newest SurfaceView has a valid surface to bind. */
    fun hasBoundSurface(textureId: Long): Boolean =
        registry.current(textureId)?.holder?.surface?.isValid == true

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *>
        val textureId = (params?.get(ARG_TEXTURE_ID) as? Number)?.toLong()
        return DrmSurfaceView(context, textureId, resizeMode(params?.get(ARG_FIT) as? String))
    }

    /**
     * Before an L1 source is given to the engine: make sure the secure decoder
     * will be configured on a SurfaceView, not the texture.
     *
     * If this player's view already has a valid surface it is (re)bound;
     * otherwise the texture is taken off, and the decoder waits for the view's
     * surface, which binds itself when created.
     */
    fun prepareForL1Session(textureId: Long) {
        registry.setL1Session(textureId, true)
        val exo = FastPixEngineAccess.exoPlayer(engine(), textureId) ?: return
        val surface = registry.current(textureId)?.holder?.surface?.takeIf { it.isValid }
        if (surface != null) {
            guarded("bind $textureId before its L1 source") { exo.setVideoSurface(surface) }
            Log.i(TAG, "player $textureId: L1 source on the existing SurfaceView")
            return
        }
        guarded("detach texture of $textureId") { exo.clearVideoSurface() }
        texturesDetached.add(textureId)
        Log.i(TAG, "player $textureId: texture detached; the decoder waits for the SurfaceView")
    }

    /**
     * Before a source that is not an L1 session: give the texture back if it
     * was taken off for an earlier L1 source and no SurfaceView shows the player.
     */
    fun onNonL1Source(textureId: Long) {
        registry.setL1Session(textureId, false)
        if (registry.hasView(textureId)) return
        if (texturesDetached.remove(textureId)) restoreTexture(textureId)
    }

    /** The engine disposed [textureId]'s player. */
    fun forget(textureId: Long) {
        registry.forget(textureId)
        texturesDetached.remove(textureId)
    }

    private fun restoreTexture(textureId: Long) {
        texturesDetached.remove(textureId)
        val player = FastPixEngineAccess.player(engine(), textureId) ?: return
        val exo = FastPixEngineAccess.exoPlayerOf(player) ?: return
        val surface = FastPixEngineAccess.textureSurfaceOf(player) ?: return
        guarded("restore texture of $textureId") { exo.setVideoSurface(surface) }
        Log.i(TAG, "player $textureId: video -> texture")
    }

    private inner class DrmSurfaceView(
        context: Context,
        private val textureId: Long?,
        resizeMode: Int,
    ) : PlatformView, Player.Listener, AnalyticsListener, SurfaceHolder.Callback {

        private val zOrder = zOrderMode(context)
        private val surfaceView = SurfaceView(context).apply {
            when (zOrder) {
                // Diagnostics only (debug builds, `debug.fastpix.drmz`): above
                // the whole window, Flutter's controls included.
                Z_TOP -> setZOrderOnTop(true)
                Z_DEFAULT -> Unit
                // Above the other SurfaceViews in the window, still behind the
                // window itself. Flutter's own renderer is a SurfaceView too,
                // full screen and opaque; at the default order the two tie and
                // this one was measured fully hidden behind it (moto g71,
                // Android 12). The Flutter widgets drawn over a hybrid
                // composition view live in overlay layers inside the window,
                // so they stay above the video.
                else -> setZOrderMediaOverlay(true)
            }
        }
        private val frame = AspectRatioFrameLayout(context).apply {
            this.resizeMode = resizeMode
            addView(surfaceView, FrameLayout.LayoutParams(MATCH, MATCH, Gravity.CENTER))
        }
        private val container = FrameLayout(context).apply {
            // Cover overflows the box; clip it to the player's bounds.
            clipChildren = true
            clipToPadding = true
            addView(frame, FrameLayout.LayoutParams(MATCH, MATCH, Gravity.CENTER))
        }
        private var exo: ExoPlayer? = null

        init {
            attach()
        }

        private fun attach() {
            val id = textureId ?: return
            val player = FastPixEngineAccess.exoPlayer(engine(), id)
            if (player == null) {
                Log.w(TAG, "player $id not found; the SurfaceView stays empty")
                return
            }
            exo = player
            registry.attach(id, surfaceView)
            surfaceView.holder.addCallback(this)
            player.addListener(this)
            player.addAnalyticsListener(this)
            applyVideoSize(player.videoSize)
            Log.i(
                TAG,
                "player $id: SurfaceView attached (state=${stateName(player.playbackState)}, " +
                    "zOrder=$zOrder)",
            )
            bindIfShowing("attach")
        }

        /** Binds this view's surface to the player, if it is valid and this view is newest. */
        private fun bindIfShowing(reason: String) {
            val id = textureId ?: return
            val player = exo ?: return
            if (registry.current(id) !== surfaceView) return
            val surface: Surface = surfaceView.holder.surface ?: return
            if (!surface.isValid) {
                Log.i(TAG, "player $id: waiting for the surface ($reason)")
                return
            }
            guarded("bind SurfaceView to $id") { player.setVideoSurface(surface) }
            texturesDetached.remove(id)
            Log.i(TAG, "player $id: video -> SurfaceView ($reason)")
            onSurfaceBound?.invoke(id)
        }

        override fun surfaceCreated(holder: SurfaceHolder) {
            Log.i(TAG, "player $textureId: surface created")
            bindIfShowing("surface created")
        }

        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
            Log.i(TAG, "player $textureId: surface ${width}x$height")
        }

        override fun surfaceDestroyed(holder: SurfaceHolder) {
            // Unbound before the surface goes; the decoder must stop using it.
            val player = exo
            if (player != null) {
                guarded("unbind destroyed surface of $textureId") {
                    player.clearVideoSurface(holder.surface)
                }
            }
            Log.i(TAG, "player $textureId: surface destroyed")
        }

        override fun onVideoSizeChanged(videoSize: VideoSize) {
            Log.i(TAG, "player $textureId: video size ${videoSize.width}x${videoSize.height}")
            applyVideoSize(videoSize)
        }

        override fun onPlaybackStateChanged(playbackState: Int) {
            Log.i(TAG, "player $textureId: state ${stateName(playbackState)}")
        }

        override fun onRenderedFirstFrame() {
            Log.i(TAG, "player $textureId: first frame rendered")
        }

        override fun onPlayerError(error: PlaybackException) {
            Log.w(TAG, "player $textureId: error ${error.errorCodeName}", error)
        }

        override fun onVideoDecoderInitialized(
            eventTime: AnalyticsListener.EventTime,
            decoderName: String,
            initializedTimestampMs: Long,
            initializationDurationMs: Long,
        ) {
            Log.i(TAG, "player $textureId: video decoder $decoderName")
        }

        override fun onVideoCodecError(eventTime: AnalyticsListener.EventTime, error: Exception) {
            Log.w(TAG, "player $textureId: video codec error", error)
        }

        override fun onDroppedVideoFrames(
            eventTime: AnalyticsListener.EventTime,
            droppedFrames: Int,
            elapsedMs: Long,
        ) {
            Log.i(TAG, "player $textureId: dropped $droppedFrames frames in ${elapsedMs}ms")
        }

        private fun applyVideoSize(size: VideoSize) {
            if (size.width <= 0 || size.height <= 0) return
            frame.setAspectRatio(size.width * size.pixelWidthHeightRatio / size.height)
        }

        override fun getView(): View = container

        override fun dispose() {
            val id = textureId ?: return
            val player = exo ?: return
            player.removeListener(this)
            player.removeAnalyticsListener(this)
            surfaceView.holder.removeCallback(this)
            when (val next = registry.detach(id, surfaceView)) {
                FastPixSurfaceRegistry.Detach.NotCurrent -> Unit
                is FastPixSurfaceRegistry.Detach.Next -> {
                    guarded("unbind $id") { player.clearVideoSurface(surfaceView.holder.surface) }
                    val surface = next.view.holder.surface
                    if (surface != null && surface.isValid) {
                        guarded("hand $id to the previous view") { player.setVideoSurface(surface) }
                        Log.i(TAG, "player $id: video -> previous SurfaceView")
                    } else {
                        // It binds itself when its surface is created again.
                        Log.i(TAG, "player $id: previous SurfaceView will bind when shown")
                    }
                }
                FastPixSurfaceRegistry.Detach.Texture -> {
                    guarded("unbind $id") { player.clearVideoSurface(surfaceView.holder.surface) }
                    restoreTexture(id)
                }
                FastPixSurfaceRegistry.Detach.Wait -> {
                    // L1 output on the texture is green. No output until the next
                    // view binds itself; a later non-L1 source gets the texture
                    // back through onNonL1Source.
                    guarded("unbind $id") { player.clearVideoSurface(surfaceView.holder.surface) }
                    texturesDetached.add(id)
                    Log.i(TAG, "player $id: L1 — no view left, waiting for the next SurfaceView")
                }
            }
            exo = null
        }
    }

    private inline fun guarded(what: String, block: () -> Unit) {
        try {
            block()
        } catch (error: RuntimeException) {
            // A player the engine already released, for one.
            Log.w(TAG, "could not $what", error)
        }
    }

    companion object {
        const val VIEW_TYPE = "fastpix/drm_surface"
        private const val TAG = "FastPixDrmSurface"
        private const val ARG_TEXTURE_ID = "textureId"
        private const val ARG_FIT = "fit"
        private const val MATCH = ViewGroup.LayoutParams.MATCH_PARENT

        private const val Z_MEDIA = "media"
        private const val Z_TOP = "top"
        private const val Z_DEFAULT = "default"

        /**
         * The SurfaceView's z-order: `media` (media overlay) always in release
         * builds. A debug build reads `adb shell setprop debug.fastpix.drmz
         * top|default|media` so the stacking can be tested without a rebuild.
         */
        private fun zOrderMode(context: Context): String {
            val debuggable = context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0
            if (!debuggable) return Z_MEDIA
            return try {
                val value = Class.forName("android.os.SystemProperties")
                    .getMethod("get", String::class.java, String::class.java)
                    .invoke(null, "debug.fastpix.drmz", Z_MEDIA) as? String
                when (value) {
                    Z_TOP, Z_DEFAULT -> value
                    else -> Z_MEDIA
                }
            } catch (_: Exception) {
                Z_MEDIA
            }
        }

        fun stateName(state: Int): String = when (state) {
            Player.STATE_IDLE -> "IDLE"
            Player.STATE_BUFFERING -> "BUFFERING"
            Player.STATE_READY -> "READY"
            Player.STATE_ENDED -> "ENDED"
            else -> "$state"
        }

        fun resizeMode(fit: String?): Int = when (fit) {
            "cover" -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
            "fill" -> AspectRatioFrameLayout.RESIZE_MODE_FILL
            else -> AspectRatioFrameLayout.RESIZE_MODE_FIT
        }
    }
}
