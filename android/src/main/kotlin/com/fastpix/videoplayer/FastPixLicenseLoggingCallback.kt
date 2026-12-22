package com.fastpix.videoplayer

import android.net.Uri
import android.util.Log
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.HttpDataSource
import androidx.media3.exoplayer.drm.ExoMediaDrm
import androidx.media3.exoplayer.drm.MediaDrmCallback
import androidx.media3.exoplayer.drm.MediaDrmCallbackException
import java.util.UUID

/**
 * Logs each Widevine licence exchange, then delegates unchanged.
 *
 * A failed licence request otherwise surfaces only as "Response code: 500" — the
 * server's own error body, which says *why*, is dropped. This logs the endpoint
 * (without the token), the challenge size, the HTTP status and, on failure, the
 * response body, so a licence-server rejection can be diagnosed from logcat.
 *
 * Neither the challenge bytes nor the `?token=` query are logged: the token is a
 * credential, and the challenge is device-identifying.
 *
 * Log tag: `FastPixLicense`.
 */
@OptIn(UnstableApi::class)
internal class FastPixLicenseLoggingCallback(
    private val delegate: MediaDrmCallback,
    licenseUrl: String,
) : MediaDrmCallback {

    /** Scheme, host and path only: the `?token=` query is a credential. */
    private val endpoint: String =
        Uri.parse(licenseUrl).buildUpon().clearQuery().build().toString()

    override fun executeProvisionRequest(
        uuid: UUID,
        request: ExoMediaDrm.ProvisionRequest,
    ): MediaDrmCallback.Response = delegate.executeProvisionRequest(uuid, request)

    override fun executeKeyRequest(
        uuid: UUID,
        request: ExoMediaDrm.KeyRequest,
    ): MediaDrmCallback.Response {
        Log.i(
            TAG,
            "licence request -> $endpoint challenge=${request.data.size}B " +
                "type=${request.requestType}",
        )
        try {
            val response = delegate.executeKeyRequest(uuid, request)
            Log.i(TAG, "licence response OK")
            return response
        } catch (e: MediaDrmCallbackException) {
            val http = generateSequence(e as Throwable) { it.cause }
                .filterIsInstance<HttpDataSource.InvalidResponseCodeException>()
                .firstOrNull()
            if (http != null) {
                val body = runCatching { String(http.responseBody, Charsets.UTF_8) }
                    .getOrDefault("<unreadable>")
                    .take(MAX_BODY_CHARS)
                Log.e(
                    TAG,
                    "licence response HTTP ${http.responseCode} " +
                        "${http.responseMessage ?: ""} body=$body",
                )
            } else {
                Log.e(TAG, "licence request failed: ${e.cause ?: e}")
            }
            throw e
        }
    }

    private companion object {
        const val TAG = "FastPixLicense"
        const val MAX_BODY_CHARS = 1000
    }
}
