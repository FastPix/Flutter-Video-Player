package com.fastpix.videoplayer

/**
 * Decides what the Widevine L1 patch does with one call on `better_player_channel`.
 *
 * Pure — no Android or Flutter types — so every branch is unit-testable.
 *
 * ## The rewrite, and why it works
 *
 * better_player_plus 1.2.1's `BetterPlayer.setDataSource` picks a DRM path from
 * the data source's `licenseUrl` and `clearKey`:
 *
 * * a `licenseUrl` builds a Widevine session manager that **forces L3**, and
 *   stores it in the player's private `drmSessionManager` field;
 * * otherwise, a `clearKey` builds a ClearKey manager but **never assigns it**,
 *   leaving `drmSessionManager` exactly as it was;
 * * otherwise the field is set to null.
 *
 * `buildMediaSource` then reads that field. So the patch writes its own
 * Widevine manager — the same one, minus the forced L3 — into the field, and
 * forwards the call with `licenseUrl` removed and a placeholder `clearKey`. The
 * engine takes the ClearKey branch, leaves the field alone, and builds the
 * media source with the patch's manager. Headers, caching, HLS/DASH and
 * clipping all stay the engine's own.
 *
 * ## Gated warm players
 *
 * A warm player whose decoder must wait for adoption (see
 * [FastPixGatedDrmSession]) is marked by Dart with [GATED_WARM_MARKER] at the
 * end of its `uri`. The marker identifies the player on the very call that
 * builds its session — there is no state to arm beforehand, so a cold load of
 * the same video can never be mistaken for the warm one — and it is always
 * stripped before the engine sees the call.
 */
internal object FastPixWidevineArgs {
    const val SET_DATA_SOURCE = "setDataSource"
    const val TEXTURE_ID = "textureId"
    const val DATA_SOURCE = "dataSource"
    const val LICENSE_URL = "licenseUrl"
    const val DRM_HEADERS = "drmHeaders"
    const val CLEAR_KEY = "clearKey"
    const val URI = "uri"

    /** Ends the `uri` of a warm player whose decoder waits for adoption. */
    const val GATED_WARM_MARKER = "#fastpix-gated-warm"

    /**
     * The placeholder `clearKey`. Its value is never used: the ClearKey manager
     * the engine builds from it is discarded unassigned.
     */
    const val CLEAR_KEY_PLACEHOLDER = "fastpix-widevine"

    sealed class Decision {
        /** Hand the call to the engine unchanged. */
        object PassThrough : Decision()

        /**
         * Install a Widevine manager for [licenseUrl] and [drmHeaders] on the
         * player behind [textureId], then forward [arguments] in place of the
         * original ones.
         *
         * [gated] marks a warm player whose decoder waits for adoption. When the
         * manager cannot be installed, [fallbackArguments] — the original call
         * without the marker — go to the engine instead.
         */
        data class Rewrite(
            val textureId: Long,
            val licenseUrl: String,
            val drmHeaders: Map<String, String>,
            val arguments: Map<String, Any?>,
            val gated: Boolean = false,
            val fallbackArguments: Map<String, Any?>? = null,
        ) : Decision()
    }

    /**
     * What to do with [method] called with [arguments], when this device's
     * Widevine plays through the L1 patches only if [l1Active].
     *
     * Rewrites only a `setDataSource` carrying a Widevine `licenseUrl` on an L1
     * device, and only when the payload has the shape the engine itself reads.
     * Anything else — another method, ClearKey, clear content, an L3 device, a
     * payload this does not recognise — passes through unchanged.
     */
    fun decide(method: String, arguments: Any?, l1Active: Boolean): Decision {
        if (!l1Active || method != SET_DATA_SOURCE) return Decision.PassThrough
        val outer = arguments as? Map<*, *> ?: return Decision.PassThrough
        val textureId = (outer[TEXTURE_ID] as? Number)?.toLong() ?: return Decision.PassThrough
        val dataSource = outer[DATA_SOURCE] as? Map<*, *> ?: return Decision.PassThrough
        val licenseUrl = dataSource[LICENSE_URL] as? String
        if (licenseUrl.isNullOrEmpty()) return Decision.PassThrough
        // A source that is already ClearKey is not Widevine; leave it alone.
        if (!(dataSource[CLEAR_KEY] as? String).isNullOrEmpty()) return Decision.PassThrough

        val headers = (dataSource[DRM_HEADERS] as? Map<*, *>)
            ?.entries
            ?.mapNotNull { (key, value) ->
                if (key is String && value is String) key to value else null
            }
            ?.toMap()
            ?: emptyMap()

        // The real URI of a gated warm, or null for any other source.
        val unmarkedUri = (dataSource[URI] as? String)
            ?.takeIf { it.endsWith(GATED_WARM_MARKER) }
            ?.removeSuffix(GATED_WARM_MARKER)
        val gated = unmarkedUri != null
        val unmarkedSource = stringKeyed(dataSource).apply {
            if (unmarkedUri != null) put(URI, unmarkedUri)
        }
        val rewrittenSource = HashMap(unmarkedSource).apply {
            put(LICENSE_URL, null)
            put(CLEAR_KEY, CLEAR_KEY_PLACEHOLDER)
        }
        val rewritten = stringKeyed(outer).apply { put(DATA_SOURCE, rewrittenSource) }
        val fallback = if (gated) stringKeyed(outer).apply { put(DATA_SOURCE, unmarkedSource) } else null
        return Decision.Rewrite(textureId, licenseUrl, headers, rewritten, gated, fallback)
    }

    /** A copy of [map] with String keys, as the engine's `call.argument` expects. */
    private fun stringKeyed(map: Map<*, *>): HashMap<String, Any?> {
        val copy = HashMap<String, Any?>(map.size + 1)
        for ((key, value) in map) {
            if (key is String) copy[key] = value
        }
        return copy
    }
}
