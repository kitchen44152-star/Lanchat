package com.example

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.example.crypto.QrPayloadCodec
import com.example.crypto.QrPeerIdentity
import com.example.data.local.TrustStatus
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * On-device QR import checks for the emulator QA job.
 *
 * The headless emulator has no way to show a QR code to the back camera, so the camera
 * decode step is not covered here. These tests cover what the scanner hands to the app:
 * payload verification, the peer row written by a scan, rejection of tampered payloads,
 * and the safety number both devices display.
 */
@RunWith(AndroidJUnit4::class)
class QrImportInstrumentedTest {

    private val app: LanChatApplication
        get() = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as LanChatApplication

    private val c get() = app.container

    @Test
    fun fixtureQrImportsPeerAsVerified() = runBlocking {
        val peerKeys = c.cryptoManager.generateIdentity()
        val payload = QrPayloadCodec.encode(
            QrPeerIdentity(peerKeys.nodeId, "QrFixturePeer", peerKeys.signingPubB64, peerKeys.dhPubB64)
        )
        val decoded = QrPayloadCodec.verifyAndDecode(payload, c.cryptoManager)
        assertNotNull("valid fixture payload must verify", decoded)
        assertEquals(peerKeys.nodeId, decoded!!.nodeId)

        val imported = c.repository.verifyPeerFromQr(decoded)
        assertEquals(TrustStatus.VERIFIED_QR, imported.trustStatus)

        val stored = c.database.peerDao().getPeer(peerKeys.nodeId)
        assertNotNull("peer row must exist after QR import", stored)
        assertEquals(TrustStatus.VERIFIED_QR, stored!!.trustStatus)
        assertEquals("QrFixturePeer", stored.displayName)
        assertEquals(peerKeys.signingPubB64, stored.signingPubKeyB64)
        assertEquals(peerKeys.dhPubB64, stored.dhPubKeyB64)
    }

    @Test
    fun tamperedQrPayloadsAreRejected() {
        val peerKeys = c.cryptoManager.generateIdentity()
        val valid = QrPayloadCodec.encode(
            QrPeerIdentity(peerKeys.nodeId, "TamperPeer", peerKeys.signingPubB64, peerKeys.dhPubB64)
        )
        assertNotNull("control payload must verify", QrPayloadCodec.verifyAndDecode(valid, c.cryptoManager))

        val wrongId = valid.replace("id=${peerKeys.nodeId}", "id=0000000000000000")
        assertNull("node id must be derived from the signing key", QrPayloadCodec.verifyAndDecode(wrongId, c.cryptoManager))

        val shortDh = valid.replace("dh=${peerKeys.dhPubB64}", "dh=AAAA")
        assertNull("short dh key must be rejected", QrPayloadCodec.verifyAndDecode(shortDh, c.cryptoManager))

        assertNull(QrPayloadCodec.verifyAndDecode("https://example.com/not-a-lanchat-qr", c.cryptoManager))
    }

    @Test
    fun safetyNumberMatchesOnBothSides() = runBlocking {
        val identity = c.preferencesStore.getIdentitySnapshot()
        assertTrue("device must be onboarded before this test", identity.isOnboarded)
        val peerKeys = c.cryptoManager.generateIdentity()

        val localSide = c.cryptoManager.computeSafetyNumber(
            identity.nodeId, identity.signingPubB64, identity.dhPubB64,
            peerKeys.nodeId, peerKeys.signingPubB64, peerKeys.dhPubB64
        )
        val peerSide = c.cryptoManager.computeSafetyNumber(
            peerKeys.nodeId, peerKeys.signingPubB64, peerKeys.dhPubB64,
            identity.nodeId, identity.signingPubB64, identity.dhPubB64
        )
        assertEquals(localSide, peerSide)
        assertEquals(6, localSide.trim().split(" ").size)
    }
}
